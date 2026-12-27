#!/usr/bin/python3
"""Compile the ordered public manuscript once for both EPUB and Core Text."""
import base64
import collections
import datetime
import hashlib
import html
import io
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import unicodedata
import xml.etree.ElementTree as ET
import zipfile


class ProofError(ValueError):
    pass


def require(ok, message):
    if not ok:
        raise ProofError(message)


esc = html.escape
# Match in the original text so offsets survive composition. Validate the NFC key.
TOKEN = re.compile(r'\[([@^])([^\[\]\s]+)\]')
LINE_BREAK = re.compile(r'\r\n|[\n\r\v\f\x1c-\x1e\x85\u2028\u2029]')
CSS = '''body {font-family:serif;line-height:1.7;overflow-wrap:anywhere;margin:5%;}
img {max-width:100%;height:auto} figure {margin:1em 0} pre {white-space:pre-wrap;overflow-wrap:anywhere}
table {border-collapse:collapse;width:100%;table-layout:fixed} th,td {padding:.2em;border:1px solid}
a {color:inherit;text-decoration:underline} h1,h2 {line-height:1.35} p {white-space:pre-wrap}
@media (prefers-color-scheme:dark) {body {background:#161616;color:#eee}}'''
CONTAINER = '''<container version="1.0" xmlns="urn:oasis:names:tc:opendocument:xmlns:container"><rootfiles>
<rootfile full-path="EPUB/package.opf" media-type="application/oebps-package+xml"/></rootfiles></container>'''


def png(value):
    data = base64.b64decode(value, validate=True)
    require(data.startswith(b'\x89PNG\r\n\x1a\n'), 'PNG 그림을 다시 선택하세요.')
    return data


def _comparison_text(text):
    return unicodedata.normalize('NFC', LINE_BREAK.sub('\n', text))


def _fixed_length(text):
    # Count composed Korean syllables without rewriting EPUB or Core Text content.
    return len(unicodedata.normalize('NFC', text))


def _token_key(match):
    if not match:
        return None
    key = unicodedata.normalize('NFC', match[2])
    require(re.fullmatch(r'[\w-]+', key), '참조 형식 오류')
    return key


def check_private(book, private_terms):
    memos = {_comparison_text(memo) for memo in map(str.strip, private_terms) if memo}
    for chapter in book['chapters']:
        for section in chapter['sections']:
            require(section.get('allowed', True) is True, '절 재출판 허가가 필요합니다.')
            memo = section.get('memo', '').strip()
            if memo:
                memos.add(_comparison_text(memo))

    def check(text):
        public = _comparison_text(text)
        require(not re.search(r'\[private\]|비공개[:：]', public, re.I)
                and not any(memo in public for memo in memos),
                '비공개 메모나 표시가 공개 원고나 메타데이터에 포함됐습니다.')

    for key in ('title', 'author', 'edition', 'rights', 'summary', 'category', 'language',
                'ebookID', 'printID', 'price', 'territory', 'publication', 'preview'):
        check(book.get(key, ''))
    for chapter in book['chapters']:
        check(chapter['title'])
        for section in chapter['sections']:
            check(section['title'])
            check(section['body'])
    for ref in book['refs']:
        for key in ('text', 'source', 'value'):
            check(ref.get(key, ''))
    return check if memos else None


