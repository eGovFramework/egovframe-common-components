"""Project tasks: local inventory and explicitly requested forge operations."""
from contextlib import contextmanager
import fcntl
import hashlib
import itertools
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
from doc_evidence import markdown_lines
from workbench import require

SKIP = {'node_modules', 'vendor', 'build', 'dist', 'target', 'out', 'bin', 'obj', 'pods',
        'deriveddata', 'coverage', 'venv', '__pycache__', 'inbox', '_templates', 'secrets'}
SOURCE = set('swift m mm c cc cpp cxx h hpp cs java kt kts scala groovy gradle go rs py rb php js jsx ts tsx mjs cjs vue svelte dart css scss sql html xml sh zsh bash fish ps1 lua r ex exs erl hs clj fs pl yaml yml toml'.split())
MARKER = re.compile(r'(?:/[/\*]|\#|--|<!--|^\s*\*)\s*@?(TODO|FIXME|HACK)\b', re.I)
BOX = re.compile(r'^\s*(?:>\s*)*(?:(?:[-*+]|\d+[.)])\s+)?\[([ xX])\]\s+(.+)')
STATUSES = ('대기', '진행 중', '보류', '완료')


def row(key, source, title, status, detail='', closed=False, kind='작업'):
    return dict(id=key, kind=kind, source=source, title=title, status=status, detail=detail, closed=closed)


def _stored_rows(items, source):
    return [row(i['id'], source, i['title'], i['status'], closed=i['status']=='완료') for i in items]


_CHANGED = '프로젝트 폴더 또는 작업 목록이 바뀌었습니다. 새로고침 후 다시 수정하세요.'
_MAX_STATE = 4*1024*1024


def state_path(folder):
    # A rename changes the path and ctime, not the directory's birth time.
    info = folder.lstat()
    require(stat.S_ISDIR(info.st_mode) and info.st_ino, _CHANGED)
    identity = [info.st_dev, info.st_ino, getattr(info, 'st_birthtime', None)]
    digest = hashlib.sha256(json.dumps(identity).encode()).hexdigest()
    path = w.STATE.parent/'project-tasks'/('v2-'+digest+'.json')
    require(path.resolve() == path and not path.is_symlink(), '로컬 작업 저장 경로를 확인하세요.')
    return path


def _legacy_path(folder):
    digest = hashlib.sha256(portfolio.path_key(folder).encode()).hexdigest()
    return w.STATE.parent/'project-tasks'/(digest+'.json')


def valid(item):
    return (isinstance(item, dict) and isinstance(item.get('id'), str)
            and re.fullmatch('[0-9a-f]{32}', item['id']) and item.get('status') in STATUSES
            and isinstance(item.get('title'), str) and 0 < len(item['title'].strip()) <= 300
            and not re.search(r'[\x00-\x1f\x7f\x85\u2028\u2029]', item['title']))


def _read_state(path, legacy=False):
    # Even a first-write approval must not be transferable to another folder.
    revision = hashlib.sha256(path.name.encode())
    message = '로컬 작업 기록을 확인하세요. 기존 파일은 변경하지 않았습니다.'
    try:
        with os.fdopen(os.open(path, _READ), 'rb') as stream:
            info = os.fstat(stream.fileno())
            require(_private(info) and info.st_size <= _MAX_STATE, message)
            data = stream.read(info.st_size+1)
    except FileNotFoundError:
        require(not legacy, '이전 경로에 해당하는 작업 기록이 없습니다. 원래 프로젝트의 절대 경로를 확인하세요.')
        return [], revision.hexdigest()
    require(len(data) == info.st_size, message)
    obj = json.loads(data)
    require(isinstance(obj, dict) and obj.get('version') == (1 if legacy else 2)
            and (legacy or obj.get('project') == path.stem) and isinstance(obj.get('items'), list), message)
    items = obj['items']
    require(all(valid(item) for item in items) and len({i['id'] for i in items}) == len(items), message)
    revision.update(data)
    return items, revision.hexdigest()


def load(folder):
    return _read_state(state_path(folder))


