"""Execute the approved module. Only the private result pipe carries evidence."""
import json
import os
from pathlib import Path
import struct
import subprocess
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from project_unittest import ProjectLoader
from sheet_common import valid_id


class SheetLoader(ProjectLoader):
    manifests = ProjectLoader.manifests | {'setup.cfg'}

    def __init__(self, root):
        super().__init__(test_tree=True, root=root)

    def discover(self, start_dir, pattern='test*.py', top_level_dir=None):
        # A hook can request a fresh start below a boundary the normal walk
        # would have pruned. Check every intervening directory before import.
        start = Path(os.path.abspath(start_dir))
        if not start.is_dir() and start_dir in sys.modules:
            package = sys.modules[start_dir]
            if getattr(package, '__file__', None) and hasattr(package, '__path__'):
                start = Path(package.__file__).parent
        if not start.is_relative_to(self.root):
            raise ImportError('OUT_OF_SCOPE')
        path = self.root
        for part in start.relative_to(self.root).parts:
            path /= part
            if part.startswith('.') or path.is_symlink() or self._excluded_dir(path):
                raise ImportError('OUT_OF_SCOPE')
            with os.scandir(path) as entries:
                if any(map(self._module_marker, entries)):
                    raise ImportError('OUT_OF_SCOPE')
        if start != self.root and not (start/'__init__.py').is_file():
            tests, _ = self._find_test_path(str(start), pattern)
            return self.suiteClass(() if tests is None else (tests,))
        return super().discover(str(start), pattern, str(self.root))

    def _file_tests(self, path, full_path, pattern):
        try:
            return super()._file_tests(path, full_path, pattern)
        except Exception:
            # As for package imports, return a failed case in the discovered
            # suite. A hook is free to discard that suite rather than run it.
            tests, error = unittest.loader._make_failed_import_test(self._get_name_from_path(full_path), self.suiteClass)
            self.errors.append(error)
            if full_path not in self.files:
                self.files[full_path] = None, tests
            return tests, False


# A successful subtest outweighs skipped siblings but not a skipped parent
# or an expected failure. Fixture and test failures take precedence over both.
SUBTEST_SKIP, PASS, SKIP, FAIL = range(1, 5)
OUTCOME = {SUBTEST_SKIP: 'skipped', PASS: 'passed', SKIP: 'skipped', FAIL: 'failed'}


class SheetResult(unittest.TestResult):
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
        self._record(SKIP if self.parent is None or test is self.parent else SUBTEST_SKIP)

    def addExpectedFailure(self, test, err):
        self._record(SKIP)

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


def _exit_code(passed, failed):
    return 1 if failed else 0 if passed else 5


def _flat(cwd, folder, patterns):
    read_fd, write_fd = os.pipe()
    with os.fdopen(read_fd, 'rb') as reader, os.fdopen(write_fd, 'wb') as writer:
        command = [sys.executable, '-I', '-S', '-B', '-X', 'pycache_prefix=/dev/null', __file__, '--flat']
        request = {'fd': write_fd, 'folder': folder, 'patterns': list(patterns)}
        child = subprocess.run(command, cwd=cwd, input=json.dumps(request).encode(), pass_fds=(write_fd,))
        writer.close()
        os.set_blocking(read_fd, False)
        data = reader.read(PART.size + 1)
    if not data or len(data) != PART.size:
        return child.returncode, None
    part = PART.unpack(data)
    if child.returncode != _exit_code(part[0], part[1]):
        # An interpreter can still terminate abnormally after writing a frame.
        return 1 if part[1] else child.returncode, None
    return child.returncode, part


def _run(root, patterns):
    cwd = os.getcwd()
    sys.path[0] = cwd
    loader = SheetLoader(root)
    suite = loader.suite(str(root), str(root), patterns)
    result = SheetResult()
    suite.run(result)
    result.complete = result.complete and not result.shouldStop and result.pending is None
    missing = failed = False
    for folder, filters in result.flat.items():
        if result.shouldStop:
            break
        code, part = _flat(cwd, folder, filters)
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


def main():
    flat = sys.argv[1:] == ['--flat']
    if flat:
        request = json.load(sys.stdin.buffer)
    else:
        line = sys.stdin.buffer.readline(256)
        if not line.endswith(b'\n'):
            return 1
        try:
            request = json.loads(line)
        except (UnicodeDecodeError, json.JSONDecodeError):
            return 1
        if not isinstance(request, dict) or request.keys() != {'runId', 'fd'} or not valid_id(request['runId']):
            return 1
    fd = request['fd']
    if type(fd) is not int or fd < 3:
        return 1
    os.set_inheritable(fd, False)
    result = _run(Path(request['folder']), request['patterns']) if flat else _run(Path.cwd(), ())
    counts = result.counts
    total = sum(counts.values())
    if total > 2147483647:
        return 1
    if flat:
        data = PART.pack(counts['passed'], counts['failed'], counts['skipped'], result.complete)
    else:
        final = {'v': 1, 'kind': 'final', 'adapter': 'python.unittest/1', 'runId': request['runId'],
                 'scopeComplete': result.complete, 'total': total, 'counts': counts}
        data = (json.dumps(final, separators=(',', ':')) + '\n').encode()
    os.write(fd, data)
    os.close(fd)
    return _exit_code(counts['passed'], counts['failed'])


if __name__ == '__main__':
    sys.exit(main())
