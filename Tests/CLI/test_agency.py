import io
import unittest
import zipfile
from AgencyDocuments import impact, render
from base64 import b64decode


class AgencyTests(unittest.TestCase):
    def package(self, path, body, extras=None):
        stream = io.BytesIO()
        with zipfile.ZipFile(stream, 'w') as package:
            package.writestr(path, body)
            for key, value in (extras or {}).items():
                package.writestr(key, value)
        return stream.getvalue()

    def test_only_named_runs_change(self):
        for ext, path in [('hwpx', 'Contents/section0.xml'), ('docx', 'word/document.xml'), ('xlsx', 'xl/sharedStrings.xml')]:
            with self.subTest(ext=ext):
                original = '<r><t>보존</t><t style="a">{{제목}}</t><t>{{제목}}</t></r>'
                parts = {'xl/workbook.xml': '<workbook/>'} if ext == 'xlsx' else {'layout.xml': '<layout/>'}
                data = self.package(path, original, parts)
                self.assertEqual(render(data, ext)['names'], ['제목'])
                value = '긴 한글 제목' * 130 + '&<>'
                result = render(data, ext, {'제목': value})
                with zipfile.ZipFile(io.BytesIO(b64decode(result['data']))) as output:
                    self.assertEqual(output.read(path).decode(), original.replace('{{제목}}', value[:-3] + '&amp;&lt;&gt;'))
                    for name, content in parts.items():
                        self.assertEqual(output.read(name).decode(), content)

    def test_hwpx_preview_before_body_keeps_field_order_and_plain_text(self):
        preview = 'Preview/PrvText.txt'
        body = 'Contents/section0.xml'
        values = {'기관명': '연구 & 개발 <본부>', '담당자': '김한글'}
        for encoding in ('utf-8', 'utf-16-le', 'utf-16-be'):
            with self.subTest(encoding=encoding):
                text = '\ufeff{{담당자}}\r\n{{기관명}} · {{담당자}}'
                data = self.package(preview, text.encode(encoding), {
                    body: '<r><t>{{기관명}}</t><t>{{담당자}}</t></r>'})
                self.assertEqual(render(data, 'hwpx')['names'], ['기관명', '담당자'])
                result = render(data, 'hwpx', values)
                with zipfile.ZipFile(io.BytesIO(b64decode(result['data']))) as output:
                    self.assertEqual(output.read(preview), '\ufeff김한글\r\n연구 & 개발 <본부> · 김한글'.encode(encoding))
                    self.assertEqual(output.read(body).decode(), '<r><t>연구 &amp; 개발 &lt;본부&gt;</t><t>김한글</t></r>')

    def test_hwpx_preview_cannot_add_hidden_fields(self):
        data = self.package('Contents/section0.xml', '<t>{{기관명}}</t>',
                            {'Preview/PrvText.txt': '{{기관명}} · {{이전담당자}}'})
        with self.assertRaisesRegex(ValueError, '미리보기'):
            render(data, 'hwpx')
        with self.assertRaisesRegex(ValueError, '미리보기'):
            render(data, 'hwpx', {'기관명': '기관', '이전담당자': '이름'})

    def test_rejects_unsafe_or_unmapped_templates(self):
        for text, extras in [('<t>{{수신}}</t>', {'../path': ''}), ('<t>{{이름}}</t>', {'word/vbaProject.bin': ''}),
                             ('<t>{{제목}}</t>', {'rel.rels': '<r TargetMode="External"/>'}),
                             ('<r><t>{{제</t><t>목}}</t></r>', {}), ('<!DOCTYPE r><r>{{제목}}</r>', {}),
                             ('<r locked="{{제목}}"/>', {}), ('<t>{{제목}}</t>', {'word/other.xml': '<p>{{별도}}</p>'})]:
            with self.assertRaises(ValueError):
                render(self.package('word/document.xml', text, extras), 'docx')
        with self.assertRaises(ValueError):
            render(b'{{title}}', 'txt', {'title': '  '})
        sheet = self.package('xl/sharedStrings.xml', '<t>{{value}}</t>', {'xl/workbook.xml': '<workbook/>'})
        with self.assertRaises(ValueError):
            render(sheet, 'xlsx', {'value': ' =external()'})

    def test_change_impact_excludes_raw_text_secrets_and_unchanged_sections(self):
        def lookup(*args):
            return ('# 사용\n' + args[-1] + '\n1. 환경을 선택하세요.\n2. token 확인\n# 설정\n계속\n# password\n' + args[-1]).encode()
        raw = b''.join(b':100644 100644 abc def M\0' + name + b'\0' for name in
                       (b'README.md', b'secret/token.py', b'.env', b'deploy.sh'))
        rows = impact(raw, lookup, 'before', 'after')
        self.assertEqual([row['kind'] for row in rows], ['사용자 매뉴얼', '운용지침'])
        self.assertEqual(rows[0]['sections'], ['사용'])
        self.assertEqual(rows[0]['procedures'], ['환경을 선택하세요.'])
        self.assertNotIn('before', str(rows))
        self.assertNotIn('after', str(rows))
