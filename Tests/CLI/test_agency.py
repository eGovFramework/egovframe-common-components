import io
import json
import subprocess
import tempfile
import unittest
import xml.etree.ElementTree as ET
import zipfile
from base64 import b64decode, b64encode
from pathlib import Path

import doc_export
from AgencyDocuments import impact, render


class AgencyTests(unittest.TestCase):
    def package(self, path, body, extras=None):
        stream = io.BytesIO()
        with zipfile.ZipFile(stream, 'w') as package:
            package.writestr(path, body)
            for key, value in (extras or {}).items():
                package.writestr(key, value)
        return stream.getvalue()

    def run_form(self, data, ext, **fields):
        return self.run_request(dict(data=b64encode(data).decode(), ext=ext, **fields))

    def run_request(self, request):
        script = Path(__file__).resolve().parents[2] / 'Sources/CLI/AgencyDocuments.py'
        with tempfile.TemporaryDirectory() as home:
            result = subprocess.run(['/usr/bin/python3', '-I', '-B', script], cwd=home,
                                    env={'HOME': home, 'TMPDIR': home, 'PATH': '/usr/bin:/bin'},
                                    input=json.dumps(request, ensure_ascii=False), text=True,
                                    capture_output=True, timeout=10)
            self.assertEqual(list(Path(home).iterdir()), [])
            return result

    def hwpx_form(self):
        text = '수신: {{기관}}'
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / '양식.hwpx'
            doc_export.hwpx(path, doc_export.printable(doc_export.parse(text)), text)
            return path.read_bytes()

    def test_cli_analyzes_without_values_and_fills_unicode_hwpx(self):
        data = self.hwpx_form()
        analysis = self.run_form(data, 'hwpx')
        self.assertEqual(analysis.returncode, 0, analysis.stderr)
        form = json.loads(analysis.stdout)
        self.assertEqual(form['names'], ['기관'])
        self.assertEqual(form['slots'][0]['original'], '{{기관}}')
        self.assertEqual((form['checked'], form['data']), (0, ''))

        value = '한글 & 研究所 <École>'
        filled = self.run_form(data, 'hwpx', values={'기관': value})
        self.assertEqual(filled.returncode, 0, filled.stderr)
        result = json.loads(filled.stdout)
        self.assertEqual(result['slots'], form['slots'])
        with zipfile.ZipFile(io.BytesIO(b64decode(result['data']))) as output:
            self.assertEqual(result['checked'], len(output.namelist()))
            body = ET.fromstring(output.read('Contents/section0.xml'))
            self.assertIn('수신: ' + value, ''.join(body.itertext()))
            self.assertEqual(output.read('Preview/PrvText.txt').decode(), '수신: ' + value)

    def test_cli_rejects_malformed_requests_without_traceback(self):
        for request in ({}, None, {'ext': 'hwpx', 'data': None}, {'ext': 'txt', 'data': '비공개'},
                        {'ext': 'txt', 'data': 'not-base64'}, {'project': 'private', 'base': None}):
            with self.subTest(request=request):
                result = self.run_request(request)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, '')
                self.assertEqual(result.stderr.strip(), '문서 요청 형식을 확인하고 다시 시도하세요.')

    def test_cli_rejects_invalid_fill_inputs_without_disclosing_details(self):
        hwpx = self.hwpx_form()
        text = '{{기관}}'.encode()
        docx = self.package('word/document.xml', '<t>{{기관}}</t>')
        xlsx = self.package('xl/sharedStrings.xml', '<t>{{기관}}</t>', {'xl/workbook.xml': '<workbook/>'})
        split = self.package('Contents/section0.xml', '<p><run><t>{{기</t></run><run><t>관}}</t></run></p>')
        mapping = '양식 입력값은 필드 이름과 값을 짝지은 객체로 보내세요.'
        strings = '양식의 필드 이름과 입력값은 모두 문자열로 입력하세요.'
        required = '양식의 모든 필수 항목에 값을 입력하세요.'
        for ext, data, values, message in [
            ('hwpx', hwpx, {'기관': None}, strings),
            ('hwpx', hwpx, None, mapping),
            ('txt', text, ['기관'], mapping),
            ('md', text, '비공개', mapping),
            ('txt', text, {'기관': False}, strings),
            ('md', text, {'기관': {'내용': '비공개'}}, strings),
            ('docx', docx, {'기관': ['비공개']}, strings),
            ('xlsx', xlsx, {'기관': 123}, strings),
            ('hwpx', hwpx, {}, required),
            ('txt', text, {'기관': ' \t'}, required),
            ('txt', text, {'기관': 'a\x00b'}, '안전하게 채울 수 없는 서식입니다. 원본을 유지하고 외부 편집기에서 검토하세요.'),
            ('hwpx', split, {'기관': '기관명'}, '한 글자 영역 안에 {{필드명}}을 넣으세요. 분할된 필드는 지원하지 않습니다.'),
        ]:
            with self.subTest(ext=ext, values=values):
                result = self.run_form(data, ext, values=values)
                self.assertNotEqual(result.returncode, 0)
                self.assertEqual(result.stdout, '')
                self.assertEqual(result.stderr.strip(), message)

    def test_text_forms_reject_invalid_output_across_field_boundaries(self):
        for ext in ('txt', 'md'):
            with self.subTest(ext=ext):
                with self.assertRaises(ValueError):
                    render(b'{{a}}{{b}}', ext, {'a': 'x{', 'b': '{y'})
                with self.assertRaises(ValueError):
                    render(b'{{a}}', ext, {'a': 'a\x00b'})
                result = render(b'{{a}}', ext, {'a': '첫 줄\r\n둘째 줄\t{값}'})
                self.assertEqual(b64decode(result['data']).decode(), '첫 줄\r\n둘째 줄\t{값}')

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

    def test_hwpx_named_clickhere_preserves_merged_cells_repeated_rows_and_other_pages(self):
        section = 'Contents/section0.xml'
        row = ('<hp:tr><hp:tc><hp:cellSpan rowSpan="1" colSpan="2"/>'
               '<hp:fieldBegin id="ID" type="CLICKHERE" name="사업명"/>'
               '<hp:t>여기에 입력</hp:t><hp:fieldEnd beginIDRef="ID"/></hp:tc></hp:tr>')
        template = ('<hp:sec xmlns:hp="urn:hp"><hp:tbl>' + row.replace('ID"', '1"') +
                    row.replace('ID"', '2"') + '</hp:tbl></hp:sec>')
        second = '<p><t>고정</t><t>{{수신}}</t></p>'
        styles = '<styles font="지정 글꼴"/>'
        data = self.package(section, template, {'Contents/section1.xml': second, 'Contents/header.xml': styles})
        form = render(data, 'hwpx')
        self.assertEqual(form['names'], ['사업명', '수신'])
        self.assertIn('표 1 · 2행 1열 (1×2)', form['slots'][1]['location'])
        self.assertEqual(form['slots'][0]['original'], '여기에 입력')
        result = render(data, 'hwpx', {'사업명': '연구 & 개발', '수신': '기관'})
        self.assertEqual(result['slots'], form['slots'])
        self.assertEqual(result['checked'], 3)
        with zipfile.ZipFile(io.BytesIO(b64decode(result['data']))) as output:
            self.assertEqual(output.read(section).decode(), template.replace('여기에 입력', '연구 &amp; 개발'))
            self.assertEqual(output.read('Contents/section1.xml').decode(), second.replace('{{수신}}', '기관'))
            self.assertEqual(output.read('Contents/header.xml').decode(), styles)

    def test_docx_named_control_preserves_unmapped_runs_and_rejects_ambiguous_or_locked_fields(self):
        path = 'word/document.xml'
        body = ('<w:document xmlns:w="urn:w"><w:t>고정</w:t><w:sdt>'
                '<w:sdtPr><w:tag w:val="제목"/><w:text/></w:sdtPr>'
                '<w:sdtContent><w:r><w:t/></w:r></w:sdtContent></w:sdt></w:document>')
        result = render(self.package(path, body), 'docx', {'제목': '<새 제목>'})
        with zipfile.ZipFile(io.BytesIO(b64decode(result['data']))) as output:
            self.assertEqual(output.read(path).decode(), body.replace('<w:t/>', '<w:t>&lt;새 제목&gt;</w:t>'))
        for bad in (body.replace('<w:text/>', '<w:text/><w:lock w:val="contentLocked"/>'),
                    body.replace('<w:t/>', '<w:t/><w:t/>'), body.replace('<w:text/>', '<w:date/>'),
                    body.replace('<w:t/>', '<w:t>{{다른 필드}}</w:t>')):
            with self.assertRaises(ValueError):
                render(self.package(path, bad), 'docx')

    def test_mismatched_clickhere_and_protected_cell_block_edits(self):
        path = 'Contents/section0.xml'
        for bad in ('<tc protect="1"><t>{{제목}}</t></tc>',
                    '<tc><fieldBegin id="1" type="CLICKHERE" name="제목"/><t>입력</t><fieldEnd beginIDRef="2"/></tc>',
                    '<tc><fieldBegin id="1" type="CLICKHERE" name="제목"/><t>입력</t></tc>',
                    '<tr><tc><fieldBegin id="1" type="CLICKHERE" name="제목"/></tc>'
                    '<tc><t>고정</t><fieldEnd beginIDRef="1"/></tc></tr>',
                    '<t>{{제목}}&#123;&#123;추가}}</t>'):
            with self.assertRaises(ValueError):
                render(self.package(path, bad), 'hwpx', {'제목': '변경'})

    def test_xlsx_inline_address_and_literal_text(self):
        sheet = '<worksheet><c r="B4" t="inlineStr"><is><t>수신: {{기관}}</t></is></c></worksheet>'
        path = 'xl/worksheets/sheet1.xml'
        data = self.package(path, sheet, {'xl/workbook.xml': '<workbook/>'})
        result = render(data, 'xlsx', {'기관': '연구 & 개발'})
        self.assertIn('셀 B4', result['slots'][0]['location'])
        with zipfile.ZipFile(io.BytesIO(b64decode(result['data']))) as output:
            self.assertEqual(output.read(path).decode(), sheet.replace('{{기관}}', '연구 &amp; 개발'))

    def test_cli_excel_overlong_replacement_returns_no_copy(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / '신청서.xlsx'
            doc_export.xlsx(path, doc_export.parse('{{항목}}'))
            original = path.read_bytes()
            result = self.run_form(original, 'xlsx', values={'항목': '가' * 32768})
            self.assertNotEqual(result.returncode, 0)
            self.assertEqual(result.stdout, '')
            self.assertIn('32,767', result.stderr)
            self.assertEqual(path.read_bytes(), original)

    def test_excel_limit_is_per_filled_string_across_runs_and_repeated_fields(self):
        for part, start, end in [
            ('xl/sharedStrings.xml', '<x:si>', '</x:si>'),
            ('xl/worksheets/sheet1.xml', '<x:c t="inlineStr"><x:is>', '</x:is></x:c>'),
        ]:
            with self.subTest(part=part):
                runs = ('<x:r><x:t>&amp;</x:t></x:r><x:r><x:t>{{항목}}</x:t></x:r>'
                        '<x:r><x:t>{{항목}}&lt;&gt;</x:t></x:r>')
                xml = '<root xmlns:x="urn:x">' + (start + runs + end) * 2 + '</root>'
                data = self.package(part, xml, {'xl/workbook.xml': '<workbook/>'})
                self.assertEqual(render(data, 'xlsx')['names'], ['항목'])
                value = '𠀀' * 8191
                with self.assertRaisesRegex(ValueError, '32,767'):
                    render(data, 'xlsx', {'항목': value + '가'})
                result = render(data, 'xlsx', {'항목': value})
                with zipfile.ZipFile(io.BytesIO(b64decode(result['data']))) as output:
                    self.assertEqual(output.read(part).decode(), xml.replace('{{항목}}', value))

    def test_excel_reusing_exported_literal_escapes_counts_displayed_units(self):
        with tempfile.TemporaryDirectory() as folder:
            path = Path(folder) / '양식.xlsx'
            doc_export.xlsx(path, doc_export.parse('_x0041_{{항목}}'))
            data = path.read_bytes()
        value = '가' * 32753 + '_x0042_'
        with self.assertRaisesRegex(ValueError, '32,767'):
            render(data, 'xlsx', {'항목': value + '가'})
        result = render(data, 'xlsx', {'항목': value})
        with zipfile.ZipFile(io.BytesIO(b64decode(result['data']))) as output:
            root = ET.fromstring(output.read('xl/worksheets/sheet1.xml'))
            self.assertEqual(root.find('.//{*}t').text, '_x005F_x0041_' + '가' * 32753 + '_x005F_x0042_')

    def test_exported_hwpx_table_round_trip(self):
        table = '| 항목 | 값 |\n| --- | --- |\n| 기관 | 고정 |\n'
        for body, row in [('', '| 신청인 | {{이름}} |'), ('{{이름}}\n\n', ''), ('{{이름}}\n\n', '| 신청인 | {{이름}} |')]:
            with self.subTest(body=body, row=row), tempfile.TemporaryDirectory() as folder:
                path = Path(folder) / '신청서.hwpx'
                markdown = body + table + row
                doc_export.hwpx(path, doc_export.printable(doc_export.parse(markdown)), markdown)
                data = path.read_bytes()
                form = render(data, 'hwpx')
                self.assertEqual(form['names'], ['이름'])
                self.assertEqual(any('표 1' in s['location'] for s in form['slots']), bool(row))
                result = render(data, 'hwpx', {'이름': '홍 & 길동'})
                with zipfile.ZipFile(io.BytesIO(b64decode(result['data']))) as output:
                    root = ET.fromstring(output.read('Contents/section0.xml'))
                    texts = [node.text for node in root.findall('.//{*}t')]
                    self.assertEqual(texts.count('홍 & 길동'), markdown.count('{{이름}}'))
                    self.assertIn('고정', texts)
                    self.assertEqual(output.read('Preview/PrvText.txt').decode(),
                                     markdown.replace('{{이름}}', '홍 & 길동'))

    def test_hwpx_locked_table_still_blocks_form_changes(self):
        for restriction in ['protect="1"', 'editable="0"']:
            with self.subTest(restriction=restriction):
                data = self.package('Contents/section0.xml',
                                    '<r><t>{{이름}}</t><tbl><tr><tc ' + restriction + '><t>고정</t></tc></tr></tbl></r>')
                with self.assertRaises(ValueError):
                    render(data, 'hwpx')
                with self.assertRaises(ValueError):
                    render(data, 'hwpx', {'이름': '홍길동'})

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
        self.assertEqual(rows[0]['parts'][0]['procedures'], ['환경을 선택하세요.'])
        self.assertNotIn('before', str(rows))
        self.assertNotIn('after', str(rows))

    def test_repeated_heading_in_another_chapter_does_not_hide_a_changed_procedure(self):
        raw = b':100644 100644 abc def M\0manual.md\0'

        def lookup(*args):
            step = '새 화면 확인' if args[-1].startswith('after:') else '이전 화면 확인'
            return f'# 관리자\n## 시작\n1. {step}\n# 일반 사용자\n## 시작\n1. 계속 선택\n'.encode()

        row = impact(raw, lookup, 'before', 'after')[0]
        self.assertEqual(row['sections'], ['관리자 › 시작'])
        self.assertEqual(row['parts'][0]['procedures'], ['새 화면 확인'])

    def test_impact_keeps_only_visible_steps_across_markdown_containers_and_line_endings(self):
        raw = b':000000 100644 000 def A\0README.md\0'
        lines = ['# 시작', '    1. 비공개 예산 확인', '<!--', '# 비공개', '1. 내부 확인', '-->',
                 '1. 환경 선택', '', '> 1. 화면 확인', '> ~~~', '> 1. 숨긴 명령 실행', '> ~~~',
                 '', '- 준비', '  1) 도구 설치', '', '~~~', '1. 예제 실행', '~~~', '2. 실행']
        for newline in ('\n', '\r\n', '\r'):
            with self.subTest(newline=newline):
                row = impact(raw, lambda *args: newline.join(lines).encode(), 'before', 'after')[0]
                self.assertEqual(row['sections'], ['시작'])
                self.assertEqual(row['parts'][0]['procedures'], ['환경 선택', '화면 확인', '도구 설치', '실행'])

    def test_adding_a_heading_does_not_change_the_previous_section(self):
        raw = b':100644 100644 abc def M\0README.md\0'
        before = '# 시작\r1. 환경 선택\r'
        after = '# 시작\n1. 환경 선택\n# 설정\n1. 도구 설치\n'

        def lookup(*args):
            return (before if args[-1].startswith('before:') else after).encode()

        row = impact(raw, lookup, 'before', 'after')[0]
        self.assertEqual(row['sections'], ['설정'])

    def test_changed_headings_keep_independent_evidence_and_never_import_fenced_steps(self):
        raw = b':100644 100644 abc def M\0README.md\0'
        versions = {
            'base': '# 설치\n1. 다운로드 확인\n# 시작\n1. 화면 실행\n# 폐지\n1. 설치\n',
            'a': '# 설치\n1. 파일 확인\n# 시작\n1. 설치 화면 실행\n```\n# 코드\n1. 비공개 명령 실행\n```\n',
            'b': '# 설치\n1. 파일 확인\n# 시작\n1. 설정 화면 실행\n',
        }

        def parts(target):
            def read(*args):
                return versions[args[-1].split(':')[0]].encode()
            return {p['heading']: p for p in impact(raw, read, 'base', target)[0]['parts']}

        first, second = parts('a'), parts('b')
        self.assertEqual(first['설치'], second['설치'])
        self.assertEqual(first['설치']['procedures'], ['파일 확인'])
        self.assertNotIn('코드', first)
        self.assertEqual(first['시작']['procedures'], ['설치 화면 실행'])
        self.assertNotIn('비공개', str(first))
        self.assertNotEqual(first['시작']['fingerprint'], second['시작']['fingerprint'])
        self.assertEqual(second['시작']['procedures'], ['설정 화면 실행'])
        self.assertTrue(second['폐지']['removed'])
