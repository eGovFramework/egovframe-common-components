"""Self-contained target inventory and package preparation, also sent over SSH."""
from contextlib import closing
import http.client
import json
import os
from pathlib import Path
import plistlib
import pwd
import signal
import socket
import subprocess
import time
from xml.parsers.expat import ExpatError


# Default TCP ports are planning hints only. Nothing here starts a service.
PACKAGES = {
    'grafana': ('formula', 'grafana', 3000),
    'prometheus': ('formula', 'prometheus', 9090),
    'uptime-kuma': ('image', 'louislam/uptime-kuma:2', 3001),
    'beszel': ('formula', 'beszel', 8090),
    'loki': ('formula', 'loki', 3100),
    'alloy': ('formula', 'grafana-alloy', 12345),
    'vector': ('formula', 'vector', 0),
    'caddy': ('formula', 'caddy', 443),
    'certbot': ('formula', 'certbot', 0),
    'lego': ('formula', 'lego', 0),
    'alertmanager': ('image', 'prom/alertmanager:latest', 9093),
    'zabbix': ('image', 'zabbix/zabbix-server-pgsql:alpine-7.0-latest', 10051),
    'node-exporter': ('formula', 'node_exporter', 9100),
    'beszel-agent': ('formula', 'beszel-agent', 45876),
    'ntfy': ('formula', 'ntfy', 0),  # macOS bottle is compiled with noserver.
    'ntfy-server': ('image', 'binwiederhier/ntfy:latest', 80),
    'telegram': ('cask', 'telegram', 0),
    'discord': ('cask', 'discord', 0),
    'mattermost': ('cask', 'mattermost', 0),
    'slack': ('cask', 'slack', 0),
    'teams': ('cask', 'microsoft-teams', 0),
    'matrix': ('image', 'matrixdotorg/synapse:latest', 8008),
    'element': ('cask', 'element', 0),
}
_APPS = {
    'telegram': ('Telegram', 'Telegram Desktop'), 'discord': ('Discord',),
    'mattermost': ('Mattermost',), 'slack': ('Slack',),
    'teams': ('Microsoft Teams', 'Microsoft Teams (work or school)', 'Microsoft Teams classic'),
    'element': ('Element',),
}
_CONFIGS = {
    'grafana': ('grafana/grafana.ini', 'grafana/grafana.ini.example'),
    'prometheus': ('prometheus.args', 'prometheus.yml'),
    'loki': ('loki-local-config.yaml',), 'node-exporter': ('node_exporter.args',),
    'alloy': ('config.alloy', 'alloy'),
    'vector': ('vector', 'vector.yaml'),
    'caddy': ('Caddyfile', 'caddy'),
    'certbot': ('letsencrypt',),
}
_PREFIX = Path('/opt/homebrew')
_LEGACY = Path('/usr/local')
_APPLICATIONS = Path('/Applications')
_ACCOUNT = pwd.getpwuid(os.getuid())
_HOME = Path(_ACCOUNT.pw_dir)
_ENV = {
    'HOME': str(_HOME), 'USER': _ACCOUNT.pw_name, 'LOGNAME': _ACCOUNT.pw_name,
    'PATH': '/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/opt/homebrew/sbin',
    'LANG': 'en_US.UTF-8', 'SHELL': '/bin/bash', 'GIT_TERMINAL_PROMPT': '0',
    'SUDO_ASKPASS': '/usr/bin/false', 'HOMEBREW_NO_ANALYTICS': '1',
    'HOMEBREW_NO_AUTO_UPDATE': '1', 'HOMEBREW_NO_INSTALL_CLEANUP': '1',
    'HOMEBREW_NO_INSTALL_UPGRADE': '1', 'HOMEBREW_NO_INSTALLED_DEPENDENTS_CHECK': '1',
    'HOMEBREW_NO_AUTOREMOVE': '1', 'HOMEBREW_NO_ENV_HINTS': '1',
}
_INSTALL_TIMEOUT = 300


def ports(key):
    # Automatic HTTPS also redirects HTTP and uses a local admin endpoint.
    if key == 'caddy':
        return (80, 443, 2019)
    port = PACKAGES[key][2]
    return (port,) if port else ()


def _query(*args):
    return subprocess.run(args, check=True, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                          stderr=subprocess.DEVNULL, cwd='/', env=_ENV, timeout=5).stdout


def _resources():
    size = _query('/usr/sbin/sysctl', '-n', 'hw.memsize').strip()
    if not size.isdigit() or len(size) > 20 or int(size) < 1 << 20:
        raise ValueError('시스템 메모리를 확인할 수 없습니다.')
    memory = int(size) >> 20
    disk = os.statvfs(_HOME)
    free = disk.f_bavail * disk.f_frsize >> 20
    used = set()
    for line in _query('/usr/sbin/netstat', '-an', '-p', 'tcp').splitlines():
        fields = line.split()
        if fields and fields[0].startswith(b'tcp') and b'LISTEN' in fields:
            port = fields[3].rsplit(b'.', 1)[-1] if len(fields) >= 6 else b''
            if not port.isdigit() or len(port) > 5 or not 1 <= int(port) <= 65535:
                raise ValueError('TCP 포트를 확인할 수 없습니다.')
            used.add(int(port))
    return dict(memory=memory, free=free, used=sorted(used))


