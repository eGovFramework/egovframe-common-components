"""Read-only local revision evidence and named-field rendering for the document sheet."""
import base64
import hashlib
import io
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import unicodedata
import xml.etree.ElementTree as ET
from xml.sax.saxutils import escape
import zipfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
from doc_evidence import SENSITIVE, label, markdown_lines
from doc_export import check_excel_cell, excel_literal

LIMIT = 8 * 1024 * 1024
FIELD = re.compile(r'\{\{([\w .가-힣-]{1,64})\}\}')
UNSUPPORTED = '안전하게 채울 수 없는 서식입니다. 원본을 유지하고 외부 편집기에서 검토하세요.'
_ANALYZE = object()


def changes(project, base, target, scope=''):
    if not (Path(project) / '.git').exists():
        raise ValueError('로컬 저장소가 없습니다. 직접 작성하거나 양식을 가져오세요.')
    env = dict(PATH='/usr/bin:/bin', GIT_CONFIG_NOSYSTEM='1', GIT_CONFIG_GLOBAL='/dev/null',
               GIT_TERMINAL_PROMPT='0', GIT_ALLOW_PROTOCOL='', GIT_NO_LAZY_FETCH='1', GIT_NO_REPLACE_OBJECTS='1')

    def git(*args):
        command = ['/usr/bin/git', '--no-optional-locks', '--literal-pathspecs', '-c', 'core.fsmonitor=false',
                   '-c', 'core.hooksPath=/dev/null', *args]
        with subprocess.Popen(command, cwd=project, env=env, stdin=subprocess.DEVNULL,
                              stderr=subprocess.DEVNULL, stdout=subprocess.PIPE) as process:
            data = process.stdout.read(LIMIT + 1)
            if len(data) > LIMIT:
                process.kill()
                raise ValueError('변경 범위가 너무 큽니다. 모듈 경로를 지정하세요.')
            if process.wait():
                raise ValueError('로컬 판본을 읽을 수 없습니다. 브랜치·태그·커밋을 확인하세요.')
            return data

    def resolve(ref):
        if not re.fullmatch(r'[\w][\w./~-]{0,180}', ref):
            raise ValueError('기준과 대상 판본을 확인하세요.')
        return git('rev-parse', '--verify', '--end-of-options', ref + '^{commit}').decode().strip()

    before, after = resolve(base), resolve(target)
    if scope and (not re.fullmatch(r'[\w][\w ./+-]{0,180}', scope) or '..' in scope.split('/') or SENSITIVE.search(scope)):
        raise ValueError('저장소 안의 모듈 경로를 확인하세요.')
    raw = git('diff', '--raw', '--no-abbrev', '-z', '--no-renames', '--no-ext-diff', '--no-textconv',
              '--ignore-submodules=all', before, after, '--', *([scope] if scope else []))
    return dict(base=before, target=after, rows=impact(raw, git, before, after),
                requestedBase=base, requestedTarget=target, scope=scope)


def headings(content):
    """Keep source blocks local. A heading inside a code sample is not a procedure."""
    blocks = {}
    key = None
    parents = []
    lines = re.split(r'\r\n?|\n', content.decode('utf-8', 'replace'))

    def finish(end):
        if key:
            # Fingerprint the whole section, including changes outside visible procedures.
            digest = hashlib.sha256('\n'.join(lines[start:end]).encode())
            if end < len(lines):
                digest.update(b'\n')
            blocks[key] = digest.hexdigest(), steps

    for number, line in markdown_lines(lines):
        title = re.match(r'^ {0,3}(#{1,6}) +(.+)', line)
        if title:
            finish(number - 1)
            depth = len(title[1])
            while parents and parents[-1][0] >= depth:
                parents.pop()
            heading = unicodedata.normalize('NFC', label(title[2].strip()))
            if heading:
                parents.append((depth, heading))
            key = ' › '.join(name for _, name in parents) if heading else ''
            if key and key in blocks:
                raise ValueError('한 문서에 같은 소제목이 있습니다. 구별되는 소제목으로 나눠 주세요.')
            start, steps = number - 1, []
        elif key and len(steps) < 20:
            match = re.match(r'^(?:[ \t]*>|[ \t]*[-+*](?=[ \t]))*[ \t]*[0-9]{1,9}[.)][ \t]+(.+)', line)
            if match:
                step = label(match[1].strip())
                if step and re.search(r'(?:합니다|하세요|십시오|한다|선택|실행|확인|설치|복구)\.?$', step) and '/' not in step:
                    steps.append(step)
    finish(len(lines))
    return blocks


