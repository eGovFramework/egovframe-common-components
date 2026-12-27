"""Run approved unittest discovery from the module directory, never from the bundle."""
import importlib.util
import json
import os
from pathlib import Path
import struct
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

    def __init__(self, folder, selection):
        super().__init__()
        self.folder = folder
        self.selection = selection

    def run(self, result, debug=False):
        result.flat.setdefault(self.folder, {})[self.selection] = None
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
        self.discovery = None

    def suite(self, start, top_level_dir, selections):
        init = self.root/'__init__.py'
        if ((top_level_dir is None or os.path.abspath(top_level_dir) == str(self.root))
                and not init.is_symlink() and init.is_file()):
            name = self.root.name
            self.package = name if name.isidentifier() and name not in sys.modules else '_maru_module'
        suite = unittest.TestSuite()
        for pattern, prefix, names in selections or (self._selection(DefaultPattern('*.py')),):
            # Each queued walk starts with the selectors in effect when the
            # hook requested it, not the state left by the previous walk.
            self.testMethodPrefix = tuple(prefix) if isinstance(prefix, list) else prefix
            self.testNamePatterns = names
            suite.addTest(self.discover(start, DefaultPattern('*.py') if pattern is None else pattern,
                                        top_level_dir))
        self._deduplicate(suite, {})
        self.cases.clear()
        return suite

    def discover(self, start_dir, pattern='test*.py', top_level_dir=None):
        previous = self.discovery
        self.discovery = object()
        try:
            return super().discover(start_dir, pattern, top_level_dir)
        finally:
            self.discovery = previous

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
        # Parameters in slots aren't visible in the instance dictionary.
        if not any('__slots__' in vars(base) for base in testCaseClass.__mro__):
            for test in tests:
                self.cases[id(test)] = test, self.discovery
        return tests

    _case_fields = frozenset(vars(unittest.TestCase()))

    def _deduplicate(self, suite, seen):
        # Collapse overlaps between retained walks, not repeated instances
        # of a method selected by one hook (including parameterized cases).
        kept = 0
        for index, test in enumerate(suite):
            if id(test) in self.cases:
                # Hooks can parameterize the standard suite after loading it.
                # Only collapse plain cases, without comparing user values.
                if vars(test).keys() == self._case_fields and not test._cleanups:
                    _, discovery = self.cases[id(test)]
                    key = type(test), test._testMethodName
                    if seen.setdefault(key, discovery) is not discovery:
                        continue
            elif type(test) in (unittest.TestSuite, DiscoveredSuite):
                if id(test) in seen:
                    continue
                seen[id(test)] = True
                self._deduplicate(test, seen)
            if kept != index:
                suite._tests[kept] = test
            kept += 1
        del suite._tests[kept:]

    def _selection(self, pattern):
        names = self.testNamePatterns
        return (None if isinstance(pattern, DefaultPattern) else pattern, self.testMethodPrefix,
                None if names is None else tuple(names))

    def _matches(self, name, full_path, pattern):
        if isinstance(pattern, DefaultPattern):
            return python_test_file(name)
        return (name.endswith('.py') and name != '__init__.py'
                and self._match_path(name, full_path, pattern))

    def _package(self, full_path, pattern, *args, **kwargs):
        # A nested load_tests can forward its pattern to discover. Only reuse
        # its decision for that pattern, not for every visit to the package.
        key = full_path, self._selection(pattern)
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
                    return FlatDiscovery(full_path, self._selection(pattern)), False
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
        key = full_path, self._selection(pattern)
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


# A successful subtest outweighs skipped siblings but not a skipped parent
# or an expected failure. Fixture and test failures take precedence over both.
SUBTEST_SKIP, PASS, TEST_SKIP, FAIL = range(1, 5)
OUTCOME = {SUBTEST_SKIP: 'skipped', PASS: 'passed', TEST_SKIP: 'skipped', FAIL: 'failed'}