def _state(state, detail):
    return dict(state=state, detail=detail)


def _executable(path):
    return path.is_file() and os.access(path, os.X_OK)


def _installed_app(app):
    try:
        with (app / 'Contents/Info.plist').open('rb') as stream:
            info = plistlib.load(stream)
    except (OSError, ValueError, plistlib.InvalidFileException, ExpatError):
        return False
    name = info.get('CFBundleExecutable') if isinstance(info, dict) else None
    return (isinstance(name, str) and name not in ('', '.', '..') and '/' not in name
            and '\0' not in name and _executable(app / 'Contents/MacOS' / name))


def _brew_state(key, kind, package):
    traces = []
    if kind == 'cask':
        for folder in (_APPLICATIONS, _HOME / 'Applications'):
            for name in _APPS[key]:
                app = folder / (name + '.app')
                if _installed_app(app):
                    return _state('ready', 'Mac 앱 설치됨')
                traces.append(app)
        traces.extend(p / 'Caskroom' / package for p in (_PREFIX, _LEGACY))
    else:
        binary = 'alloy' if key == 'alloy' else package
        for prefix in (_PREFIX, _LEGACY):
            opt = prefix / 'opt' / package
            if _executable(opt / 'bin' / binary):
                return _state('ready', '설치된 실행 파일 확인')
            traces.extend((opt, prefix / 'Cellar' / package))
        for folder in (_PREFIX / 'bin', _LEGACY / 'bin', _HOME / '.local/bin', _HOME / 'bin'):
            path = folder / binary
            # alloy-analyzer also installs an unrelated command named alloy.
            if _executable(path) and (key != 'alloy' or package in path.resolve().parts):
                return _state('ready', '설치된 실행 파일 확인')
            traces.append(path)
        traces.extend(_PREFIX / 'etc' / name for name in _CONFIGS.get(key, ()))
    if any(os.path.lexists(p) for p in traces):
        return _state('blocked', '기존 설치 흔적이나 설정을 확인하세요. 덮어쓰지 않습니다.')
    if key == 'teams':
        return _state('blocked', 'Teams는 관리자 승인이 필요한 패키지입니다. 공식 Mac 앱을 직접 설치한 뒤 다시 점검하세요.')
    if not _executable(_PREFIX / 'bin/brew'):
        return _state('blocked', 'Apple Silicon용 Homebrew를 먼저 설치하세요.')
    # brew reads these after inheriting the sanitized environment and can override it.
    if any(os.path.lexists(p) for p in (Path('/etc/homebrew/brew.env'),
                                        _PREFIX / 'etc/homebrew/brew.env', _HOME / '.homebrew/brew.env')):
        return _state('blocked', 'Homebrew 사용자 지정 환경이 있어 자동 설치할 수 없습니다.')
    if kind == 'cask' and not os.access(_APPLICATIONS, os.W_OK):
        return _state('blocked', '응용 프로그램 폴더 쓰기 권한을 확인하세요.')
    if not os.access(_PREFIX, os.W_OK):
        return _state('blocked', 'Homebrew 설치 권한을 확인하세요.')
    return _state('missing', 'Mac 앱 설치 가능' if kind == 'cask' else 'Homebrew 패키지 설치 가능')


def _brew_install(kind, package):
    cmd = [str(_PREFIX / 'bin/brew'), 'install', '--' + kind]
    if kind == 'cask':
        cmd.extend(('--require-sha', '--appdir=/Applications', 'homebrew/cask/' + package))
    else:
        cmd.append('homebrew/core/' + package)
    with subprocess.Popen(cmd, cwd='/', env=_ENV, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                          stderr=subprocess.DEVNULL, start_new_session=True) as proc:
        try:
            status = proc.wait(timeout=_INSTALL_TIMEOUT)
        except subprocess.TimeoutExpired:
            try:
                os.killpg(proc.pid, signal.SIGKILL)
            except ProcessLookupError:
                pass
            raise ValueError('Homebrew 설치 시간이 초과되었습니다. 다시 점검하세요.') from None
        if status:
            raise ValueError('Homebrew 설치에 실패했습니다. 네트워크와 설치 권한을 확인하고 다시 점검하세요.')


