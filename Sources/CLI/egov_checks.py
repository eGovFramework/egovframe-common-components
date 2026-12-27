"""Read-only eGovFrame inventory and explicitly approved Maven cache preparation."""
from contextlib import closing
import hashlib
from http.client import HTTPException, HTTPSConnection
import os
from pathlib import Path
import re
import stat
import struct
import uuid
from zipfile import BadZipFile, ZIP_DEFLATED, ZIP_STORED, ZipFile
import zlib

import local_ai
import ops
import runtime_checks as runtime
from workbench import require

HOME = Path.home()
BREW = Path('/opt/homebrew')
SYSTEM = {'curl': Path('/usr/bin/curl'), 'log': Path('/usr/bin/log'),
          'launchctl': Path('/bin/launchctl')}
# Maven group path, artifact selector, minimum release, optional required major/minor.
LIBRARIES = {
    'junit': (('org/junit/jupiter', 'junit-jupiter*', (5,), ()),
              ('junit', 'junit', (4,), ())),
    'rte': (('org/egovframe/rte', 'egovframe-rte-*', (5, 0), (5, 0)),
            ('org/egovframe/rte', 'org.egovframe.rte.*', (5, 0), (5, 0))),
    'spring-mvc': (('org/springframework', 'spring-webmvc', (6,), ()),),
    'mybatis': (('org/mybatis', 'mybatis', (3,), ()),),
    'jpa': (('jakarta/persistence', 'jakarta.persistence-api', (3,), ()),
            ('org/hibernate/orm', 'hibernate-core', (6,), ()),
            ('org/springframework/data', 'spring-data-jpa', (3,), ())),
    'jdbc': (('org/springframework', 'spring-jdbc', (6,), ()),
             ('org/postgresql', 'postgresql', (), ()),
             ('org/mariadb/jdbc', 'mariadb-java-client', (), ()),
             ('com/mysql', 'mysql-connector-j', (), ()),
             ('com/oracle/database/jdbc', 'ojdbc*', (), ())),
    'embedded': (('org/apache/tomcat/embed', 'tomcat-embed-core', (10, 1), ()),
                 ('org/eclipse/jetty', 'jetty-server', (12,), ()),
                 ('io/undertow', 'undertow-servlet', (2, 3), ())),
}
CLASSES = {
    'junit': 'org/junit/Test',
    'junit-jupiter-api': 'org/junit/jupiter/api/Test',
    'junit-jupiter-engine': 'org/junit/jupiter/engine/JupiterTestEngine',
    'junit-jupiter-params': 'org/junit/jupiter/params/ParameterizedTest',
    'junit-jupiter-migrationsupport': 'org/junit/jupiter/migrationsupport/rules/EnableRuleMigrationSupport',
    'spring-webmvc': 'org/springframework/web/servlet/DispatcherServlet',
    'mybatis': 'org/apache/ibatis/session/SqlSession',
    'jakarta.persistence-api': 'jakarta/persistence/EntityManager',
    'hibernate-core': 'org/hibernate/Session',
    'spring-data-jpa': 'org/springframework/data/jpa/repository/JpaRepository',
    'spring-jdbc': 'org/springframework/jdbc/core/JdbcTemplate',
    'postgresql': 'org/postgresql/Driver',
    'mariadb-java-client': 'org/mariadb/jdbc/Driver',
    'mysql-connector-j': 'com/mysql/cj/jdbc/Driver',
    'ojdbc': 'oracle/jdbc/OracleDriver',
    'tomcat-embed-core': 'org/apache/catalina/startup/Tomcat',
    'jetty-server': 'org/eclipse/jetty/server/Server',
    'undertow-servlet': 'io/undertow/servlet/Servlets',
}


_JAR_LABELS = {
    'rte': 'eGovFrame RTE', 'spring-mvc': 'Spring MVC', 'mybatis': 'MyBatis',
    'jpa': 'JPA', 'jdbc': 'JDBC', 'embedded': '내장 WAS',
}
_RELEASE = re.compile(r'[0-9]{1,5}(?:\.[0-9]{1,5}){0,5}')
_PRERELEASE = re.compile(_RELEASE.pattern+r'-(?:SNAPSHOT|RC[0-9]{1,3}|M[0-9]{1,3})')
# Only public module coordinates may be echoed from wildcard matches.
_RTE_MODULES = frozenset("""
    ptl-mvc ptl-reactive psl-dataaccess psl-dataaccess-reactive psl-orm
    fdl-cmmn fdl-crypto fdl-excel fdl-filehandling fdl-idgnr fdl-logging
    fdl-property fdl-security fdl-string fdl-validator fdl-xml
    fdl-access fdl-excel-poi fdl-reactive fdl-websocket psl-reactive
    bat-core bat-support itm-integration itm-integration-webservice
""".split())
_RTE_PACKAGES = {
    prefix+module.replace('-', separator): 'rte/'+module.replace('-', '/')
    for module in _RTE_MODULES
    for prefix, separator in (('egovframe-rte-', '-'), ('org.egovframe.rte.', '.'))
}