def changed_parts(old, new):
    parts = []
    for key in sorted(old.keys() | new.keys()):
        if old.get(key) == new.get(key):
            continue
        if len(parts) == 20:
            raise ValueError('변경 소제목이 많습니다. 비교 판본을 좁혀 주세요.')
        fingerprint, steps = new[key] if key in new else (hashlib.sha256(b'').hexdigest(), [])
        parts.append(dict(heading=key, procedures=steps, removed=key not in new, fingerprint=fingerprint))
    return parts


def impact(raw, git, before, after):
    rows = []
    items = iter(raw.split(b'\0')[:-1])
    inspected = 0
    seen = set()
    for metadata, path in zip(items, items):
        old_mode, new_mode, old_hash, new_hash, status = metadata.split()
        if {old_mode[1:], new_mode} - {b'100644', b'100755', b'000000'}:
            continue
        rel = path.decode('utf-8', 'replace')
        if not re.fullmatch(r'[\w .()/+-]{1,220}', rel) or any(p.startswith('.') for p in rel.split('/')) or SENSITIVE.search(rel):
            continue
        canonical = unicodedata.normalize('NFC', rel)
        if canonical in seen or canonical == '본문':
            raise ValueError('같은 이름으로 표시되는 경로가 있습니다. 모듈 범위를 좁혀 주세요.')
        seen.add(canonical)
        if len(rows) >= 300:
            raise ValueError('변경 파일이 많습니다. 모듈별로 나눠 검토하세요.')
        lower = rel.lower()
        action = {b'A': '추가', b'D': '삭제', b'M': '변경'}.get(status, '유형 변경')
        kind = '변경 요약'
        if re.search(r'operation|deploy|migrat|install|config|runbook|docker|운용|운영|설치|배포', lower):
            kind = '운용지침'
        elif re.search(r'readme|manual|guide|usage|user|view\.|/ui/|화면|사용', lower):
            kind = '사용자 매뉴얼'
        parts = []
        if lower.endswith('.md') and status in (b'A', b'M', b'D') and inspected < 16:
            inspected += 1

            def read(commit):
                return headings(git('show', '--no-textconv', '--no-ext-diff', commit + ':' + rel))

            parts = changed_parts({} if status == b'A' else read(before), {} if status == b'D' else read(after))
        rows.append(dict(path=rel, kind=kind, action=action, sections=[p['heading'] for p in parts], parts=parts,
                         fingerprint=(old_hash + b':' + new_hash).decode('ascii')))
    return rows


def render(data, ext, values=_ANALYZE):
    if not 0 < len(data) <= LIMIT:
        raise ValueError(UNSUPPORTED)
    if values is _ANALYZE:
        values = None
    elif not isinstance(values, dict):
        raise ValueError('양식 입력값은 필드 이름과 값을 짝지은 객체로 보내세요.')
    elif any(not isinstance(key, str) or not isinstance(value, str) for key, value in values.items()):
        raise ValueError('양식의 필드 이름과 입력값은 모두 문자열로 입력하세요.')
    names, slots = [], []
    preview_names = set()
    checked = 0
    remaining = LIMIT

    def fill(text, xml=False, preview_encoding=None, location='', original=None):
        def replace(match):
            nonlocal remaining
            key = match[1]
            if preview_encoding:
                preview_names.add(key)
                if len(preview_names) > 100:
                    raise ValueError(UNSUPPORTED)
            elif key not in names:
                if len(names) >= 100 or unicodedata.normalize('NFC', key) in {unicodedata.normalize('NFC', item) for item in names}:
                    raise ValueError(UNSUPPORTED)
                names.append(key)
            if not preview_encoding:
                if len(slots) >= 500:
                    raise ValueError('편집 영역이 너무 많습니다. 서식을 나눠 검토하세요.')
                slots.append(dict(name=key, location=location or f'문자 {match.start() + 1}',
                                  original=match[0] if original is None else original[:160]))
            if values is None:
                return match[0]
            value = values.get(key, '')
            if not value.strip():
                raise ValueError('양식의 모든 필수 항목에 값을 입력하세요.')
            if '\x00' in value:
                raise ValueError(UNSUPPORTED)
            if '{{' in value or '}}' in value or (ext == 'xlsx' and value.lstrip().startswith(('=', '+', '-', '@'))):
                raise ValueError('필드 표시나 수식으로 해석될 수 있는 값을 확인하세요.')
            if ext == 'xlsx':
                value = excel_literal(value)
            if xml:
                value = escape(value).replace('\r', '&#13;')
            remaining -= len(value.encode(preview_encoding or 'utf-8'))
            if remaining < 0:
                raise ValueError(UNSUPPORTED)
            return value
        residue = FIELD.sub('', text)
        if '{{' in residue or '}}' in residue:
            raise ValueError('한 글자 영역 안에 {{필드명}}을 넣으세요. 분할된 필드는 지원하지 않습니다.')
        filled = FIELD.sub(replace, text)
        if values is not None and ('{{' in filled or '}}' in filled):
            raise ValueError(UNSUPPORTED)
        return filled

    if ext in ('txt', 'md'):
        text = data.decode('utf-8')
        if '\x00' in text:
            raise ValueError(UNSUPPORTED)
        filled = fill(text)
        result = filled.encode() if values is not None else b''
        if len(result) > LIMIT:
            raise ValueError(UNSUPPORTED)
        if values is not None:
            if result.decode() != FIELD.sub(lambda m: values.get(m[1], ''), text):
                raise ValueError(UNSUPPORTED)
            checked = 1
    elif ext in ('hwpx', 'docx', 'xlsx'):
        result, checked = office(data, ext, fill, values)
        if not preview_names.issubset(names):
            raise ValueError('미리보기에만 있는 필드가 있습니다. 원본 HWPX의 본문과 미리보기를 맞춰 다시 저장하세요.')
    else:
        raise ValueError(UNSUPPORTED)
    if not names or len(names) > 100 or (values is not None and set(values) != set(names)):
        raise ValueError('원본의 {{필드명}}과 연결 항목을 확인하세요.')
    return dict(names=names, slots=slots, checked=checked, data=base64.b64encode(result).decode())


