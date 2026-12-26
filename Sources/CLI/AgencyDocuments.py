"""Read-only local revision evidence and named-field rendering for the document sheet."""
import base64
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
from doc_evidence import SENSITIVE, label

LIMIT = 8 * 1024 * 1024
FIELD = re.compile(r'\{\{([\w .가-힣-]{1,64})\}\}')
UNSUPPORTED = '안전하게 채울 수 없는 서식입니다. 원본을 유지하고 외부 편집기에서 검토하세요.'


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
        sections, procedures = [], []
        if lower.endswith('.md') and status in (b'A', b'M', b'D') and inspected < 16:
            inspected += 1
            def headings(commit):
                content = git('show', '--no-textconv', '--no-ext-diff', commit + ':' + rel)
                return {label(m[1].strip()): m[0] for m in re.finditer(
                    r'^#{1,6} +([^\n]+)[\s\S]*?(?=^#{1,6} +|\Z)', content.decode('utf-8', 'replace'), re.M) if label(m[1].strip())}
            old = {} if status == b'A' else headings(before)
            new = {} if status == b'D' else headings(after)
            sections = sorted(key for key in old.keys() | new.keys() if old.get(key) != new.get(key))[:20]
            for key in sections:
                # Only numbered, human-readable instructions. Never copy fenced code, links, raw config or command lines.
                block = new.get(key, '')
                if '```' in block or '~~~' in block:
                    continue
                for match in re.finditer(r'^ *\d+[.)] +([^\n]+)', block, re.M):
                    step = label(match[1].strip())
                    if step and re.search(r'(?:합니다|하세요|십시오|한다|선택|실행|확인|설치|복구)\.?$', step) and '/' not in step:
                        procedures.append(step)
                    if len(procedures) == 20:
                        break
                if len(procedures) == 20:
                    break
        rows.append(dict(path=rel, kind=kind, action=action, sections=sections, procedures=procedures,
                         fingerprint=(old_hash + b':' + new_hash).decode('ascii')))
    return rows


def render(data, ext, values=None):
    if not 0 < len(data) <= LIMIT:
        raise ValueError(UNSUPPORTED)
    names = []
    preview_names = set()
    remaining = LIMIT

    def fill(text, xml=False, preview_encoding=None):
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
            if values is None:
                return match[0]
            value = values.get(key, '')
            if not value.strip() or '{{' in value or '}}' in value or (ext == 'xlsx' and value.lstrip().startswith(('=', '+', '-', '@'))):
                raise ValueError('필수 입력값과 수식으로 해석될 수 있는 값을 확인하세요.')
            value = escape(value) if xml else value
            remaining -= len(value.encode(preview_encoding or 'utf-8'))
            if remaining < 0:
                raise ValueError(UNSUPPORTED)
            return value
        if '{{' in FIELD.sub('', text) or '}}' in FIELD.sub('', text):
            raise ValueError('한 글자 영역 안에 {{필드명}}을 넣으세요. 분할된 필드는 지원하지 않습니다.')
        return FIELD.sub(replace, text)

    if ext in ('txt', 'md'):
        text = data.decode('utf-8')
        if '\x00' in text:
            raise ValueError(UNSUPPORTED)
        result = fill(text).encode()
    elif ext in ('hwpx', 'docx', 'xlsx'):
        result = office(data, ext, fill)
        if not preview_names.issubset(names):
            raise ValueError('미리보기에만 있는 필드가 있습니다. 원본 HWPX의 본문과 미리보기를 맞춰 다시 저장하세요.')
    else:
        raise ValueError(UNSUPPORTED)
    if not names or len(names) > 100 or (values is not None and set(values) != set(names)):
        raise ValueError('원본의 {{필드명}}과 연결 항목을 확인하세요.')
    return dict(names=names, data=base64.b64encode(result).decode() if values is not None else '')


def office(data, ext, fill):
    destination = io.BytesIO()
    required = {'hwpx': 'Contents/section0.xml', 'docx': 'word/document.xml', 'xlsx': 'xl/workbook.xml'}[ext]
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
                for node in root.iter():
                    if (node.attrib.get('TargetMode', '').lower() == 'external' or
                            any(k.split('}')[-1].lower() in ('href', 'target', 'src') and re.match(r'(?i)\s*(?:[a-z]+:|//)', v) for k, v in node.attrib.items())
                            or node.tag.split('}')[-1] in ('f', 'fldSimple', 'instrText', 'altChunk', 'object', 'script',
                                                          'documentProtection', 'sheetProtection', 'workbookProtection', 'lock')):
                        raise ValueError(UNSUPPORTED)
                if '{{' in text or '}}' in text:
                    if not re.fullmatch(r'Contents/section\d+\.xml|word/document\.xml|xl/(sharedStrings|worksheets/sheet\d+)\.xml', name):
                        raise ValueError(UNSUPPORTED)
                    # Preserve original bytes outside complete, named text runs, including locked layout and styles.
                    chunks = re.split(r'(<(?:[\w.-]+:)?t(?:\s[^>]*)?>[^<]*</(?:[\w.-]+:)?t>)', text)
                    for i, part in enumerate(chunks):
                        if i % 2:
                            chunks[i] = fill(part, True)
                        elif '{{' in part or '}}' in part:
                            raise ValueError(UNSUPPORTED)
                    content = ''.join(chunks).encode()
                    ET.fromstring(content)
            output.writestr(info, content)
            if destination.tell() > LIMIT:
                raise ValueError(UNSUPPORTED)
    with zipfile.ZipFile(destination) as check:
        if check.testzip():
            raise ValueError(UNSUPPORTED)
    return destination.getvalue()


if __name__ == '__main__':
    try:
        request = json.load(sys.stdin)
        if 'project' in request:
            reply = changes(**request)
        else:
            reply = render(base64.b64decode(request['data'], validate=True), request['ext'], request.get('values'))
        print(json.dumps(reply, ensure_ascii=False))
    except (UnicodeError, ET.ParseError, zipfile.BadZipFile, RuntimeError, OSError):
        sys.exit(UNSUPPORTED)
    except ValueError as error:
        sys.exit(str(error))
