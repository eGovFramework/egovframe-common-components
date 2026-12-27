"""Run approved unittest discovery from the module directory, never from the bundle."""
import importlib.util
import os
from pathlib import Path
import subprocess
import sys
import unittest

from project_modules import EXAMPLES, MANIFESTS, SKIP, python_test_file, python_test_tree


class DefaultPattern(str):
    """A forwarded default still means both project conventions, not every .py file."""


class DiscoveredSuite(unittest.TestSuite):
    """Overlapping discoveries may return the same suite. Only a retained copy runs."""
    ran = False

    @classmethod
    def once(cls, tests):
        # load_tests may return a custom suite instead of the loader's suiteClass.
        if tests is None or isinstance(tests, cls):
            return tests
        return cls((tests,))

    def run(self, result, debug=False):
        if self.ran:
            return result
        self.ran = True
        return super().run(result, debug)


class FlatDiscovery(unittest.TestSuite):
    """Queue the isolated import root only if the hook actually returns it."""

    def __init__(self, folder, pattern):
        super().__init__()
        self.folder = folder
        self.pattern = pattern

    def run(self, result, debug=False):
        result.flat.setdefault(self.folder, {})[self.pattern] = None
        return result


class ProjectLoader(unittest.TestLoader):
    suiteClass = DiscoveredSuite
    manifests = MANIFESTS

    def __init__(self, test_tree, root=None):
        super().__init__()
        self.root = root or Path.cwd()
        self.test_tree = test_tree
        self.package = None
        self.files = {}
        self.loaded = {}
        self.cases = {}

    def suite(self, start, top_level_dir, patterns):
        init = self.root/'__init__.py'
        if ((top_level_dir is None or os.path.abspath(top_level_dir) == str(self.root))
                and not init.is_symlink() and init.is_file()):
            name = self.root.name
            self.package = name if name.isidentifier() and name not in sys.modules else '_maru_module'
        suite = unittest.TestSuite(self.discover(start, pattern or DefaultPattern('*.py'), top_level_dir)
                                   for pattern in patterns or ('',))
        self._deduplicate(suite, set())
        self.cases.clear()
        return suite

    def _get_name_from_path(self, path):
        name = super()._get_name_from_path(path)
        if not self.package:
            return name
        return self.package if name == '.' else self.package + '.' + name

    def _get_module_from_name(self, name):
        if name != self.package or name in sys.modules:
            return super()._get_module_from_name(name)
        # Import the selected root as a package without exposing its parent.
        spec = importlib.util.spec_from_file_location(name, self.root/'__init__.py')
        module = importlib.util.module_from_spec(spec)
        sys.modules[name] = module
        spec.loader.exec_module(module)
        return module

    @staticmethod
    def _excluded_dir(path):
        return (path.name in SKIP or path.name.lower() in EXAMPLES or os.path.lexists(path/'.git')
                or (path/'__init__.py').is_symlink())

    def _module_marker(self, entry):
        return entry.name in self.manifests and entry.is_file(follow_symlinks=False)

    def loadTestsFromTestCase(self, testCaseClass):
        # Hooks can change selectors and flatten the returned suite with addTests.
        # Let unittest select afresh and remember only loader-created instances.
        tests = super().loadTestsFromTestCase(testCaseClass)
        for test in tests:
            self.cases[id(test)] = test
        return tests

    def _deduplicate(self, suite, seen):
        # Only retained discoveries count. Leave custom suites and parameterized
        # cases supplied directly by hooks alone, even if their test IDs match.
        kept = 0
        for index, test in enumerate(suite):
            if id(test) in self.cases:
                key = type(test), test._testMethodName
                if key in seen:
                    continue
                seen.add(key)
            elif type(test) in (unittest.TestSuite, DiscoveredSuite):
                if id(test) in seen:
                    continue
                seen.add(id(test))
                self._deduplicate(test, seen)
            if kept != index:
                suite._tests[kept] = test
            kept += 1
        del suite._tests[kept:]

    def _selection(self, full_path, pattern):
        names = self.testNamePatterns
        return (full_path, type(pattern), pattern, self.testMethodPrefix,
                None if names is None else tuple(names))

    def _matches(self, name, full_path, pattern):
        if isinstance(pattern, DefaultPattern):
            return python_test_file(name)
        return (name.endswith('.py') and name != '__init__.py'
                and self._match_path(name, full_path, pattern))

    def _package(self, full_path, pattern, *args, **kwargs):
        # A nested load_tests can forward its pattern to discover. Only reuse
        # its decision for that pattern, not for every visit to the package.
        key = self._selection(full_path, pattern)
        if key not in self.loaded:
            tests, recurse = super()._find_test_path(full_path, pattern, *args, **kwargs)
            self.loaded[key] = DiscoveredSuite.once(tests), recurse
        return self.loaded[key]

    def _find_test_path(self, full_path, pattern, *args, **kwargs):
        path = Path(full_path)
        if path == self.root:
            # This package's manifest approved it as the start directory.
            # unittest owns load_tests, including any recursive discover call.
            return self._package(full_path, pattern, *args, **kwargs)
        if path.name.startswith('.') or path.is_symlink() or self.root not in path.parents:
            return None, False
        if path.is_dir():
            if self._excluded_dir(path):
                return None, False
            package = (path/'__init__.py').is_file()
            if not package and not self.test_tree and not python_test_tree(self.root, path):
                return None, False
            candidate = False
            with os.scandir(path) as entries:
                for entry in entries:
                    if self._module_marker(entry):
                        return None, False  # Separate module with its own approval.
                    if not package and not candidate and not entry.name.startswith('.'):
                        candidate = self._matches(entry.name, entry.path, pattern) or (
                            entry.name not in SKIP and entry.is_dir(follow_symlinks=False))
            if not package:
                if candidate:
                    key = '' if isinstance(pattern, DefaultPattern) else pattern
                    return FlatDiscovery(full_path, key), False
                return None, False
            # Preserve package load_tests hooks and relative imports.
            return self._package(full_path, pattern, *args, **kwargs)
        if not self._matches(path.name, full_path, pattern) or not path.is_file():
            return None, False
        return self._file_tests(path, full_path, pattern)

    def _file_tests(self, path, full_path, pattern):
        # An import (including a skip or error) belongs to the file. A hook's
        # decision belongs to a specific pattern and set of method selectors.
        if full_path not in self.files:
            self.files[full_path] = self._import_file(path, full_path)
        module, failure = self.files[full_path]
        if module is None:
            return failure, False
        key = self._selection(full_path, pattern)
        if key not in self.loaded:
            tests = self.loadTestsFromModule(module, pattern=pattern)
            self.loaded[key] = DiscoveredSuite.once(tests), False
        return self.loaded[key]

    def _import_file(self, path, full_path):
        # unittest's filename prefilter rejects Unicode-leading module names.
        name = self._get_name_from_path(full_path)
        try:
            module = importlib.import_module(name)
        except unittest.SkipTest as exc:
            skip = unittest.FunctionTestCase(unittest.skip(str(exc))(lambda: None))
            return None, self.suiteClass((skip,))
        if not path.samefile(module.__file__):
            raise ImportError(f'다른 경로의 모듈입니다: {name}')
        return module, None


