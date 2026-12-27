import json
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys
import tempfile
import unittest


ROOT = Path(__file__).resolve().parents[2]


class ProjectCheckExitTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        bundle = tempfile.TemporaryDirectory()
        cls.addClassCleanup(bundle.cleanup)
        cls.resources = Path(bundle.name).resolve()/'Contents/Resources'
        # Resolve sibling imports, subpackages and policy exactly as in the app bundle.
        shutil.copytree(ROOT/'Sources/CLI', cls.resources, ignore=shutil.ignore_patterns('__pycache__'))
        shutil.copy2(ROOT/'Resources/Policies/maru-studio-v1.json', cls.resources)

    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        self.project = self.home/'Developer/si/app'
        self.project.mkdir(parents=True)
        (self.project/'pom.xml').write_text('<project/>')
        self.wrapper = self.project/'mvnw'
        self.wrapper.write_text('#!/bin/sh\necho PRIVATE\necho PRIVATE >&2\n'
                                'if [ "$1" = test ]; then exit 7; fi\nexit 0\n')
        self.wrapper.chmod(0o700)

    def invoke(self, *args, shorten_timeout=False):
        command = [self.resources/'maru', 'project-check']
        if shorten_timeout:
            # Shorten only the approved child's wait, keeping the real kill and reap path.
            command = [sys.executable, '-I', '-B', '-c', '''
import runpy, subprocess, sys
wait = subprocess.Popen.wait
def short_wait(self, timeout=None):
    return wait(self, timeout=0 if timeout == 300 else timeout)
subprocess.Popen.wait = short_wait
sys.argv.pop(0)
runpy.run_path(sys.argv[0], run_name='__main__')
''', self.resources/'project_check.py']
        return subprocess.run([*command, *args], cwd=self.home, capture_output=True,
                              text=True, timeout=10, env={'HOME':str(self.home), 'PATH':'/usr/bin:/bin'})

    def commands(self):
        inspection = self.invoke(self.project)
        self.assertEqual(inspection.returncode, 0, inspection.stdout + inspection.stderr)
        return {item['argv'][-1]:item for item in json.loads(inspection.stdout)['commands']}

    def python_project(self):
        self.project = self.home/'Developer/si/python tests'
        self.project.mkdir()
        return self.project

    def run_python(self, expected, module=None):
        inspection = self.invoke(self.project)
        self.assertEqual(inspection.returncode, 0, inspection.stderr)
        items = json.loads(inspection.stdout)['commands']
        item, = (c for c in items if module is None or c['module']==module)
        result = self.invoke('run', self.project, item['id'], '--approve', item['token'])
        self.assertEqual(result.returncode, 0 if expected==0 else 2, result.stdout + result.stderr)
        self.assertEqual(json.loads(result.stdout)['code'], expected)
        return item

    def test_fresh_approval_reads_source_instead_of_matching_timestamp_cache(self):
        folder = self.python_project()
        test = folder/'test_code.py'
        test.write_text('import unittest, helper\nclass Case(unittest.TestCase):\n'
                        '    def test_value(self): self.assertEqual(helper.value, 1)\n')
        helper = folder/'helper.py'
        helper.write_text('value = 1\n')
        previous = helper.stat()
        # Seed a real cache independently of the launcher, which may suppress writes.
        subprocess.run(['python3','-m','py_compile',test.name,helper.name],cwd=folder,
                       env={'HOME':str(self.home),'PATH':'/usr/bin:/bin'},check=True)
        old = self.run_python(0)
        helper.write_text('value = 2\n')
        os.utime(helper, ns=(previous.st_atime_ns,previous.st_mtime_ns))
        denied = self.invoke('run',folder,old['id'],'--approve',old['token'])
        self.assertEqual(denied.returncode,1)
        self.run_python(1)

    def test_suffix_only_and_empty_discovery_never_pass_vacuously(self):
        folder = self.python_project()
        test = folder/'math_test.py'
        (folder/'__init__.py').touch()
        test.write_text('import unittest\nclass Case(unittest.TestCase):\n'
                        '    def test_math(self): self.fail("not yet")\n')
        self.run_python(1)
        test.write_text('import unittest\n')
        self.run_python(5)

    def test_skips_alone_are_empty_but_do_not_cancel_a_pass(self):
        folder = self.python_project()
        (folder/'test_skip.py').write_text(
            'import unittest\nclass Case(unittest.TestCase):\n'
            ' @unittest.skip("not available")\n def test_skip(self): pass\n'
            'class Other(unittest.TestCase):\n'
            ' @classmethod\n def setUpClass(cls): raise unittest.SkipTest("no fixture")\n'
            ' def test_other(self): pass\n')
        self.run_python(5)
        tests = folder/'tests'
        tests.mkdir()
        child = tests/'test_child.py'
        child.write_text('import unittest\nraise unittest.SkipTest("not supported")\n')
        self.run_python(5)
        child.write_text('import unittest\nclass T(unittest.TestCase):\n def test_ok(self): pass\n')
        self.run_python(0)
        child.unlink()
        (folder/'test_ok.py').write_text('import unittest\nclass T(unittest.TestCase):\n def test_ok(self): pass\n')
        self.run_python(0)

    def test_subtest_success_counts_even_when_other_subtests_skip(self):
        test = self.python_project()/'test_cases.py'
        for values, expected in [((0, 0), 5), ((0, 1), 0)]:
            with self.subTest(values=values):
                test.write_text(
                    'import unittest\nclass T(unittest.TestCase):\n def test_values(self):\n'
                    f'  for value in {values}:\n'
                    '   with self.subTest(value=value):\n'
                    '    if not value: self.skipTest("not available")\n'
                    '    self.assertEqual(value, 1)\n')
                self.run_python(expected)

    def test_parent_and_fixture_skips_do_not_certify_successful_subtests(self):
        folder = self.python_project()
        (folder/'test_skip.py').write_text(
            'import unittest\nclass T(unittest.TestCase):\n'
            ' def test_skip(self):\n  with self.subTest(): pass\n  self.skipTest("parent")\n'
            ' def test_cleanup(self):\n  self.addCleanup(self.skipTest, "later")\n  with self.subTest(): pass\n'
            'class U(unittest.TestCase):\n def test_teardown(self):\n  with self.subTest(): pass\n'
            ' def tearDown(self): self.skipTest("later")\n')
        self.run_python(5)
        (folder/'test_ok.py').write_text('import unittest\nclass T(unittest.TestCase):\n def test_ok(self): pass\n')
        self.run_python(0)

    def test_hook_reselects_prefix_and_name_patterns_before_running(self):
        folder = self.python_project()
        case = ('import unittest\nclass T(unittest.TestCase):\n'
                ' def test_a(self):\n  with open("seen","a") as f: f.write("a")\n'
                ' def check_bad(self):\n  with open("seen","a") as f: f.write("b")\n  self.fail()\n')
        for selector, action, expected, seen in [
                ('testMethodPrefix = "check"', 'return loader.loadTestsFromTestCase(T)', 1, 'b'),
                ('testMethodPrefix = "check"', 'tests.addTests(loader.loadTestsFromTestCase(T)); return tests', 1, 'ab'),
                ('testNamePatterns = ["*.test_a"]', 'return loader.loadTestsFromTestCase(T)', 0, 'a')]:
            with self.subTest(selector=selector, action=action):
                extra = ' def test_bad(self): self.fail()\n' if 'testNamePatterns' in selector else ''
                (folder/'test_one.py').write_text(case + extra + 'def load_tests(loader, tests, pattern):\n'
                                                  f' loader.{selector}\n {action}\n')
                self.run_python(expected)
                self.assertEqual((folder/'seen').read_text(), seen)
                (folder/'seen').unlink()

    def test_flat_discovery_uses_each_retained_prefix_and_name_selection(self):
        root = self.python_project()
        flat = root/'tests/flat'
        flat.mkdir(parents=True)
        (flat/'test_a.py').write_text(
            'import unittest\nclass T(unittest.TestCase):\n'
            ' def test_first(self):\n  with open("seen","a") as f: f.write("a")\n'
            ' def test_second(self):\n  with open("seen","a") as f: f.write("b")\n'
            ' def test_z(self): self.fail()\n'
            ' def check_bad(self):\n  with open("seen","a") as f: f.write("c")\n  self.fail()\n')
        hook = root/'tests/__init__.py'
        hook.write_text(
            'def load_tests(loader, tests, pattern):\n'
            ' loader.testMethodPrefix = "check"\n'
            ' return loader.discover("tests", pattern="test*.py", top_level_dir=".")\n')
        self.run_python(1)
        self.assertEqual((root/'seen').read_text(), 'c')
        (root/'seen').unlink()
        hook.write_text(
            'def load_tests(loader, tests, pattern):\n'
            ' loader.testNamePatterns = []\n'
            ' for names in ([], ["*.test_first"], ["*.test_second"]):\n'
            '  loader.testNamePatterns[:] = names\n'
            '  tests.addTests(loader.discover("tests", pattern="test*.py", top_level_dir="."))\n'
            ' loader.testNamePatterns[:] = ["*.test_z"]\n'
            ' return tests\n')
        self.run_python(0)
        self.assertEqual((root/'seen').read_text(), 'ab')

    def test_hook_can_return_multiple_loader_cases_for_the_same_method(self):
        root = self.python_project()
        (root/'test_variants.py').write_text(
            'import unittest\nclass T(unittest.TestCase):\n'
            ' def test_variant(self):\n'
            '  with open("seen","a") as f: f.write(str(self.i))\n'
            '  self.assertEqual(self.i, 1)\n'
            'def load_tests(loader, tests, pattern):\n'
            ' first, = loader.loadTestsFromTestCase(T)\n'
            ' second, = loader.loadTestsFromTestCase(T)\n'
            ' first.i, second.i = 1, 2\n'
            ' return unittest.TestSuite([first, first, second])\n')
        self.run_python(1)
        self.assertEqual((root/'seen').read_text(), '112')

    def test_nested_skip_requires_a_reported_success(self):
        test = self.python_project()/'test_cases.py'
        source = ('import unittest\nclass T(unittest.TestCase):\n def test_values(self):\n'
                  '  with self.subTest("outer"):\n'
                  '   with self.subTest("inner"): self.skipTest("not available")\n')
        # A bare assertion does not yield a successful case or subtest to unittest.
        test.write_text(source + '   self.assertTrue(True)\n')
        self.run_python(5)
        test.write_text(source + '   with self.subTest("other"): self.assertTrue(True)\n')
        self.run_python(0)
        test.write_text(source + '   self.fail()\n')
        self.run_python(1)

    def test_separate_flat_module_runs_nested_failures_despite_empty_inputs(self):
        folder = self.python_project()
        (folder/'test_control.py').write_text('import unittest\nclass T(unittest.TestCase):\n def test_ok(self): pass\n')
        nested = folder/'tests/integration'
        nested.mkdir(parents=True)
        (folder/'tests/requirements.txt').touch()
        (nested/'test_00.py').touch()
        (nested/'test_bad.py').write_text('import unittest\nclass T(unittest.TestCase):\n def test_bad(self): self.fail()\n')
        self.run_python(0, '.')
        self.run_python(1, 'tests')

    def test_bom_only_first_test_cannot_hide_nested_failure(self):
        tests = self.python_project()/'tests'
        (tests/'api').mkdir(parents=True)
        (tests/'requirements.txt').touch()
        (tests/'test_00.py').write_text('\ufeff')
        (tests/'api/test_bad.py').write_text(
            'import unittest\nclass T(unittest.TestCase):\n def test_bad(self): self.fail()\n')
        self.run_python(1, 'tests')

    def test_manifest_below_tests_keeps_deep_discovery_in_its_own_command(self):
        root = self.python_project()
        tests = root/'tests'
        module = tests/'integration'
        api = module/'api'
        api.mkdir(parents=True)
        for base in (root, tests, module):
            (base/'requirements.txt').touch()
        passing = 'import unittest\nclass T(unittest.TestCase):\n def test_ok(self): pass\n'
        for base in (root, tests):
            (base/'test_ok.py').write_text(passing)
        failing = ('import unittest\nclass T(unittest.TestCase):\n def test_bad(self):\n'
                   '  with open("seen","a") as f: f.write("bad")\n  self.fail()\n')
        (api/'test_bad.py').write_text(failing)
        self.run_python(0, '.')
        self.run_python(0, 'tests')
        self.run_python(1, 'tests/integration')
        (module/'test_ok.py').write_text(passing)
        self.run_python(1, 'tests/integration')
        for base in (tests, module, api):
            (base/'__init__.py').touch()
        (tests/'helper.py').write_text('VALUE = 1\n')
        (api/'test_bad.py').write_text('from ...helper import VALUE\n' + failing)
        self.run_python(1, 'tests/integration')
        self.assertEqual((module/'seen').read_text(), 'badbadbad')

    def test_package_hook_alone_provides_a_suite(self):
        folder = self.python_project()
        tests = folder/'tests'
        tests.mkdir()
        (folder/'pyproject.toml').write_text('[project]\nname="demo"')
        (tests/'pyproject.toml').write_text('[project]\nname="checks"')
        (tests/'__init__.py').write_text(
            'import unittest\n'
            'def load_tests(loader, tests, pattern):\n'
            ' def check():\n'
            '  with open("seen","w") as f: f.write("hook")\n'
            '  raise AssertionError()\n'
            ' tests.addTest(unittest.FunctionTestCase(check))\n'
            ' return tests\n')
        self.assertEqual(self.run_python(1)['module'], 'tests')
        self.assertEqual((tests/'seen').read_text(), 'hook')

    def test_only_package_cases_or_imported_hooks_enable_approval_without_import(self):
        root = self.python_project()
        case = ('import unittest\nclass T(unittest.TestCase):\n'
                ' def test_bad(self):\n  with open("seen","a") as f: f.write("bad")\n  self.fail()\n')
        for folder in (root, root/'tests'):
            folder.mkdir(exist_ok=True)
            (folder/'run.py').write_text(case + 'def load_tests(loader, tests, pattern):\n'
                                         ' return loader.loadTestsFromTestCase(T)\n')
            for source in (case, 'from .run import load_tests\n'):
                with self.subTest(folder=folder, source=source):
                    init = folder/'__init__.py'
                    init.write_text('with open("seen","a") as f: f.write("import")\n' + source)
                    self.assertTrue(self.commands())
                    self.assertFalse((root/'seen').exists())
                    self.run_python(1)
                    self.assertEqual((root/'seen').read_text(), 'importbad')
                    (root/'seen').unlink()
                    init.unlink()
        (root/'test_empty.py').touch()
        (root/'tests/__init__.py').write_text(case)
        self.run_python(1)
        self.assertEqual((root/'seen').read_text(), 'bad')

    def test_overlapping_module_hook_patterns_select_failures_in_either_order(self):
        root = self.python_project()
        tests = root/'tests'
        tests.mkdir()
        case = ('import unittest\nclass T(unittest.TestCase):\n def test_case(self):\n'
                '  with open("seen","a") as f: f.write("%s")\n')
        (tests/'test_ok.py').write_text(case % 'o')
        (tests/'test_shared_test.py').write_text(case % 's')
        (tests/'test_hidden_test.py').write_text(case % 'x' + '  self.fail()\n'
            'def load_tests(loader, tests, pattern): return unittest.TestSuite()\n')
        (tests/'test_dual_test.py').write_text(case % 'b' + '  self.fail()\n'
            'def load_tests(loader, tests, pattern):\n'
            ' with open("patterns","a") as f: f.write(pattern+"\\n")\n'
            ' return tests if pattern == "*_test.py" else unittest.TestSuite()\n')
        for first, second in [('test*.py', '*_test.py'), ('*_test.py', 'test*.py')]:
            with self.subTest(first=first):
                (tests/'__init__.py').write_text(
                    'def load_tests(loader, tests, pattern):\n'
                    f' for pat in {(first, second, first)!r}:\n'
                    '  tests.addTests(loader.discover("tests", pattern=pat, top_level_dir="."))\n'
                    ' return tests\n')
                self.run_python(1)
                self.assertCountEqual((root/'seen').read_text(), 'osb')
                self.assertEqual((root/'patterns').read_text().splitlines(), [first, second])
                (root/'seen').unlink()
                (root/'patterns').unlink()

    def test_overlapping_patterns_keep_each_returned_price(self):
        root = self.python_project()
        tests = root/'tests'
        tests.mkdir()
        (tests/'test_price_test.py').write_text(
            'import unittest\nclass Price(unittest.TestCase):\n'
            ' def test_price(self):\n'
            '  with open("seen","a") as f: f.write(str(self.price))\n'
            '  self.assertEqual(self.price, 1)\n'
            'def load_tests(loader, tests, pattern):\n'
            ' case, = loader.loadTestsFromTestCase(Price)\n'
            ' case.price = 1 if pattern == "test*.py" else 2\n'
            ' return unittest.TestSuite([case])\n')
        for order, expected in [(('test*.py', '*_test.py'), '12'), (('*_test.py', 'test*.py'), '21')]:
            with self.subTest(order=order):
                (tests/'__init__.py').write_text(
                    'def load_tests(loader, tests, pattern):\n'
                    f' for pat in {order!r}:\n'
                    '  tests.addTests(loader.discover("tests", pattern=pat, top_level_dir="."))\n'
                    ' return tests\n')
                self.run_python(1)
                self.assertEqual((root/'seen').read_text(), expected)
                (root/'seen').unlink()

    def test_package_patterns_filter_and_deduplicate_package_and_flat_tests(self):
        tests = self.python_project()/'tests'
        flat = tests/'integration'
        flat.mkdir(parents=True)
        (tests/'requirements.txt').write_text('# local tests\n')
        (tests/'__init__.py').write_text(
            'import os\n'
            'def load_tests(loader, tests, pattern):\n'
            ' for p in ("test_smoke*.py", "*_test.py"):\n'
            '  tests.addTests(loader.discover(os.path.dirname(__file__), pattern=p))\n'
            ' return tests\n')
        for base in (tests, flat):
            (base/'test_unselected.py').write_text('raise AssertionError("not selected")')
        for base, name, marker in [(tests,'test_smoke_test.py','a'), (flat,'test_smoke_test.py','b'),
                                   (tests,'결제_test.py','c'), (flat,'결제_test.py','d')]:
            (base/name).write_text(
                'import unittest\nclass T(unittest.TestCase):\n def test_selected(self):\n'
                f'  with open("seen","a") as f: f.write("{marker}")\n')
        self.run_python(0)
        self.assertCountEqual((tests/'seen').read_text(), 'abcd')

    def test_custom_patterns_reach_flat_and_package_files_without_repeating_hooks(self):
        tests = self.python_project()/'tests'
        for name in ['flat','package','hook','separate']:
            (tests/name).mkdir(parents=True)
        (tests/'requirements.txt').touch()
        (tests/'__init__.py').write_text(
            'import os\n'
            'def load_tests(loader, tests, pattern):\n'
            ' for p in ("spec_*.py", "*_test.py"):\n'
            '  tests.addTests(loader.discover(os.path.dirname(__file__), pattern=p))\n'
            ' return tests\n')
        case = ('import unittest\nclass T(unittest.TestCase):\n def test_selected(self):\n'
                '  with open("seen","a") as f: f.write("%s")\n')
        (tests/'hook/__init__.py').write_text(
            case % 'h' + 'def load_tests(loader, tests, pattern): return tests\n')
        (tests/'hook/spec_hidden.py').write_text(case % 'x')
        (tests/'package/__init__.py').touch()
        (tests/'package/pass_test.py').write_text(case % 'p')
        (tests/'flat/spec_bad.py').write_text(case % 'f' + '  self.fail()\n')
        (tests/'spec_bad.py').write_text(case % 's' + '  self.fail()\n')
        (tests/'test_unselected.py').write_text(case % 'x')
        (tests/'separate/requirements.txt').touch()
        (tests/'separate/spec_other.py').write_text(case % 'x')
        self.run_python(1, 'tests')
        self.assertCountEqual((tests/'seen').read_text(), 'hpfs')

    def test_nested_hooks_forward_each_pattern_and_run_shared_tests_once(self):
        root = self.python_project()
        tests = root/'tests'
        unit = tests/'unit'
        unit.mkdir(parents=True)
        for folder in (root, tests):
            (folder/'requirements.txt').touch()
        (tests/'helper.py').write_text(
            'def record(value):\n with open("seen","a") as f: f.write(value)\n')
        case = ('import unittest\nfrom ..helper import record\nclass Case(unittest.TestCase):\n'
                ' def test_case(self): record("%s")\n')
        (unit/'__init__.py').write_text(
            case % 'h' + 'import os\ndef load_tests(loader, tests, pattern):\n'
            ' with open("patterns","a") as f: f.write(pattern+"\\n")\n'
            ' tests.addTests(loader.discover(os.path.dirname(__file__), pattern=pattern))\n'
            ' return tests\n')
        (unit/'test_a.py').write_text(case % 'a')
        (unit/'b_test.py').write_text(case % 'b' + ' def test_failure(self): self.fail()\n')
        (unit/'test_shared_test.py').write_text(case % 's')
        for first, second in [('test*.py','*_test.py'), ('*_test.py','test*.py')]:
            with self.subTest(first=first):
                (tests/'__init__.py').write_text(
                    'def load_tests(loader, tests, pattern):\n'
                    f' for p in {(first, second, first)!r}:\n'
                    '  tests.addTests(loader.discover(".", pattern=p))\n'
                    ' return tests\n')
                self.run_python(1, 'tests')
                self.assertCountEqual((tests/'seen').read_text(), 'absh')
                self.assertEqual((tests/'patterns').read_text().splitlines(), [first, second])
                (tests/'seen').unlink()
                (tests/'patterns').unlink()

    def test_only_returned_discoveries_run_for_flat_and_package_directories(self):
        root = self.python_project()
        tests = root/'tests'
        flat = tests/'flat'
        package = tests/'package'
        flat.mkdir(parents=True)
        package.mkdir()
        (package/'__init__.py').touch()
        (root/'requirements.txt').touch()
        (tests/'requirements.txt').touch()
        case = ('import unittest\nclass Case(unittest.TestCase):\n def test_case(self):\n'
                '  with open("seen","a") as f: f.write("%s")\n')
        for folder, marker in [(flat,'f'), (package,'p')]:
            (folder/'test_bad.py').write_text(case % 'x' + '  self.fail()\n')
            (folder/'test_shared_test.py').write_text(case % marker)
        (tests/'pass_test.py').write_text(case % 'r')
        hook = 'import unittest\ndef load_tests(loader, tests, pattern):\n'
        for first, second in [('test*.py','*_test.py'), ('*_test.py','test*.py')]:
            with self.subTest(first=first):
                (tests/'__init__.py').write_text(
                    hook + f' loader.discover(".", pattern="{first}")\n'
                    f' return loader.discover(".", pattern="{second}")\n')
                passing = second == '*_test.py'
                self.run_python(0 if passing else 1, 'tests')
                self.assertCountEqual((tests/'seen').read_text(), 'fpr' if passing else 'fpxx')
                (tests/'seen').unlink()
        (tests/'__init__.py').write_text(
            hook + ' loader.discover(".", pattern="*_test.py")\n return unittest.TestSuite()\n')
        self.run_python(5, 'tests')
        self.assertFalse((tests/'seen').exists())

    def test_bom_prefixed_hook_discovers_nonstandard_pattern_only_after_approval(self):
        root = self.python_project()
        tests = root/'tests'
        tests.mkdir()
        (root/'requirements.txt').touch()
        (tests/'requirements.txt').touch()
        (tests/'__init__.py').write_text(
            '\ufeffdef load_tests(loader, tests, pattern):\n'
            ' with open("seen","a") as f: f.write("hook")\n'
            ' return loader.discover(".", pattern="spec_*.py")\n')
        (tests/'spec_bad.py').write_text(
            'import unittest\nclass T(unittest.TestCase):\n def test_bad(self):\n'
            '  with open("seen","a") as f: f.write("bad")\n  self.fail()\n')
        self.run_python(1, 'tests')
        self.assertEqual((tests/'seen').read_text(), 'hookbad')

    def test_early_exit_cannot_report_success_in_package_module_or_flat_discovery(self):
        root = self.python_project()
        tests = root/'tests'
        flat = tests/'flat'
        flat.mkdir(parents=True)
        (tests/'requirements.txt').touch()
        (tests/'test_ok.py').write_text('import unittest\nclass T(unittest.TestCase):\n def test_ok(self): pass\n')
        hook = 'def load_tests(loader, tests, pattern): raise SystemExit(0)\n'
        for path in [tests/'__init__.py', tests/'test_hook.py', flat/'test_hook.py']:
            with self.subTest(path=path.name, folder=path.parent.name):
                path.write_text(hook)
                self.run_python(1, 'tests')
                path.unlink()
        (tests/'test_exit.py').write_text('raise SystemExit(0)\n')
        self.run_python(1, 'tests')

    def test_interrupted_suite_cannot_pass_even_after_another_success(self):
        root = self.python_project()
        flat = root/'tests'
        flat.mkdir()
        (root/'test_a.py').write_text('import unittest\nclass T(unittest.TestCase):\n def test_ok(self): pass\n')
        for folder in (root, flat):
            for action in ('def test_first(self): self._outcome.result.stop()',
                           'def test_first(self): os._exit(0)',
                           '@classmethod\n def setUpClass(cls): raise SystemExit(0)'):
                with self.subTest(folder=folder.name, action=action):
                    test = folder/'test_stop.py'
                    test.write_text('import os, unittest\nclass T(unittest.TestCase):\n'
                                    f' {action}\n def test_z(self): self.fail()\n')
                    self.run_python(1)
                    test.unlink()

    def test_expected_failures_alone_are_not_verification(self):
        root = self.python_project()
        flat = root/'tests'
        flat.mkdir()
        source = ('import unittest\nclass T(unittest.TestCase):\n'
                  ' @unittest.expectedFailure\n def test_known(self):\n'
                  '  with self.subTest(): pass\n  self.fail()\n')
        (root/'test_known.py').write_text(source)
        self.run_python(5)
        (flat/'test_known.py').write_text(source)
        self.run_python(5)
        (flat/'test_ok.py').write_text('import unittest\nclass T(unittest.TestCase):\n def test_ok(self): pass\n')
        self.run_python(0)

    def test_declared_tests_package_owns_its_hook_and_not_the_parent_suite(self):
        folder = self.python_project()
        tests = folder/'tests'
        tests.mkdir()
        passing = 'import unittest\nclass T(unittest.TestCase):\n def test_ok(self): pass\n'
        (folder/'test_ok.py').write_text(passing)
        (tests/'test_rel.py').write_text(passing)
        (tests/'requirements.txt').write_text('# local tests\n')
        (tests/'__init__.py').write_text(
            'import unittest\nclass HookCase(unittest.TestCase):\n'
            ' def test_hook(self):\n'
            '  with open("seen","a") as f: f.write("hook")\n'
            '  self.fail("failed in package")\n'
            'def load_tests(loader, tests, pattern): return tests\n')
        self.run_python(0, '.')
        self.assertFalse((tests/'seen').exists())
        self.run_python(1, 'tests')
        self.assertEqual((tests/'seen').read_text(), 'hook')

    def test_declared_package_preserves_relative_imports_and_recursive_discovery(self):
        folder = self.python_project()
        tests = folder/'tests'
        tests.mkdir()
        (folder/'test_other.py').write_text('raise AssertionError("outside module")\n')
        (tests/'requirements.txt').write_text('# local tests\n')
        (tests/'helper.py').write_text('VALUE = 42\n')
        (tests/'test_rel.py').write_text(
            'from .helper import VALUE\nimport unittest\nclass T(unittest.TestCase):\n'
            ' def test_value(self):\n'
            '  with open("seen","a") as f: f.write(str(VALUE))\n'
            '  self.assertEqual(VALUE, 42)\n')
        init = tests/'__init__.py'
        for hook in ['', 'import os\ndef load_tests(loader, tests, pattern):\n'
                         ' return loader.discover(os.path.dirname(__file__), pattern=pattern)\n']:
            with self.subTest(hook=bool(hook)):
                init.write_text(hook)
                self.run_python(0, 'tests')
                self.assertEqual((tests/'seen').read_text(), '42')
                (tests/'seen').unlink()

    def test_root_and_tests_run_once_even_with_the_same_module_name(self):
        folder = self.python_project()
        tests = folder/'tests'
        tests.mkdir()
        for base, marker, fail in ((folder,'root',True),(tests,'nested',False)):
            (base/'test_check_test.py').write_text(
                'import unittest\nclass Case(unittest.TestCase):\n'
                '    def test_check(self):\n'
                f'        with open("seen","a") as stream: stream.write("{marker}\\n")\n'
                f'        self.assertFalse({fail})\n')
        for package in (False,True):
            with self.subTest(package=package):
                if package:
                    (tests/'__init__.py').touch()
                self.run_python(1)
                self.assertCountEqual((folder/'seen').read_text().splitlines(),['root','nested'])
                (folder/'seen').unlink()

    def test_korean_and_nested_tests_are_not_masked_by_passing_siblings(self):
        folder = self.python_project()
        (folder/'test_ok.py').write_text('import unittest\nclass T(unittest.TestCase):\n def test_ok(self): pass\n')
        tests = folder/'tests'
        for name, value in [('unit', 1), ('integration', 2)]:
            base = tests/name
            base.mkdir(parents=True)
            (base/'helper.py').write_text(f'VALUE = {value}\n')
            (base/'test_check.py').write_text(
                'import unittest, helper\nclass T(unittest.TestCase):\n'
                ' def test_value(self):\n'
                '  with open("seen","a") as f: f.write(str(helper.VALUE))\n'
                f'  self.assertEqual(helper.VALUE, {value})\n')
        self.run_python(0)
        self.assertCountEqual((folder/'seen').read_text(), '12')
        for file in [tests/'결제_test.py', tests/'unit/test_error.py', folder/'결제_test.py']:
            with self.subTest(file=file):
                file.write_text('import unittest\nclass T(unittest.TestCase):\n'
                                ' def test_fail(self): self.fail("bad")\n')
                self.run_python(1)
                file.unlink()

    def test_nested_package_keeps_relative_imports_and_module_boundaries(self):
        folder = self.python_project()
        package = folder/'tests/unit/checkout'
        package.mkdir(parents=True)
        (package/'__init__.py').touch()
        (package/'helper.py').write_text('VALUE = 42\n')
        (package/'결제_test.py').write_text(
            'from .helper import VALUE\nimport unittest\nclass T(unittest.TestCase):\n'
            ' def test_value(self): self.assertEqual(VALUE, 42)\n')
        for other in ['app','tests/vendor']:
            base = folder/other
            base.mkdir()
            (base/'__init__.py').touch()
            (base/'test_other.py').write_text('raise AssertionError("unrelated")\n')
        (folder/'app/pyproject.toml').write_text('[project]\nname="app"\n')
        self.run_python(0, '.')

    def test_shell_status_is_separate_from_child_code(self):
        commands = self.commands()
        for action, expected, status, code in [('package', 0, '성공', 0), ('test', 2, '실패', 7)]:
            with self.subTest(action=action):
                item = commands[action]
                result = self.invoke('run', self.project, item['id'], '--approve', item['token'])
                self.assertEqual(result.returncode, expected, result.stdout + result.stderr)
                self.assertNotIn('PRIVATE', result.stdout + result.stderr)
                receipt = json.loads(result.stdout)
                self.assertEqual((receipt['status'], receipt['code']), (status, code))
                self.assertEqual(receipt['command'], item['command'])
                self.assertGreaterEqual(receipt['seconds'], 0)

    def test_invalid_approval_stays_an_execution_error(self):
        item = self.commands()['test']
        denied = self.invoke('run', self.project, item['id'], '--approve', 'invalid')
        self.assertEqual(denied.returncode, 1)
        self.assertIn('승인', denied.stdout)

    def test_timeout_reports_signal_and_fails_shell(self):
        self.wrapper.write_text('#!/bin/sh\nexec /bin/sleep 3\n')
        item = self.commands()['test']
        result = self.invoke('run', self.project, item['id'], '--approve', item['token'], shorten_timeout=True)
        self.assertEqual(result.returncode, 2, result.stdout + result.stderr)
        receipt = json.loads(result.stdout)
        self.assertIn('시간 초과', receipt['status'])
        self.assertEqual(receipt['code'], -signal.SIGKILL)
