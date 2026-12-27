import base64
import importlib.util
import json
from pathlib import Path
import subprocess
import tempfile
import unicodedata
import unittest
import zipfile


SCRIPT = Path(__file__).resolve().parents[2] / 'Sources/CLI/book_press.py'
spec = importlib.util.spec_from_file_location('book_press', SCRIPT)
press = importlib.util.module_from_spec(spec)
spec.loader.exec_module(press)
PNG = 'iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mNk+A8AAQUBAScY42YAAAAASUVORK5CYII='


class BookPressTests(unittest.TestCase):
    def setUp(self):
        self.first = dict(title='구름', key='cloud', body='비와 <물> [^rain] [@sea]', memo='비밀')
        self.second = dict(title='바다', key='sea', body='다시 [^rain]')
        self.note = dict(key='rain', kind='각주', text='빗물', source='직접 작성', allowed=True)
        self.book = dict(title='비 & 바람', author='마루', language='ko', fixed=False, edition='초판', rights='자작',
                         category='자연', summary='여행', ebookID='urn:uuid:87c11655-591d-43b5-b689-f9edb266420a',
                         chapters=[dict(title='먼저', sections=[self.first]), dict(title='다음', sections=[self.second])], refs=[self.note])

    def test_reordered_toc_cross_references_and_multiple_backlinks(self):
        self.book['chapters'].reverse()
        with tempfile.TemporaryDirectory() as folder:
            result = subprocess.run(['/usr/bin/python3', '-I', str(SCRIPT), folder], text=True, input=json.dumps(dict(book=self.book, cover=PNG)), capture_output=True, check=True)
            self.assertIn('[1장 1절]', str(json.loads(result.stdout)['blocks']))
            with zipfile.ZipFile(Path(folder)/'book.epub') as archive:
                self.assertEqual(archive.namelist()[0], 'mimetype')
                self.assertEqual(archive.getinfo('mimetype').compress_type, zipfile.ZIP_STORED)
                nav = archive.read('EPUB/nav.xhtml').decode()
                self.assertLess(nav.index('다음'), nav.index('먼저'))
                self.assertIn('&lt;물&gt;', archive.read('EPUB/c2s1.xhtml').decode())
                self.assertNotIn('비밀', archive.read('EPUB/c2s1.xhtml').decode())
                notes = archive.read('EPUB/notes.xhtml').decode()
                self.assertIn('c1s1.xhtml#back', notes)
                self.assertIn('c2s1.xhtml#back', notes)

    def test_private_memo_and_markers_across_normalization_forms(self):
        memo = '교정메모'
        decomposed = unicodedata.normalize('NFD', memo)
        self.first['memo'] = memo
        self.second['body'] = '본문 '+decomposed
        with tempfile.TemporaryDirectory() as folder:
            result = subprocess.run(['/usr/bin/python3', '-I', str(SCRIPT), folder], text=True,
                                    input=json.dumps(dict(book=self.book, cover=PNG)), capture_output=True)
            self.assertEqual(result.returncode, 1)
            self.assertIn('비공개 메모', result.stderr)
            self.assertFalse((Path(folder)/'book.epub').exists())
        self.first['memo'] = decomposed
        self.second['body'] = unicodedata.normalize('NFD', '일반 본문')
        for obj, key, text in [(self.book, 'summary', memo), (self.note, 'source', memo),
                               (self.second, 'body', '비'+unicodedata.normalize('NFD', '공개: 예시'))]:
            previous = obj[key]
            obj[key] = text
            with self.subTest(key=key), self.assertRaisesRegex(press.ProofError, '비공개'):
                press.compile_book(self.book, PNG)
            obj[key] = previous
        files, _ = press.compile_book(self.book, PNG)
        self.assertIn(self.second['body'], files['c2s1.xhtml'])

    def test_broken_private_and_unauthorized_material(self):
        for text in ['[^missing]', '[@rain]', '[^rain', '[private] 평가', '![그림](photo.png)']:
            self.first['body'] = text
            with self.subTest(text=text), self.assertRaises(press.ProofError):
                press.compile_book(self.book, PNG)
        self.first['body'] = '[@sea]'
        self.note.update(kind='그림', allowed=False, image=PNG)
        self.second['body'] = '[@rain]'
        with self.assertRaisesRegex(press.ProofError, '재출판'):
            press.compile_book(self.book, PNG)
        self.note['allowed'] = True
        self.book['refs'].append(self.note.copy())
        with self.assertRaisesRegex(press.ProofError, '중복'):
            press.compile_book(self.book, PNG)

    def test_caption_after_earlier_reference_and_reorder(self):
        self.note.update(kind='표', value='위치|횟수\n서울|1')
        self.first['body'] = '다음 장의 [@rain] 참조'
        self.second['body'] = '[@rain]'
        files, _ = press.compile_book(self.book, PNG)
        self.assertIn('href="c2s1.xhtml#', files['c1s1.xhtml'])
        self.assertIn('<table>', files['c2s1.xhtml'])
        self.book['chapters'].reverse()
        files, _ = press.compile_book(self.book, PNG)
        self.assertIn('href="c1s1.xhtml#', files['c2s1.xhtml'])

    def test_recheck_refuses_replaced_proof(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder)/'book.epub'
            path.write_bytes(b'first')
            previous = press.digest(path)
            path.write_bytes(b'second')
            with self.assertRaisesRegex(press.ProofError, '변경'):
                press.inspect(path, previous)

    def test_untrusted_epubcheck_distribution_never_extracted(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / 'epubcheck-5.4.0.zip'
            with zipfile.ZipFile(path, 'x') as archive:
                archive.writestr('epubcheck.jar', b'not official')
            with self.assertRaisesRegex(press.ProofError, 'SHA-256'):
                press.official_validator(path, Path(folder))
            self.assertFalse((Path(folder) / 'epubcheck.jar').exists())

    def test_structured_errors_and_warnings_block_false_success(self):
        checker = dict(filename='book.epub', checkerVersion='5.4.0', nFatal=0, nError=0, nWarning=1)
        report = dict(checker=checker, messages=[dict(severity='WARNING', message='검토 필요')])
        passed, warning, details = press.validation(report, 0)
        self.assertTrue(passed and warning)
        self.assertIn('검토 필요', details)
        self.assertFalse(press.validation(report, 1)[0])
        checker.update(nError=1)
        self.assertFalse(press.validation(report, 0)[0])
        checker.update(filename='stale.epub')
        with self.assertRaises(press.ProofError):
            press.validation(report, 0)

    def test_fixed_picture_has_viewport_and_description(self):
        self.book['fixed'] = True
        self.book['chapters'].pop()
        self.first['body'] = '[@rain]'
        self.note.update(kind='그림', image=PNG)
        files, _ = press.compile_book(self.book, PNG)
        self.assertIn('pre-paginated', files['package.opf'])
        self.assertIn('viewport', files['c1s1.xhtml'])
        self.assertIn('alt="빗물"', files['c1s1.xhtml'])
        self.assertIn(base64.b64decode(PNG), files.values())
