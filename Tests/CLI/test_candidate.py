import hashlib
from pathlib import Path
import plistlib
import tempfile
import unittest
import zipfile

import candidate


class CandidateTests(unittest.TestCase):
    def test_version_and_build_must_both_advance(self):
        old = {'version': '10.23.1', 'build': 71}
        for version, build in [('10.24.0', 71), ('10.24.0', 70), ('10.23.1', 72), ('10.9.0', 72)]:
            with self.subTest(version=version, build=build), self.assertRaises(SystemExit):
                candidate.require_upgrade(old, {'version': version, 'build': build})

    def test_changed_zip_or_substituted_name_rejected(self):
        with tempfile.TemporaryDirectory() as temp:
            archive = Path(temp) / 'app.zip'
            with zipfile.ZipFile(archive, 'w') as package:
                package.writestr('app/MARU WorkBench.app/Contents/Info.plist', plistlib.dumps({
                    'CFBundleIdentifier': 'local.maru.workbench', 'CFBundleVersion': '71',
                    'CFBundleShortVersionString': '10.24.0'}))
            checksum = archive.with_suffix('.zip.sha256')
            digest = hashlib.sha256(archive.read_bytes()).hexdigest()
            checksum.write_text(f'{digest}  other.zip\n')
            with self.assertRaises(SystemExit):
                candidate.verified_zip(archive)
            checksum.write_text(f'{digest}  app.zip\n')
            self.assertEqual(candidate.verified_zip(archive)['build'], 71)
            with archive.open('ab') as stream:
                stream.write(b'corruption')
            with self.assertRaises(SystemExit):
                candidate.verified_zip(archive)
