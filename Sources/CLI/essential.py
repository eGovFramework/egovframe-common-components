"""Shared resolver and reviewed recovery for MARU's three GitHub repositories."""
import hashlib
import json
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile

HOME = Path.home()
ROOT = HOME / 'Library/Application Support/MARU WorkBench'
DEFAULT = HOME / 'Developer/personal'
OWNER = 'leejongyoung'
ROLES = {'chezmoi-dotfiles': ('chezmoi-dotfiles',),
         'agents-workbench': ('agent-workbench', 'agents-workbench'),
         'maru-workbench': ('maru-workbench',)}
HTTPS = 'https://github.com/'
SSH = 'git@github.com:'
SYNC = ('fetch', 'pull', 'push')


def require(ok, message):
    if not ok:
        raise ValueError(message)


def run(*args, optional=False, network=False):
    env = {k: v for k, v in os.environ.items() if not k.startswith('GIT_')}
    env.update(GIT_OPTIONAL_LOCKS='0', GIT_TERMINAL_PROMPT='0', GH_PROMPT_DISABLED='1',
               GH_HOST='github.com', GIT_SSH_COMMAND='/usr/bin/ssh -oBatchMode=yes -oStrictHostKeyChecking=yes -oPermitLocalCommand=no',
               GIT_CONFIG_GLOBAL='/dev/null', GIT_CONFIG_NOSYSTEM='1')
    try:
        result = subprocess.run(args, cwd=HOME, env=env, stdin=subprocess.DEVNULL,
                                capture_output=True, text=True, errors='replace', timeout=120 if network else 10)
    except (OSError, subprocess.TimeoutExpired):
        if optional:
            return ''
        raise ValueError('도구 설치 및 연결 상태를 확인하세요.') from None
    if result.returncode and not optional:
        raise ValueError('Git 인증·권한·네트워크와 브랜치를 확인하세요.' if network else 'Git 저장소 상태를 확인하세요.')
    return '' if result.returncode else result.stdout.rstrip('\n')


def git(path, *args, **options):
    return run('/usr/bin/git', '-C', path, '-c', 'core.hooksPath=/dev/null', '-c', 'core.fsmonitor=false',
               '-c', 'core.quotePath=false', '-c', 'credential.helper=', '-c', 'credential.helper=!gh auth git-credential',
               '-c', 'submodule.recurse=false', '-c', 'protocol.allow=never', '-c', 'protocol.https.allow=always',
               '-c', 'protocol.ssh.allow=always', *args, **options)


def safe(value):
    path = Path(value)
    require(path.is_absolute() and '..' not in path.parts and str(value).isprintable(), '절대 경로를 확인하세요.')
    # macOS exposes temporary HOME directories via /var -> /private/var.
    anchor = Path('/')
    if path.is_relative_to(HOME):
        anchor = HOME
    elif sys.platform == 'darwin' and path.parts[1:2] in (('var',), ('tmp',)):
        anchor = Path('/', path.parts[1])
    require(path.resolve() == anchor.resolve() / path.relative_to(anchor), '심볼릭 링크 경로는 사용할 수 없습니다.')
    return path


def file_for(name):
    cfg = safe(ROOT / (name + '.path'))
    if name == 'agents-workbench' and not cfg.exists():
        previous = safe(ROOT / 'agent-workbench.path')
        if previous.exists():
            return previous
    return cfg


def saved(name):
    cfg = file_for(name)
    if not cfg.exists():
        return ''
    require(cfg.is_file(), '연결 설정 파일을 확인하세요.')
    value = cfg.read_text().removesuffix('\n')
    require(value and Path(value).is_absolute() and value.isprintable() and '..' not in Path(value).parts,
            '저장된 경로를 확인하세요.')
    return value


def save(name, path):
    cfg = file_for(name)
    if path is None:
        cfg.unlink(missing_ok=True)
        return
    ROOT.mkdir(parents=True, exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=ROOT, delete=False, mode='w') as tmp:
        tmp.write(str(path) + '\n')
    Path(tmp.name).replace(cfg)


def location(name):
    config = saved('base')
    base = Path(config) if config else DEFAULT
    default = base / ROLES[name][0]
    if name == 'chezmoi-dotfiles' and not config:
        default = HOME / '.local/share/chezmoi'
    return saved(name), default


