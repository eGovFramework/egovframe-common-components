"""Run the real sandbox from this checkout, not a possibly stale app bundle."""
from pathlib import Path
import subprocess
import tempfile
import unittest
from unittest.mock import patch

import lab_runner


class LabRunnerCase(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        super().setUpClass()
        tmp = tempfile.TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        source = Path(__file__).resolve().parents[2]/'Sources/Helpers/LabRunner.c'
        helper = Path(tmp.name)/'MaruLabRunner'
        subprocess.run(['/usr/bin/clang', '-Os', '-target', 'arm64-apple-macosx14.0',
                        '-framework', 'JavaScriptCore', source, '-o', helper], check=True)
        subprocess.run(['/usr/bin/codesign', '--force', '--options', 'runtime', '--sign', '-', helper], check=True)
        location = patch.object(lab_runner, 'HELPER', helper)
        location.start()
        cls.addClassCleanup(location.stop)
