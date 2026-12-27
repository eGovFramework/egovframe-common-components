import os
from pathlib import Path
import shutil
import sys
import tempfile
import unittest
from unittest.mock import patch

import sheet_inspect as sheet
from sheet_common import SheetError, new_id, valid_id


class SheetInspectTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        self.root = self.home / '선택한 폴더'
        self.root.mkdir()
        environment = patch.dict(os.environ, HOME=str(self.home), PATH=str(self.root))
        environment.start()
        self.addCleanup(environment.stop)

    def write(self, name, text=''):
        path = self.root / name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(text, encoding='utf-8')
        return path

    def prepare(self, module='.'):
        return sheet.prepare(str(self.root), module, new_id())

    @staticmethod
    def checks(data):
        return {row['key']: row for row in data['checks']}

    def test_direct_project_and_nested_module_are_static_and_independent(self):
        flag = self.home / 'executed'
        code = f'from pathlib import Path\nPath({str(flag)!r}).touch()\n'
        for name in ('setup.py', 'sitecustomize.py', 'test_main.py', 'services/api/tests/math_test.py'):
            self.write(name, code)
        for tool in ('git', 'python3', '.git/hooks/post-checkout'):
            self.write(tool, f'#!/bin/sh\n: > "{flag}"\n').chmod(0o755)
        self.write('.git/HEAD', 'ref: refs/heads/feature/api\n')
        self.write('services/api/pyproject.toml', '[project]\nname = "api"\nrequires-python = ">=3.9, <4"\n')
        listing = sheet.inventory(str(self.root))
        self.assertTrue(listing['complete'])
        candidates = {item['modulePath']: item for item in listing['candidates']}
        self.assertEqual(set(candidates), {'.', 'services/api'})
        for module, candidate in candidates.items():
            self.assertEqual(candidate['branch'], 'feature/api')
            result = self.prepare(module)
            self.assertEqual(result['readiness'], 'ready')
            for key in ('projectId', 'moduleId'):
                self.assertTrue(valid_id(result[key]))
                self.assertEqual(result[key], candidate[key])
        api = self.prepare('services/api')
        self.assertEqual(self.checks(api)['tests']['source'], 'tests/math_test.py')
        self.assertEqual(self.checks(api)['declaration']['source'], 'pyproject.toml')
        plan = sheet.command(str(self.root), 'services/api')
        self.assertEqual(plan['cwd'], str(self.root / 'services/api'))
        self.assertEqual(plan['argv'][0], str(Path(sys.executable).resolve()))
        self.assertFalse(flag.exists())
        (self.root / 'test_main.py').unlink()
        self.assertEqual(self.prepare()['readiness'], 'blocked')
        self.assertEqual(self.prepare('services/api')['targetRevision'], api['targetRevision'])

    def test_same_name_worktrees_are_distinct_and_branch_read_stays_inside_root(self):
        main = 'one/orders'
        linked = 'two/orders'
        self.write(main + '/.git/HEAD', 'ref: refs/heads/main\n')
        admin = self.root / main / '.git/worktrees/other'
        marker = self.write(linked + '/.git', f'gitdir: {admin}\n')
        self.write(admin / 'gitdir', f'{marker}\n')
        self.write(admin / 'HEAD', 'ref: refs/heads/other\n')
        for project in (main, linked):
            self.write(project + '/api/setup.cfg', '[options]\npython_requires = >=3\n')
            self.write(project + '/api/test.py')
        modules = [item for item in sheet.inventory(str(self.root))['candidates'] if item['modulePath'] == 'api']
        self.assertEqual({m['branch'] for m in modules}, {'main', 'other'})
        self.assertEqual(len({m['projectId'] for m in modules}), 2)
        separate = sheet.inventory(str(marker.parent))['candidates']
        self.assertEqual([c['branch'] for c in separate], [None, None])
        with self.assertRaises(SheetError):
            self.prepare(linked + '/api')

    def test_revision_covers_content_even_with_restored_mtime_but_not_sibling_inputs(self):
        self.write('test_main.py')
        source = self.write('src/app.py', 'x = 1')
        self.write('other/pyproject.toml', '[project]\nname="other"')
        before = self.prepare()
        self.assertRegex(before['targetRevision'], r'^sha256:[0-9a-f]{64}$')
        self.write('other/test_failing.py', 'raise RuntimeError')
        self.assertEqual(before['targetRevision'], self.prepare()['targetRevision'])
        stamp = source.stat()
        source.write_text('x = 2')
        os.utime(source, ns=(stamp.st_atime_ns, stamp.st_mtime_ns))
        after = self.prepare()
        self.assertEqual(before['moduleId'], after['moduleId'])
        self.assertNotEqual(before['targetRevision'], after['targetRevision'])
        self.write('settings.json', '{}')
        self.assertNotEqual(after['targetRevision'], self.prepare()['targetRevision'])

    def test_replacing_module_or_parent_invalidates_unchanged_content(self):
        self.write('api/requirements.txt')
        self.write('api/test_main.py')
        before = self.prepare('api')
        (self.root / 'api').rename(self.home / 'old-module')
        shutil.copytree(self.home / 'old-module', self.root / 'api')
        changed = self.prepare('api')
        self.assertEqual(before['projectId'], changed['projectId'])
        self.assertNotEqual(before['moduleId'], changed['moduleId'])
        self.assertNotEqual(before['targetRevision'], changed['targetRevision'])
        self.root.rename(self.home / 'old-project')
        self.root.mkdir()
        (self.home / 'old-project/api').rename(self.root / 'api')
        replaced = self.prepare('api')
        self.assertNotEqual(changed['projectId'], replaced['projectId'])
        self.assertNotEqual(changed['moduleId'], replaced['moduleId'])

    def test_paths_and_nonregular_inputs_cannot_escape_or_be_approved(self):
        outside = self.home / 'outside'
        outside.mkdir()
        (outside / 'test_private.py').touch()
        (self.root / 'linked').symlink_to(outside)
        (self.root / 'test_escape.py').symlink_to(outside / 'test_private.py')
        self.write('test_real.py')
        for module in ('../outside', 'linked', '/absolute', 'dir/../linked', 'bad\nname'):
            with self.subTest(module=module), self.assertRaises(SheetError) as rejection:
                self.prepare(module)
            self.assertEqual(rejection.exception.code, 'OUT_OF_SCOPE')
        with self.assertRaises(SheetError):
            sheet.inventory(str(self.root / 'linked'))
        listing = sheet.inventory(str(self.root))
        self.assertFalse(listing['complete'])
        self.assertNotIn('test_private.py', str(listing))
        result = self.prepare()
        self.assertIsNone(result['targetRevision'])
        self.assertEqual(self.checks(result)['scope']['reasonCode'], 'OUT_OF_SCOPE')
        (self.root / 'linked').unlink()
        (self.root / 'test_escape.py').unlink()
        os.mkfifo(self.root / 'test_pipe.py')
        self.assertEqual(self.prepare()['readiness'], 'blocked')

    def test_invalid_declarations_version_mismatch_and_package_hook(self):
        self.write('__init__.py', 'raise RuntimeError\ndef load_tests(loader, tests, pattern): return tests\n')
        self.write('pyproject.toml', '[project]\nrequires-python = ">=80"\n')
        mismatch = self.prepare()
        self.assertEqual(mismatch['readiness'], 'blocked')
        self.assertEqual(self.checks(mismatch)['runtime']['reasonCode'], 'RUNTIME_MISMATCH')
        self.write('pyproject.toml', '[project\nrequires-python = "invalid"\n')
        self.assertEqual(self.checks(self.prepare())['declaration']['reasonCode'], 'INVALID_DECLARATION')
        self.write('pyproject.toml', '[project]\nrequires-python = ">=3"\n')
        ready = self.prepare()
        self.assertEqual(ready['readiness'], 'ready')
        self.assertEqual(self.checks(ready)['tests']['source'], '__init__.py')

    def test_package_suite_is_static_evidence_even_beside_an_empty_test_file(self):
        flag = self.home / 'imported'
        side_effect = f'from pathlib import Path\nPath({str(flag)!r}).touch()\n'
        for prefix in ('', 'tests/'):
            self.write(prefix + 'run.py', side_effect + 'def load_tests(loader, tests, pattern): return tests\n')
            for source in ('import unittest\nclass Case(unittest.TestCase):\n def test_check(self): pass\n',
                           'from unittest import TestCase as Base\nclass Case(Base):\n def test_check(self): pass\n',
                           'from .run import load_tests\n'):
                with self.subTest(prefix=prefix, source=source):
                    init = self.write(prefix + '__init__.py', side_effect + source)
                    for empty in (False, True):
                        if empty:
                            self.write('test_empty.py')
                        result = self.prepare()
                        self.assertEqual(result['readiness'], 'ready')
                        self.assertEqual(self.checks(result)['tests']['source'], prefix + '__init__.py')
                        self.assertFalse(flag.exists())
                    (self.root / 'test_empty.py').unlink()
                    init.unlink()

    def test_no_package_evidence_from_strings_other_modules_or_excluded_trees(self):
        self.write('tests/__init__.py', '"""class Case(unittest.TestCase): pass"""\n'
                   '# def load_tests(loader, tests, pattern): return tests\nfrom .run import load_tests as other')
        self.write('tests/run.py', 'def load_tests(loader, tests, pattern): return tests\n')
        self.write('nested/pyproject.toml', '[project]\nname = "nested"')
        for prefix in ('nested', 'vendor', 'fixtures', '.private'):
            self.write(prefix + '/__init__.py', 'from .run import load_tests')
        self.assertEqual(self.checks(self.prepare())['tests']['state'], 'missing')
        self.assertEqual(self.prepare('nested')['readiness'], 'ready')

    def test_empty_truncated_and_mixed_required_defects_are_not_equivalent(self):
        empty = sheet.inventory(str(self.root))
        self.assertEqual(empty['candidates'], [])
        self.assertTrue(empty['complete'])
        self.write('test_ok.py')
        self.write('config.toml')
        with patch.object(sheet, 'MAX_FILES', 1):
            listing = sheet.inventory(str(self.root))
            self.assertFalse(listing['complete'])
            self.assertEqual(listing['issues'][0]['reasonCode'], 'SCAN_INCOMPLETE')
            unknown = self.prepare()
            self.assertEqual(unknown['readiness'], 'error')
            self.assertIsNone(unknown['targetRevision'])
            with patch.object(sys, 'executable', str(self.home / 'absent')):
                mixed = self.prepare()
            self.assertEqual(mixed['readiness'], 'blocked')
            self.assertEqual(self.checks(mixed)['runtime']['reasonCode'], 'RUNTIME_MISSING')
            self.assertEqual(self.checks(mixed)['tests']['state'], 'unknown')
        self.write('pyproject.toml', '#' * (sheet._MAX_DECLARATION + 1))
        oversized = self.prepare()
        self.assertEqual(oversized['readiness'], 'error')
        self.assertEqual(self.checks(oversized)['declaration']['reasonCode'], 'SCAN_INCOMPLETE')