def check_root(path):
    safe(path)
    marker = path / '.git'
    require(marker.exists() and not marker.is_symlink(), 'Git 저장소 루트를 선택하세요.')
    if marker.is_dir():
        safe(marker / 'config')
    top = git(path, 'rev-parse', '--show-toplevel')
    require(path.samefile(top), 'Git 저장소 루트를 선택하세요.')
    gitdir = safe(git(path, 'rev-parse', '--absolute-git-dir'))
    safe(gitdir / 'config')
    # A checkout or status must never start a repository-defined filter program.
    keys = git(path, 'config', '--name-only', '--list').splitlines()
    require(not any(k.startswith(('filter.', 'url.', 'include.', 'includeif.', 'remote.origin.uploadpack',
                                  'remote.origin.receivepack', 'remote.origin.vcs', 'remote.origin.mirror')) for k in keys),
            'Git 필터 또는 원격 재지정 설정을 먼저 확인하세요.')


def verify(path, name):
    check_root(path)
    url = git(path, 'remote', 'get-url', '--all', 'origin', optional=True)
    allowed = [prefix + OWNER + '/' + slug for slug in ROLES[name] for prefix in (HTTPS, SSH, 'ssh://git@github.com/')]
    require(url.removesuffix('/').removesuffix('.git') in allowed and
            git(path, 'remote', 'get-url', '--push', '--all', 'origin') == url,
            'GitHub origin과 push 대상이 일치하지 않습니다.')
    return url


def resolve(name):
    value, default = location(name)
    path = Path(value) if value else default
    candidates = [path, default]
    for parent in (path.parent, DEFAULT, HOME, HOME / 'Developer', HOME / '.local/share'):
        candidates.extend(parent / slug for slug in ROLES[name])
    if name == 'chezmoi-dotfiles':
        candidates.append(HOME / '.local/share/chezmoi')
    valid = {}
    status, message = 'missing', '저장된 경로에 폴더가 없습니다.' if value else '저장소 연결이 필요합니다.'
    for candidate in dict.fromkeys(candidates):
        try:
            safe(candidate)
            if candidate.exists():
                valid[candidate] = verify(candidate, name)
        except (OSError, RuntimeError, ValueError) as error:
            if candidate == path:
                status, message = 'conflict', str(error) if isinstance(error, ValueError) else '경로를 확인하세요.'
    if not value and status == 'missing' and path not in valid and len(valid) == 1:
        path = next(iter(valid))
    if path in valid:
        status, message = 'ready', '연결됨'
    elif valid:
        message += ' 다른 위치의 기존 저장소를 확인하세요.'
    return dict(name=name, path=str(path), status=status, message=message, saved=bool(value),
                origin=valid.get(path, ''), alternatives=[str(p) for p in valid if p != path])


def connected(name):
    item = resolve(name)
    return Path(item['path']) if item['status'] == 'ready' else None


def local_changes(lines):
    """Split porcelain rows. One file can be both staged and modified again."""
    return dict(staged=[x[0] + ' ' + x[3:] for x in lines if x[0] not in ' ?'],
                unstaged=[x[1] + ' ' + x[3:] for x in lines if x[1] not in ' ?'],
                untracked=[x[3:] for x in lines if x.startswith('??')])


def describe(title, rows):
    shown = rows[:100] + ([f'외 {len(rows) - 100}개'] if len(rows) > 100 else [])
    return '\n'.join([f'{title} {len(rows)}개', *('  ' + row for row in shown)])


def leftover(changes):
    if not changes:
        return '커밋하지 않은 변경 없음'
    parts = local_changes(changes)
    return (f"커밋하지 않은 파일 {len(changes)}개는 이 Mac에만 있음(스테이징 {len(parts['staged'])}"
            f" · 미스테이징 {len(parts['unstaged'])} · 미추적 {len(parts['untracked'])})")


def inspect(name):
    try:
        item = resolve(name)
        return details(item)
    except (ValueError, OSError, RuntimeError):
        return dict(name=name, path='', status='blocked', message='저장소 또는 연결 설정을 확인하세요.',
                    saved=True, origin='', alternatives=[], branch='', latest='', dirty=False, tracking='',
                    ahead=0, behind=0, changes=[], **local_changes([]), actions=['adopt', 'reset'])


