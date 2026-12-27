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

    def test_parent_skip_outweighs_a_passed_subtest_but_not_a_failure(self):
        self.put('test_skips.py', '''
            import unittest
            class Parent(unittest.TestCase):
                def test_parent(self):
                    with self.subTest(): pass
                    self.skipTest('parent')
                def test_cleanup(self):
                    self.addCleanup(self.skipTest, 'cleanup')
                    with self.subTest(): pass
            class Teardown(unittest.TestCase):
                def test_teardown(self):
                    with self.subTest(): pass
                def tearDown(self): self.skipTest('teardown')
        ''')
        self.invoke(5, (0, 0, 3))
        self.put('test_ok.py', 'import unittest\nclass T(unittest.TestCase):\n def test_ok(self): pass')
        self.invoke(0, (1, 0, 3))
        self.put('test_failure.py', '''
            import unittest
            class T(unittest.TestCase):
                def test_failure(self):
                    with self.subTest(): self.fail()
                    self.skipTest('parent')
        ''')
        self.invoke(1, (1, 1, 3))

    def test_hook_reloads_the_class_with_its_own_selection(self):
        for action, code, counts in [
                ("loader.testMethodPrefix = 'check'; return loader.loadTestsFromTestCase(T)", 1, (0, 1, 0)),
                ("loader.testMethodPrefix = 'check'; tests.addTests(loader.loadTestsFromTestCase(T)); return tests",
                 1, (1, 1, 0)),
                ("loader.testNamePatterns = ['*.test_a']; return loader.loadTestsFromTestCase(T)", 0, (1, 0, 0))]:
            with self.subTest(action=action):
                extra = 'def test_bad(self): self.fail()' if 'testNamePatterns' in action else ''
                self.put('test_one.py', f'''
                    import unittest
                    class T(unittest.TestCase):
                        def test_a(self): pass
                        def check_bad(self): self.fail()
                        {extra}
                    def load_tests(loader, tests, pattern):
                        {action}
                ''')
                self.invoke(code, counts)

    def test_flat_walks_replay_their_own_method_prefix_and_name_filters(self):
        self.put('tests/flat/test_a.py', '''
            import unittest
            class T(unittest.TestCase):
                def test_first(self): pass
                def test_second(self): pass
                def test_z(self): self.fail()
                def check_bad(self): self.fail()
        ''')
        self.put('tests/__init__.py', '''
            def load_tests(loader, tests, pattern):
                loader.testMethodPrefix = 'check'
                return loader.discover('tests', pattern='test*.py', top_level_dir='.')
        ''')
        self.invoke(1, (0, 1, 0))
        self.put('tests/__init__.py', '''
            def load_tests(loader, tests, pattern):
                loader.testNamePatterns = []
                for names in ([], ['*.test_first'], ['*.test_second']):
                    loader.testNamePatterns[:] = names
                    tests.addTests(loader.discover('tests', pattern='test*.py', top_level_dir='.'))
                loader.testNamePatterns[:] = ['*.test_z']
                loader.discover('tests', pattern='test*.py', top_level_dir='.')
                return tests
        ''')
        self.invoke(0, (2, 0, 0))

    def test_returned_loader_instances_and_repeat_references_all_run(self):
        self.put('test_variants.py', '''
            import unittest
            class T(unittest.TestCase):
                def test_variant(self): self.assertEqual(self.i, 1)
            def load_tests(loader, tests, pattern):
                first, = loader.loadTestsFromTestCase(T)
                second, = loader.loadTestsFromTestCase(T)
                first.i, second.i = 1, 2
                return unittest.TestSuite([first, first, second])
        ''')
        self.invoke(1, (2, 1, 0))

    def test_repeated_discovery_snapshots_name_filters_and_keeps_only_returned_cases(self):
        self.put('tests/__init__.py', '''
            def load_tests(loader, tests, pattern):
                loader.discover('tests', pattern='test*.py', top_level_dir='.')
                loader.testNamePatterns = []
                for names in ([], ['*.test_a'], ['*.test_a', '*.test_b']):
                    loader.testNamePatterns[:] = names
                    tests.addTests(loader.discover('tests', pattern='test*.py', top_level_dir='.'))
                return tests
        ''')
        self.put('tests/test_selected.py', '''
            import unittest
            class T(unittest.TestCase):
                def test_a(self): pass
                def test_b(self): pass
                def test_bad(self): self.fail()
        ''')
        self.invoke(0, (2, 0, 0))

    def test_overlapping_patterns_respect_module_hooks_and_do_not_merge_custom_cases(self):
        self.put('tests/test_dual_test.py', '''
            import unittest
            class T(unittest.TestCase):
                def test_bad(self): self.fail()
            def load_tests(loader, tests, pattern):
                return tests if pattern == '*_test.py' else unittest.TestSuite()
        ''')
        self.put('tests/test_shared_test.py', '''
            import unittest
            class T(unittest.TestCase):
                def test_once(self): pass
        ''')
        self.put('tests/test_custom_test.py', '''
            import unittest
            class T(unittest.TestCase):
                def test_filtered(self): self.fail()
                def check(self): self.assertIn(self.value, ('test*.py', '*_test.py'))
            def load_tests(loader, tests, pattern):
                case = T('check')
                case.value = pattern
                return unittest.TestSuite([case])
        ''')
        for first, second in [('test*.py', '*_test.py'), ('*_test.py', 'test*.py')]:
            with self.subTest(first=first):
                self.put('tests/__init__.py', f'''
                    def load_tests(loader, tests, pattern):
                        for pat in {(first, second, first)!r}:
                            tests.addTests(loader.discover('tests', pattern=pat, top_level_dir='.'))
                        return tests
                ''')
                self.invoke(1, (3, 1, 0))

    def test_overlap_keeps_parameters_on_reloaded_and_standard_cases(self):
        self.put('tests/test_price_test.py', '''
            import unittest
            class Price(unittest.TestCase):
                def test_price(self): self.assertEqual(self.price, 1)
            def load_tests(loader, tests, pattern):
                case, = loader.loadTestsFromTestCase(Price)
                case.price = 1 if pattern == 'test*.py' else 2
                return unittest.TestSuite([case])
        ''')
        self.put('tests/test_fee_test.py', '''
            import unittest
            class Fee(unittest.TestCase):
                __slots__ = ('fee',)
                def test_fee(self): self.assertEqual(self.fee, 1)
            def load_tests(loader, tests, pattern):
                group, = tests
                case, = group
                case.fee = 1 if pattern == 'test*.py' else 2
                return tests
        ''')
        for order in [('test*.py', '*_test.py'), ('*_test.py', 'test*.py')]:
            with self.subTest(order=order):
                self.put('tests/__init__.py', f'''
                    def load_tests(loader, tests, pattern):
                        for glob in {order!r}:
                            tests.addTests(loader.discover('tests', pattern=glob, top_level_dir='.'))
                        return tests
                ''')
                self.invoke(1, (2, 2, 0))

    def test_overlapping_patterns_report_a_module_skip_or_import_error_once(self):
        self.put('tests/__init__.py', '''
            def load_tests(loader, tests, pattern):
                for pat in ('test*.py', '*_test.py'):
                    tests.addTests(loader.discover('tests', pattern=pat, top_level_dir='.'))
                return tests
        ''')
        self.put('tests/test_skip_test.py', 'import unittest\nraise unittest.SkipTest("skip")')
        self.put('tests/test_error_test.py', 'raise RuntimeError("import")')
        self.invoke(1, (0, 1, 1))

    def test_package_only_cases_and_imported_hooks_run_without_a_filename_match(self):
        self.put('tests/__init__.py', '''
            import unittest
            class T(unittest.TestCase):
                def test_bad(self): self.fail()
        ''')
        self.invoke(1, (0, 1, 0))
        self.put('tests/run.py', '''
            import unittest
            class T(unittest.TestCase):
                def test_ok(self): pass
            def load_tests(loader, tests, pattern):
                return loader.loadTestsFromTestCase(T)
        ''')
        self.put('tests/__init__.py', 'from .run import load_tests')
        self.invoke(0, (1, 0, 0))
        self.put('test_empty.py')
        self.invoke(0, (1, 0, 0))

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
        self.put('flat/test_exit.py', '''
            import unittest
            class Case(unittest.TestCase):
                @classmethod
                def setUpClass(cls): raise SystemExit(0)
                def test_bad(self): self.fail()
        ''')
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
        for path in ('test_stop.py', 'flat/test_stop.py'):
            with self.subTest(path=path):
                test = self.put(path, '''
                    import unittest
                    class Case(unittest.TestCase):
                        def test_first(self): self._outcome.result.stop()
                        def test_second(self): self.fail()
                ''')
                self.invoke(0, (1, 0, 0), complete=False)
                test.unlink()
