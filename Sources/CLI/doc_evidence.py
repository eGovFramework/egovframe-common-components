"""로컬 산출물용 근거. 프로젝트 명령을 실행하거나 외부 참조를 열지 않는다."""
from datetime import datetime,timezone
import json
import os
from pathlib import Path
import re
import stat
import sys
import xml.etree.ElementTree as ET

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ops

KEYS = 'readme install requirements trace architecture programs api tables unit integration security changes operations user handover adr'.split()
SKIP = {'node_modules','vendor','venv','__pycache__','dist','coverage','deriveddata','pods','out','classes','generated'}
LANG = {'java':'Java','kt':'Kotlin','swift':'Swift','py':'Python','js':'JavaScript','ts':'TypeScript',
        'tsx':'TSX','jsx':'JSX','go':'Go','rs':'Rust','rb':'Ruby','cs':'C#','cpp':'C++','c':'C','php':'PHP'}
SENSITIVE = re.compile(r'password|passwd|pwd\b|secret|api[ _-]?key|token|credential|authorization|bearer|private[ _-]?key|cookie|sessionid|비밀번호|암호|비밀키|인증키|gh[pousr]_|github_pat_|sk-|AKIA|AIza|[a-z0-9_+-]{32}|\d{3}[- ]?\d{3,4}[- ]?\d{4}|\d{6}-?\d{7}|://|www\.|@', re.I)
REQ = re.compile(r'\b(?:REQ|SFR|NFR|FUN)-\d{1,6}\b')
ROUTE = re.compile(r'/[\w/{}.-]{0,150}')
METHODS = {'get','post','put','patch','delete','head','options','trace'}
TABLE = re.compile(r'''\s*CREATE\s+TABLE\s+(?:IF\s+NOT\s+EXISTS\s+)?([\w.`"\[\]]+)''',re.I)
COLUMN = re.compile(r'''\s*[`"\[]?(\w+)[`"\]]?\s+([a-zA-Z]\w*(?:\(\d+(?:,\s*\d+)?\))?)''')
INTEGRATION = re.compile(r'(?i:failsafe|integration|(?:^|[./_-])it[./_-])|IT(?:Case)?\.')
MAPPING = re.compile(r'@(Get|Put|Post|Patch|Delete|Request)Mapping\b(?:\s*\(([^)]*)\))?')
MAX_FILE = 1024 * 1024
MAX_TOTAL = 24 * MAX_FILE
MAX_ROWS = 160
DIR_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW


_QUOTE = re.compile(r' {0,3}> ?')
_ITEM = re.compile(r' {0,3}(?:[-+*]|[0-9]{1,9}[.)])(?: {1,4}(?=\S)| )')
_FENCE = re.compile(r' {0,3}(`{3,}|~{3,})')
_BLOCK = re.compile(r' {0,3}(?:#{1,6}(?: |$)|(?:=+|-+) *$|(?:- *){3,}$|(?:\* *){3,}$|(?:_ *){3,}$)')
_HTML_BLOCK = re.compile(r' {0,3}(?:<!--|<pre[ >])', re.I)
_INLINE = re.compile(r'\\[\\`<]|`+|<!--|<(pre|code)(?:\s[^<>]*)?>', re.I)
_CLOSE = {'<!--': re.compile('-->'), 'pre': re.compile(r'</pre\s*>', re.I),
          'code': re.compile(r'</code\s*>', re.I)}
_TICKS = re.compile(r'`+')


def _prefix(text, containers):
    pos = 0
    for depth, width in enumerate(containers):
        if width:
            if text.startswith(' ' * width, pos):
                pos += width
                continue
            if not text[pos:].strip():
                return len(text), len(containers)
        elif quote := _QUOTE.match(text, pos):
            pos = quote.end()
            continue
        return pos, depth
    return pos, len(containers)


def _span_end(lines, i, opening, containers, block):
    # Only paired, equal-length runs form code. Never consume the next block.
    pos = opening.end()
    width = pos - opening.start()
    for n in range(i, (i if block else len(lines)) + 1):
        line = lines[n-1]
        if n != i:
            text = line.expandtabs(4)
            start, depth = _prefix(text, containers)
            if (depth < len(containers) or not text[start:].strip() or _BLOCK.match(text, start)
                    or _QUOTE.match(text, start) or _ITEM.match(text, start) or _FENCE.match(text, start)):
                break
            pos = 0
        for ticks in _TICKS.finditer(line, pos):
            if ticks.end() - ticks.start() == width:
                return n, ticks.end()
    return None