def details(item):
    actions = ['adopt'] + (['reset'] if item['saved'] else [])
    item.update(branch='', latest='', dirty=False, tracking='', ahead=0, behind=0, changes=[],
                **local_changes([]), actions=actions)
    if item['status'] != 'ready':
        actions.extend(['clone', 'clone-ssh'])
        return item
    path = Path(item['path'])
    branch = git(path, 'branch', '--show-current')
    tracking = git(path, 'rev-parse', '--symbolic-full-name', '@{upstream}', optional=True)
    changes = git(path, 'status', '--porcelain', '--untracked-files=all', '--ignore-submodules=none').splitlines()
    head = git(path, 'rev-parse', '--verify', 'HEAD', optional=True)
    item.update(branch=branch, tracking=tracking.removeprefix('refs/remotes/'), changes=changes,
                **local_changes(changes), dirty=bool(changes), latest=git(path, 'log', '-1', '--format=%h · %cs · %s', optional=True))
    if head and tracking:
        ahead, behind = git(path, 'rev-list', '--left-right', '--count', 'HEAD...@{upstream}').split()
        item.update(ahead=int(ahead), behind=int(behind))
    gitdir = Path(git(path, 'rev-parse', '--absolute-git-dir'))
    conflicts = sum(line[:2] in ('DD', 'AU', 'UD', 'UA', 'DU', 'AA', 'UU') for line in changes)
    if conflicts:
        item['message'] = f'미해결 충돌 {conflicts}개 · 충돌을 먼저 해결하세요.'
    elif not head or not branch:
        item['message'] = '커밋과 현재 브랜치를 확인하세요.'
    elif any((gitdir / f).exists() for f in ('MERGE_HEAD', 'CHERRY_PICK_HEAD', 'REVERT_HEAD', 'rebase-apply', 'rebase-merge', 'sequencer', 'index.lock')):
        item['message'] = '진행 중인 Git 작업을 마쳐 주세요.'
    else:
        actions.append('fetch')
        if tracking != 'refs/remotes/origin/' + branch:
            item['message'] = '동일한 이름의 origin 추적 브랜치가 필요합니다.'
        elif item['ahead'] and item['behind']:
            item['message'] = '브랜치가 갈라졌습니다. 직접 병합하세요.'
        elif item['behind']:
            if changes:
                item['message'] = '미커밋 변경을 먼저 정리하세요.'
            else:
                actions.append('pull')
        elif item['ahead']:
            actions.append('push')
            if changes:
                item['message'] = '커밋한 내용만 푸시할 수 있습니다. ' + leftover(changes)
        elif changes:
            item['message'] = '푸시할 커밋이 없습니다. ' + leftover(changes)
    return item


def status():
    gh = bool(shutil.which('gh'))
    return dict(base=saved('base') or str(DEFAULT), git=bool(shutil.which('git')), gh=gh, ssh=bool(shutil.which('ssh')),
                login=run('gh', 'config', 'get', 'user', '--host', 'github.com', optional=True) if gh else '',
                repos=[inspect(name) for name in ROLES])


def clone_target(name, path):
    safe(path)
    require(not path.exists(), '기존 경로를 덮어쓰지 않습니다. 새 폴더 이름을 선택하세요.')
    require(not any((parent / '.git').exists() for parent in path.parents), '다른 저장소 내부에는 복제할 수 없습니다.')
    for other in ROLES:
        if other != name:
            value, default = location(other)
            reserved = Path(value) if value else default
            require(not (path.is_relative_to(reserved) or reserved.is_relative_to(path)), '다른 필수 저장소와 경로가 겹칩니다.')


def access(urls, branch=''):
    login = 'SSH'
    if urls[0].startswith(HTTPS):
        login = run('gh', 'api', '--hostname', 'github.com', 'user', '--jq', '.login', optional=True, network=True)
        require(login, 'GitHub CLI(gh) 로그인과 인터넷 연결을 확인하세요.')
    for target in urls:
        ref = 'refs/heads/' + branch if branch else 'HEAD'
        remote = git(HOME, 'ls-remote', '--exit-code', target, ref, optional=True, network=True)
        if remote:
            return target, login, remote.split()[0]
    raise ValueError('저장소 접근 권한, 브랜치와 인증을 확인하세요.')


