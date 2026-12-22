"""Local runtime evidence. Never launch a product, inspect arguments or dial a service."""
from glob import iglob
import os
from pathlib import Path
import re
import subprocess

PRODUCTS = {
    'was': ('tomcat', 'jetty', 'embedded'),
    'database': ('postgres', 'mariadb', 'mysql', 'oracle'),
    'web-server': ('nginx', 'apache', 'caddy'),
    'container': ('docker', 'podman', 'orbstack'),
}
# Display name, server process names, server or desktop package executables.
SERVERS = {
    'postgres': ('PostgreSQL', ('postgres', 'postmaster'),
                 ('bin/postgres', 'opt/postgresql*/bin/postgres',
                  '/Applications/Postgres.app/Contents/Versions/latest/bin/postgres',
                  '/Library/PostgreSQL/*/bin/postgres')),
    'mariadb': ('MariaDB', ('mariadbd',), ('bin/mariadbd', 'opt/mariadb*/bin/mariadbd')),
    'mysql': ('MySQL', ('mysqld',), ('bin/mysqld', 'opt/mysql*/bin/mysqld', '/usr/local/mysql/bin/mysqld')),
    'oracle': ('Oracle Database', ('oracle',), ('/opt/oracle/product/*/*/bin/oracle',)),
    'nginx': ('Nginx', ('nginx',), ('bin/nginx', 'opt/nginx/bin/nginx')),
    'apache': ('Apache HTTP Server', ('httpd',), ('bin/httpd', 'opt/httpd/bin/httpd', '/usr/sbin/httpd')),
    'caddy': ('Caddy', ('caddy',), ('bin/caddy', 'opt/caddy/bin/caddy')),
    'docker': ('Docker', ('dockerd', 'com.docker.backend'),
               ('bin/dockerd', '/Applications/Docker.app/Contents/MacOS/com.docker.backend')),
    'podman': ('Podman', ('Podman Desktop',),
               ('/Applications/Podman Desktop.app/Contents/MacOS/Podman Desktop',)),
    'orbstack': ('OrbStack', ('OrbStack', 'OrbStack Helper'),
                 ('/Applications/OrbStack.app/Contents/MacOS/OrbStack',)),
}


def executable(path):
    return path.is_file() and os.access(path, os.X_OK)


def _query(*args):
    try:
        result = subprocess.run(args, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
                                stderr=subprocess.DEVNULL, timeout=3, check=False)
    except (OSError, subprocess.TimeoutExpired):
        return None
    if result.returncode == 0:
        return result.stdout.decode('utf-8', 'replace')
    if result.returncode == 1:
        return ''
    return None


def default_java():
    # /usr/bin/java may just be Apple's installation prompt. Use the selected
    # bundle's release metadata and require a compiler rather than accepting a JRE.
    location = _query('/usr/libexec/java_home', '-F')
    if location is None:
        return 'unknown', 'macOS 기본 JDK 조회 불가'
    root = Path(location.strip())
    if not root.is_absolute() or not all(executable(root/'bin'/tool) for tool in ('java', 'javac')):
        return 'missing', 'macOS 기본 JDK 미확인'
    release = root/'release'
    if release.is_file() and release.stat().st_size <= 65536:
        match = re.search(r'^JAVA_VERSION="(?:1\.)?([0-9]{1,3})(?:[._+][0-9._+]+)?"$',
                          release.read_text(errors='replace'), re.M)
        if match:
            major = int(match[1])
            return ('ready' if major >= 17 else 'different'), f'macOS 기본 JDK {major}'
    return 'unknown', 'macOS 기본 JDK 버전 판독 불가'


def _installed(brew, *patterns):
    for pattern in patterns:
        if '*' not in pattern:
            if executable(brew/pattern):
                return True
        else:
            if any(executable(Path(path)) for path in iglob(str(brew/pattern))):
                return True
    return False


def _server(product, processes, home, brew):
    label, commands, patterns = SERVERS[product]
    if processes is not None and any(name in processes for name in commands):
        return 'running', label+' 프로세스 실행 중 · 서비스 응답 미확인'
    if _installed(brew, *patterns):
        return 'ready', label+' 실행 파일 확인 · 구동 미확인'
    if product in ('docker', 'podman') and _installed(brew, 'bin/'+product, '/usr/local/bin/'+product):
        if product == 'podman' and any((home/'.config/containers/podman/machine').glob('*/*.json')):
            return 'ready', 'Podman CLI·가상 머신 구성 확인 · 구동 미확인'
        return 'unknown', label+' CLI만 확인 · 엔진 미확인'
    if processes is None:
        return 'unknown', label+' 설치 미확인 · 프로세스 조회 불가'
    return 'missing', label+' 로컬 서버 패키지·프로세스 미확인'