def local(tag):
    return tag.rsplit('}', 1)[-1]


def attr(node, name):
    return next((v for k, v in node.attrib.items() if local(k) == name), '')


def regions(root, ext):
    """Map only explicit form controls, never infer an editable field from a cell position."""
    table = shared = 0
    click = None

    def visit(node, location, depth=0, control=None, scope=None):
        nonlocal table, shared, click
        if depth > 100:
            raise ValueError(UNSUPPORTED)
        tag = local(node.tag)
        if tag in ('p', 'tc') or (ext == 'xlsx' and tag in ('c', 'is', 'si', 'rPh')):
            scope = node
        if tag == 'tbl':
            table += 1
            location = f'표 {table}'
        elif tag == 'c' and ext == 'xlsx':
            location = '셀 ' + attr(node, 'r')[:16]
        elif tag == 'si' and ext == 'xlsx':
            shared += 1
            location = f'공유 문자열 {shared}'
        elif tag == 'sdt' and ext == 'docx':
            props = node.find('{*}sdtPr')
            content = node.find('{*}sdtContent')
            if props is None or content is None or control is not None:
                raise ValueError(UNSUPPORTED)
            labels = {local(child.tag): attr(child, 'val') for child in props}
            key = labels.get('tag') or labels.get('alias')
            if key:
                if ('text' not in labels or set(labels) & {'showingPlcHdr', 'dataBinding', 'temporary'}
                        or len(content.findall('.//{*}t')) != 1):
                    raise ValueError(UNSUPPORTED)
                control = key
                location += ' · 콘텐츠 컨트롤'
        elif tag == 'fieldBegin' and ext == 'hwpx':
            if click or attr(node, 'type').upper() != 'CLICKHERE' or not attr(node, 'id') or not attr(node, 'name'):
                raise ValueError(UNSUPPORTED)
            click = (attr(node, 'id'), attr(node, 'name'), False, scope)
        elif tag == 'fieldEnd' and ext == 'hwpx':
            if not click or not click[2] or attr(node, 'beginIDRef') != click[0] or scope is not click[3]:
                raise ValueError(UNSUPPORTED)
            click = None
        elif tag == 't':
            if click:
                if click[2] or scope is not click[3]:
                    raise ValueError(UNSUPPORTED)
                control = click[1]
                click = (click[0], control, True, scope)
                location += ' · 누름틀'
            yield node, location, control, scope
        row = column = 0
        for child in node:
            child_location = location
            if local(child.tag) == 'tr':
                row += 1
                child_location += f' · {row}행'
            elif local(child.tag) == 'tc':
                column += 1
                child_location += f' {column}열'
                span = child.find('{*}cellSpan')
                grid = child.find('{*}tcPr/{*}gridSpan')
                if span is not None:
                    child_location += f" ({attr(span, 'rowSpan')[:5]}×{attr(span, 'colSpan')[:5]})"
                if grid is not None:
                    child_location += f" (가로 {attr(grid, 'val')[:5]}칸)"
            yield from visit(child, child_location, depth + 1, control, scope)

    yield from visit(root, '')
    if click:
        raise ValueError(UNSUPPORTED)


