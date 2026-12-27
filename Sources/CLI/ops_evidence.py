"""Local operations evidence. Never run a discovered tool or inspect its arguments."""
import json
import os
from pathlib import Path
import subprocess

GROUPS = {
    'backup': ('restic', 'borg', 'time-machine'),
    'security': ('clamav', 'xprotect'),
    'logs': ('loki', 'elastic', 'fluent-bit', 'alloy', 'vector'),
    'remote': ('ssh', 'tailscale', 'wireguard'),
    'deploy': ('github-actions', 'jenkins', 'argo'),
    'cert': ('certbot', 'caddy', 'acme', 'lego'),
}

# Purpose, executable names, exact short process names, limit of the evidence.
PRODUCTS = {
    'restic': ('restic · 스냅샷 백업', ('restic',), ('restic',), '백업 완료 미확인'),
    'borg': ('Borg · 중복 제거 백업', ('borg', 'borg2'), ('borg', 'borg2'), '백업 완료 미확인'),
    'time-machine': ('Time Machine · Mac 자동 백업', ('tmutil',), (), '백업 완료 미확인'),
    'clamav': ('ClamAV · 악성코드 검사', ('clamscan', 'clamd'), ('clamd', 'clamscan'), '검사 결과 미확인'),
    'xprotect': ('XProtect · macOS 악성코드 검사', ('xprotect',), (), '검사 결과 미확인'),
    'loki': ('Loki · 로그 저장·검색', ('loki',), ('loki',), '로그 수신 미확인'),
    'elastic': ('Elastic · 로그 색인·검색', ('elasticsearch', 'filebeat', 'elastic-agent'),
                ('elasticsearch', 'filebeat', 'elastic-agent'), '로그 수집 미확인'),
    'fluent-bit': ('Fluent Bit · 로그 전달', ('fluent-bit',), ('fluent-bit',), '로그 전송 미확인'),
    'alloy': ('Grafana Alloy · 로그 수집·전달', ('alloy',), ('alloy',), '로그 전송 미확인'),
    'vector': ('Vector · 로그 가공·전달', ('vector',), ('vector',), '로그 전송 미확인'),
    'ssh': ('SSH · 원격 접속', ('ssh',), ('ssh',), '접속 성공 미확인'),
    'tailscale': ('Tailscale · 사설망 접속', ('tailscale', 'tailscaled'), ('tailscaled', 'Tailscale'), '연결 미확인'),
    'wireguard': ('WireGuard · VPN 터널', ('wg', 'wireguard-go'), ('wireguard-go', 'WireGuard'), '연결 미확인'),
    'github-actions': ('GitHub Actions · 작업 자동화', ('Runner.Listener',), ('Runner.Listener', 'Runner.Worker'), '배포 결과 미확인'),
    'jenkins': ('Jenkins · 빌드·배포 자동화', ('jenkins', 'jenkins-lts'), ('jenkins',), '배포 결과 미확인'),
    'argo': ('Argo CD · 선언형 배포', ('argocd',), ('argocd',), '동기화 결과 미확인'),
    'certbot': ('Certbot · 인증서 발급·갱신', ('certbot',), ('certbot',), '갱신 결과 미확인'),
    'caddy': ('Caddy · HTTPS 자동 관리', ('caddy',), ('caddy',), '인증서 적용 미확인'),
    'acme': ('acme.sh · 인증서 발급·갱신', ('acme.sh',), ('acme.sh',), '갱신 결과 미확인'),
    'lego': ('lego · ACME 인증서 발급·갱신', ('lego',), ('lego',), '갱신 결과 미확인'),
}

BIN = tuple(Path(prefix)/folder for prefix in ('/opt/homebrew', '/usr/local', '/usr') for folder in ('bin', 'sbin'))
APPS = {'tailscale': 'Tailscale', 'wireguard': 'WireGuard'}
HOME = Path.home()
APP_DIRS = (Path('/Applications'), HOME/'Applications')
TIME_MACHINE = Path('/Library/Preferences/com.apple.TimeMachine.plist')
XPROTECT = Path('/usr/bin/xprotect')


def _executable(path):
    return path.is_file() and os.access(path, os.X_OK)


def _installation(product):
    if product in APPS:
        app = APPS[product]
        if any(_executable(folder/f'{app}.app/Contents/MacOS/{app}') for folder in APP_DIRS):
            return 'Mac 앱 확인'
    if product == 'acme' and _executable(HOME/'.acme.sh/acme.sh'):
        return '실행 파일 확인'
    if product == 'alloy':
        # The unrelated Alloy Analyzer also provides a command named alloy.
        for folder in BIN:
            path = folder/'alloy'
            if _executable(path) and 'grafana-alloy' in path.resolve().parts:
                return '실행 파일 확인'
        return None
    if any(_executable(folder/name) for name in PRODUCTS[product][1] for folder in BIN):
        return '실행 파일 확인'
    if product == 'github-actions' and any(_executable(folder/'gh') for folder in BIN):
        return 'GitHub CLI만 확인 · 러너 미확인'
    return None