def _was(product, brew, listeners):
    if product == 'embedded':
        if listeners is None:
            return 'unknown', '내장 WAS 사용 정보 조회 불가'
        for prefix, label, minimum in (('tomcat-embed-core', 'Tomcat', (10, 1)),
                                       ('jetty-server', 'Jetty', (12,)),
                                       ('undertow-servlet', 'Undertow', (2, 3))):
            for jars in listeners:
                if 'start.jar' in jars or 'catalina.jar' in jars:
                    continue
                version = _jar_version(jars, prefix)
                if version and version >= minimum:
                    text = '.'.join(map(str, version))
                    return 'running', f'내장 {label} {text} 사용 중 · JVM 수신 확인 · 서비스 응답 미확인'
        return 'missing', '내장 WAS 사용 근거 미확인'
    if product == 'jetty':
        for jars in listeners or ():
            version = _jar_version(jars, 'jetty-server')
            if 'start.jar' in jars and version >= (12,):
                text = '.'.join(map(str, version))
                return 'running', f'Jetty {text} 외부 WAS 실행 중 · 서비스 응답 미확인'
    tomcat = product == 'tomcat'
    label, minimum = ('Tomcat', (10, 1)) if tomcat else ('Jetty', (12,))
    launcher = 'libexec/bin/catalina.sh' if tomcat else 'libexec/bin/jetty.sh'
    versions = []
    for folder in (brew/'opt').glob(product+'*'):
        if not re.fullmatch(product+r'(?:@[0-9.]+)?', folder.name):
            continue
        if not (executable(folder/launcher) or (not tomcat and (folder/'libexec/start.jar').is_file())):
            continue
        version = folder.resolve().name.split('_')[0]
        if re.fullmatch(r'[0-9]{1,3}(?:\.[0-9]{1,5}){1,3}', version):
            versions.append(tuple(map(int, version.split('.'))))
        else:
            versions.append(())
    if not versions:
        if listeners is None:
            return 'unknown', label+' 외부 WAS 설치 미확인 · 프로세스 조회 불가'
        if tomcat and any('catalina.jar' in jars and 'bootstrap.jar' in jars for jars in listeners):
            return 'unknown', 'Tomcat 외부 WAS 실행 중 · 버전 미확인'
        return 'missing', label+' 외부 WAS 패키지 미확인'
    best = max(versions)
    if not best:
        return 'unknown', label+' 외부 WAS 버전 미확인'
    version = '.'.join(map(str, best))
    return ('ready' if best >= minimum else 'different'), f'Homebrew {label} {version} · 구동 미확인'


def _jar_version(jars, prefix):
    versions = []
    for name in jars:
        match = re.fullmatch(prefix+r'-([0-9]{1,3}(?:\.[0-9]{1,5}){1,3})\.jar', name)
        if match:
            versions.append(tuple(map(int, match[1].split('.'))))
    return max(versions, default=())


def _listeners():
    # Only associate JARs and listening sockets belonging to the same JVM.
    # lsof's NUL fields prevent filenames containing newlines forging records.
    data = _query('/usr/sbin/lsof', '-nP', '-a', '-c', '/^java$/', '-FpnT0')
    if data is None:
        return None
    listeners = []
    jars = set()
    listening = False
    for field in data.split('\0'):
        field = field.lstrip('\n')
        if field.startswith('p'):
            if listening:
                listeners.append(jars)
            jars = set()
            listening = False
        elif field == 'TST=LISTEN':
            listening = True
        elif field.startswith('n/') and field.endswith('.jar'):
            jars.add(field.rsplit('/', 1)[-1])
    if listening:
        listeners.append(jars)
    return listeners


def _gradle(home, brew):
    if (_installed(brew, 'bin/gradle', 'opt/gradle*/bin/gradle', '/usr/local/bin/gradle')
            or executable(home/'.sdkman/candidates/gradle/current/bin/gradle')
            or _installed(home, '.local/share/mise/installs/gradle/*/bin/gradle')):
        return 'ready', 'Gradle 실행 파일 확인 · 빌드 미확인'
    return 'missing', 'Gradle 설치 미확인 · 프로젝트 Wrapper 제외'


def inspect(ids, choices, home, brew):
    results = {}
    listeners = _listeners() if 'was' in ids else None
    processes = None
    if any(key in ids for key in ('database', 'web-server', 'container')):
        output = _query('/bin/ps', '-A', '-o', 'comm=')
        if output:
            processes = {line.strip().rsplit('/', 1)[-1] for line in output.splitlines()}
    if 'gradle' in ids:
        try:
            results['gradle'] = _gradle(home, brew)
        except OSError:
            results['gradle'] = 'unknown', 'Gradle 설치 정보 조회 불가'
    for key, products in PRODUCTS.items():
        if key not in ids:
            continue
        selected = choices.get(key)
        if selected is not None:
            if selected not in products:
                raise ValueError('지원하지 않는 실행환경 제품')
            products = (selected,)
        rows = []
        for product in products:
            try:
                if key == 'was':
                    rows.append(_was(product, brew, listeners))
                else:
                    rows.append(_server(product, processes, home, brew))
            except OSError:
                rows.append(('unknown', '로컬 제품 정보 조회 불가'))
        # Prefer an active product over installed alternatives in automatic mode.
        ranks = ('missing', 'unknown', 'different', 'ready', 'running')
        state, detail = max(rows, key=lambda row: ranks.index(row[0]))
        if state == 'missing' and selected is None:
            labels = ('Tomcat', 'Jetty', '내장 WAS') if key == 'was' else tuple(SERVERS[p][0] for p in products)
            detail = '·'.join(labels)+' 로컬 설치·사용 근거 미확인'
        results[key] = ('ready' if state == 'running' else state), detail
    return results
