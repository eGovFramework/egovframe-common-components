"""Read-only eGovFrame 5.0 inventory; never start a tool or probe a service."""
import os
from pathlib import Path
import re

HOME = Path.home()
APPLICATIONS = Path('/Applications')
BREW = Path('/opt/homebrew')
SYSTEM = {'curl': Path('/usr/bin/curl'), 'log': Path('/usr/bin/log'),
          'launchctl': Path('/bin/launchctl')}
APPS = {'ide': ('eGovFrame*', 'Eclipse', 'Visual Studio Code'),
        'notify': ('Slack', 'Microsoft Teams', 'Discord', 'Mattermost', 'Zoom.us')}
# Maven group path, artifact selector, minimum release, optional required major/minor.
LIBRARIES = {
    'junit': (('org/junit/jupiter', 'junit-jupiter*', (5,), ()),
              ('junit', 'junit', (4,), ())),
    'rte': (('org/egovframe/rte', 'egovframe-rte-*', (5, 0), (5, 0)),
            ('org/egovframe/rte', 'org.egovframe.rte.*', (5, 0), (5, 0))),
    'spring-mvc': (('org/springframework', 'spring-webmvc', (6,), ()),),
    'mybatis': (('org/mybatis', 'mybatis', (3,), ()),),
    'tomcat': (('org/apache/tomcat/embed', 'tomcat-embed-core', (10, 1), ()),
               ('org/apache/tomcat', 'tomcat-catalina', (10, 1), ())),
}


def _java(key, active):
    if active is None:
        return 'unknown', 'mise 활성 JDK 조회 불가'
    version = active.get('java')
    if not version:
        return 'missing', 'mise 활성 JDK 없음'
    match = re.fullmatch(r'(?:[a-zA-Z][\w-]*?-)?(?:1\.)?(\d+)(?:\.\d+)*(?:\+[\w.]+)?', version)
    if not match:
        return 'unknown', 'mise JDK 버전 판독 불가'
    major = int(match[1])
    ok = major == 21 if key == 'jdk21' else major >= 17
    return ('ready' if ok else 'different'), f'mise 활성 JDK {major}'


def _executable(path):
    return path.is_file() and os.access(path, os.X_OK)


def _app(key):
    for root in (APPLICATIONS, HOME/'Applications'):
        for name in APPS[key]:
            for app in root.glob(name+'.app'):
                if any(_executable(p) for p in (app/'Contents/MacOS').glob('*')):
                    note = '플러그인 미확인' if key == 'ide' else '연결 미확인'
                    return 'ready', f'{app.stem} 앱 · {note}'
    return 'missing', '응용 프로그램 폴더에 앱 미확인'


def _monitor():
    for name in ('prometheus', 'grafana', 'grafana-server', 'node_exporter'):
        if _executable(BREW/'bin'/name):
            return 'ready', f'{name} 실행 파일 · 가동 미확인'
    return 'missing', 'Homebrew 모니터링 실행 파일 미확인'


def _versions(key):
    if key == 'tomcat':
        for formula in ('tomcat', 'tomcat@10', 'tomcat@9'):
            folder = BREW/'opt'/formula
            if _executable(folder/'libexec/bin/catalina.sh'):
                yield folder.resolve().name.split('_')[0], 'Homebrew Tomcat', (10, 1), ()
    repo = HOME/'.m2/repository'
    for group, pattern, minimum, prefix in LIBRARIES[key]:
        for artifact in (repo/group).glob(pattern):
            for version in artifact.glob('[0-9]*'):
                jar = version/f'{artifact.name}-{version.name}.jar'
                if jar.is_file() and jar.stat().st_size:
                    yield version.name, f'Maven 캐시 {artifact.name}', minimum, prefix


def _library(key):
    best = None
    unparsed = False
    for label, source, minimum, prefix in _versions(key):
        if not re.fullmatch(r'\d+(?:\.\d+)*', label):
            unparsed = True
            continue
        version = tuple(map(int, label.split('.')))
        compatible = version >= minimum and version[:len(prefix)] == prefix
        if best is None or (compatible, version) > best[:2]:
            best = compatible, version, f'{source} {label} · 구동 미확인'
    if best:
        return ('ready' if best[0] else 'different'), best[2]
    if unparsed:
        return 'unknown', '로컬 패키지 정식 버전 미확인'
    location = 'Homebrew·Maven 캐시' if key == 'tomcat' else 'Maven 캐시'
    return 'missing', location+'에서 패키지 미확인'


def _check(key, active):
    if key in ('jdk21', 'jdk17'):
        return _java(key, active)
    if key in APPS:
        return _app(key)
    if key in LIBRARIES:
        return _library(key)
    if key in SYSTEM:
        if _executable(SYSTEM[key]):
            return 'ready', f'macOS {key} 실행 파일 확인'
        return 'missing', f'macOS {key} 실행 파일 미확인'
    if key == 'monitor':
        return _monitor()
    raise ValueError('지원하지 않는 전자정부 표준프레임워크 점검 항목')


def inspect(ids, active):
    results = {}
    for key in ids:
        try:
            results[key] = _check(key, active)
        except OSError:
            results[key] = 'unknown', '로컬 설치 정보 조회 불가'
    return results