RUN = re.compile(r'<(?P<tag>(?:[\w.-]+:)?t)(?:\s[^<>]*?)?(?:\s*/>|>(?P<body>[^<]*)</(?P=tag)\s*>)')


def fill_runs(root, text, name, ext, fill, values):
    # Keep the original serialization, including prefixes, styles, page settings and unedited runs.
    matches = iter(RUN.finditer(text))
    chunks, cursor = [], 0
    changed_cells = set()
    for number, (node, location, control, scope) in enumerate(regions(root, ext), 1):
        match = next(matches, None)
        if not match or len(node):
            raise ValueError(UNSUPPORTED)
        raw = match['body'] or ''
        displayed = node.text or ''
        if not control and '{{' not in displayed and '}}' not in displayed:
            continue
        prefix = text[cursor:match.start()]
        if '{{' in prefix or '}}' in prefix:
            raise ValueError(UNSUPPORTED)
        chunks.append(prefix)
        address = f'{name} · {number}번 영역' + (f' · {location.strip(" ·")}' if location else '')
        source = raw
        if control:
            source = '{{' + control + '}}'
            if not FIELD.fullmatch(source) or ('{{' in displayed or '}}' in displayed) and displayed != source:
                raise ValueError(UNSUPPORTED)
        elif FIELD.findall(raw) != FIELD.findall(displayed) or not ('{{' in raw or '}}' in raw):
            raise ValueError(UNSUPPORTED)
        replacement = fill(source, xml=True, location=address, original=displayed if control else None)
        if values is not None:
            if ext == 'xlsx':
                node.text = FIELD.sub(lambda m: excel_literal(values[m[1]]), displayed)
                changed_cells.add(scope if scope is not None else node)
            else:
                node.text = values[control] if control else FIELD.sub(lambda m: values[m[1]], displayed)
            if match['body'] is None:
                chunks.append(match[0][:-2] + '>' + replacement + '</' + match['tag'] + '>')
            else:
                chunks.extend((text[match.start():match.start('body')], replacement, text[match.end('body'):match.end()]))
        cursor = match.end()
    tail = text[cursor:]
    if next(matches, None) or '{{' in tail or '}}' in tail:
        raise ValueError(UNSUPPORTED)
    if values is None:
        return
    for cell in changed_cells:
        # Plain and rich text share one limit. Phonetic guides are separate strings.
        if local(cell.tag) == 't':
            runs = (cell.text,)
        else:
            runs = (node.text or '' for child in cell if local(child.tag) in ('t', 'r')
                    for node in child.iter() if local(node.tag) == 't')
        check_excel_cell(runs, spreadsheetml=True)
    chunks.append(tail)
    content = ''.join(chunks).encode()
    # Reparse: the complete tree must equal the original with only the selected values changed.
    actual = ET.fromstring(content)
    for expected, found in zip(root.iter(), actual.iter()):
        if (expected.tag != found.tag or expected.attrib != found.attrib or expected.text != found.text
                or expected.tail != found.tail or len(expected) != len(found)):
            raise ValueError('입력값이나 원본 배치가 다릅니다. 외부 편집기에서 대조하세요.')
    return content