def publication(path, name, item, tip):
    """What a push sends, and what stays behind. Ignored files are never listed or added."""
    visibility = ''
    if name == 'maru-workbench':
        visibility = run('gh', 'repo', 'view', OWNER + '/' + name, '--json', 'visibility', '--jq', '.visibility',
                         optional=True, network=True)
        require(visibility in ('', 'PRIVATE'), '비공개 저장소가 아닙니다. 공개 범위를 확인하세요.')
    commits = git(path, 'log', '--format=%h %s', tip + '..HEAD').splitlines()
    files = git(path, 'diff', '--name-status', '--no-renames', '--no-ext-diff', tip, 'HEAD').splitlines()
    copies = git(path, 'worktree', 'list', '--porcelain').count('\nworktree ')
    lines = [describe('게시할 커밋', commits),
             describe('게시할 파일(원격 대비)', [row.replace('\t', ' ') for row in files]),
             '푸시에 포함되지 않는 로컬 변경' if item['changes'] else '커밋하지 않은 변경 없음']
    lines += [describe(title, item[key]) for title, key in
              (('스테이징', 'staged'), ('미스테이징', 'unstaged'), ('미추적', 'untracked')) if item[key]]
    if copies:
        lines.append(f'다른 작업 사본 {copies}개의 변경은 확인하거나 포함하지 않음')
    if name == 'maru-workbench':
        lines.insert(0, '공개 범위 · ' + ('비공개' if visibility else '확인 불가 · 게시 전에 직접 확인하세요'))
    return '\n\n' + '\n'.join(lines)


def review(name, action, value=''):
    require(name in ROLES or name == 'base', '지원하지 않는 저장소입니다.')
    old = saved(name)
    info = [name, action, old]
    path = url = tip = branch = head = None
    if action == 'reset':
        summary = f'{name} 지정 경로 해제 · 파일 유지\n{old or DEFAULT}'
    elif name == 'base':
        require(action == 'set', '기본 경로 작업을 확인하세요.')
        path = safe(value)
        require(not path.exists() or path.is_dir(), '기본 상위 폴더를 확인하세요.')
        summary = f'기본 복제 상위 폴더 변경 · 기존 파일 유지\n{path}'
    else:
        item = inspect(name)
        require(action in item['actions'], item['message'] + ' · 작업을 다시 확인하세요.')
        path = safe(value or item['path'])
        info.extend([item['status'], item['path'], item['alternatives']])
        if action == 'adopt':
            url = verify(path, name)
            summary = f'기존 저장소 연결 · 파일 유지\n{url}\n{path}'
        elif action in ('clone', 'clone-ssh'):
            clone_target(name, path)
            prefix = SSH if action == 'clone-ssh' else HTTPS
            url, login, tip = access([prefix + OWNER + '/' + slug + '.git' for slug in ROLES[name]])
            summary = f'복제 후 연결 · {login} · {tip[:10]}\n{url}\n{path}'
            info.append(tip)
        else:
            require(not value or value == item['path'], '연결 경로를 다시 확인하세요.')
            branch = item['branch']
            url, login, tip = access([item['origin']], branch)
            head = git(path, 'rev-parse', 'HEAD')
            if action != 'fetch':
                require(tip == git(path, 'rev-parse', '@{upstream}'), '원격 변경이 있습니다. 먼저 fetch 하세요.')
            label = {'pull': 'pull --ff-only', 'push': 'push', 'fetch': 'fetch'}[action]
            summary = (f'{label} · {login} · {branch}\n{url}\n{path}\n로컬 {head[:10]} · 원격 {tip[:10]}'
                       f" · 앞섬 {item['ahead']} · 뒤처짐 {item['behind']} · 변경 {len(item['changes'])}개")
            if action == 'push':
                summary += publication(path, name, item, tip)
            info.extend([head, tip, item['changes']])
    token = hashlib.sha256(json.dumps([info, summary]).encode()).hexdigest()
    return dict(summary=summary, token=token), path, url, tip, branch, head


