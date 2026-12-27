"""Execute the approved module. Only the private result pipe carries evidence."""
import json
import os
from pathlib import Path
import sys
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
from project_unittest import ProjectLoader, exit_code, run_suite, worker
from sheet_common import valid_id


class SheetLoader(ProjectLoader):
    manifests = ProjectLoader.manifests | {'setup.cfg'}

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


def main():
    command = [sys.executable, '-I', '-S', '-B', '-X', 'pycache_prefix=/dev/null', __file__, '--flat']
    if sys.argv[1:] == ['--flat']:
        return worker(SheetLoader, command)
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
    result = run_suite(SheetLoader(test_tree=True), command)
    counts = result.counts
    total = sum(counts.values())
    if total > 2147483647:
        return 1
    final = {'v': 1, 'kind': 'final', 'adapter': 'python.unittest/1', 'runId': request['runId'],
             'scopeComplete': result.complete, 'total': total, 'counts': counts}
    data = (json.dumps(final, separators=(',', ':')) + '\n').encode()
    os.write(fd, data)
    os.close(fd)
    return exit_code(counts['passed'], counts['failed'])


if __name__ == '__main__':
    sys.exit(main())
