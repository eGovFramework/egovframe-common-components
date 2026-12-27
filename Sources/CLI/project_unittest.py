"""Run approved unittest discovery from the module directory, never from the bundle."""
import importlib
import os
from pathlib import Path
import subprocess
import sys
import unittest

from project_modules import EXAMPLES, MANIFESTS, SKIP, python_test_file


class ProjectLoader(unittest.TestLoader):
    def __init__(self):
        super().__init__()
        self.root = Path.cwd()
        self.flat = []

    def _find_test_path(self, full_path, pattern, *args, **kwargs):
        path = Path(full_path)
        if path.name.startswith('.') or path.is_symlink():
            return None, False
        if path.is_dir():
            if path.name in SKIP or path.name.lower() in EXAMPLES or os.path.lexists(path/'.git'):
                return None, False
            package = (path/'__init__.py').is_file()
            in_tests = path.relative_to(self.root).parts[0] == 'tests'
            if not package and not in_tests:
                return None, False
            candidate = False
            with os.scandir(path) as entries:
                for entry in entries:
                    if entry.name in MANIFESTS and entry.is_file(follow_symlinks=False):
                        return None, False  # Separate module with its own approval.
                    if not package and not candidate and not entry.name.startswith('.'):
                        candidate = python_test_file(entry.name) or (
                            entry.name not in SKIP and entry.is_dir(follow_symlinks=False))
            if not package:
                if candidate:
                    self.flat.append(full_path)
                return None, False
            # Preserve package load_tests hooks and relative imports.
            return super()._find_test_path(full_path, pattern, *args, **kwargs)
        if not python_test_file(path.name) or not path.is_file():
            return None, False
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


def run(start):
    sys.path[0] = os.getcwd()
    loader = ProjectLoader()
    suite = loader.discover(start)
    # Each flat directory is a new import root. Keep sibling tests and their
    # helpers isolated, but in the same cwd and approved timeout group.
    codes = {subprocess.run([sys.executable, '-B', '-X', 'pycache_prefix='+os.devnull,
                             __file__, folder]).returncode for folder in loader.flat}
    result = unittest.TextTestRunner().run(suite)
    if not result.wasSuccessful() or codes - {0, 5}:
        return 1
    return 0 if result.testsRun or 0 in codes else 5


if __name__ == '__main__':
    sys.exit(run(sys.argv[1] if len(sys.argv) > 1 else '.'))
