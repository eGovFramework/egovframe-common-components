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


class ProjectLoader(unittest.TestLoader):
    def __init__(self, test_tree):
        super().__init__()
        self.root = Path.cwd()
        self.test_tree = test_tree
        self.flat = {}
        self.loaded = set()
        self.packages = {}

    def _matches(self, name, full_path, pattern):
        if isinstance(pattern, DefaultPattern):
            return python_test_file(name)
        return (name.endswith('.py') and name != '__init__.py'
                and self._match_path(name, full_path, pattern))

    def _package(self, full_path, pattern, *args, **kwargs):
        # Load __init__ once. Plain packages still need to be walked again
        # for each pattern; packages with load_tests own their own traversal.
        if full_path in self.packages:
            return None, self.packages[full_path]
        tests, recurse = super()._find_test_path(full_path, pattern, *args, **kwargs)
        self.packages[full_path] = recurse
        return tests, recurse

    def _find_test_path(self, full_path, pattern, *args, **kwargs):
        path = Path(full_path)
        if path == self.root:
            # This package's manifest approved it as the start directory.
            # unittest owns load_tests, including any recursive discover call.
            return self._package(full_path, pattern, *args, **kwargs)
        if path.name.startswith('.') or path.is_symlink() or self.root not in path.parents:
            return None, False
        if path.is_dir():
            if path.name in SKIP or path.name.lower() in EXAMPLES or os.path.lexists(path/'.git'):
                return None, False
            package = (path/'__init__.py').is_file()
            if not package and not self.test_tree and not python_test_tree(self.root, path):
                return None, False
            candidate = False
            with os.scandir(path) as entries:
                for entry in entries:
                    if entry.name in MANIFESTS and entry.is_file(follow_symlinks=False):
                        return None, False  # Separate module with its own approval.
                    if not package and not candidate and not entry.name.startswith('.'):
                        candidate = self._matches(entry.name, entry.path, pattern) or (
                            entry.name not in SKIP and entry.is_dir(follow_symlinks=False))
            if not package:
                if candidate:
                    key = '' if isinstance(pattern, DefaultPattern) else pattern
                    self.flat.setdefault(full_path, {})[key] = None
                return None, False
            # Preserve package load_tests hooks and relative imports.
            return self._package(full_path, pattern, *args, **kwargs)
        if (full_path in self.loaded or not self._matches(path.name, full_path, pattern)
                or not path.is_file()):
            return None, False
        self.loaded.add(full_path)
        # unittest's filename prefilter rejects Unicode-leading module names.
        name = self._get_name_from_path(full_path)
        try:
            module = importlib.import_module(name)
        except unittest.SkipTest as exc:
            return unittest.FunctionTestCase(unittest.skip(str(exc))(lambda: None)), False
        except SystemExit as exc:
            raise ImportError(name) from exc
        if not path.samefile(module.__file__):
            raise ImportError(f'다른 경로의 모듈입니다: {name}')
        return self.loadTestsFromModule(module, pattern=pattern), False


class ProjectResult(unittest.TextTestResult):
    # Skips can refer to fixtures or subtests, not just individual test cases.
    passed = False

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
    suite = unittest.TestSuite(loader.discover(start, pattern or DefaultPattern('*.py'), top_level_dir)
                               for pattern in patterns or ('',))
    # Each flat directory is a new import root. Keep sibling tests and their
    # helpers isolated, but in the same cwd and approved timeout group.
    codes = {subprocess.run([sys.executable, '-B', '-X', 'pycache_prefix='+os.devnull,
                             __file__, '--test-tree', folder, folder, *filters]).returncode
             for folder, filters in loader.flat.items()}
    result = unittest.TextTestRunner(resultclass=ProjectResult).run(suite)
    if not result.wasSuccessful() or codes - {0, 5}:
        return 1
    return 0 if result.passed or result.expectedFailures or 0 in codes else 5


if __name__ == '__main__':
    test_tree = sys.argv[1:2] == ['--test-tree']
    sys.exit(run(*sys.argv[2 if test_tree else 1:], test_tree=test_tree))
