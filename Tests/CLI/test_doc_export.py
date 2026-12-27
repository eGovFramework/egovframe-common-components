import hashlib
import io
import json
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ET
from pathlib import Path
from zipfile import ZIP_STORED, ZipFile

import doc_export


class DocumentExportTests(unittest.TestCase):
    def setUp(self):
        directory = tempfile.TemporaryDirectory()
        self.addCleanup(directory.cleanup)
        self.parent = Path(directory.name).resolve()

    def run_export(self, documents):
        return subprocess.run(['/usr/bin/python3', '-I', str(Path(__file__).resolve().parents[2]/'Sources/CLI/doc_export.py'), str(self.parent)],
                              input=json.dumps(documents, ensure_ascii=False), capture_output=True, text=True)

    def test_delivery(self):
        markdown = ('# 시험 <기준> & 기록\n\n| 항목 | 결과 |\n| :--- | ---: |\n'
                    '| 접근\\|권한 | =확인 |\n\n' + '근거 자료\n' * 52 + '마지막 검토')
        original = self.parent / '보고서.md'
        original.write_text('이전 버전')
        result = self.run_export({'보고서': markdown, '운영 지침': '배포 절차'})
        self.assertEqual(result.returncode, 0, result.stderr)
        output = Path(result.stdout.strip())
        self.assertEqual(output.parent, self.parent)
        self.assertEqual(original.read_text(), '이전 버전')
        self.assertEqual((output / '보고서.md').read_text(), markdown)
        expected = {f'{name}.{suffix}' for name in ['보고서', '운영 지침'] for suffix in ['md', 'pdf', 'xlsx', 'docx', 'hwpx']}
        manifest = 'SHA256SUMS.txt'
        archive = output / 'MARU.zip'
        with ZipFile(archive) as package:
            self.assertEqual(set(package.namelist()), expected | {manifest})
            sums = package.read(manifest).decode()
            for name in expected:
                data = package.read(name)
                self.assertEqual((output / name).read_bytes(), data)
                self.assertIn(f'{hashlib.sha256(data).hexdigest()}  {name}\n', sums)
                if name.endswith(('.docx', '.xlsx', '.hwpx')):
                    with ZipFile(io.BytesIO(data)) as parts:
                        for entry in parts.namelist():
                            if entry.endswith(('.xml', '.rels', '.hpf')):
                                ET.fromstring(parts.read(entry))
        self.assertEqual((output / manifest).read_text(), sums + f'{hashlib.sha256(archive.read_bytes()).hexdigest()}  MARU.zip\n')
        with ZipFile(output / '보고서.xlsx') as book:
            sheet = ET.fromstring(book.read('xl/worksheets/sheet1.xml'))
            self.assertEqual(sheet.find('.//{*}c[@r="B4"]/{*}is/{*}t').text, '=확인')
            self.assertIsNone(sheet.find('.//{*}f'))
        with ZipFile(output / '보고서.hwpx') as hangul:
            first = hangul.infolist()[0]
            self.assertEqual((first.filename, first.compress_type), ('mimetype', ZIP_STORED))
            self.assertEqual(hangul.read(first), b'application/hwp+zip')
            for item in ET.fromstring(hangul.read('Contents/content.hpf')).findall('.//{*}item'):
                self.assertIn(item.attrib['href'], hangul.namelist())
            section = ET.fromstring(hangul.read('Contents/section0.xml'))
            self.assertIn('접근|권한', [node.text for node in section.findall('.//{*}tbl//{*}t')])
            self.assertIn('마지막 검토', ''.join(section.itertext()))
        word = subprocess.check_output(['/usr/bin/textutil', '-convert', 'txt', '-stdout', str(output / '보고서.docx')], text=True)
        pdf = subprocess.check_output(['/usr/bin/swift', '-e', '''import PDFKit
let pdf = PDFDocument(url: URL(fileURLWithPath: CommandLine.arguments[1]))!
print(pdf.pageCount)
print(pdf.string!)''', str(output / '보고서.pdf')], text=True)
        self.assertGreater(int(pdf.splitlines()[0]), 1)
        for text in (word, pdf):
            for value in ('시험 <기준> & 기록', '접근|권한', '=확인', '마지막 검토'):
                self.assertIn(value, text)

    def test_initial_bom_only_affects_source_not_fenced_table_or_following_heading(self):
        lines = ['|A|B|', '|---|---|', '|1|2|', '제목\ufeff보존']
        markdown = '\ufeff```md\r\n' + '\r\n'.join(lines[:3]) + '\r\n```\r\n# ' + lines[-1]
        result = self.run_export({'예시': markdown})
        self.assertEqual(result.returncode, 0, result.stderr)
        output = Path(result.stdout.strip())
        self.assertEqual((output / '예시.md').read_bytes(), markdown.encode())
        for ext, part in [('docx', 'word/document.xml'), ('hwpx', 'Contents/section0.xml'),
                          ('xlsx', 'xl/worksheets/sheet1.xml')]:
            with self.subTest(ext=ext), ZipFile(output / f'예시.{ext}') as package:
                root = ET.fromstring(package.read(part))
                self.assertIsNone(root.find('.//{*}tbl'))
                self.assertEqual([node.text for node in root.findall('.//{*}t') if node.text], lines)
                if ext == 'hwpx':
                    self.assertEqual(package.read('Preview/PrvText.txt'), markdown.encode())
        self.assertEqual(doc_export.parse('\ufeff~~~\n# 코드\n~~~\n# 제목'),
                         [dict(level=0, rows=[['# 코드']]), dict(level=1, rows=[['제목']])])

    def test_excel_direct_utf16_limit_preserves_literal_escapes(self):
        path = self.parent / '한도.xlsx'
        value = '𠀀' * 16380 + '_x0041_'
        with self.assertRaisesRegex(ValueError, '32,767'):
            doc_export.xlsx(path, doc_export.parse(value + '가'))
        self.assertFalse(path.exists())
        doc_export.xlsx(path, doc_export.parse(value))
        with ZipFile(path) as book:
            root = ET.fromstring(book.read('xl/worksheets/sheet1.xml'))
            self.assertEqual(root.find('.//{*}t').text, '𠀀' * 16380 + '_x005F_x0041_')

    def test_rejects_conflicting_or_unsafe_names(self):
        for documents in [{'../원본': '본문'}, {'문서\n다른이름': '본문'}, {'a': '본문', 'A': '본문'}, {'한': '본문', '한': '다른 본문'}]:
            with self.subTest(names=list(documents)):
                self.assertNotEqual(self.run_export(documents).returncode, 0)
                self.assertEqual(list(self.parent.iterdir()), [])


if __name__ == '__main__':
    unittest.main()
