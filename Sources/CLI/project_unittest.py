"""Run approved unittest discovery from the module directory, never from the bundle."""
import os
from pathlib import Path
import subprocess
import sys
import unittest


class ProjectLoader(unittest.TestLoader):
    def _match_path(self, path, full_path, pattern):
        # Match the union in one pass, including test_x_test.py only once.
        return path.endswith('_test.py') or super()._match_path(path, full_path, pattern)


def run(start):
    sys.path[0] = os.getcwd()
    suite = ProjectLoader().discover(start)
    result = unittest.TextTestRunner().run(suite)
    if not result.wasSuccessful():
        return 1
    return 0 if result.testsRun else 5


def main():
    if sys.argv[1:]:
        return run('tests')
    tests = Path('tests')
    if not tests.is_dir() or (tests/'__init__.py').is_file():
        return run('.')
    # Flat tests/ is not a package. Separate its imports so equally named root
    # modules cannot shadow it. Both processes share the approved timeout group.
    child = subprocess.run([sys.executable, '-B', '-X', 'pycache_prefix='+os.devnull,
                            __file__, 'tests']).returncode
    root = run('.')
    if child not in (0, 5) or root == 1:
        return 1
    return 5 if root == child == 5 else 0


if __name__ == '__main__':
    sys.exit(main())