@contextmanager
def _lock(path):
    path.parent.mkdir(parents=True, exist_ok=True, mode=0o700)
    with os.fdopen(os.open(path.with_suffix('.lock'), os.O_WRONLY | os.O_CREAT | os.O_NOFOLLOW, 0o600), 'w') as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        yield


def _write_state(folder, path, items):
    text = json.dumps(dict(version=2, project=path.stem, items=items), ensure_ascii=False)
    require(len(text) <= _MAX_STATE//4 or len(text.encode()) <= _MAX_STATE, '로컬 작업 저장 한도를 초과했습니다.')
    require(state_path(folder) == path, _CHANGED)
    runtime.write(path, text)


def save(folder, request):
    require(isinstance(request, dict) and isinstance(request.get('id'), str), '작업 ID를 확인하세요.')
    key = request['id']
    item = dict(id=key or uuid.uuid4().hex, title=request.get('title'), status=request.get('status'))
    require(valid(item), '제목은 1~300자 한 줄, 상태는 대기·진행 중·보류·완료 중 선택하세요.')
    item['title'] = item['title'].strip()
    path = state_path(folder)
    with _lock(path):
        items, revision = _read_state(path)
        require(revision == request.get('revision'), _CHANGED)
        if key:
            old = next((i for i in items if i['id'] == key), None)
            require(old is not None, '저장된 작업을 찾지 못했습니다.')
            old.update(item)
        else:
            require(len(items) < 2000, '프로젝트별 로컬 작업은 최대 2,000개입니다.')
            items.insert(0, item)
        _write_state(folder, path, items)
    return path


def _recovery_snapshot(path, legacy, backup, request):
    current, revision = _read_state(path)
    require(request.get('revision') == revision, _CHANGED)
    # A crash after reserving the old file but before publishing the merge
    # leaves a backup which only this destination can resume.
    source = legacy if legacy.exists() else backup
    old, token = _read_state(source, legacy=True)
    require(len(old)+len(current) <= 2000, '복구 후 프로젝트별 로컬 작업 한도 2,000개를 초과합니다.')
    ids = {i['id'] for i in current}
    require(not any(i['id'] in ids for i in old), '이미 복구했거나 같은 ID의 작업이 있어 복구하지 않았습니다.')
    return current, old, hashlib.sha256((revision+token).encode()).hexdigest()


def recovery(folder, request, approve):
    # v1 only recorded a path hash. The old path may no longer exist, or
    # belong to somebody else; never infer ownership or open that directory.
    require(isinstance(request, dict) and isinstance(request.get('originalPath'), str)
            and Path(request['originalPath']).is_absolute(), '이전 프로젝트의 절대 경로를 입력하세요.')
    path = state_path(folder)
    legacy = _legacy_path(Path(request['originalPath']))
    backup = legacy.with_suffix('.'+path.stem+'.bak')
    require(not legacy.is_symlink() and not backup.is_symlink(), '이전 작업 기록 경로를 확인하세요.')
    if not approve:
        _, old, token = _recovery_snapshot(path, legacy, backup, request)
        rows = _stored_rows(old, '이전 버전')
        return dict(rows=rows, notes=[], revision=token, repo='')

    # Serialize with old clients and other recovery targets before locking the destination.
    with _lock(legacy), _lock(path):
        current, old, token = _recovery_snapshot(path, legacy, backup, request)
        require(request.get('legacyRevision') == token, _CHANGED)
        current.extend(old)
        reserve = legacy.exists()
        if reserve:
            require(not backup.exists() and not backup.is_symlink(), '이미 복구 백업이 있어 덮어쓰지 않았습니다.')
            legacy.rename(backup)
        try:
            _write_state(folder, path, current)
        except (OSError, ValueError, RuntimeError):
            if reserve and not legacy.exists() and not legacy.is_symlink():
                backup.rename(legacy)
            raise
    return path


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


def _matches(text, markdown):
    if markdown and '[' not in text:
        return
    lines = text.splitlines()
    numbered = markdown_lines(lines, keep_code=True) if markdown else enumerate(lines, 1)
    for number, line in numbered:
        if markdown:
            match = BOX.match(line)
            if not match:
                continue
            closed = match[1] != ' '
            source, title = '체크리스트', match[2].strip()
            if not title:
                continue
        else:
            match = MARKER.search(line)
            if not match:
                continue
            closed = False
            source = match[1].upper()
            title = line[match.end():]
            if '<!--' in title:
                title = ' '.join(part.strip() for part in re.split(r'<!--.*?(?:-->|$)', title) if part.strip())
            title = title.strip(' :\t').removesuffix('*/').removesuffix('-->').strip() or source
        # Hash the full match and its neighbours, never cache neighbouring source text.
        context = '\n'.join(lines[max(0, number-2):number+1])
        yield [number, source, title[:300], closed, hashlib.sha256(context.encode()).hexdigest()]


_INDEX_LIMIT = 5*1024*1024
_INDEX_NAME = re.compile(r'[0-9a-f]{64}\.json')
_READ = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK


def _index_dir(create):
    # Pin each component; neither writes nor cleanup may follow a redirected cache.
    fd = os.open(w.HOME, _READ | os.O_DIRECTORY)
    try:
        for part in ('Library', 'Caches', 'MARU WorkBench', 'project-tasks'):
            if create:
                try:
                    os.mkdir(part, 0o700, dir_fd=fd)
                except FileExistsError:
                    pass
            child = os.open(part, _READ | os.O_DIRECTORY, dir_fd=fd)
            os.close(fd)
            fd = child
        info = os.fstat(fd)
        if info.st_uid != os.getuid() or info.st_mode & 0o077:
            raise PermissionError
        return fd
    except OSError:
        os.close(fd)
        raise


def _private(info):
    return (stat.S_ISREG(info.st_mode) and info.st_nlink == 1 and
            info.st_uid == os.getuid() and not info.st_mode & 0o077)


def _prune(fd, purge=False):
    entries = []
    for name in os.listdir(fd):
        temporary = re.fullmatch(r'[0-9a-f]{32}\.tmp', name)
        if not temporary and not _INDEX_NAME.fullmatch(name):
            continue
        info = os.stat(name, dir_fd=fd, follow_symlinks=False)
        if not _private(info):
            continue
        if temporary:  # Exclusive lock: no active publisher owns this leftover.
            os.unlink(name, dir_fd=fd)
        else:
            entries.append((info.st_mtime_ns, name, info.st_size))
    total = 0
    for number, (_, name, size) in enumerate(sorted(entries, reverse=True)):
        if purge or number >= 32 or total + size > 32*1024*1024:
            os.unlink(name, dir_fd=fd)
        else:
            total += size


def _read_index(fd, name):
    try:
        with os.fdopen(os.open(name, _READ, dir_fd=fd), 'rb') as stream:
            info = os.fstat(stream.fileno())
            if not _private(info) or info.st_size > _INDEX_LIMIT:
                return {}
            data = stream.read(_INDEX_LIMIT+1)
        digest, _, payload = data.partition(b'\n')
        if digest == hashlib.sha256(payload).hexdigest().encode():
            return json.loads(payload)
    except (OSError, ValueError, RecursionError):
        pass
    return {}


def _publish(fd, name, records):
    payload = json.dumps(records, ensure_ascii=False, separators=(',', ':')).encode()
    if len(payload)+65 > _INDEX_LIMIT:
        return
    fcntl.flock(fd, fcntl.LOCK_EX)
    try:
        if not _private(os.stat(name, dir_fd=fd, follow_symlinks=False)):
            return
    except FileNotFoundError:
        pass
    temp = uuid.uuid4().hex+'.tmp'
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW
    stream = os.open(temp, flags, 0o600, dir_fd=fd)
    try:
        with os.fdopen(stream, 'wb') as out:
            out.write(hashlib.sha256(payload).hexdigest().encode()+b'\n')
            out.write(payload)
        os.replace(temp, name, src_dir_fd=fd, dst_dir_fd=fd)
    finally:
        try:
            os.unlink(temp, dir_fd=fd)
        except FileNotFoundError:
            pass
    _prune(fd)


def _stamp(info):
    return [info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns, info.st_ctime_ns]


def _parse(file, rel, name, markdown):
    data = file.read(1024*1024+1)
    if len(data) > 1024*1024:
        raise OSError
    if b'\0' in data:
        return None, [], None
    try:
        text = data.decode('utf-8-sig').replace('\r\n','\n')
    except UnicodeDecodeError:
        return None, None, None
    task = None
    if len(rel.parts) == 2 and rel.parts[0] == 'tasks' and name == 'README.md':
        task = task_row(rel.name, text)
    matches = list(itertools.islice(_matches(text, markdown), 2500))
    return task, matches, hashlib.sha256(data).hexdigest() if matches else None


def scan(folder, notes, project):
    try:
        fd = _index_dir(True)
    except OSError:
        return _scan(folder, notes, {}, {})
    try:
        # Bump the key version for changes to parsing or cached record format.
        name = hashlib.sha256(('v6:'+project).encode()).hexdigest()+'.json'
        previous = _read_index(fd, name)
        current = {}
        result = _scan(folder, notes, previous, current)
        if current != previous:
            require(state_path(folder).stem == project, _CHANGED)
            try:
                _publish(fd, name, current)
            except OSError:
                pass  # The index is optional, not the private task store.
        return result
    finally:
        os.close(fd)


def _scan(folder, notes, previous, current):
    rows, tasks = [], {}
    skipped = count = size = visited = 0
    try:
        tasks.update(branch_tasks(folder))
    except (OSError, RuntimeError):
        notes.append('일부 워크트리의 작업 상태를 읽지 못했습니다.')
    def inaccessible(error):
        nonlocal skipped
        skipped += 1
    if not folder.is_dir():
        notes.append('프로젝트 폴더에 접근할 수 없습니다.')
        return []
    for root, dirs, files, directory in os.fwalk(folder, onerror=inaccessible, follow_symlinks=False):
        rel = Path(root).relative_to(folder)
        # Nested checkouts (including worktrees with a .git file) own their own tasks.
        if rel.parts and ('.git' in dirs or '.git' in files):
            dirs.clear()
            continue
        visited += len(files)+len(dirs)
        if visited > 100000 or len(rel.parts) >= 48:
            notes.append('경로 검사 한도에 도달해 일부만 표시합니다.')
            break
        dirs[:] = sorted(d for d in dirs if not d.startswith('.') and d.lower() not in SKIP
                         and not d.lower().endswith(('.app', '.framework', '.xctest'))
                         and not (rel == Path('tasks') and (d == 'archive' or d.startswith('_'))))
        for name in sorted(files):
            if name.startswith('.'):
                continue
            spec = len(rel.parts) == 2 and rel.parts[0] == 'specs' and name == 'tasks.md'
            markdown = spec or name.lower() in ('readme.md', 'todo.md', 'progress.md')
            if not markdown and name.rsplit('.', 1)[-1].lower() not in SOURCE and name not in ('Dockerfile','Makefile'):
                continue
            if count >= 8000 or size >= 48*1024*1024 or len(rows)+len(tasks) >= 2500:
                notes.append('검사 한도 도달 · 최대 8,000개 파일 / 48 MB / 2,500개 항목 중 일부만 표시')
                return list(tasks.values())+rows
            count += 1
            path = rel/name
            key = hashlib.sha256(os.fsencode(path)).hexdigest()
            try:
                info = os.stat(name, dir_fd=directory, follow_symlinks=False)
                if not stat.S_ISREG(info.st_mode):
                    continue
                if info.st_size > 1024*1024:
                    skipped += 1
                    continue
                size += info.st_size
                stamp = _stamp(info)
                cached = previous.get(key)
                if cached and cached[0] == stamp:
                    if not os.access(name, os.R_OK, dir_fd=directory):
                        skipped += 1
                        continue
                    current[key] = cached
                    _, task, matches, revision = cached
                else:
                    with os.fdopen(os.open(name, _READ, dir_fd=directory), 'rb') as file:
                        if _stamp(os.fstat(file.fileno())) != stamp:
                            skipped += 1
                            continue
                        task, matches, revision = _parse(file, rel, name, markdown)
                        if _stamp(os.fstat(file.fileno())) != stamp:
                            skipped += 1
                            continue
                    current[key] = [stamp, task, matches, revision]
            except (OSError, UnicodeError):
                skipped += 1
                continue
            if matches is None:
                skipped += 1
                continue
            if task:
                tasks.setdefault(rel.name, task)
            for number, source, title, closed, context in matches:
                if len(rows)+len(tasks) >= 2500:
                    break
                location = f'{path}:{number}'
                rows.append(row('line:'+location, 'Spec Kit' if spec else source, title,
                                '완료' if closed else '미완료', location, closed, '작업' if spec else 'TODO'))
                rows[-1].update(fileRevision=revision, contextHash=context)
                if len(rows)+len(tasks) >= 2500:
                    notes.append('작업·TODO 2,500개까지 표시')
                    return list(tasks.values())+rows
    if skipped:
        notes.append(f'1 MB 초과·접근 불가·인코딩 문제로 {skipped}개 제외')
    return list(tasks.values())+rows


def local_tasks(folder, expected=None):
    try:
        path = state_path(folder)
    except FileNotFoundError:
        if expected is not None:
            raise
        return dict(rows=[], notes=['프로젝트 폴더에 접근할 수 없습니다.'], revision='', repo='')
    require(expected is None or expected == path, _CHANGED)
    items, revision = _read_state(path)
    rows = _stored_rows(items, 'MARU')
    notes = []
    legacy = _legacy_path(folder)
    if legacy.exists() or legacy.is_symlink():
        notes.append('이 경로의 이전 버전 작업은 자동 연결하지 않았습니다. 작업 및 TODO에서 원래 프로젝트를 확인하고 복구하세요.')
    rows.extend(scan(folder, notes, path.stem))
    repo = origin(folder)
    require(state_path(folder) == path, _CHANGED)
    return dict(rows=rows, notes=notes, revision=revision, repo=repo)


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
    require(portfolio.personal_project(folder), '개인 프로젝트에서만 GitHub를 조회할 수 있습니다.')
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
    if args == ['purge-cache']:
        try:
            fd = _index_dir(False)
        except FileNotFoundError:
            return {}
        try:
            fcntl.flock(fd, fcntl.LOCK_EX)
            _prune(fd, purge=True)
        finally:
            os.close(fd)
        return {}
    require(len(args) in (2, 3), 'project-tasks list 경로 | github 경로 소유자/저장소 | save 경로 --approve | preview-recovery 경로 | recover 경로 --approve | purge-cache')
    action, path, *extra = args
    folder = Path(path)
    group = portfolio.project_group(folder)
    require(group in portfolio.GROUPS and folder.is_dir() and folder.resolve()==folder
            and any(portfolio.path_key(p)==portfolio.path_key(folder) and p.samefile(folder)
                    for _,p in portfolio.candidates([group])), '프로젝트 목록의 폴더를 선택하세요.')
    if action.startswith('forge-'):
        import forge
        require(extra == (['--approve'] if action == 'forge-publish' else []), '게시 승인을 확인하세요.')
        raw = sys.stdin.buffer.read(131073)
        require(len(raw) <= 131072, '요청은 128 KiB 이하로 줄이세요.')
        return forge.command(folder, action, json.loads(raw))
    if action == 'github' and extra:
        return github(folder, extra[0])
    if action == 'preview-recovery' and not extra:
        return recovery(folder, json.loads(sys.stdin.buffer.read(8193)), approve=False)
    if action in ('save', 'recover'):
        require(extra == ['--approve'], '로컬 작업 변경 승인이 필요합니다.')
        request = json.loads(sys.stdin.buffer.read(8193))
        target = recovery(folder, request, approve=True) if action == 'recover' else save(folder, request)
        return local_tasks(folder, expected=target)
    require(action == 'list' and not extra, '작업 명령과 인수를 확인하세요.')
    return local_tasks(folder)


if __name__ == '__main__':
    try:
        print(json.dumps(command(sys.argv[1:]), ensure_ascii=False))
    except (OSError, UnicodeError, KeyError, TypeError, json.JSONDecodeError, RuntimeError):
        sys.exit('작업 데이터 형식·경로·접근 권한을 확인하세요.')
    except ValueError as error:
        sys.exit(str(error))