def _java(key, active):
    version = (active or {}).get('java')
    if key == 'jdk17' and not version:
        return runtime.default_java()
    if active is None:
        return 'unknown', 'mise 활성 JDK 조회 불가'
    if not version:
        return 'missing', 'mise 활성 JDK 없음'
    match = re.fullmatch(r'(?:[a-zA-Z][\w-]*?-)?(?:1\.)?(\d+)(?:\.\d+)*(?:\+[\w.]+)?', version)
    if not match:
        return 'unknown', 'mise JDK 버전 판독 불가'
    major = int(match[1])
    ok = major == 21 if key == 'jdk21' else major >= 17
    return ('ready' if ok else 'different'), f'mise 활성 JDK {major}'


_CLASS_LIMIT = 1024 * 1024
# JVMS §§4.2–4.4. Slashes separate nonempty components of an internal name.
_CONSTANT_SIZE = {3: 4, 4: 4, 5: 8, 6: 8, 15: 3, 16: 2, 17: 4, 18: 4, 19: 2, 20: 2}
_INTERNAL_NAME = re.compile(rb'[^.;[/]+(?:/[^.;[/]+)*')
_FIELD_TYPE = re.compile(rb'\[{0,255}(?:[BCDFIJSZ]|L' + _INTERNAL_NAME.pattern + rb';)')
_FIELD_NAME = re.compile(rb'[^.;[/]+')
_METHOD_NAME = re.compile(rb'[^.;[/<>]+|<init>|<clinit>')


def _method_slots(descriptor):
    """Return argument slots excluding the receiver, or None for invalid syntax."""
    if not descriptor.startswith(b'('):
        return None
    pos, slots = 1, 0
    while not descriptor.startswith(b')', pos):
        argument = _FIELD_TYPE.match(descriptor, pos)
        if not argument:
            return None
        slots += 2 if descriptor[pos] in b'JD' else 1
        if slots > 255:
            return None
        pos = argument.end()
    pos += 1
    if _FIELD_TYPE.fullmatch(descriptor, pos) or (pos + 1 == len(descriptor) and descriptor.endswith(b'V')):
        return slots
    return None