def _prose(lines, i, containers, block, hidden, span):
    line = lines[i-1]
    if not hidden and not span and '`' not in line and '<' not in line:
        return line, None, None
    if span and i < span[0]:
        return '', None, span
    start = span[1] if span else 0
    if hidden:
        closing = hidden.search(line)
        if not closing:
            return '', hidden, None
        start = closing.end()
    visible = []
    pos = start
    while token := _INLINE.search(line, pos):
        pos = token.end()
        marker = line[token.start()]
        if marker == '\\':
            continue
        if marker == '`':
            span = _span_end(lines, i, token, containers, block)
            if not span:
                continue
            visible.append(line[start:token.start()])
            if span[0] != i:
                return ' '.join(visible), None, span
            pos = span[1]
        else:
            visible.append(line[start:token.start()])
            hidden = _CLOSE[(token[1] or token[0]).lower()]
            closing = hidden.search(line, pos)
            if not closing:
                return ' '.join(visible), hidden, None
            pos = closing.end()
        start = pos
    visible.append(line[start:])
    return ' '.join(visible), None, None


def markdown_lines(lines, *, exclude_generated=False):
    """Yield visible prose with original line numbers, excluding code and comments."""
    containers = []  # 0: explicit quote prefix; positive: list item's content indent.
    fence = generated_end = ''
    hidden = span = None
    paragraph = False
    for i, line in enumerate(lines, 1):
        if generated_end:
            if line.strip() == generated_end:
                generated_end = ''
            continue
        text = line.expandtabs(4)
        pos, depth = _prefix(text, containers)
        if depth < len(containers):
            del containers[depth:]
            fence = ''
            hidden = span = None
            paragraph = False

        if fence:
            match = _FENCE.match(text, pos)
            if match and match[1].startswith(fence) and not text[match.end():].strip():
                fence = ''
            continue
        if not hidden and not span:
            while True:
                if quote := _QUOTE.match(text, pos):
                    containers.append(0)
                    pos = quote.end()
                elif item := _ITEM.match(text, pos):
                    containers.append(item.end() - pos)
                    pos = item.end()
                else:
                    break
            if len(containers) != depth:
                paragraph = False
            if not paragraph and text.startswith('    ', pos):
                continue
            match = _FENCE.match(text, pos)
            if match and (match[1][0] == '~' or '`' not in text[match.end():]):
                fence = match[1]
                paragraph = False
                continue
            if exclude_generated and '<!-- maru:' in line:
                marker = re.fullmatch(r'<!-- maru:([\w-]+) -->', line.strip())
                if marker:
                    generated_end = f'<!-- /maru:{marker[1]} -->'
                    paragraph = False
                    continue
        block = _BLOCK.match(text, pos)
        html_block = hidden or _HTML_BLOCK.match(text, pos)
        visible, hidden, span = _prose(lines, i, containers, block, hidden, span)
        # Indented code cannot interrupt a paragraph in the same container.
        paragraph = not hidden and not block and bool(
            visible.strip() if html_block else text[pos:].strip())
        if visible.strip():
            yield i, visible


def label(value):
    # Only short titles, never Markdown links, HTML, code, assignments or command lines.
    if isinstance(value,str) and re.fullmatch(r'[\w가-힣][\w가-힣 .(),/-]{0,95}',value) and not SENSITIVE.search(value):
        return value
    return ''


def stamped_path(rel, supply):
    # ops.stamp() also matches the phone-number filter. Only trust known MARU paths.
    pattern = r'([0-9]{8}-[0-9]{6}-[0-9]{6})'
    match = re.fullmatch(pattern+r'\.summary' if supply else 'docs/adr/'+pattern+r'\.md',rel)
    if not match:
        return False
    try:
        datetime.strptime(match[1],'%Y%m%d-%H%M%S-%f')
    except ValueError:
        return False
    return True


