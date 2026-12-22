"""Git service accounts. Credentials never cross the MARU command boundary."""
import http.client
import json
import os
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys
import tempfile

sys.path.insert(0, str(Path(__file__).resolve().parent))
import ops
import runtime
from workbench import require

BUILTINS = ('github.com', 'gitlab.com')
STORE = ops.ROOT / 'access/git-hosts.json'
LABEL = re.compile(r'[a-z0-9](?:[a-z0-9-]{0,61}[a-z0-9])?')
USER = re.compile(r'[A-Za-z0-9_][A-Za-z0-9_.-]{0,254}')


def hostname(value):
    require(isinstance(value, str) and value.isascii() and len(value) <= 253, 'DNS 호스트 이름을 입력하세요.')
    labels = value.lower().split('.')
    require(len(labels) >= 2 and all(LABEL.fullmatch(s) for s in labels) and
            labels[-1][0].isalpha() and labels[-1] != 'localhost' and
            not re.fullmatch('0x[0-9a-f]+', labels[-1]), 'URL·포트·IP 주소 없이 GitLab 호스트 이름만 입력하세요.')
    return value.lower()


def hosts() -> list[str]:
    result = list(BUILTINS)
    require(STORE.resolve() == STORE, 'Git 호스트 설정 경로를 확인하세요.')
    if STORE.exists():
        info = STORE.stat()
        require(STORE.is_file() and info.st_uid == os.getuid() and not info.st_mode & 0o022 and
                info.st_size < 65536, 'Git 호스트 설정 권한을 확인하세요.')
        values = json.loads(STORE.read_text())
        require(isinstance(values, list), 'Git 호스트 설정을 확인하세요.')
        for value in values:
            host = hostname(value)
            if host not in result:
                result.append(host)
    return result


def edit_hosts(action, value):
    host = hostname(value)
    saved = hosts()[2:]
    if action == 'add':
        require(host not in BUILTINS and host not in saved and len(saved) < 200, '이미 등록했거나 등록 한도에 도달했습니다.')
        saved.append(host)
    else:
        require(host in saved, '직접 등록한 GitLab만 제거할 수 있습니다.')
        saved.remove(host)
    runtime.write(STORE, json.dumps(saved))
    return {'host': host}


def cli(host):
    return 'gh' if host == 'github.com' else 'glab'


def environment():
    # No repository discovery, inherited tokens, API overrides, Git config overrides or debug logs.
    env = {k: os.environ[k] for k in ('HOME','PATH','USER','LOGNAME','TMPDIR','LANG','TERM','SSH_AUTH_SOCK') if k in os.environ}
    return dict(env, NO_COLOR='1', GH_NO_UPDATE_NOTIFIER='1', GIT_TERMINAL_PROMPT='0')


def run(*args, timeout=45):
    try:
        return subprocess.run(args, cwd='/', env=environment(), stdin=subprocess.DEVNULL,
                              capture_output=True, text=True, errors='replace', timeout=timeout)
    except (OSError, subprocess.TimeoutExpired):
        raise ValueError('CLI 설치와 연결 상태를 확인하세요.') from None


def credentials(host):
    require(host in hosts(), '등록된 Git 호스트를 선택하세요.')
    users, active, secret = [], '', ''
    if host == 'github.com':
        p = run('gh','auth','status','--hostname',host,'--json','hosts','--show-token')
        if not p.returncode:
            for row in json.loads(p.stdout)['hosts'].get(host, []):
                login = row.get('login', '')
                if USER.fullmatch(login):
                    users.append(login)
                    if row.get('active'):
                        active = login
                        if row.get('tokenSource') == 'keyring':
                            secret = row.get('token', '')
    else:
        # glab has no auth token command; --show-token is incompatible with JSON.
        p = run('glab','auth','status','--hostname',host,'--show-token')
        text = p.stderr + '\n' + p.stdout
        user = re.search(r'Logged in to '+re.escape(host)+r' as ([A-Za-z0-9_.-]+)\b', text)
        if user and USER.fullmatch(user[1]):
            active = user[1]
        match = re.search(r'(?m)^\s*\S+ Token found in (?:operating system )?keyring: (\S+)[ \t]*$', text)
        if match and not p.returncode:
            secret = match[1]
    if not re.fullmatch(r'[A-Za-z0-9._~+/=-]{1,8192}', secret):
        secret = ''
    return users, active, secret


def token(host: str) -> str:
    try:
        return credentials(host)[2]
    except ValueError:
        return ''