def apply(name, action, token, value=''):
    plan, path, url, tip, branch, head = review(name, action, value)
    require(plan['token'] == token, '검토 후 상태가 변경되었습니다. 다시 확인하세요.')
    if action in ('clone', 'clone-ssh'):
        path.mkdir(parents=True)
        try:
            git(HOME, 'clone', '--template=', '--no-recurse-submodules', '--', url, path, network=True)
        except ValueError:
            # Only release our empty reservation; never recursively remove a partial checkout.
            if path.is_dir() and not path.is_symlink() and not any(path.iterdir()):
                path.rmdir()
            raise
        verify(path, name)
        require(git(path, 'rev-parse', 'HEAD') == tip, '복제 중 원격 변경이 있습니다. 폴더를 다시 확인하세요.')
    if action not in SYNC:
        save(name, path)
    else:
        require(verify(path, name) == url and git(path, 'rev-parse', 'HEAD') == head and
                git(path, 'branch', '--show-current') == branch, '저장소 변경을 확인하세요.')
        if action == 'pull':
            require(not git(path, 'status', '--porcelain', '--ignore-submodules=none'), '미커밋 변경을 확인하세요.')
        ref = 'refs/heads/' + branch
        if action == 'fetch':
            git(path, 'fetch', '--no-tags', '--no-recurse-submodules', '--refmap=', url,
                ref + ':refs/remotes/origin/' + branch, network=True)
        elif action == 'pull':
            # The reviewed tracking commit is already fetched; never merge an unreviewed new tip.
            git(path, 'merge', '--ff-only', '--no-overwrite-ignore', tip)
        else:
            git(path, 'push', '--no-follow-tags', '--recurse-submodules=no', 'origin', head + ':' + ref, network=True)
            remote = git(path, 'ls-remote', 'origin', ref, optional=True, network=True).split()
            require(remote[:1] == [head], '푸시 명령은 끝났지만 원격 커밋 일치를 확인하지 못했습니다. Fetch로 다시 확인하세요.')
            changes = git(path, 'status', '--porcelain', '--untracked-files=all', '--ignore-submodules=none').splitlines()
            return dict(message=f'원격 커밋 일치 · {branch} {head[:10]}\n{leftover(changes)}')
    return dict(message='지정 경로 해제 · 저장소 파일은 유지됨' if action == 'reset' else f'{name} · {action} 완료')


def legacy(args):
    action = args[0] if args else 'list'
    if action == 'list':
        for role in ROLES:
            print(role)
            legacy(['show', role])
        return
    name = args[1] if len(args) > 1 else ''
    if name == 'agent-workbench':
        name = 'agents-workbench'
    require(name in ROLES, '지원하지 않는 저장소입니다.')
    if action in ('connect', 'clone', 'reset'):
        value = args[2] if len(args) > 2 else ''
        require(action != 'connect' or value, '폴더를 선택하세요.')
        operation = 'adopt' if action == 'connect' else action
        plan = review(name, operation, value)[0]
        result = apply(name, operation, plan['token'], value)
        if action == 'reset':
            print(result['message'])
            return
    else:
        require(action in ('show', 'path', 'publish-path'), '지원하지 않는 작업입니다.')
    item = resolve(name)
    path = Path(item['path'])
    if action == 'publish-path' and item['status'] != 'ready':
        require(name == 'maru-workbench', '게시 대상을 확인하세요.')
        check_root(path)
        require(not git(path, 'remote'), '기존 원격 설정을 확인하세요.')
        print(path)
        return
    if action in ('path', 'publish-path'):
        require(item['status'] == 'ready', item['message'])
        print(path)
    elif item['status'] == 'ready':
        print('연결됨', path, git(path, 'status', '--short', '--branch', '--ignore-submodules=dirty'), sep='\n')
    else:
        require(not item['saved'] and item['status'] == 'missing', item['message'])
        print('연결 대기', path, sep='\n')


def main(args):
    if args[:1] == ['legacy']:
        return legacy(args[1:])
    if len(args) > 1 and args[1] == 'agent-workbench':
        args[1] = 'agents-workbench'
    if args == ['status']:
        result = status()
    elif args[:1] == ['review'] and len(args) in (3, 4):
        result = review(*args[1:])[0]
    elif args[:1] == ['apply'] and len(args) in (4, 5):
        result = apply(*args[1:])
    else:
        raise ValueError('essential status | review NAME ACTION [PATH] | apply NAME ACTION TOKEN [PATH]')
    print(json.dumps(result, ensure_ascii=False))


if __name__ == '__main__':
    os.umask(0o077)
    try:
        main(sys.argv[1:])
    except (ValueError, OSError, RuntimeError) as error:
        sys.exit(str(error) if isinstance(error, ValueError) else '경로와 파일 접근 권한을 확인하세요.')