def compile_book(book, cover, private_terms=()):
    lang = book['language']
    require(re.fullmatch('[a-zA-Z]{2,3}(?:-[a-zA-Z0-9]{2,8})*', lang), '언어 태그를 확인하세요.')
    fixed = book['fixed']
    files = {'style.css': CSS, 'cover.png': png(cover)}
    if fixed:
        files['style.css'] += 'body{width:1080px;height:1520px;margin:40px;font-size:32px} img{max-height:1050px} .cover{max-height:1520px} figure{margin:0}'
    spine, toc, blocks = [], [], []

    def page(name, title, content, include=True):
        view = '<meta name="viewport" content="width=1160,height=1600"/>' if fixed else ''
        files[name] = (f'<html xmlns="http://www.w3.org/1999/xhtml" xmlns:epub="http://www.idpf.org/2007/ops" lang="{lang}" xml:lang="{lang}">'
                       f'<head><title>{esc(title)}</title>{view}<link rel="stylesheet" href="style.css"/></head><body>{content}</body></html>')
        if include:
            spine.append(name)

    def block(kind, text, key=''):
        blocks.append(dict(kind=kind, text=text, key=key))

    page('cover.xhtml', book['title'], '<section epub:type="cover"><img class="cover" src="cover.png" alt="'+esc(book['title']+' · '+book['author'])+'"/></section>')
    chapters = book['chapters']
    require(chapters, '장을 추가하세요.')
    check_rendered = check_private(book, private_terms)
    refs, targets, labels, calls = {}, {}, {}, collections.defaultdict(list)
    numbers = collections.Counter()
    for ref in book['refs']:
        key = unicodedata.normalize('NFC', ref['key'])
        require(re.fullmatch(r'[\w-]+', key) and key not in refs, '중복 또는 잘못된 참조 키: '+ref['key'])
        require(ref.get('allowed') is True and ref['source'].strip(), '재출판 허가와 출처 필요: '+ref['key'])
        require(ref['text'].strip(), '설명 또는 대체 텍스트 필요: '+ref['key'])
        refs[key] = ref
    # Labels follow reading order. A figure/table/code link must go to its
    # standalone placement, even when an earlier chapter cites it first.
    placements = {}
    for c, chapter in enumerate(chapters, 1):
        require(chapter['title'].strip() and chapter['sections'], '장 제목과 절이 필요합니다.')
        chapter_fits = not fixed or _fixed_length(chapter['title']) <= 14
        for s, section in enumerate(chapter['sections'], 1):
            key, body = unicodedata.normalize('NFC', section['key']), section['body']
            require(re.fullmatch(r'[\w-]+', key) and key not in refs and key not in targets, '중복 또는 잘못된 절 키: '+section['key'])
            require(section['title'].strip() and body.strip(), '절 제목과 본문 필요: '+section['key'])
            targets[key], labels[key] = f'c{c}s{s}.xhtml', f'{c}장 {s}절'
            require(not re.search(r'!\[|<!--|<img\b|^```', body, re.I | re.M), '미등록 그림·코드: '+section['key'])
            require(not re.search(r'\[[@^]', TOKEN.sub('', body)), '참조 형식 오류: '+section['key'])
            if fixed:
                image = _token_key(TOKEN.fullmatch(body.strip()))
                require(refs.get(image, {}).get('kind') == '그림' and chapter_fits
                        and _fixed_length(section['title']) <= 14 and _fixed_length(refs[image]['text']) <= 32,
                        '고정형: 각 절에 그림 참조 하나, 장·절 제목 각 14자, 설명 32자 이하가 필요합니다.')
            for line in body.splitlines():
                placement = _token_key(TOKEN.fullmatch(line.strip()))
                if refs.get(placement, {}).get('kind') in ('그림', '표', '코드'):
                    require(not fixed or placement not in placements, '고정형 각 절에 서로 다른 그림 키를 사용하세요.')
                    placements.setdefault(placement, targets[key])
            for match in TOKEN.finditer(body):
                k = _token_key(match)
                if k in refs and k not in labels:
                    kind = refs[k]['kind']
                    require(kind in ('각주', '출처', '용어', '그림', '표', '코드'), '자료 유형을 확인하세요.')
                    numbers[kind] += 1
                    labels[k] = f'{kind} {numbers[kind]}'
                    targets[k] = ('notes.xhtml' if kind in ('각주', '출처', '용어') else targets[key]) + f'#r{len(labels)}'
    for k, page_name in placements.items():
        targets[k] = page_name + '#' + targets[k].split('#')[1]
    used = set()
    for c, chapter in enumerate(chapters, 1):
        heading = f"{c}장 {chapter['title']}"
        block('chapter', heading)
        links = []
        for s, section in enumerate(chapter['sections'], 1):
            name = targets[unicodedata.normalize('NFC', section['key'])]
            title = f"{c}.{s} {section['title']}"
            links.append(f'<li><a href="{name}">{esc(title)}</a></li>')
            block('section', title)
            content = [f'<h1>{esc(heading)}</h1>' if s == 1 else '', f'<h{2 if s == 1 else 1}>{esc(title)}</h{2 if s == 1 else 1}>']
            for line in section['body'].splitlines():
                full = TOKEN.fullmatch(line.strip())
                k = _token_key(full)
                ref = refs.get(k)
                if ref and ref['kind'] in ('그림', '표', '코드') and k not in used:
                    require(full[1] == '@', '그림·표·코드는 [@키]로 표시하세요.')
                    used.add(k)
                    anchor = targets[k].split('#')[1]
                    caption = labels[k]+' · '+ref['text']
                    if ref['kind'] == '그림':
                        files[anchor+'.png'] = png(ref['image'])
                        item = f'<img src="{anchor}.png" alt="{esc(ref["text"])}"/>'
                        block('image', caption, ref['key'])
                    else:
                        data = ref['value']
                        require(data.strip(), '빈 표 또는 코드: '+ref['key'])
                        if ref['kind'] == '코드':
                            item = '<pre><code>'+esc(data)+'</code></pre>'
                        else:
                            rows = [row.split('|') for row in data.splitlines()]
                            require(all(len(row) == len(rows[0]) for row in rows), '표의 열 수를 맞추세요: '+ref['key'])
                            item = '<table><thead><tr>'+''.join('<th scope="col">'+esc(cell)+'</th>' for cell in rows[0])+'</tr></thead><tbody>'
                            item += ''.join('<tr>'+''.join('<td>'+esc(cell)+'</td>' for cell in row)+'</tr>' for row in rows[1:])+'</tbody></table>'
                        block('body', caption+'\n'+data)
                    content.append(f'<figure id="{anchor}">{item}<figcaption>{esc(caption)}</figcaption></figure>')
                    continue
                parts, offset = [], 0
                for match in TOKEN.finditer(line):
                    k = _token_key(match)
                    require(k in targets, '끊어진 참조: '+match[2])
                    note = refs.get(k, {}).get('kind') == '각주'
                    require((match[1] == '^') == note, '각주 [^키]와 일반 참조 [@키]를 구분하세요: '+match[2])
                    parts.append(esc(line[offset:match.start()]))
                    attr = ''
                    if targets[k].startswith('notes.'):
                        link = f'back{targets[k].split("#")[1]}_{len(calls[k])}'
                        calls[k].append(name+'#'+link)
                        attr = f' id="{link}"' + (' epub:type="noteref" role="doc-noteref"' if note else '')
                    parts.append(f'<a{attr} href="{targets[k]}">[{labels[k]}]</a>')
                    offset = match.end()
                parts.append(esc(line[offset:]))
                content.append('<p>'+''.join(parts)+'</p>')
                block('body', TOKEN.sub(lambda m: '['+labels[_token_key(m)]+']', line))
            page(name, title, ''.join(content))
        toc.append(f'<li><a href="c{c}s1.xhtml">{esc(heading)}</a><ol>'+''.join(links)+'</ol></li>')
    notes = []
    for k in labels:
        if k not in refs:
            continue
        ref = refs[k]
        if k not in calls:
            require(k in used, '그림·표·코드는 별도 행에 한 번 배치하세요: '+ref['key'])
        detail = labels[k]+' · '+(ref['text']+' — ' if k in calls else '')+ref['source']
        block('note', detail)
        attr = ' epub:type="footnote" role="doc-footnote"' if ref['kind'] == '각주' else ''
        backlinks = ''.join(f' <a href="{url}">본문 {i}로 돌아가기</a>' for i, url in enumerate(calls[k], 1))
        notes.append(f'<aside id="{targets[k].split("#")[1]}"{attr}><p>{esc(detail)}{backlinks}</p></aside>' if k in calls else f'<p>{esc(detail)}</p>')
    rights = ' · '.join(book[k] for k in ('title','author','edition','rights'))
    require(not fixed or (_fixed_length(rights) <= 100 and all(_fixed_length(ref['source']) <= 60 for ref in refs.values())),
            '고정형 판권은 100자, 출처는 60자 이하로 줄이세요.')
    page('nav.xhtml', '목차', '<nav epub:type="toc"><h1>목차</h1><ol>'+''.join(toc)+'<li><a href="notes.xhtml">주석과 판권</a></li></ol></nav>', False)
    if not fixed:
        spine.insert(1, 'nav.xhtml')
    for start in range(0, max(len(notes), 1), 8 if fixed else max(len(notes), 1)):
        page('notes.xhtml' if not start else f'notes{start}.xhtml', '주석과 판권', '<h1>주석과 판권</h1>'+''.join(notes[start:start+8] if fixed else notes)+'<p>'+esc(rights)+'</p>')
    ids = {name: f'i{i}' for i, name in enumerate(files)}
    manifest = []
    for name, uid in ids.items():
        mime = {'png':'image/png','css':'text/css','xhtml':'application/xhtml+xml'}[name.split('.')[-1]]
        prop = {'cover.png':' properties="cover-image"','nav.xhtml':' properties="nav"'}.get(name, '')
        manifest.append(f'<item id="{uid}" href="{name}" media-type="{mime}"{prop}/>')
    order = ''.join(f'<itemref idref="{ids[name]}"/>' for name in spine)
    stamp = datetime.datetime.now(datetime.timezone.utc).strftime('%Y-%m-%dT%H:%M:%SZ')
    layout = 'pre-paginated' if fixed else 'reflowable'
    files['package.opf'] = f'''<package xmlns="http://www.idpf.org/2007/opf" version="3.0" unique-identifier="uid" xml:lang="{lang}">
<metadata xmlns:dc="http://purl.org/dc/elements/1.1/"><dc:identifier id="uid">{esc(book['ebookID'])}</dc:identifier>
<dc:title>{esc(book['title'])}</dc:title><dc:creator>{esc(book['author'])}</dc:creator><dc:language>{lang}</dc:language>
<dc:rights>{esc(book['rights'])}</dc:rights><dc:description>{esc(book['summary'])}</dc:description><dc:subject>{esc(book['category'])}</dc:subject>
<meta property="dcterms:modified">{stamp}</meta><meta property="rendition:layout">{layout}</meta></metadata>
<manifest>{''.join(manifest)}</manifest><spine>{order}</spine></package>'''
    docs = {name: ET.fromstring(text) for name, text in files.items() if name.endswith(('.opf', '.xhtml'))}
    for name, root in docs.items():
        if check_rendered and name.endswith('.xhtml'):
            # Preserve inline links, but compare paragraph boundaries like splitlines().
            tags = ('h1', 'a') if name == 'nav.xhtml' else ('h1', 'h2', 'p', 'figcaption', 'pre', 'th', 'td')
            visible = []
            for node in root.iter():
                if node.get('alt'):
                    check_rendered(node.get('alt'))
                if node.tag.rpartition('}')[2] in tags:
                    visible.append(''.join(node.itertext()))
            check_rendered('\n'.join(visible))
        for node in root.iter():
            url = node.get('href') or node.get('src')
            if url:
                dest, _, anchor = url.partition('#')
                require(dest in files and (not anchor or docs[dest].find(f".//*[@id='{anchor}']") is not None), '끊어진 링크: '+url)
    if check_rendered:
        check_rendered('\n'.join(block['text'] for block in blocks))
    return files, blocks