# Talk directly to a local Engine. No CLI contexts, credential helpers or registry login.
def _engine(path, endpoint, pull=False):
    timeout = _INSTALL_TIMEOUT if pull else 3
    deadline = time.monotonic() + timeout
    with socket.socket(socket.AF_UNIX, socket.SOCK_STREAM) as sock:
        sock.settimeout(timeout)
        sock.connect(str(path))
        with closing(http.client.HTTPConnection('localhost', timeout=timeout)) as conn:
            conn.sock = sock
            conn.request('POST' if pull else 'GET', '/v1.44/' + endpoint)
            with conn.getresponse() as response:
                if not pull:
                    data = json.loads(response.read(1024 * 1024))
                    if not isinstance(data, dict):
                        raise ValueError('Docker 응답을 확인하세요.')
                    return response.status, data
                if response.status != 200:
                    raise ValueError('Docker 이미지 다운로드 요청이 거절되었습니다.')
                while True:
                    remaining = deadline - time.monotonic()
                    if remaining <= 0:
                        raise TimeoutError
                    sock.settimeout(remaining)
                    line = response.readline(65536)
                    if not line:
                        return
                    progress = json.loads(line)
                    if not isinstance(progress, dict) or 'error' in progress or 'errorDetail' in progress:
                        raise ValueError('Docker 이미지 다운로드에 실패했습니다.')


_ENGINE_ERRORS = (OSError, http.client.HTTPException, ValueError, RecursionError)


def _local_engine():
    for path in (Path('/var/run/docker.sock'), _HOME / '.docker/run/docker.sock',
                 _HOME / '.orbstack/run/docker.sock', _HOME / '.colima/default/docker.sock'):
        if path.is_socket():
            try:
                status, info = _engine(path, 'version')
            except _ENGINE_ERRORS:
                return None
            if status == 200 and info.get('Os') == 'linux' and info.get('Arch') in ('arm64', 'aarch64'):
                return path
            return None
    return None


def _image_state(path, package):
    if not path:
        return _state('blocked', 'Docker Desktop 또는 로컬 ARM64 Docker 엔진을 직접 설치·실행한 뒤 다시 점검하세요.')
    try:
        status, info = _engine(path, 'images/' + package + '/json')
    except _ENGINE_ERRORS:
        return _state('blocked', '로컬 Docker 이미지 조회에 실패했습니다.')
    if status == 404 and info.get('message'):
        return _state('missing', 'ARM64 이미지 다운로드 가능 · 컨테이너 생성 안 함')
    if status != 200:
        return _state('blocked', '로컬 Docker 이미지 접근 권한을 확인하세요.')
    if info.get('Os') != 'linux' or info.get('Architecture') != 'arm64':
        return _state('blocked', '기존 이미지가 ARM64용이 아닙니다. 덮어쓰지 않습니다.')
    return _state('ready', '로컬 ARM64 이미지 준비됨')


def _pull(path, package):
    repo, tag = package.split(':')
    try:
        _engine(path, 'images/create?fromImage=' + repo + '&tag=' + tag + '&platform=linux/arm64', pull=True)
    except _ENGINE_ERRORS:
        raise ValueError('ARM64 이미지 다운로드에 실패했습니다. Docker와 네트워크를 확인하세요.') from None


def _inspect(ids, engine):
    result = _resources()
    tools = {}
    for key in ids:
        kind, package, _ = PACKAGES[key]
        tools[key] = _image_state(engine, package) if kind == 'image' else _brew_state(key, kind, package)
    result['tools'] = tools
    return result


def run(ids, install=False):
    if (type(install) is not bool or type(ids) not in (list, tuple) or len(ids) > len(PACKAGES)
            or any(type(key) is not str or key not in PACKAGES for key in ids) or len(set(ids)) != len(ids)):
        raise ValueError('선택한 운영 도구를 확인하세요.')
    try:
        engine = _local_engine() if any(PACKAGES[k][0] == 'image' for k in ids) else None
        result = _inspect(ids, engine)
        if not install:
            return result
        for row in result['tools'].values():
            if row['state'] == 'blocked':
                raise ValueError(row['detail'])
        missing = [key for key, row in result['tools'].items() if row['state'] == 'missing']
        if not missing:
            return result
        if result['memory'] < 4096:
            raise ValueError('설치하려면 총 메모리가 4 GiB 이상이어야 합니다.')
        if result['free'] < 1024 * len(missing):
            raise ValueError('설치할 도구마다 여유 디스크 공간이 1 GiB 이상 필요합니다.')
        if any(port in result['used'] for key in missing for port in ports(key)):
            raise ValueError('설치할 도구의 기본 포트를 이미 사용 중입니다. 다시 점검하세요.')
        for key in missing:
            kind, package, _ = PACKAGES[key]
            if kind == 'image':
                _pull(engine, package)
            else:
                _brew_install(kind, package)
        result = _inspect(ids, engine)
        if any(row['state'] != 'ready' for row in result['tools'].values()):
            raise ValueError('설치 결과를 확인하지 못했습니다. 다시 점검하세요.')
        return result
    except (OSError, subprocess.SubprocessError, RuntimeError):
        raise ValueError('대상 Mac의 시스템 상태와 접근 권한을 확인하세요.') from None
