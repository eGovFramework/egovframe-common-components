import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tempfile
import unicodedata
import unittest

import integrity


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

    def test_mixed_and_unterminated_manifest_lines_with_identical_hashes(self):
        for name in ('a','b'):
            (self.root / name).touch()
        digest = hashlib.sha256(b'').hexdigest()
        manifest = self.root / 'SHA256SUMS'
        for ending in ('','\n','\r\n'):
            for blank in ('','\r\n'):
                with self.subTest(ending=ending, blank=blank):
                    manifest.write_bytes(f'{digest}  a\r\n{blank}{digest}  b{ending}'.encode())
                    rows = integrity.scan(str(self.root), str(manifest))['rows']
                    self.assertEqual([(r['path'],r['status']) for r in rows], [('a','정상'),('b','정상')])
        (self.root / 'b').rename(self.root / 'b\r')
        manifest.write_bytes(f'{digest}  a\r\n{digest}  b\r\n'.encode())
        rows = integrity.scan(str(self.root), str(manifest))['rows']
        self.assertEqual([(r['path'],r['status']) for r in rows], [('a','정상'),('b\r','정상')])

    @unittest.skipUnless(sys.platform == 'darwin', 'macOS system aliases')
    def test_manifest_hardlink_across_tmp_aliases(self):
        with tempfile.TemporaryDirectory(dir='/tmp') as directory:
            alias = Path(directory)
            physical = Path('/private/tmp') / alias.name
            (alias / 'a').touch()
            manifest = alias / 'SHA256SUMS'
            manifest.write_text(hashlib.sha256(b'').hexdigest() + '  a\r\n', encoding='utf-8')
            os.link(manifest, alias / 'extra')
            for root, source in ((physical, alias), (alias, physical)):
                with self.subTest(root=root):
                    rows = integrity.scan(str(root), str(source / manifest.name))['rows']
                    self.assertEqual([(r['path'], r['status']) for r in rows], [('a', '정상'), ('extra', '추가')])

    def test_manifest_alias_excluded_but_unrelated_hardlink_is_scanned(self):
        (self.root / 'a').touch()
        manifest = self.root / 'SHA256SUMS'
        manifest.write_bytes(integrity.scan(str(self.root))['text'].encode())
        alias = self.root / 'sha256sums'
        distinct = not alias.exists()
        if distinct:
            os.link(manifest, alias)
        os.link(manifest, self.root / 'copy')
        nested = self.root / 'nested'
        nested.mkdir()
        os.link(manifest, nested / manifest.name)
        (self.root / 'other').write_bytes(manifest.read_bytes())
        for source, other in ((alias, manifest), (manifest, alias)):
            with self.subTest(source=source):
                rows = integrity.scan(str(self.root), str(source))['rows']
                expected = {'a': '정상', 'copy': '추가', 'nested/SHA256SUMS': '추가', 'other': '추가'}
                if distinct:
                    expected[other.name] = '추가'
                self.assertEqual({r['path']: r['status'] for r in rows}, expected)

    def test_case_alias_does_not_hide_distinct_casefold_match(self):
        (self.root / 'a').touch()
        manifest = self.root / 'MASS.txt'
        manifest.write_bytes(integrity.scan(str(self.root))['text'].encode())
        other = self.root / 'Maß.txt'
        if other.exists():
            self.skipTest('Filesystem treats ß and SS as the same name')
        os.link(manifest, other)
        alias = self.root / 'mass.txt'
        source = alias if alias.exists() else manifest
        rows = integrity.scan(str(self.root), str(source))['rows']
        self.assertEqual({r['path']: r['status'] for r in rows}, {'a': '정상', 'Maß.txt': '추가'})

    def test_manifest_normalized_name_distinguishes_hardlinks(self):
        (self.root / 'a').touch()
        nfc = self.root / '목록.txt'
        nfd = self.root / unicodedata.normalize('NFD', nfc.name)
        nfc.write_bytes(integrity.scan(str(self.root))['text'].encode())
        distinct = not nfd.exists()
        if distinct:
            os.link(nfc, nfd)
        os.link(nfc, self.root / 'extra')
        for source, other in ((nfc, nfd), (nfd, nfc)):
            with self.subTest(source=source):
                rows = integrity.scan(str(self.root), str(source))['rows']
                expected = {'a': '정상', 'extra': '추가'}
                if distinct:
                    expected[other.name] = '추가'
                self.assertEqual({r['path']: r['status'] for r in rows}, expected)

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