def _class_structure(data, expected):
    """Check class and member references and table boundaries, not bytecode or linkage."""
    if not data.startswith(b'\xca\xfe\xba\xbe'):
        return False
    minor, major, count = struct.unpack_from('>HHH', data, 4)
    if major < 45 or (major >= 56 and minor not in (0, 65535)):
        return False
    pos = 10

    def u2():
        nonlocal pos
        value, = struct.unpack_from('>H', data, pos)
        pos += 2
        return value

    utf8 = {}
    classes = {}
    strings = []
    name_types = {}
    references = []
    index = 1
    while index < count:
        tag = data[pos]
        pos += 1
        if tag == 1:
            size = u2()
            value = data[pos:pos+size]
            # Modified UTF-8 encodes NUL in two bytes and supplementary characters as surrogates.
            if b'\0' in value or re.search(rb'[\xf0-\xff]', value):
                return False
            if not value.isascii():
                value.replace(b'\xc0\x80', b'\0').decode('utf-8', 'surrogatepass')
            utf8[index] = value
            pos += size
        elif tag == 7:
            classes[index] = u2()
        elif tag == 8:
            strings.append(u2())
        elif tag in (9, 10, 11):  # Fieldref, Methodref, InterfaceMethodref
            references.append((tag, u2(), u2()))
        elif tag == 12:
            name_types[index] = (u2(), u2())
        elif tag in _CONSTANT_SIZE:
            pos += _CONSTANT_SIZE[tag]
            if tag in (5, 6):  # Long and Double occupy two pool slots.
                index += 1
        else:
            return False
        index += 1

    if index != count or any(ref not in utf8 for ref in strings):
        return False

    # A large pool string may be referenced many times. Parse it once per role.
    checked_classes = set()
    for name in classes.values():
        if name not in checked_classes:
            value = utf8.get(name, b'')
            if not (_FIELD_TYPE if value.startswith(b'[') else _INTERNAL_NAME).fullmatch(value):
                return False
            checked_classes.add(name)

    def declared(index):
        return index in classes and not utf8[classes[index]].startswith(b'[')

    access, this, parent, interface_count = struct.unpack_from('>4H', data, pos)
    pos += 8
    if access & 0x0010 and access & (0x0200 | 0x0400):  # final interface or abstract class
        return False
    if not declared(this) or utf8[classes[this]] != expected or not declared(parent) or this == parent:
        return False
    interfaces = set()
    for _ in range(interface_count):
        index = u2()
        if not declared(index):
            return False
        name = utf8[classes[index]]
        if name in interfaces:
            return False
        interfaces.add(name)

    names = set()
    descriptors = {}

    def member(method, name_index, descriptor_index, flags=None):
        name = utf8.get(name_index, b'')
        if (method, name_index) not in names:
            if not (_METHOD_NAME if method else _FIELD_NAME).fullmatch(name):
                return False
            names.add((method, name_index))
        value = utf8.get(descriptor_index, b'')
        key = method, descriptor_index
        if key not in descriptors:
            slots = _method_slots(value) if method else (0 if _FIELD_TYPE.fullmatch(value) else None)
            if slots is None:
                return False
            descriptors[key] = slots
        if not method:
            return True
        if flags is not None and not flags & 0x0008 and descriptors[key] == 255:  # implicit this
            return False
        if name == b'<init>':
            return value.endswith(b'V') and (flags is None or not flags & 0x0008)
        if name == b'<clinit>':
            return flags is not None and value.endswith(b'V') and (major < 51 or (flags & 0x0008 and value == b'()V'))
        return True

    for tag, owner, pair in references:
        if owner not in classes or pair not in name_types or not member(tag != 9, *name_types[pair]):
            return False
        if tag == 11 and utf8[name_types[pair][0]] == b'<init>':
            return False

    def attributes():
        nonlocal pos
        for _ in range(u2()):
            name, size = struct.unpack_from('>HI', data, pos)
            if not utf8.get(name):
                return False
            pos += 6 + size
        return True

    for method in (False, True):  # fields, then methods
        signatures = set()
        for _ in range(u2()):
            flags, name, descriptor = struct.unpack_from('>3H', data, pos)
            pos += 6
            if not member(method, name, descriptor, flags) or not attributes():
                return False
            # A constant pool may contain multiple indices for the same UTF-8 value.
            signature = utf8[name], utf8[descriptor]
            if signature in signatures:
                return False
            signatures.add(signature)
    return attributes() and pos == len(data)


def _has_class(jar, name):
    try:
        with ZipFile(jar) as archive:
            if name.startswith('rte/'):
                package = 'org/egovframe/'+name+'/'
                info = next((entry for path, entry in archive.NameToInfo.items()
                             if path.startswith(package) and path.endswith('.class')), None)
            else:
                info = archive.NameToInfo.get(CLASSES[name]+'.class')
            if (not info or not 0 < info.file_size <= _CLASS_LIMIT or info.compress_size > 2 * _CLASS_LIMIT
                    or info.compress_type not in (ZIP_STORED, ZIP_DEFLATED) or info.flag_bits & 1):
                return False
            # Read just this entry through EOF so zipfile verifies its CRC.
            with archive.open(info) as stream:
                data = stream.read(info.file_size+1)
            return len(data) == info.file_size and _class_structure(data, info.filename[:-6].encode())
    except (BadZipFile, UnicodeError, OSError, EOFError, NotImplementedError, zlib.error,
            IndexError, struct.error):
        return False


_MYBATIS_VERSION = '3.5.19'
_MYBATIS_JAR = Path('org/mybatis/mybatis')/_MYBATIS_VERSION/f'mybatis-{_MYBATIS_VERSION}.jar'
_CENTRAL = 'repo.maven.apache.org'
# Maven Central mybatis-3.5.19.jar.sha256, verified against the release binary.
_MYBATIS_SHA256 = '93eea616ae355751bd5fbabb57f0732713fbe79f3196f33c51a0aeeb4255862a'
_MYBATIS_BYTES = 1819063