def validation(report, status):
    checker = report['checker']
    counts = [checker[name] for name in ('nFatal', 'nError', 'nWarning')]
    require(checker['filename'] == 'book.epub' and checker['checkerVersion'] and
            all(type(n) is int and n >= 0 for n in counts), 'EPUBCheck 판정 자료를 확인할 수 없습니다.')
    fatal, errors, warnings = counts
    summary = f"EPUBCheck {checker['checkerVersion']} · 치명 {fatal} · 오류 {errors} · 경고 {warnings}"
    details = [json.dumps(entry, ensure_ascii=False) for entry in report['messages']]
    return status == 0 and not fatal and not errors, bool(warnings), '\n'.join([summary, *details])


def digest(path):
    compiled = hashlib.sha256()
    with path.open('rb') as f:
        for block in iter(lambda: f.read(262144), b''):
            compiled.update(block)
    return compiled.hexdigest()


# GitHub release asset https://api.github.com/repos/w3c/epubcheck/releases/tags/v5.4.0
# Pin the whole distribution, not only the launcher: Java also loads lib/*.jar.
EPUBCHECK_ZIP = '33350c61038e71dfb3d45a76aed04bf5481e6d5500cb780f6e98db8bbd15a28c'


def official_validator(archive, temp):
    require(archive.is_file() and not archive.is_symlink(), '공식 EPUBCheck 배포 ZIP을 선택하세요.')
    with archive.open('rb') as f:
        payload = f.read(33093170 + 1)
    require(hashlib.sha256(payload).hexdigest() == EPUBCHECK_ZIP,
            'W3C EPUBCheck 5.4.0 원본 ZIP과 SHA-256이 다릅니다. 실행하지 않았습니다.')
    with zipfile.ZipFile(io.BytesIO(payload)) as bundle:
        bundle.extractall(temp)
    jar = next(temp.rglob('epubcheck.jar'))
    java = next((Path(root) / 'java' for root in ('/opt/homebrew/opt/openjdk/bin', '/usr/local/opt/openjdk/bin')
                 if os.access(Path(root) / 'java', os.X_OK)), None)
    if not java:
        home = subprocess.run(['/usr/libexec/java_home', '-F'], capture_output=True, text=True, timeout=5)
        require(home.returncode == 0 and home.stdout.strip(), '설치된 Java를 찾지 못했습니다. 자동으로 설치하지 않습니다.')
        java = Path(home.stdout.strip()) / 'bin/java'
    return [java, '-jar', jar]


