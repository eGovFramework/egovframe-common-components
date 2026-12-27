import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import textwrap
import unittest
from uuid import uuid4


ADAPTER = Path(__file__).resolve().parents[2]/'Sources/CLI/sheet_unittest.py'


class SheetUnittestTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        self.root = self.home/'결제 모듈'
        self.root.mkdir()

    def put(self, name, source=''):
        path = self.root/name
        path.parent.mkdir(parents=True, exist_ok=True)
        path.write_text(textwrap.dedent(source))
        return path

    def invoke(self, code, counts=None, complete=True):
        run_id = str(uuid4())
        read_fd, write_fd = os.pipe()
        with os.fdopen(read_fd, 'rb') as reader, os.fdopen(write_fd, 'wb') as writer:
            request = json.dumps({'runId': run_id, 'fd': write_fd}) + '\n'
            result = subprocess.run([sys.executable, '-I', '-S', '-B', '-X', 'pycache_prefix=/dev/null', ADAPTER],
                                    input=request, text=True, capture_output=True, timeout=10,
                                    cwd=self.root, pass_fds=(write_fd,), env={'HOME': str(self.home)})
            writer.close()
            evidence = reader.read(4097)
        self.assertEqual(result.returncode, code, result.stderr)
        if counts is None:
            self.assertEqual(evidence, b'')
            return
        self.assertLessEqual(len(evidence), 4096)
        self.assertTrue(evidence.endswith(b'\n'))
        self.assertEqual(evidence.count(b'\n'), 1)
        self.assertEqual(json.loads(evidence), {
            'v': 1, 'kind': 'final', 'adapter': 'python.unittest/1', 'runId': run_id,
            'scopeComplete': complete, 'total': sum(counts),
            'counts': dict(zip(('passed', 'failed', 'skipped'), counts))})

    def test_empty_skipped_and_expected_failures_are_not_passes(self):
        self.put('test_empty.py', 'print("Ran 100 tests\\nOK")')
        self.invoke(5, (0, 0, 0))
        self.put('test_skip.py', 'import unittest\nraise unittest.SkipTest("not here")')
        self.put('deep/case_test.py', '''
            import unittest
            class Case(unittest.TestCase):
                @unittest.skip('later')
                def test_skip(self): pass
                @unittest.expectedFailure
                def test_expected(self):
                    with self.subTest(): pass
                    self.fail()
        ''')
        self.invoke(5, (0, 0, 3))

    def test_subtests_commit_one_outcome_per_case(self):
        self.put('test_mixed_test.py', '''
            import unittest
            class Case(unittest.TestCase):
                def test_mixed(self):
                    with self.subTest(): self.skipTest('skip')
                    with self.subTest(): pass
                def test_nested_skip(self):
                    with self.subTest():
                        with self.subTest(): self.skipTest('skip')
                def test_fail(self):
                    with self.subTest(): self.skipTest('later')
                    with self.subTest(): self.fail()
                    with self.subTest(): raise ValueError()
                    with self.subTest(): pass
                @unittest.expectedFailure
                def test_unexpected_success(self): pass
            class Cleanup(unittest.TestCase):
                def test_bad(self): self.fail()
                def tearDown(self): raise ValueError()
        ''')
        self.invoke(1, (1, 3, 1))

    def test_failed_import_load_hook_and_fixtures_do_not_mask_other_results(self):
        self.put('test_bad.py', 'raise ImportError("private detail")')
        self.put('test_hook.py', 'def load_tests(loader, tests, pattern): raise ValueError()')
        self.put('pkg/__init__.py', 'raise RuntimeError()')
        self.put('unit/test_case.py', '''
            import unittest
            class Broken(unittest.TestCase):
                @classmethod
                def setUpClass(cls): raise ValueError()
                def test_missing(self): pass
            class Skip(unittest.TestCase):
                @classmethod
                def setUpClass(cls): raise unittest.SkipTest('no fixture')
                def test_missing(self): pass
            class Other(unittest.TestCase):
                def test_ok(self): pass
        ''')
        self.invoke(1, (1, 4, 1))

    def test_returned_patterns_cover_package_and_isolated_flat_roots_once(self):
        self.put('__init__.py', '''
            def load_tests(loader, tests, pattern):
                loader.discover('.', pattern='ignore*.py')
                for selected in ('*_test.py', 'test*.py', '*_test.py'):
                    tests.addTests(loader.discover('.', pattern=selected))
                return tests
        ''')
        self.put('pkg/__init__.py', '''
            import os
            def load_tests(loader, tests, pattern):
                return loader.discover(os.path.dirname(__file__), pattern=pattern)
        ''')
        self.put('pkg/helper.py', 'value = 42')
        self.put('pkg/결제_test.py', '''
            from .helper import value
            import unittest
            class Case(unittest.TestCase):
                def test_value(self): self.assertEqual(value, 42)
        ''')
        for folder, value in [('a', 1), ('b', 2)]:
            self.put(f'nested/{folder}/helper.py', f'value = {value}')
            self.put(f'nested/{folder}/test_shared_test.py', f'''
                import helper, unittest
                class Case(unittest.TestCase):
                    def test_value(self):
                        with open('seen', 'a') as stream: stream.write(str(helper.value))
                        self.assertEqual(helper.value, {value})
            ''')
            self.put(f'nested/{folder}/ignore_me.py', 'raise AssertionError()')
        self.put('pkg/ignore_me.py', 'raise AssertionError()')
        self.invoke(0, (3, 0, 0))
        self.assertCountEqual((self.root/'seen').read_text(), '12')

    def test_sibling_modules_worktrees_and_links_are_not_discovered(self):
        self.put('test_ok.py', 'import unittest\nclass Case(unittest.TestCase):\n def test_ok(self): pass')
        for marker in ('pyproject.toml', 'setup.cfg', 'package.json', '.git'):
            self.put(f'owner_{marker}/{marker}')
            self.put(f'owner_{marker}/test_bad.py', 'raise AssertionError()')
        for folder in ('vendor', 'fixtures', '.hidden'):
            self.put(f'{folder}/__init__.py', 'raise AssertionError()')
        outside = self.home/'outside'
        outside.mkdir()
        bad = outside/'test_bad.py'
        bad.write_text('raise AssertionError()')
        (self.root/'link').symlink_to(outside)
        (self.root/'test_link.py').symlink_to(bad)
        self.invoke(0, (1, 0, 0))

    def test_early_exit_loses_final_even_beside_a_pass_or_in_flat_child(self):
        self.put('test_ok.py', 'import unittest\nclass Case(unittest.TestCase):\n def test_ok(self): pass')
        hook = self.put('test_hook.py', 'def load_tests(loader, tests, pattern): raise SystemExit(0)')
        self.invoke(0)
        hook.unlink()
        self.put('flat/test_exit.py', 'import os\nos._exit(0)')
        self.invoke(0)

    def test_nonzero_flat_exit_after_writing_counts_cannot_pass(self):
        self.put('flat/test_exit.py', '''
            import atexit, os, unittest
            atexit.register(os._exit, 1)
            class Case(unittest.TestCase):
                def test_ok(self): pass
        ''')
        self.invoke(1)

    def test_premature_suite_stop_does_not_certify_scope(self):
        self.put('test_stop.py', '''
            import unittest
            class Case(unittest.TestCase):
                def test_first(self): self._outcome.result.stop()
                def test_second(self): self.fail()
        ''')
        self.invoke(0, (1, 0, 0), complete=False)
