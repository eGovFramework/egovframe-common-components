"""Execute the approved module. Only the private result pipe carries evidence."""
import importlib.util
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
        super().__init__(test_tree=True)
        self.root = root
        self.package = None
        init = root/'__init__.py'
        if not init.is_symlink() and init.is_file():
            self.package = root.name if root.name.isidentifier() and root.name not in sys.modules else '_maru_module'

    def _get_name_from_path(self, path):
        name = super()._get_name_from_path(path)
        if not self.package:
            return name
        return self.package if name == '.' else self.package + '.' + name

    def _get_module_from_name(self, name):
        if name != self.package or name in sys.modules:
            return super()._get_module_from_name(name)
        # Support the selected package's own load_tests and relative imports
        # without putting the directory above the approved module on sys.path.
        spec = importlib.util.spec_from_file_location(name, self.root/'__init__.py')
        module = importlib.util.module_from_spec(spec)
        sys.modules[name] = module
        spec.loader.exec_module(module)
        return module

    @staticmethod
    def _excluded_dir(path):
        return ProjectLoader._excluded_dir(path) or (path/'__init__.py').is_symlink()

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
            return tests


# One outcome per case, in order of precedence. An expected failure may
# follow successful subtests, but it is never evidence of a passing case.
SKIP, PASS, EXPECTED, FAIL = range(1, 5)
OUTCOME = {SKIP: 'skipped', PASS: 'passed', EXPECTED: 'skipped', FAIL: 'failed'}


class SheetResult(unittest.TestResult):
    def __init__(self):
        super().__init__()
        self.counts = {'passed': 0, 'failed': 0, 'skipped': 0}
        self.flat = {}
        self.complete = True
        self.pending = None

    def startTest(self, test):
        super().startTest(test)
        self.pending = 0

    def stopTest(self, test):
        if self.pending:
            self.counts[OUTCOME[self.pending]] += 1
        else:
            self.complete = False
        self.pending = None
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
        self._record(SKIP)

    def addExpectedFailure(self, test, err):
        self._record(EXPECTED)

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
