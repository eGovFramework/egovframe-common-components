"""Project tasks: bounded local reads, approved private edits and opt-in GitHub queries."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import stat
import sys
import uuid

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import network
import portfolio
import runtime
import workbench as w
from workbench import require

SKIP = {'node_modules', 'vendor', 'build', 'dist', 'target', 'out', 'bin', 'obj', 'pods',
        'deriveddata', 'coverage', 'venv', '__pycache__', 'inbox', '_templates', 'secrets'}
SOURCE = set('swift m mm c cc cpp cxx h hpp cs java kt kts scala groovy gradle go rs py rb php js jsx ts tsx mjs cjs vue svelte dart css scss sql html xml sh zsh bash fish ps1 lua r ex exs erl hs clj fs pl yaml yml toml'.split())
MARKER = re.compile(r'(?:/[/\*]|\#|--|<!--|^\s*\*)\s*@?(TODO|FIXME|HACK)\b', re.I)
BOX = re.compile(r'^\s*(?:>\s*)*(?:(?:[-*+]|\d+[.)])\s+)?\[([ xX])\]\s+(.+)')
FENCE = re.compile(r'^\s*(`{3,}|~{3,})')
STATUSES = ('대기', '진행 중', '보류', '완료')


def row(key, source, title, status, detail='', closed=False, kind='작업'):
    return dict(id=key, kind=kind, source=source, title=title, status=status, detail=detail, closed=closed)


def state_path(folder):
    digest = hashlib.sha256(portfolio.path_key(folder).encode()).hexdigest()
    path = w.STATE.parent/'project-tasks'/(digest+'.json')
    require(path.resolve() == path and not path.is_symlink(), '로컬 작업 저장 경로를 확인하세요.')
    return path


def valid(item):
    return (isinstance(item, dict) and isinstance(item.get('id'), str)
            and re.fullmatch('[0-9a-f]{32}', item['id']) and item.get('status') in STATUSES
            and isinstance(item.get('title'), str) and 0 < len(item['title'].strip()) <= 300
            and not re.search(r'[\x00-\x1f\x7f]', item['title']))


def load(folder):
    path = state_path(folder)
    if not path.exists():
        return [], 'new'
    message = '로컬 작업 기록을 확인하세요. 기존 파일은 변경하지 않았습니다.'
    require(path.is_file() and path.stat().st_size <= 4*1024*1024, message)
    data = path.read_bytes()
    obj = json.loads(data)
    require(isinstance(obj, dict) and obj.get('version') == 1 and isinstance(obj.get('items'), list), message)
    items = obj['items']
    require(all(valid(item) for item in items) and len({i['id'] for i in items}) == len(items), message)
    return items, hashlib.sha256(data).hexdigest()


def save(folder, request):
    require(isinstance(request, dict) and isinstance(request.get('id'), str), '작업 ID를 확인하세요.')
    key = request['id']
    item = dict(id=key or uuid.uuid4().hex, title=request.get('title'), status=request.get('status'))
    require(valid(item), '제목은 1~300자 한 줄, 상태는 대기·진행 중·보류·완료 중 선택하세요.')
    item['title'] = item['title'].strip()
    path = state_path(folder)
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    with os.fdopen(os.open(path.with_suffix('.lock'), os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW, 0o600), 'w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        items, revision = load(folder)
        require(revision == request.get('revision'), '작업 목록이 바뀌었습니다. 새로고침 후 다시 수정하세요.')
        if key:
            old = next((i for i in items if i['id'] == key), None)
            require(old is not None, '저장된 작업을 찾지 못했습니다.')
            old.update(item)
        else:
            require(len(items) < 2000, '프로젝트별 로컬 작업은 최대 2,000개입니다.')
            items.insert(0, item)
        runtime.write(path, json.dumps(dict(version=1, items=items), ensure_ascii=False))


def origin(folder):
    git = folder/'.git'
    if git.is_symlink() or not git.is_dir():
        return ''
    section = False
    for line in runtime.read(git/'config').splitlines():
        line = line.strip()
        if line.startswith('['):
            section = bool(re.fullmatch(r'\[remote\s+"origin"\]', line, re.I))
        elif section:
            m = re.fullmatch(r'url\s*=\s*(?:https://github\.com/|git@github\.com:|ssh://git@github\.com/)([a-z0-9-]{1,39}/[a-z0-9_.-]{1,100}?)(?:\.git)?/?', line, re.I)
            if m and m[1].split('/')[1] not in ('.', '..'):
                return m[1]
    return ''


def task_row(name, text, branch=''):
    head = re.match(r'---\n(.*?)\n---(?:\n|$)', text, re.S)
    meta = {}
    if head:
        for line in head[1].splitlines():
            key, _, value = line.partition(':')
            meta[key.strip()] = value.split('#', 1)[0].strip().strip('"\'')[:300]
    status = meta.get('status', 'active')
    detail = ' · '.join(x for x in (name, meta.get('type', 'basic'), meta.get('updated'), branch) if x)
    return row('task:'+name, 'agent-workbench', meta.get('title') or name, status, detail, status in ('done', 'dropped'))


def branch_tasks(folder):
    # Only follow a sibling checkout with a matching gitfile backlink. Never run scripts/task.
    root = folder/'.git/worktrees'
    if not root.is_dir() or root.resolve() != root or not (folder/'tasks/_templates').is_dir():
        return
    for entry in sorted(root.iterdir()):
        if entry.is_symlink() or not entry.is_dir():
            continue
        head = runtime.read(entry/'HEAD').strip()
        if not head.startswith('ref: refs/heads/'):
            continue
        branch = head[16:]
        gitfile = Path(runtime.read(entry/'gitdir').strip())
        tree = gitfile.parent
        if (gitfile.name != '.git' or tree.parent != folder.parent or tree == folder
                or tree.name.startswith('.') or tree.resolve() != tree):
            continue
        link = runtime.read(gitfile).strip()
        if not link.startswith('gitdir: ') or (tree/link[8:]).resolve() != entry:
            continue
        tasks = tree/'tasks'
        if not tasks.is_dir() or tasks.is_symlink():
            continue
        for path in tasks.iterdir():
            if path.name[11:] != branch or path.is_symlink() or not path.is_dir():
                continue
            readme = path/'README.md'
            if readme.is_file() and not readme.is_symlink():
                text = runtime.read(readme)
                if text:
                    yield path.name, task_row(path.name, text, branch)


def annotations(path, text, markdown):
    fence = ''
    for number, line in enumerate(text.splitlines(), 1):
        if markdown:
            delim = FENCE.match(line)
            if delim:
                if not fence:
                    fence = delim[1]
                elif delim[1].startswith(fence) and not line[delim.end():].strip():
                    fence = ''
                continue
            if fence:
                continue
            match = BOX.match(line)
            if not match:
                continue
            closed = match[1] != ' '
            source, title = '체크리스트', match[2].strip()
        else:
            match = MARKER.search(line)
            if not match:
                continue
            closed = False
            source = match[1].upper()
            title = line[match.end():].strip(' :\t').removesuffix('*/').removesuffix('-->').strip() or source
        location = f'{path}:{number}'
        yield row('line:'+location, source, title[:300], '완료' if closed else '미완료', location, closed, 'TODO')


def scan(folder, notes):
    rows, tasks = [], {}
    skipped = count = size = visited = 0
    try:
        tasks.update(branch_tasks(folder))
    except (OSError, RuntimeError):
        notes.append('일부 워크트리의 작업 상태를 읽지 못했습니다.')
    def inaccessible(error):
        nonlocal skipped
        skipped += 1
    for root, dirs, files in os.walk(folder, onerror=inaccessible):
        rel = Path(root).relative_to(folder)
        visited += len(files)+len(dirs)
        if visited > 100000 or len(rel.parts) >= 48:
            notes.append('경로 검사 한도에 도달해 일부만 표시합니다.')
            break
        dirs[:] = sorted(d for d in dirs if not d.startswith('.') and d.lower() not in SKIP
                         and not (rel == Path('tasks') and (d == 'archive' or d.startswith('_'))))
        for name in sorted(files):
            if name.startswith('.'):
                continue
            markdown = name.lower() in ('readme.md', 'todo.md', 'progress.md')
            if not markdown and name.rsplit('.', 1)[-1].lower() not in SOURCE and name not in ('Dockerfile','Makefile'):
                continue
            if count >= 8000 or size >= 48*1024*1024 or len(rows)+len(tasks) >= 2500:
                notes.append('검사 한도 도달 · 최대 8,000개 파일 / 48 MB / 2,500개 항목 중 일부만 표시')
                return list(tasks.values())+rows
            count += 1
            path = Path(root)/name
            try:
                info = path.lstat()
                if not stat.S_ISREG(info.st_mode):
                    continue
                if info.st_size > 1024*1024:
                    skipped += 1
                    continue
                with os.fdopen(os.open(path, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK), 'rb') as file:
                    data = file.read(1024*1024+1)
                size += len(data)
                if b'\0' in data:
                    continue
                text = data.decode('utf-8-sig').replace('\r\n','\n')
            except (OSError, UnicodeError):
                skipped += 1
                continue
            if len(rel.parts) == 2 and rel.parts[0] == 'tasks' and name == 'README.md':
                if rel.name not in tasks:
                    tasks[rel.name] = task_row(rel.name, text)
            for item in annotations(rel/name, text, markdown):
                rows.append(item)
                if len(rows)+len(tasks) >= 2500:
                    notes.append('작업·TODO 2,500개까지 표시')
                    return list(tasks.values())+rows
    if skipped:
        notes.append(f'1 MB 초과·접근 불가·인코딩 문제로 {skipped}개 제외')
    return list(tasks.values())+rows


def local_tasks(folder):
    items, revision = load(folder)
    rows = [row(i['id'], 'MARU', i['title'], i['status'], closed=i['status']=='완료') for i in items]
    notes = []
    rows.extend(scan(folder, notes))
    return dict(rows=rows, notes=notes, revision=revision, repo=origin(folder))


QUERY = '''query($owner:String!, $name:String!) {
  repository(owner:$owner,name:$name) {
    issues(first:50,orderBy:{field:UPDATED_AT,direction:DESC}) { totalCount nodes { number title state } }
    pullRequests(first:50,orderBy:{field:UPDATED_AT,direction:DESC}) { totalCount nodes {
      number title state isDraft reviewDecision mergeable mergeStateStatus
      commits(last:1) { nodes { commit { statusCheckRollup { state } } } }
    } }
  }
}'''


def github(folder, slug):
    require(portfolio.project_group(folder) == 'personal', '개인 프로젝트에서만 GitHub를 조회할 수 있습니다.')
    require(slug and origin(folder) == slug, 'GitHub origin이 변경되었습니다. 다시 불러오세요.')
    key, policy = network.read_profile()
    require(key == 'personal' and policy['github'], '네트워크 프로필에서 GitHub 조회를 허용하지 않습니다.')
    owner, name = slug.split('/')
    rc, output, _ = network.run('gh', 'api', '--hostname', 'github.com', 'graphql', '-f', 'query='+QUERY,
                                '-f', 'owner='+owner, '-f', 'name='+name, timeout=18)
    failure = 'GitHub 조회 실패 · gh 설치, 로그인, 저장소 및 CI 읽기 권한을 확인하세요.'
    require(rc == 0, failure)
    data = json.loads(output)
    require(not data.get('errors') and data.get('data', {}).get('repository'), failure)
    repo = data['data']['repository']
    rows, notes = [], []
    for field, source in [('issues','Issue'), ('pullRequests','PR')]:
        group = repo[field]
        notes.append(f'{source} {group["totalCount"]}건 중 최근 변경 {len(group["nodes"])}건')
        for node in group['nodes']:
            detail = slug
            if source == 'PR':
                commits = node['commits']['nodes']
                rollup = commits[-1]['commit']['statusCheckRollup'] if commits else None
                ci = rollup['state'] if rollup else '기록 없음'
                review = node['reviewDecision'] or '판정 없음'
                merge = node['state'] if node['state'] != 'OPEN' else node['mergeable']+' / '+node['mergeStateStatus']
                detail += (' · 초안' if node['isDraft'] else '')+f' · 검토 {review} · 병합 {merge} · CI {ci}'
            number = str(node['number'])
            rows.append(row(source+number, source, '#'+number+' '+node['title'], node['state'], detail, node['state']!='OPEN'))
    return dict(rows=rows, notes=notes, repo=slug, revision='')


def command(args):
    require(len(args) in (2, 3), 'project-tasks list 경로 | github 경로 소유자/저장소 | save 경로 --approve')
    action, path, *extra = args
    folder = Path(path)
    group = portfolio.project_group(folder)
    require(group in portfolio.GROUPS and folder.is_dir() and folder.resolve()==folder
            and any(portfolio.path_key(p)==portfolio.path_key(folder) and p.samefile(folder)
                    for _,p in portfolio.candidates([group])), '프로젝트 목록의 폴더를 선택하세요.')
    if action == 'github' and extra:
        return github(folder, extra[0])
    if action == 'save':
        require(extra == ['--approve'], '로컬 작업 변경 승인이 필요합니다.')
        save(folder, json.loads(sys.stdin.buffer.read(8193)))
    else:
        require(action == 'list' and not extra, '작업 명령과 인수를 확인하세요.')
    return local_tasks(folder)


if __name__ == '__main__':
    try:
        print(json.dumps(command(sys.argv[1:]), ensure_ascii=False))
    except (OSError, UnicodeError, KeyError, TypeError, json.JSONDecodeError, RuntimeError):
        sys.exit('작업 데이터 형식·경로·접근 권한을 확인하세요.')
    except ValueError as error:
        sys.exit(str(error))