def _local(*args, discard=False):
    try:
        result = subprocess.run(args, stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL,
                                stdout=subprocess.DEVNULL if discard else subprocess.PIPE,
                                env={'LC_ALL': 'C'}, timeout=2)
    except (OSError, subprocess.TimeoutExpired):
        return None
    if result.returncode == 0:
        return b'' if discard else result.stdout.strip()
    return None


def _time_machine():
    # Query only the switch and destination type, never a volume name or URL.
    if TIME_MACHINE.is_symlink():
        return 'unknown', '자동 백업 설정 조회 불가'
    if not TIME_MACHINE.is_file():
        return 'unconfigured', '자동 백업 설정 미확인'
    auto = _local('/usr/bin/plutil', '-extract', 'AutoBackup', 'raw', '-expect', 'bool', '-o', '-', str(TIME_MACHINE))
    if auto == b'false':
        return 'different', '자동 백업 꺼짐'
    if auto != b'true':
        return 'unknown', '자동 백업 설정 조회 불가'
    if _local('/usr/bin/plutil', '-type', 'Destinations.0', str(TIME_MACHINE)) != b'dictionary':
        return 'unknown', '자동 백업 켜짐 · 대상 설정 미확인'
    return 'ready', '자동 백업 켜짐 · 대상 등록 확인'


def _xprotect():
    # Only the system status query; no update check or scan.
    raw = _local(str(XPROTECT), 'status', '--json') if _executable(XPROTECT) else None
    try:
        state = json.loads(raw or b'{}')
    except ValueError:
        state = None
    if isinstance(state, dict):
        flags = [state.get('xprotect_'+key+'_scans') for key in ('launch', 'background')]
        if any(flag is False for flag in flags):
            return 'different', '실행 시 또는 백그라운드 검사 꺼짐'
        if all(flag is True for flag in flags):
            return 'ready', '실행 시·백그라운드 검사 설정 켜짐'
    return 'unknown', '검사 설정 조회 불가'


def _registered(product):
    # JVM services cannot be identified from the generic java process name.
    labels = {'jenkins': ('jenkins', 'jenkins-lts'), 'elastic': ('elasticsearch', 'elasticsearch-full')}
    for name in labels.get(product, ()):
        for domain in ('gui/'+str(os.getuid()), 'system'):
            if _local('/bin/launchctl', 'print', domain+'/homebrew.mxcl.'+name, discard=True) is not None:
                return True
    return False


def _check(product, running):
    active = any(name in running for name in PRODUCTS[product][2])
    if active:
        if product == 'alloy' and not _installation(product):
            return 'unknown', '같은 이름의 프로세스 · Grafana Alloy 여부 미확인'
        return 'ready', '제품 프로세스 실행 확인'
    installed = _installation(product)
    if not installed:
        return 'missing', '로컬 설치 미확인'
    if product == 'time-machine':
        return _time_machine()
    if product == 'xprotect':
        return _xprotect()
    if _registered(product):
        return 'ready', 'Homebrew 서비스 등록 확인 · 실행 미확인'
    return 'unknown', installed+' · 실행 미확인'


def inspect(ids, choices=None):
    """Prefer active/configured products, but never substitute for a selected product."""
    selected = {}
    for key in ids:
        product = (choices or {}).get(key)
        if key not in GROUPS or (product is not None and product not in GROUPS[key]):
            raise ValueError('운영 점검 항목과 제품 선택을 확인하세요.')
        selected[key] = (product,) if product is not None else GROUPS[key]
    # macOS ucomm is the short executable name only, not a path or command line.
    names = {name for products in selected.values() for product in products for name in PRODUCTS[product][2]}
    running = set()
    if names:
        output = _local('/bin/ps', '-A', '-o', 'ucomm=')
        if output:
            running = names.intersection(line.strip() for line in output.decode(errors='replace').splitlines())
    rows = {}
    priority = ('missing', 'unconfigured', 'unknown', 'different', 'ready')
    for key, products in selected.items():
        best = None
        for product in products:
            title, _, _, limit = PRODUCTS[product]
            try:
                state, evidence = _check(product, running)
            except OSError:
                state, evidence = 'unknown', '로컬 정보 조회 불가'
            if best is None or priority.index(state) > priority.index(best[0]):
                best = state, f'{title} · {evidence} · {limit}'
            if state == 'ready':
                break
        if len(products) > 1 and best[0] == 'missing':
            best = 'missing', ', '.join(PRODUCTS[p][0].split(' · ')[0] for p in products)+' · 로컬 설치 미확인'
        rows[key] = best
    return rows