def files(folder, supply=False):
    """Bound entries as well as bytes; keep all descendant opens relative to pinned directories."""
    remaining = 1000 if supply else 12000
    budget = 512*1024 if supply else MAX_TOTAL

    def visit(fd, prefix, depth):
        nonlocal remaining, budget
        names = []
        with os.scandir(fd) as entries:
            for entry in entries:
                if not remaining:
                    break
                remaining -= 1
                names.append(entry.name)
        dirs = []
        for name in sorted(names,reverse=supply):
            rel = prefix + name
            if len(rel)>220 or not re.fullmatch(r'[\w .()/+-]+',rel):
                continue
            if SENSITIVE.search(rel) and not stamped_path(rel,supply):
                continue
            if name.startswith('.') and rel not in ('.github','.git','.pytest-report.json','.report.json'):
                continue
            if rel.startswith('.git/') and rel not in ('.git/HEAD','.git/logs','.git/logs/HEAD','.git/refs','.git/refs/heads','.git/refs/tags','.git/packed-refs') and not rel.startswith(('.git/refs/heads/','.git/refs/tags/')):
                continue
            try:
                info = os.stat(name,dir_fd=fd,follow_symlinks=False)
                if stat.S_ISDIR(info.st_mode):
                    if not supply and depth<14 and name.lower() not in SKIP:
                        dirs.append(name)
                    continue
                if not stat.S_ISREG(info.st_mode) or info.st_nlink!=1:
                    continue
                lower = name.lower()
                ext = lower.rpartition('.')[2]
                if supply:
                    if ext!='summary' or info.st_size>4096:
                        continue
                elif rel.startswith('.git/'):
                    pass
                elif ext not in LANG and ext not in ('md','sql','ddl','xml','json','yaml','yml','gradle','kts') and lower not in ('readme','dockerfile','requirements.txt'):
                    continue
                elif ext=='json' and not re.search(r'openapi|swagger|issues|trivy|gitleaks|pytest|report|^api\.',lower):
                    continue
                tail = rel=='.git/logs/HEAD'
                if info.st_size>MAX_FILE and not tail or min(info.st_size,MAX_FILE)>budget:
                    yield None,None
                    continue
                raw = os.open(name,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK,dir_fd=fd)
                with os.fdopen(raw,'rb') as stream:
                    current = os.fstat(raw)
                    if not stat.S_ISREG(current.st_mode) or current.st_nlink!=1 or current.st_ino!=info.st_ino:
                        continue
                    if tail and current.st_size>MAX_FILE:
                        stream.seek(-MAX_FILE,os.SEEK_END)
                    data = stream.read(min(info.st_size,MAX_FILE)+1)
                budget -= len(data)
                if len(data)<=min(MAX_FILE,info.st_size) and b'\0' not in data:
                    yield rel,data.decode('utf-8-sig')
            except (OSError,UnicodeError):
                continue
        for name in dirs:
            if not remaining or budget<=0:
                break
            try:
                child = os.open(name,DIR_FLAGS,dir_fd=fd)
                try:
                    yield from visit(child,prefix+name+'/',depth+1)
                finally:
                    os.close(child)
            except OSError:
                continue

    try:
        root = os.open(folder,DIR_FLAGS)
        try:
            yield from visit(root,'',0)
            if not remaining or budget<=0:
                yield None,None
        finally:
            os.close(root)
    except OSError:
        return


def yaml_keys(lines):
    # Only block mapping keys; do not evaluate YAML tags, aliases, or scalar values.
    stack = []
    for i,line in enumerate(lines,1):
        if not line.strip() or line.lstrip().startswith('#'):
            continue
        indent = len(line)-len(line.lstrip())
        while stack and stack[-1][0]>=indent:
            stack.pop()
        match = re.match(r''' *["']?([\w./{}-]+)["']?\s*:(.*)''',line)
        if match:
            key,value = match.groups()
            yield i,[k for _,k in stack]+[key]
            if not value.strip().split('#',1)[0]:
                stack.append((indent,key))


def counts(data, names):
    values = [data.get(k,0) for k in names]
    if all(type(v) is int and 0<=v<=10**9 for v in values):
        return ' · '.join(f'{k} {v}' for k,v in zip(names,values))
    return ''