class ProjectResult(unittest.TextTestResult):
    # Skips can refer to fixtures or subtests, not just individual test cases.
    passed = False

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.flat = {}
        self.parent = None

    def startTest(self, test):
        super().startTest(test)
        self.parent = test
        self.subtest_passed = False

    def stopTest(self, test):
        if self.parent is test and self.subtest_passed:
            self.passed = True
        self.parent = None
        super().stopTest(test)

    def addSuccess(self, test):
        self.passed = True
        super().addSuccess(test)

    def addSkip(self, test, reason):
        if test is self.parent:
            self.parent = None
        super().addSkip(test, reason)

    def addSubTest(self, test, subtest, err):
        if err is None:
            self.subtest_passed = True
        super().addSubTest(test, subtest, err)


def run(start='.', top_level_dir=None, *patterns, test_tree=False):
    sys.path[0] = os.getcwd()
    loader = ProjectLoader(test_tree)
    suite = loader.suite(start, top_level_dir, patterns)
    result = unittest.TextTestRunner(resultclass=ProjectResult).run(suite)
    # Each flat directory is a new import root. Keep sibling tests and their
    # helpers isolated, but in the same cwd and approved timeout group.
    codes = {subprocess.run([sys.executable, '-B', '-X', 'pycache_prefix='+os.devnull,
                             __file__, '--test-tree', folder, folder, *filters], cwd=loader.root).returncode
             for folder, filters in result.flat.items()}
    if not result.wasSuccessful() or codes - {0, 5}:
        return 1
    return 0 if result.passed or result.expectedFailures or 0 in codes else 5


if __name__ == '__main__':
    test_tree = sys.argv[1:2] == ['--test-tree']
    try:
        code = run(*sys.argv[2 if test_tree else 1:], test_tree=test_tree)
    except SystemExit:
        # A hook or import exiting is not a completed test run.
        code = 1
    sys.exit(code)