def _mybatis_download():
    try:
        # No redirects, Maven plugins, shell commands or user-supplied repositories.
        with closing(HTTPSConnection(_CENTRAL, timeout=20)) as client:
            client.request('GET', '/maven2/'+str(_MYBATIS_JAR))
            with client.getresponse() as response:
                require(response.status == 200, 'Maven Central에서 MyBatis JAR을 받지 못했습니다.')
                data = response.read(_MYBATIS_BYTES+1)
    except (OSError, HTTPException):
        raise ValueError('Maven Central 연결 실패 · 네트워크와 인증서를 확인하세요.') from None
    require(len(data) == _MYBATIS_BYTES and hashlib.sha256(data).hexdigest() == _MYBATIS_SHA256,
            'MyBatis JAR 크기 또는 SHA-256 불일치 · 저장하지 않았습니다.')
    return data


def _cache_identity(info):
    require(stat.S_ISDIR(info.st_mode) and info.st_uid == os.getuid() and not info.st_mode & 0o022,
            'Maven 캐시 폴더의 소유자·쓰기 권한·심볼릭 링크를 확인하세요.')
    return info.st_dev, info.st_ino


def _publish_mybatis(target, parents, data):
    # Anchor each operation to an open directory. A new path component since
    # confirmation, even a dangling symlink, must never redirect the write.
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    directory = os.open(HOME, flags)
    try:
        require(_cache_identity(os.fstat(directory)) == parents[0], '홈 폴더가 변경되었습니다.')
        for index, part in enumerate(target.parent.parts, 1):
            if index >= len(parents):
                os.mkdir(part, 0o700, dir_fd=directory)
            child = os.open(part, flags, dir_fd=directory)
            os.close(directory)
            directory = child
            identity = _cache_identity(os.fstat(directory))
            require(identity[0] == parents[0][0] and (index >= len(parents) or parents[index] == identity),
                    'Maven 캐시가 변경되었습니다. 다시 확인하세요.')
        temp = '.maru-'+uuid.uuid4().hex
        fd = os.open(temp, os.O_RDWR | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW, 0o600, dir_fd=directory)
        try:
            with os.fdopen(fd, 'w+b') as stream:
                stream.write(data)
                stream.flush()
                require(_has_class(stream, 'mybatis'), 'MyBatis JAR 필수 클래스 확인 실패')
                require(os.path.samestat(os.fstat(directory), (HOME/target.parent).lstat()) and
                        os.path.samestat(os.fstat(fd), os.stat(temp, dir_fd=directory, follow_symlinks=False)),
                        'Maven 캐시 경로가 변경되었습니다.')
                # Publish the complete binary atomically, never replace an existing JAR.
                os.link(temp, target.name, src_dir_fd=directory, dst_dir_fd=directory, follow_symlinks=False)
        finally:
            os.unlink(temp, dir_fd=directory)
    finally:
        os.close(directory)


def _cache_parents(target):
    directory = HOME
    parents = [_cache_identity(HOME.lstat())]
    for part in target.parent.parts:
        try:
            identity = _cache_identity((directory/part).lstat())
        except FileNotFoundError:
            break
        require(identity[0] == parents[0][0], '홈 폴더와 같은 볼륨의 Maven 캐시만 지원합니다.')
        parents.append(identity)
        directory /= part
    require(os.access(directory, os.W_OK | os.X_OK), 'Maven 캐시 폴더의 쓰기 권한을 확인하세요.')
    require(not os.path.lexists(HOME/target), '같은 버전의 파일이 이미 있습니다. 기존 파일을 유지합니다.')
    return parents


def prepare_mybatis(token=None):
    target = Path('.m2/repository')/_MYBATIS_JAR
    local_ai.require_online()
    try:
        parents = _cache_parents(target)
    except OSError:
        raise ValueError('Maven 캐시 경로·접근 권한을 확인하세요.') from None
    url = f'https://{_CENTRAL}/maven2/{_MYBATIS_JAR}'
    proof = ops.digest([url, _MYBATIS_SHA256, str(HOME/target), parents])
    if token is None:
        return dict(token=proof, message='\n'.join((
            f'MyBatis {_MYBATIS_VERSION} · Maven Central에서 JAR 한 개 다운로드',
            url, f'SHA-256: {_MYBATIS_SHA256}', f'저장: ~/{target}',
            '기존 버전은 유지합니다. 프로젝트 의존성·설정은 변경하지 않으며 실행하거나 배포하지 않습니다.')))
    require(token == proof, 'Maven 캐시가 변경되었습니다. 다시 확인하세요.')
    data = _mybatis_download()
    try:
        _publish_mybatis(target, parents, data)
    except OSError:
        raise ValueError('MyBatis 저장 실패 · Maven 캐시 경로·권한과 기존 파일을 확인하세요.') from None
    require(_has_class(HOME/target, 'mybatis'), '저장한 MyBatis JAR을 다시 확인하세요.')
    return dict(message=f'MyBatis {_MYBATIS_VERSION} · Maven 캐시 준비 완료 · 구동 미확인')