def request(host, secret, route, method='GET', body=None):
    require(secret and host in hosts(), 'CLI 키체인 로그인을 확인하세요.')
    gitHub = host == 'github.com'
    connection = http.client.HTTPSConnection('api.github.com' if gitHub else host, timeout=12)
    try:
        headers = {'Authorization': 'Bearer '+secret, 'User-Agent':'MARU-WorkBench', 'Accept':'application/json'}
        if body is not None:
            headers['Content-Type'] = 'application/json'
        connection.request(method, ('/' if gitHub else '/api/v4/')+route,
                           None if body is None else json.dumps(body), headers)
        response = connection.getresponse()
        require(200 <= response.status < 300, f'Git 서비스 응답 {response.status} · 인증과 권한을 확인하세요.')
        if response.status == 204:
            return None
        data = response.read(2097153)
        require(len(data) <= 2097152, 'Git 서비스 응답이 너무 큽니다.')
        return json.loads(data)
    except (OSError, http.client.HTTPException, json.JSONDecodeError, UnicodeError):
        raise ValueError('Git 서비스에 연결할 수 없거나 응답 형식이 다릅니다.') from None
    finally:
        connection.close()


def api(host, route, method='GET', body=None):
    require(method in ('GET','POST','DELETE') and re.fullmatch(r'user(?:/keys(?:/[0-9]+)?)?(?:\?[a-z0-9_=&]+)?', route),
            '계정 또는 SSH 키 요청을 확인하세요.')
    return request(host, token(host), route, method, body)


def status(host):
    users, active, secret = credentials(host)
    info = dict(active=active, users=users, auth='키체인 로그인 또는 연결 확인 필요', access='미확인')
    if secret:
        try:
            profile = request(host, secret, 'user')
            login = profile.get('login' if host == 'github.com' else 'username') if isinstance(profile,dict) else None
            require(isinstance(login, str) and USER.fullmatch(login) and login != secret, '계정 응답 확인 필요')
            info.update(active=login, auth='키체인 인증됨')
            route = 'user/repos?per_page=1' if host == 'github.com' else 'projects?membership=true&per_page=1'
            rows = request(host, secret, route)
            require(isinstance(rows, list), '목록 응답 확인 필요')
            info['access'] = '목록 읽기 가능' if rows else '목록 읽기 가능 · 소속 저장소 없음'
        except ValueError as error:
            info['access' if info['auth']=='키체인 인증됨' else 'auth'] = str(error)
    return info


def ssh_command(host):
    import ssh_manage
    # Only the exact MARU-managed file may select a key. Never evaluate arbitrary SSH config for pasted URLs.
    if host in hosts():
        _, _, bound = ssh_manage.git_config(host)
        if bound:
            return ssh_manage.ssh_options(ssh_manage.filename(bound))
    return ['/usr/bin/ssh','-F','/dev/null','-oBatchMode=yes','-oStrictHostKeyChecking=yes',
            '-oUpdateHostKeys=no','-oForwardAgent=no','-oConnectTimeout=6','-oPreferredAuthentications=publickey']


def ssh_test(host):
    result = run(*ssh_command(host),'-T','git@'+host, timeout=12)
    pattern = r"Hi ([\w.-]+)! You've successfully authenticated" if host=='github.com' else r'Welcome to GitLab, @([\w.-]+)!'
    match = re.search(pattern, result.stdout+'\n'+result.stderr, re.ASCII)
    return dict(ssh='인증됨 · @'+match[1] if match and result.returncode in (0,1) else '확인 실패 · 호스트 지문과 기본 키 확인 필요')


def login(host):
    require(host in hosts() and sys.stdin.isatty(), '터미널에서 등록된 호스트를 선택하세요.')
    args = [cli(host),'auth','login','--hostname',host,'--web']
    if host == 'github.com':
        args.append('--skip-ssh-key')
    else:
        flags = run('glab','auth','login','--help').stdout
        require('--use-keyring' in flags or '--insecure-storage' in flags, '키체인을 지원하는 glab으로 업데이트하세요.')
        if '--use-keyring' in flags:
            args.append('--use-keyring')
        args += ['--api-host',host,'--api-protocol','https']
    print('브라우저에서 대상 호스트와 계정을 확인하세요. CLI가 평문 저장을 경고하면 키체인을 확인하세요.', flush=True)
    os.chdir('/')
    os.execvpe(args[0], args, environment())


def terminal(host, user=None):
    require(shutil.which(cli(host)), '먼저 CLI를 설치하세요.')
    operation = ['login',host] if user is None else ['grant-ssh',host,user]
    command = shlex.join([str(Path(__file__).resolve().with_name('maru')), 'git-accounts', *operation])
    with tempfile.NamedTemporaryFile(mode='w', suffix='.command', delete=False) as f:
        f.write('#!/bin/bash\n/bin/rm -f "$0"\nexec '+command+'\n')
        os.fchmod(f.fileno(), 0o700)
    if run('/usr/bin/open','-a','/System/Applications/Utilities/Terminal.app',f.name).returncode:
        Path(f.name).unlink(missing_ok=True)
        raise ValueError('터미널을 열지 못했습니다.')
    return {}