def collect(folder: Path) -> dict[str,list[str]]:
    result = {key:[] for key in KEYS}
    limited = set()
    refs = {}
    head = ''

    def add(keys, text, ref):
        if SENSITIVE.search(text) or len(text)>300 or not text.isprintable():
            return
        for key in keys.split():
            if len(result[key])<MAX_ROWS:
                result[key].append(f'{text} · {ref}')
            else:
                limited.add(key)

    def requirement(number,title,ref,role):
        if number not in refs and len(refs)>=MAX_ROWS:
            limited.add('trace')
            return
        items = refs.setdefault(number,{})
        if role not in items:
            items[role] = ref
            if role=='정의':
                add('requirements',f'{number} {title}'.strip(),ref)

    def endpoint(method,path,ref,kind):
        if method.lower() in METHODS|{'request'} and ROUTE.fullmatch(path) and '//' not in path:
            add('api',f'{method.upper()} {path} · {kind}',ref)

    def service(name,ref):
        if re.fullmatch(r'[\w.-]{1,80}',name):
            add('architecture operations',f'Docker Compose 서비스 {name}',ref)

    def json_report(obj,rel,kind):
        low = rel.lower()
        if isinstance(obj,dict):
            paths = obj.get('paths')
            if isinstance(paths,dict):
                for path,methods in paths.items():
                    if isinstance(methods,dict):
                        for method in methods:
                            endpoint(method,path,rel,'Swagger' if 'swagger' in obj else 'OpenAPI')
            summary = obj.get('summary')
            if isinstance(summary,dict) and 'total' in summary and ('pytest' in low or 'tests' in obj):
                text = counts(summary,['total','passed','failed','error','skipped','xfailed','xpassed'])
                if text:
                    add(kind,'pytest · '+text,rel)
            if 'trivy' in low or 'SchemaVersion' in obj:
                records = obj.get('Results')
                if isinstance(records,list) and all(isinstance(r,dict) and isinstance(r.get('Vulnerabilities',[]),list) for r in records):
                    vulnerabilities = [v for r in records for v in r.get('Vulnerabilities',[])]
                    if all(isinstance(v,dict) for v in vulnerabilities):
                        high = sum(v.get('Severity') in ('HIGH','CRITICAL') for v in vulnerabilities)
                        add('security',f'Trivy 취약점 {len(vulnerabilities)}건 · HIGH 이상 {high}건',rel)
            obj = obj.get('issues',obj.get('items'))
        if not isinstance(obj,list):
            return
        if 'gitleaks' in low and all(isinstance(item,dict) and 'RuleID' in item for item in obj):
            add('security',f'Gitleaks 탐지 {len(obj)}건',rel)
        if 'issues' in low:
            for idx,item in enumerate(obj):
                if not isinstance(item,dict) or 'pull_request' in item:
                    continue
                number = item.get('number')
                state = str(item.get('state','')).lower()
                if type(number) is int and 0<number<10**9 and state in ('open','closed'):
                    title = label(item.get('title'))
                    ref = f'{rel} · 항목 {idx+1}'
                    requirement(f'GitHub Issue #{number}',f'{state} {title}',ref,'정의')
                    for req in REQ.findall(title):
                        requirement(req,title,ref,'정의')

    def xml_report(text,rel,kind):
        if '<!DOCTYPE' in text or '<!ENTITY' in text:
            return
        root = ET.fromstring(text)
        if root.tag.split('}')[-1]=='project' and rel.lower().endswith('pom.xml'):
            add('install architecture','Maven 빌드 정의',rel)
            for dep in root.iterfind('.//{*}dependency'):
                parts = [dep.findtext('{*}'+key,'').strip() for key in ('groupId','artifactId','version')]
                if parts[0] and parts[1] and all(re.fullmatch(r'[\w.${}-]*',p) for p in parts):
                    add('architecture install','Maven '+':'.join(parts).rstrip(':'),rel)
        elif root.tag in ('testsuite','testsuites'):
            suites = [root] if root.tag=='testsuite' or 'tests' in root.attrib else root.findall('testsuite')
            for i,suite in enumerate(suites,1):
                keys = ['tests','failures','errors','skipped']
                if not all(re.fullmatch('[0-9]{1,9}',suite.get(k,'0')) for k in keys) or 'tests' not in suite.attrib:
                    continue
                details = counts({k:int(suite.get(k)) for k in keys if k in suite.attrib},[k for k in keys if k in suite.attrib])
                tool = 'pytest' if suite.get('name')=='pytest' else 'JUnit'
                add(kind,f'{tool} · {details}',f'{rel} · suite {i}')

    for rel,text in files(folder):
        if rel is None:
            limited.update(KEYS)
            continue
        low = rel.lower()
        name = low.rsplit('/',1)[-1]
        ext = name.rsplit('.',1)[-1]
        kind = 'integration' if INTEGRATION.search(rel) else 'unit'
        if rel.startswith('.git/'):
            if rel=='.git/HEAD':
                head = text.strip()
                if re.fullmatch('ref: refs/heads/[\\w./-]{1,100}',head):
                    add('changes handover','Git 브랜치 '+head[16:],rel)
                elif re.fullmatch('[a-f0-9]{40,64}',head):
                    add('changes handover','Git HEAD '+head[:12],rel)
            elif rel=='.git/logs/HEAD':
                for line in reversed(text.splitlines()[-30:]):
                    m = re.match(r'^[a-f0-9]{40,64} ([a-f0-9]{40,64}) .*? (\d{9,11}) [+-]\d{4}\t(commit|merge|rebase|pull|cherry-pick)\b',line)
                    if m:
                        day = datetime.fromtimestamp(int(m[2]),timezone.utc).date()
                        add('changes',f'Git {day} UTC · {m[3]} {m[1][:12]}',rel)
            elif rel=='.git/packed-refs':
                for i,line in enumerate(text.splitlines(),1):
                    m = re.fullmatch(r'([a-f0-9]{40,64}) refs/tags/([\w./-]+)',line)
                    if m:
                        add('changes',f'Git 태그 {m[2]} · {m[1][:12]}',f'{rel}:{i}')
            elif re.fullmatch('[a-f0-9]{40,64}',text.strip()):
                if rel.startswith('.git/refs/tags/'):
                    add('changes',f'Git 태그 {rel[15:]} · {text[:12]}',rel)
                elif head=='ref: '+rel[5:]:
                    add('changes handover','Git HEAD '+text[:12],rel)
            continue
        if low=='docs/adr/index.md':
            continue
        if ext in ('json','xml'):
            try:
                if ext=='json':
                    json_report(json.loads(text),rel,kind)
                else:
                    xml_report(text,rel,kind)
            except (ValueError,ET.ParseError,RecursionError):
                pass
            continue
        lines = text.splitlines()
        if ext in ('yaml','yml'):
            for i,keys in yaml_keys(lines):
                if len(keys)==3 and keys[0]=='paths':
                    endpoint(keys[2],keys[1],f'{rel}:{i}','Swagger' if 'swagger' in low else 'OpenAPI')
                if len(keys)==2 and keys[0]=='services' and 'compose' in name:
                    service(keys[1],f'{rel}:{i}')
            continue
        if name=='dockerfile':
            add('install operations architecture','Docker 이미지 빌드 정의',rel)
            continue
        if name=='requirements.txt':
            add('install','Python 의존성 목록',rel)
            continue
        if name in ('build.gradle','build.gradle.kts'):
            add('install architecture','Gradle 빌드 정의',rel)
        source = ext in LANG
        test = bool(re.search(r'(?:^|/)(?:tests?|integrationtest)/|(?:^|/)test_|_test\.|(?:Test|Tests|IT)\.',rel))
        if source:
            add('programs',LANG[ext]+(' 시험 코드' if test else ' 소스'),rel)
        doc = ext=='md' or name=='readme'
        adr = bool(re.search(r'(?:^|/)adr(?:/|-|\.)',low))
        guide = name in ('readme','readme.md','agents.md')
        if guide:
            add('readme install user handover' if name!='agents.md' else 'readme install handover','개발 지침' if name=='agents.md' else '프로젝트 안내',rel)
        if adr:
            add('adr changes handover','기술 결정 기록',rel)
        prefix = ''
        in_class = False
        table = ''
        pending = ''
        for i,line in (markdown_lines(lines, exclude_generated=True) if doc else enumerate(lines,1)):
            if len(line)>1024 or not line.strip():
                continue
            ref = f'{rel}:{i}'
            if doc or source:
                for req in REQ.findall(line):
                    title = label(line.partition(req)[2].strip(' :-')) if doc else ''
                    requirement(req,title,ref,'정의' if doc else '시험' if test else '소스')
            if doc:
                m = re.match(r'^#{1,6}\s+(.+)',line)
                title = label(m[1].strip()) if m else ''
                if title:
                    if guide:
                        add('readme handover',title,ref)
                    if adr:
                        add('adr',title,ref)
                    for key,pattern in [('install','설치|실행|install|setup|build|getting started'),('user','사용|이용|usage|user guide'),('operations','운영|복구|배포|백업|deploy|operation|backup'),('architecture','구성|아키텍처|architecture'),('changes','변경|changelog'),('handover','인수인계|handover')]:
                        if re.search(pattern,title,re.I):
                            add(key,title,ref)
                continue
            if ext in ('java','kt'):
                if line.lstrip().startswith(('//','/*','*')):
                    continue
                if pending:
                    line = pending+' '+line.strip()
                    pending = ''
                    if len(line)>1024:
                        continue
                if 'Mapping(' in line and ')' not in line:
                    pending = line
                    continue
                component = re.search(r'@(RestController|Controller|Service|Repository|SpringBootApplication)\b',line)
                if component:
                    add('architecture','Spring '+component[1],ref)
                for m in MAPPING.finditer(line):
                    args = m[2] or ''
                    route = re.search(r'(?:^|,)\s*(?:(?:path|value)\s*=\s*)?"([\w/{}.-]*)"',args)
                    if not route and ('"' in args or 'path' in args or 'value' in args):
                        continue
                    path = '/'+route[1].lstrip('/') if route else ''
                    method = re.search(r'RequestMethod\.(\w+)',args)
                    if m[1]=='Request' and not in_class and not method:
                        prefix = path.rstrip('/')
                    else:
                        endpoint(method[1] if method else m[1],prefix+path,ref,'Spring')
                if re.search(r'\b(?:class|interface|object)\s+\w+',line):
                    in_class = True
            if ext in ('sql','ddl'):
                m = TABLE.match(line)
                if m:
                    table = re.sub(r'[`"\[\]]','',m[1])
                    add('tables','TABLE '+table,ref)
                    line = line[m.end():]
                if table:
                    # Only emit identifiers and types, never defaults, comments or data values.
                    column = COLUMN.match(line.lstrip(' (\t'))
                    if column and column[1].upper() not in ('CONSTRAINT','PRIMARY','UNIQUE','FOREIGN','CHECK','KEY','INDEX'):
                        add('tables',f'{table}.{column[1]} · {column[2]}',ref)
                    if ';' in line or line.lstrip().startswith(')'):
                        table = ''
            if name in ('build.gradle','build.gradle.kts'):
                dep = re.match(r'''\s*(implementation|api|compileOnly|runtimeOnly|testImplementation|classpath)\s*\(?\s*['"]([\w.-]+:[\w.-]+(?::[\w.+${}-]+)?)['"]''',line)
                if dep:
                    add('architecture install',f'Gradle {dep[1]} {dep[2]}',ref)

    for req,items in refs.items():
        result['trace'].append(req+' · '+' · '.join(role+' '+items.get(role,'근거 미확인') for role in ('정의','소스','시험')))
    project = ops.digest(str(folder))[:12]
    for rel,text in files(ops.ROOT/'supply',supply=True):
        if not rel:
            limited.add('security')
            continue
        try:
            row = json.loads(text)
        except (ValueError,RecursionError):
            continue
        if not isinstance(row,dict) or row.get('project')!=project or row.get('tool') not in ('trivy','gitleaks'):
            continue
        if type(row.get('count')) is int and 0<=row['count']<10**9 and re.fullmatch(r'\d{4}-\d{2}-\d{2}',str(row.get('date'))):
            warning = ' · 경고 있음' if row.get('warning') else ''
            add('security',f"{row['date']} {row['tool']} 탐지 {row['count']}건{warning}",'MARU supply/'+rel)
    for key,rows in result.items():
        if not rows:
            rows.append('근거 미확인')
        if key in limited:
            rows.append('수집 한도 초과 · 일부 근거 미확인')
    return result
