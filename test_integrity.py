import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unittest

sys.path.insert(0, str(Path(__file__).resolve().parent))
import integrity
sys.path.pop(0)


class IntegrityTests(unittest.TestCase):
    def setUp(self):
        sandbox = tempfile.TemporaryDirectory()
        self.addCleanup(sandbox.cleanup)
        self.root = Path(sandbox.name) / '테스트 & 자료'
        self.root.mkdir()

    def cli(self, *args, data=None):
        return subprocess.run([sys.executable, '-I', integrity.__file__, *args], input=data,
                              stdout=subprocess.PIPE, check=True).stdout

    def test_manifest_interoperability_and_comparison(self):
        nested = self.root / '공백 폴더'
        nested.mkdir()
        special = nested / ' #$한글\t\\n\nA*? '
        special.write_bytes(b'abc')
        changed, removed = self.root / '-', self.root / '.hidden'
        changed.write_bytes(b'first')
        removed.touch()
        manifest = self.root / 'SHA256SUMS.txt'
        text = json.loads(self.cli('scan', self.root))['text']
        self.cli('save', manifest, data=text.encode())
        subprocess.run(['/usr/bin/shasum', '-a', '256', '-c', '--strict', manifest],
                       cwd=self.root, stdout=subprocess.PIPE, check=True)
        changed.write_bytes(b'second')
        removed.unlink()
        (nested / 'new').touch()
        result = json.loads(self.cli('scan', self.root, manifest))
        self.assertEqual({integrity.key(r['path']): r['status'] for r in result['rows']}, {
            str(special.relative_to(self.root)): '정상', '-': '변경', '.hidden': '누락', '공백 폴더/new': '추가'})

    def test_single_digest_and_external_list(self):
        path = self.root / '한글.txt'
        path.write_bytes(b'abc')
        digest = hashlib.sha256(b'abc').hexdigest()
        self.assertEqual(json.loads(self.cli('file', path, digest.upper()))['rows'][0]['status'], '정상')
        manifest = self.root / 'SHA256SUMS'
        manifest.write_bytes((digest + ' *./한글.txt\r\n').encode())
        self.assertEqual(integrity.scan(str(path), str(manifest))['rows'][0]['status'], '정상')
        path.write_bytes(b'123')
        self.assertEqual(integrity.scan(str(path), str(manifest))['rows'][0]['status'], '변경')

    def test_trailing_carriage_return_and_manifest_hardlink(self):
        (self.root / 'name\r').touch()
        manifest = self.root / 'source.txt'
        integrity.save(str(manifest), integrity.scan(str(self.root))['text'].encode())
        os.link(manifest, self.root / 'other')
        rows = integrity.scan(str(self.root), str(manifest))['rows']
        self.assertEqual({r['path']: r['status'] for r in rows}, {'name\r': '정상', 'other': '추가'})

    def test_invalid_paths_and_duplicates(self):
        digest = 'a' * 64 + '  '
        for name in ('/etc/hosts', '../private', 'sub/../outside', '././bad', 'foo\0', 'x\n' + digest + './x'):
            with self.subTest(name=name), self.assertRaises(ValueError):
                integrity.parse((digest + name).encode())

    def test_symlinks_fifo_and_no_overwrite(self):
        outside = self.root.parent / 'outside'
        outside.write_bytes(b'original')
        (self.root / 'link').symlink_to(outside)
        (self.root / 'dir').symlink_to(outside.parent)
        os.mkfifo(self.root / 'pipe')
        manifest = self.root / 'list.txt'
        data = ('a' * 64 + '  dir/outside\n').encode()
        integrity.save(str(manifest), data)
        result = integrity.scan(str(self.root), str(manifest))
        self.assertEqual(result['skipped'], 3)
        self.assertEqual([r['status'] for r in result['rows']], ['누락'])
        for path in (self.root / 'link', self.root / 'dir/outside'):
            with self.assertRaises(OSError):
                integrity.scan(str(path))
        for path in (manifest, self.root / 'dir/new.txt'):
            with self.assertRaises(OSError):
                integrity.save(str(path), data)
        self.assertFalse((self.root.parent / 'new.txt').exists())
        self.assertEqual(outside.read_bytes(), b'original')


if __name__ == '__main__':
    unittest.main()