def _versions(key):
    repo = HOME/'.m2/repository'
    for group, pattern, minimum, prefix in LIBRARIES[key]:
        for artifact in sorted((repo/group).glob(pattern)):
            name = artifact.name
            if key == 'rte':
                name = _RTE_PACKAGES.get(name)
                if not name:
                    continue
            elif key == 'junit' and name not in CLASSES:
                continue
            elif pattern == 'ojdbc*':
                if not re.fullmatch(r'ojdbc[0-9]{1,2}', name):
                    continue
                name = 'ojdbc'
            for directory in sorted(artifact.glob('[0-9]*')):
                label = directory.name
                jar = directory/f'{artifact.name}-{label}.jar'
                if not jar.is_file():
                    continue
                version = tuple(map(int, label.split('.'))) if _RELEASE.fullmatch(label) else ()
                if not _has_class(jar, name):
                    yield 'unknown', version, jar, 'JAR 형식 또는 필수 클래스 확인 불가'
                    continue
                if not version:
                    yield 'unknown', (), jar, '정식 버전 확인 불가'
                    continue
                match = version >= minimum and version[:len(prefix)] == prefix
                detail = 'Maven 캐시 · 구동 미확인' if match else '기준 버전 불일치 · 구동 미확인'
                yield 'ready' if match else 'different', version, jar, detail


def jar_inventory():
    """One row per cached execution binary, or one absence per library family."""
    rows = []
    for key, label in _JAR_LABELS.items():
        start = len(rows)
        try:
            for state, version, jar, detail in _versions(key):
                artifact = jar.parent.parent.name
                release = jar.parent.name
                safe = version or _PRERELEASE.fullmatch(release)
                identity = jar.name if safe else f'{artifact}:unknown:{len(rows)-start}'
                rows.append(dict(id=identity, label=label, filename=jar.name if safe else '',
                                 version=release if safe else '', state=state, detail=detail))
        except OSError:
            rows.append(dict(id=key, label=label, filename='', version='', state='unknown',
                             detail='Maven 캐시 조회 불가'))
        else:
            if len(rows) == start:
                rows.append(dict(id=key, label=label, filename='', version='', state='missing',
                                 detail='Maven 캐시에서 JAR 미확인'))
    return rows


def _library(key):
    best = None
    unparsed = False
    for state, version, jar, _ in _versions(key):
        if state == 'unknown':
            unparsed = True
            continue
        compatible = state == 'ready'
        if best is None or (compatible, version) > best[:2]:
            label = {'rte': 'eGovFrame RTE', 'junit': 'JUnit'}.get(key, jar.parent.parent.name)
            best = compatible, version, f'Maven 캐시 {label} {jar.parent.name} · 구동 미확인'
    if best:
        return ('ready' if best[0] else 'different'), best[2]
    if unparsed:
        return 'unknown', 'Maven 캐시 정식 버전·바이너리 확인 불가'
    return 'missing', 'Maven 캐시에서 패키지 미확인'


def _check(key, active):
    if key in ('jdk21', 'jdk17'):
        return _java(key, active)
    if key in LIBRARIES:
        return _library(key)
    if key in SYSTEM:
        if runtime.executable(SYSTEM[key]):
            return 'ready', f'macOS {key} 실행 파일 확인'
        return 'missing', f'macOS {key} 실행 파일 미확인'
    raise ValueError('지원하지 않는 전자정부 표준프레임워크 점검 항목')


def inspect(ids, active, choices=None):
    ids = tuple(ids)
    choices = choices or {}
    products = runtime.inspect(ids, choices, HOME, BREW)
    results = {}
    for key in ids:
        try:
            if key == 'was' and choices.get(key) in (None, 'embedded') and products[key][0] != 'ready':
                state, detail = _library('embedded')
                if state != 'missing':
                    results[key] = 'unknown', '내장 WAS 후보 · '+detail+' · 배포 패키지 미확인'
                    continue
            results[key] = products[key] if key in products else _check(key, active)
        except OSError:
            results[key] = 'unknown', '로컬 설치 정보 조회 불가'
    return results