class ProjectResult(unittest.TestResult):
    def __init__(self):
        super().__init__()
        self.counts = {'passed': 0, 'failed': 0, 'skipped': 0}
        self.flat = {}
        self.complete = True
        self.pending = None
        self.parent = None

    def startTest(self, test):
        super().startTest(test)
        self.parent = test
        self.pending = 0

    def stopTest(self, test):
        if self.pending:
            self.counts[OUTCOME[self.pending]] += 1
        else:
            self.complete = False
        self.pending = None
        self.parent = None
        super().stopTest(test)

    def _record(self, outcome):
        if self.pending is None:
            # Module/class fixtures can fail or skip outside start/stopTest.
            self.counts[OUTCOME[outcome]] += 1
        else:
            self.pending = max(self.pending, outcome)

    def addSuccess(self, test):
        self._record(PASS)

    def addSkip(self, test, reason):
        self._record(TEST_SKIP if self.parent is None or test is self.parent else SUBTEST_SKIP)

    def addExpectedFailure(self, test, err):
        self._record(TEST_SKIP)

    def addUnexpectedSuccess(self, test):
        self._record(FAIL)

    def addFailure(self, test, err):
        self._record(FAIL)

    def addError(self, test, err):
        self._record(FAIL)

    def addSubTest(self, test, subtest, err):
        self._record(PASS if err is None else FAIL)

    def wasSuccessful(self):
        return not self.counts['failed'] and self.pending != FAIL


# A flat directory needs a fresh import root, e.g. when two siblings have
# test_main.py and helper.py. Never forward the supervisor's descriptor.
PART = struct.Struct('!III?')


def exit_code(passed, failed):
    return 1 if failed else 0 if passed else 5


def _child(command, cwd, folder, selections):
    read_fd, write_fd = os.pipe()
    with os.fdopen(read_fd, 'rb') as reader, os.fdopen(write_fd, 'wb') as writer:
        request = {'fd': write_fd, 'folder': folder, 'selections': list(selections)}
        child = subprocess.run(command, cwd=cwd, input=json.dumps(request).encode(), pass_fds=(write_fd,))
        writer.close()
        os.set_blocking(read_fd, False)
        data = reader.read(PART.size + 1)
    if not data or len(data) != PART.size:
        return child.returncode, None
    part = PART.unpack(data)
    if child.returncode != exit_code(part[0], part[1]):
        # An interpreter can still terminate abnormally after writing a frame.
        return 1 if part[1] else child.returncode, None
    return child.returncode, part


def run_suite(loader, command, selections=(), start=None, top_level_dir=None):
    cwd = os.getcwd()
    sys.path[0] = cwd
    suite = loader.suite(start or str(loader.root), top_level_dir, selections)
    result = ProjectResult()
    suite.run(result)
    result.complete = result.complete and not result.shouldStop and result.pending is None
    missing = failed = False
    for folder, filters in result.flat.items():
        if result.shouldStop:
            break
        code, part = _child(command, cwd, folder, filters)
        if part is None:
            missing = True
            failed |= code not in (0, 5)
            continue
        passed, failures, skipped, complete = part
        result.counts['passed'] += passed
        result.counts['failed'] += failures
        result.counts['skipped'] += skipped
        result.complete &= complete
    if missing:
        # A normal exit without a child frame is not an empty discovery.
        raise SystemExit(1 if failed or result.counts['failed'] else 0)
    return result


def worker(loader_type, command, start=None, top_level_dir=None, *, test_tree=True):
    request = json.load(sys.stdin.buffer)
    fd = request['fd']
    if type(fd) is not int or fd < 3:
        return 1
    os.set_inheritable(fd, False)
    loader = loader_type(test_tree, root=Path(request['folder']))
    result = run_suite(loader, command, request['selections'], start, top_level_dir)
    counts = result.counts
    if sum(counts.values()) > 2147483647:
        return 1
    os.write(fd, PART.pack(counts['passed'], counts['failed'], counts['skipped'], result.complete))
    os.close(fd)
    return exit_code(counts['passed'], counts['failed'])


def main():
    # A bare exit status cannot distinguish os._exit(0) from a completed run.
    # Keep the approved cwd and process group, and require a final frame even
    # for the top-level legacy command, which has no external sheet supervisor.
    command = [sys.executable, '-B', '-X', 'pycache_prefix='+os.devnull, __file__, '--worker']
    if sys.argv[1:2] == ['--worker']:
        test_tree = sys.argv[2:3] == ['--test-tree']
        return worker(ProjectLoader, command + ['--test-tree'], *sys.argv[3 if test_tree else 2:],
                      test_tree=test_tree)
    cwd = os.getcwd()
    code, part = _child(command + sys.argv[1:], cwd, cwd, ())
    return code if part and part[3] else 1


if __name__ == '__main__':
    sys.exit(main())
