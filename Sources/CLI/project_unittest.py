"""Run approved unittest discovery from the module directory, never from the bundle."""
import importlib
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

    def __init__(self, test_tree):
        super().__init__()
        self.root = Path.cwd()
        self.test_tree = test_tree
        self.loaded = {}
        self.packages = {}
        self.cases = {}

    def suite(self, start, top_level_dir, patterns):
        return unittest.TestSuite(self.discover(start, pattern or DefaultPattern('*.py'), top_level_dir)
                                  for pattern in patterns or ('',))

    @staticmethod
    def _excluded_dir(path):
        return path.name in SKIP or path.name.lower() in EXAMPLES or os.path.lexists(path/'.git')

    def _module_marker(self, entry):
        return entry.name in self.manifests and entry.is_file(follow_symlinks=False)

    def loadTestsFromTestCase(self, testCaseClass):
        # Different patterns can each return the package's own standard tests.
        if testCaseClass not in self.cases:
            self.cases[testCaseClass] = super().loadTestsFromTestCase(testCaseClass)
        return self.cases[testCaseClass]

    def _matches(self, name, full_path, pattern):
        if isinstance(pattern, DefaultPattern):
            return python_test_file(name)
        return (name.endswith('.py') and name != '__init__.py'
                and self._match_path(name, full_path, pattern))

    def _package(self, full_path, pattern, *args, **kwargs):
        # A nested load_tests can forward its pattern to discover. Only reuse
        # its decision for that pattern, not for every visit to the package.
        key = full_path, type(pattern), pattern
        if key not in self.packages:
            tests, recurse = super()._find_test_path(full_path, pattern, *args, **kwargs)
            self.packages[key] = DiscoveredSuite.once(tests), recurse
        return self.packages[key]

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
        if full_path not in self.loaded:
            self.loaded[full_path] = DiscoveredSuite.once(self._file_tests(path, full_path, pattern))
        return self.loaded[full_path], False

    def _file_tests(self, path, full_path, pattern):
        # unittest's filename prefilter rejects Unicode-leading module names.
        name = self._get_name_from_path(full_path)
        try:
            module = importlib.import_module(name)
        except unittest.SkipTest as exc:
            return unittest.FunctionTestCase(unittest.skip(str(exc))(lambda: None))
        if not path.samefile(module.__file__):
            raise ImportError(f'다른 경로의 모듈입니다: {name}')
        return self.loadTestsFromModule(module, pattern=pattern)


class ProjectResult(unittest.TextTestResult):
    # Skips can refer to fixtures or subtests, not just individual test cases.
    passed = False

    def __init__(self, *args, **kwargs):
        super().__init__(*args, **kwargs)
        self.flat = {}

    def addSuccess(self, test):
        self.passed = True
        super().addSuccess(test)

    def addSubTest(self, test, subtest, err):
        if err is None:
            self.passed = True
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