def office(data, ext, fill, values):
    destination = io.BytesIO()
    required = {'hwpx': 'Contents/section0.xml', 'docx': 'word/document.xml', 'xlsx': 'xl/workbook.xml'}[ext]
    expected = {}
    editable = {'hwpx': r'Contents/section\d+\.xml', 'docx': r'word/document\.xml',
                'xlsx': r'xl/(sharedStrings|worksheets/sheet\d+)\.xml'}[ext]
    with zipfile.ZipFile(io.BytesIO(data)) as source, zipfile.ZipFile(destination, 'w') as output:
        files = source.infolist()
        if required not in source.namelist() or len(files) > 500 or sum(f.file_size for f in files) > 3 * LIMIT:
            raise ValueError(UNSUPPORTED)
        seen = set()
        for info in files:
            name = info.filename
            key = name.casefold()
            if (key in seen or name.startswith('/') or '\\' in name or ':' in name or '..' in name.split('/')
                    or info.flag_bits & 1 or info.compress_type not in (0, 8) or (info.external_attr >> 16) & 0o170000 == 0o120000
                    or re.search(r'script|signature|embedding|vba|activex|externallink|\.bin$|\.zip$|\.exe$', key)):
                raise ValueError(UNSUPPORTED)
            seen.add(key)
            content = source.read(info)
            if content.startswith(b'PK\x03\x04'):
                raise ValueError(UNSUPPORTED)
            if ext == 'hwpx' and key == 'preview/prvtext.txt':
                # Preview text is not XML. Preserve the BOM and line endings, even for UTF-16 templates.
                encoding = {b'\xff\xfe': 'utf-16-le', b'\xfe\xff': 'utf-16-be'}.get(content[:2], 'utf-8')
                text = content.decode(encoding)
                if '\x00' in text:
                    raise ValueError(UNSUPPORTED)
                if '{{' in text or '}}' in text:
                    content = fill(text, preview_encoding=encoding).encode(encoding)
            elif key.endswith(('.xml', '.rels', '.hpf', '.rdf')):
                text = content.decode('utf-8')
                if re.search(r'<!DOCTYPE|<!ENTITY|<!\[CDATA|\x00|macroEnabled|encrypted-data|<[^>]*\{\{', text, re.I):
                    raise ValueError(UNSUPPORTED)
                root = ET.fromstring(content)
                has_fields = '{{' in text or '}}' in text
                for node in root.iter():
                    if not has_fields and (local(node.tag) in ('sdt', 'fieldBegin', 'fieldEnd')
                                           or '{{' in (node.text or '') or '}}' in (node.text or '')):
                        has_fields = True
                    if any(local(k).lower() in ('locked', 'protect', 'editable') and
                           v.lower() not in (('true', '1') if local(k).lower() == 'editable' else ('false', '0'))
                           for k, v in node.attrib.items()):
                        raise ValueError(UNSUPPORTED)
                    if (node.attrib.get('TargetMode', '').lower() == 'external' or
                            any(k.split('}')[-1].lower() in ('href', 'target', 'src') and re.match(r'(?i)\s*(?:[a-z]+:|//)', v) for k, v in node.attrib.items())
                            or node.tag.split('}')[-1] in ('f', 'fldSimple', 'instrText', 'altChunk', 'object', 'script',
                                                          'documentProtection', 'sheetProtection', 'workbookProtection', 'lock',
                                                          'dataBinding', 'permissionStart', 'permStart', 'vanish', 'webHidden')):
                        raise ValueError(UNSUPPORTED)
                if has_fields:
                    if not re.fullmatch(editable, name):
                        raise ValueError(UNSUPPORTED)
                    content = fill_runs(root, text, name, ext, fill, values)
            if values is not None:
                expected[name] = hashlib.sha256(content).digest()
                output.writestr(info, content)
                if destination.tell() > LIMIT:
                    raise ValueError(UNSUPPORTED)
    if values is None:
        return b'', 0
    if destination.tell() > LIMIT:
        raise ValueError(UNSUPPORTED)
    with zipfile.ZipFile(destination) as check:
        if check.namelist() != list(expected) or any(hashlib.sha256(check.read(k)).digest() != v for k, v in expected.items()):
            raise ValueError('원본 구성 파일이나 입력값이 변경되었습니다. 검토본을 만들지 않았습니다.')
    return destination.getvalue(), len(expected)


def process(request):
    invalid = '문서 요청 형식을 확인하고 다시 시도하세요.'
    if not isinstance(request, dict):
        raise ValueError(invalid)
    if 'project' in request:
        scope = request.get('scope', '')
        if not isinstance(scope, str) or not all(isinstance(request.get(key), str) for key in ('project', 'base', 'target')):
            raise ValueError(invalid)
        return changes(request['project'], request['base'], request['target'], scope)
    if not isinstance(request.get('data'), str) or not isinstance(request.get('ext'), str):
        raise ValueError(invalid)
    try:
        data = base64.b64decode(request['data'], validate=True)
    except ValueError:
        raise ValueError(invalid) from None
    return render(data, request['ext'], request.get('values', _ANALYZE))


if __name__ == '__main__':
    try:
        print(json.dumps(process(json.load(sys.stdin)), ensure_ascii=False))
    except (UnicodeError, json.JSONDecodeError, ET.ParseError, zipfile.BadZipFile, RuntimeError, OSError):
        sys.exit(UNSUPPORTED)
    except ValueError as error:
        sys.exit(str(error))