def change_account(action, host, user):
    users, active, _ = credentials(host)
    args = [cli(host),'auth',action,'--hostname',host]
    if host == 'github.com':
        require(user in users, '저장된 GitHub 계정을 다시 확인하세요.')
        args += ['--user',user]
        if action == 'logout':
            args.append('--no-revoke')
    else:
        require(action == 'logout' and active and active == user, 'GitLab 계정이 변경되었습니다. 다시 확인하세요.')
    require(run(*args).returncode == 0, '계정을 변경하지 못했습니다. CLI 버전과 키체인을 확인하세요.')
    return status(host)


def projects():
    import portfolio
    for _, folder in portfolio.candidates(portfolio.GROUPS):
        config = folder/'.git/config'
        if config.is_file() and config.resolve() == config and config.stat().st_nlink == 1:
            yield str(folder)


def author(args):
    action, path = args[:2]
    cmd = ['/usr/bin/git','config','--no-includes']
    if path:
        require(path in projects(), '프로젝트 목록을 다시 확인하세요.')
        cmd += ['--file',str(Path(path)/'.git/config')]
    else:
        cmd.append('--global')
    if action != 'author':
        key = args[2]
        require(key in ('name','email'), '작성자 항목을 확인하세요.')
        if action == 'inherit':
            require(path, '저장소를 선택하세요.')
            update = ['--unset-all','user.'+key]
        else:
            value = sys.stdin.read(258).strip()
            require(value and len(value) <= 255 and value.isprintable() and not any(c in value for c in '<>'), '작성자 형식을 확인하세요.')
            if key == 'email':
                require(re.fullmatch(r'[^\s@]+@[^\s@]+\.[^\s@]+',value), '이메일 형식을 확인하세요.')
            update = ['--replace-all','user.'+key,value]
        require(run(*cmd,*update).returncode == 0, 'Git 설정을 변경하지 못했습니다.')
    result = {}
    for key in ('name','email'):
        p = run(*cmd,'--get','user.'+key)
        require(p.returncode in (0,1), 'Git 설정을 읽지 못했습니다.')
        result[key] = p.stdout.rstrip('\n')
    return result


def command(args):
    if not args or args == ['list']:
        return dict(hosts=hosts(), tools=[tool for tool in ('gh','glab') if shutil.which(tool)], projects=list(projects()))
    if (len(args)==2 and args[0]=='author') or (len(args)==3 and args[0] in ('set','inherit')):
        return author(args)
    require(len(args) in (2,3), '명령과 대상 호스트를 확인하세요.')
    action, host = args[:2]
    if len(args)==2 and action in ('add','remove'):
        return edit_hosts(action, host)
    require(host in hosts(), '등록된 호스트를 선택하세요.')
    if action == 'install-cli' and len(args)==3:
        import workbench as w
        tool=cli(host)
        require(args[2]=='--approve' and tool in ('gh','glab'), '도구 설치를 먼저 승인하세요.')
        with w.package_change():
            require(w.BREW.is_file(), 'Homebrew를 먼저 설치하세요.')
            require(not shutil.which(tool) and not os.path.lexists(w.BREW.parent/tool) and not (w.CELLAR/tool).exists(),
                    '기존 설치와 PATH를 먼저 확인하세요.')
            require(run(w.BREW,'install','--formula',tool,timeout=600).returncode==0 and shutil.which(tool),
                    'Homebrew 설치 결과를 확인하세요.')
        return {}
    if len(args)==3 and action in ('terminal-ssh','grant-ssh'):
        user = args[2]
        require(host == 'github.com' and USER.fullmatch(user), 'GitHub 계정을 확인하세요.')
        if action == 'terminal-ssh':
            return terminal(host, user)
        require(sys.stdin.isatty(), '터미널에서 실행하세요.')
        _, active, secret = credentials(host)
        require(active == user and secret, 'GitHub 키체인 계정이 변경되었습니다. 다시 확인하세요.')
        print(f'GitHub @{user} · SSH 공개키 관리 권한을 승인하세요.', flush=True)
        os.chdir('/')
        os.execvpe('gh', ['gh','auth','refresh','--hostname',host,'--scopes','admin:public_key'], environment())
    if len(args)==3 and action in ('logout','switch'):
        return change_account(action, host, args[2])
    actions = {'status':status, 'terminal':terminal, 'login':login, 'ssh':ssh_test}
    require(len(args)==2 and action in actions, '계정 작업을 확인하세요.')
    return actions[action](host)


if __name__ == '__main__':
    try:
        print(json.dumps(command(sys.argv[1:]), ensure_ascii=False))
    except (OSError, RuntimeError, KeyError, TypeError, json.JSONDecodeError, UnicodeError):
        sys.exit('CLI 버전과 계정 설정을 확인하세요.')
    except ValueError as error:
        sys.exit(str(error))