def check(path, archive=None):
    exe = next((Path(root)/'epubcheck' for root in ('/opt/homebrew/bin','/usr/local/bin','/usr/bin') if os.access(Path(root)/'epubcheck', os.X_OK)), None)
    if not exe and not archive:
        return False, False, 'EPUBCheck 미설치 · 구조만 검사했습니다. 배포할 수 없습니다.'
    try:
        with tempfile.TemporaryDirectory() as temp:
            report = Path(temp) / 'validation.json'
            command = official_validator(archive, Path(temp)) if archive else [exe]
            env = {'PATH': '/usr/bin:/bin', 'HOME': temp, 'LANG': 'en_US.UTF-8'} if archive else None
            result = subprocess.run([*command, '--json', report, path.resolve()], stdin=subprocess.DEVNULL,
                                    stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=45, cwd=temp, env=env)
            return validation(json.loads(report.read_text(encoding='utf-8')), result.returncode)
    except ProofError as exc:
        return False, False, str(exc)
    except (OSError, subprocess.TimeoutExpired, ValueError, KeyError, TypeError):
        return False, False, 'EPUBCheck 실행 실패·시간 초과 또는 JSON 검사 결과 누락 · 설치와 Java 환경을 확인하세요.'


def inspect(path, expected=None, archive=None):
    require(path.name == 'book.epub' and not path.is_symlink() and path.is_file(), '일반 EPUB 교정쇄를 선택하세요.')
    current = digest(path)
    require(expected is None or expected == current, '교정쇄가 변경되었습니다. 다시 제작하세요.')
    passed, warning, report = check(path, archive)
    require(not path.is_symlink() and digest(path) == current, '검사 도중 EPUB이 변경되었습니다. 다시 제작하세요.')
    return dict(passed=passed, warning=warning, report=report, digest=current)


def main():
    try:
        request = json.load(sys.stdin)
        if sys.argv[1] == '--recheck':
            archive = Path(request['archive']) if request.get('archive') else None
            result = inspect(Path(request['path']), request['digest'], archive)
            print(json.dumps(result, ensure_ascii=False))
            return 0
        files, blocks = compile_book(request['book'], request['cover'], request.get('privateTerms', ()))
        path = Path(sys.argv[1])/'book.epub'
        with zipfile.ZipFile(path, 'x', compression=zipfile.ZIP_DEFLATED) as archive:
            archive.writestr('mimetype', 'application/epub+zip', zipfile.ZIP_STORED)
            archive.writestr('META-INF/container.xml', CONTAINER)
            for name, data in files.items():
                archive.writestr('EPUB/'+name, data)
        print(json.dumps(dict(blocks=blocks, **inspect(path)), ensure_ascii=False))
    except ProofError as exc:
        print(str(exc), file=sys.stderr)
        return 1
    except (OSError, KeyError, IndexError, TypeError, ValueError, ET.ParseError, AttributeError):
        print('원고 형식, 문자, 그림 또는 새 출력 폴더를 확인하세요.', file=sys.stderr)
        return 1
    return 0


if __name__ == '__main__':
    sys.exit(main())
