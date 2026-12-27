"""Local, opaque copies of a quiesced export. Never import, activate or run it."""
from contextlib import contextmanager
import ctypes
import errno
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import secrets
import stat
import subprocess
import sys
import time
import unicodedata
import uuid
from xml.parsers.expat import ExpatError

from workbench import require


_STATE = Path.home() / 'Library/Application Support/MARU WorkBench/restore-plans'
_LIBC = ctypes.CDLL(None, use_errno=True)
if sys.platform == 'darwin':
    _LIBC.acl_get_fd.restype = ctypes.c_void_p
_DIRECTORY = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
_READ = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
_CREATE = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW
_MAX_ENTRIES = 50000
_MAX_BYTES = 1 << 40
_MAX_MANIFEST = 16 << 20
_TTL = 300
_CHANGED = '선택한 대상 또는 내용이 바뀌었습니다. 쓰기를 중지하고 다시 검토하세요.'
_BROKEN = '사본 목록·세대·파일이 일치하지 않습니다. 독립 보관한 기록과 대조하세요.'
_UNSAFE = '링크·특수 파일·중첩 볼륨·모호한 이름은 지원하지 않습니다.'
_PRIVATE = '소유자만 접근할 수 있는 전용 저장 공간을 선택하세요.'
_EXPIRED = '이미 사용했거나 만료된 승인입니다. 대상을 다시 검토하세요.'
_LIMIT = '내보낸 자료의 파일 수·경로·크기 한도를 초과했습니다.'
_MEDIA = '암호화된 외장 APFS 사본과 별도 물리 디스크의 내보내기·격리 폴더가 필요합니다.'


def _encode(obj):
    return json.dumps(obj, ensure_ascii=False, sort_keys=True, separators=(',', ':')).encode()


def _digest(data):
    return hashlib.sha256(data).hexdigest()


def _object(data):
    try:
        obj = json.loads(data.decode())
        require(type(obj) is dict and _encode(obj) == data, _BROKEN)
        return obj
    except (ValueError, RecursionError):
        raise ValueError(_BROKEN) from None


def _name(value):
    require(value not in ('', '.', '..') and len(value.encode()) <= 255
            and not any(unicodedata.category(c) in ('Cc', 'Cs') or c in '\u202a\u202b\u202c\u202d\u202e\u2066\u2067\u2068\u2069' for c in value), _UNSAFE)
    return unicodedata.normalize('NFC', value)


def _path(value):
    require(isinstance(value, str) and value.startswith('/') and len(value.encode()) < 1024,
            '기존 폴더의 절대 경로를 선택하세요.')
    parts = tuple(_name(p).casefold() for p in value[1:].split('/'))
    protected = tuple(unicodedata.normalize('NFC', p).casefold() for p in _STATE.parent.parts[1:])
    require(parts[:len(protected)] != protected and protected[:len(parts)] != parts,
            '앱 상태·승인 저장소와 분리된 서비스 내보내기 폴더를 선택하세요.')
    return value


def _identity(info):
    return info.st_dev, info.st_ino


def _revision(info):
    return (*_identity(info), info.st_uid, info.st_gid, info.st_mode, info.st_nlink,
            info.st_size, info.st_mtime_ns, info.st_ctime_ns)


def _private(fd, directory):
    info = os.fstat(fd)
    require(info.st_uid == os.geteuid() and stat.S_IMODE(info.st_mode) == (0o700 if directory else 0o600), _PRIVATE)
    if sys.platform == 'darwin':
        # POSIX mode alone doesn't rule out inherited grants on APFS.
        acl = _LIBC.acl_get_fd(fd)
        if acl:
            _LIBC.acl_free(ctypes.c_void_p(acl))
            raise ValueError(_PRIVATE)
        require(ctypes.get_errno() == errno.ENOENT, _PRIVATE)


@contextmanager
def _directory(path, create=False):
    fd = os.open('/', _DIRECTORY)
    ancestors = []
    try:
        for part in Path(path).parts[1:]:
            ancestors.append(_identity(os.fstat(fd)))
            if create:
                try:
                    os.mkdir(part, 0o700, dir_fd=fd)
                except FileExistsError:
                    pass
            child = os.open(part, _DIRECTORY, dir_fd=fd)
            os.close(fd)
            fd = child
        yield fd, ancestors
    finally:
        os.close(fd)


def _check_path(path, fd):
    with _directory(path) as (current, _):
        require(os.path.samestat(os.fstat(current), os.fstat(fd)), _CHANGED)


@contextmanager
def _child(parent, name, directory, create=False, private=False, old=None, created=None):
    if create:
        if directory:
            os.mkdir(name, 0o700, dir_fd=parent)
        flags = _DIRECTORY if directory else _CREATE
    else:
        if old is None:
            old = os.stat(name, dir_fd=parent, follow_symlinks=False)
        require(stat.S_ISDIR(old.st_mode) if directory else stat.S_ISREG(old.st_mode) and old.st_nlink == 1, _UNSAFE)
        flags = _DIRECTORY if directory else _READ
    fd = os.open(name, flags, 0o600, dir_fd=parent)
    try:
        info = os.fstat(fd)
        require(info.st_dev == os.fstat(parent).st_dev and (directory or info.st_nlink == 1), _UNSAFE)
        if not create:
            require(_revision(info) == _revision(old), _CHANGED)
        if create or private:
            _private(fd, directory)
        if created is not None:
            created.add(_identity(info))
        yield fd
        current = os.stat(name, dir_fd=parent, follow_symlinks=False)
        require(os.path.samestat(info, current) and (directory or current.st_nlink == 1), _CHANGED)
        if create:
            os.fsync(fd)
        else:
            require(_revision(info) == _revision(current), _CHANGED)
    finally:
        os.close(fd)


def _write(fd, data):
    view = memoryview(data)
    while view:
        count = os.write(fd, view)
        require(count > 0, '저장 장치에 기록하지 못했습니다.')
        view = view[count:]


def _read(parent, name, limit):
    with _child(parent, name, False, private=True) as fd:
        info = os.fstat(fd)
        require(0 < info.st_size <= limit, _BROKEN)
        with os.fdopen(fd, 'rb', closefd=False) as stream:
            data = stream.read(info.st_size + 1)
        require(len(data) == info.st_size, _CHANGED)
        return data, _revision(info)


def _copy(fd, size, output):
    digest = hashlib.sha256()
    while size:
        block = os.read(fd, min(size, 1 << 20))
        require(block, _CHANGED)
        digest.update(block)
        if output is not None:
            _write(output, block)
        size -= len(block)
    require(not os.read(fd, 1), _CHANGED)
    return digest.hexdigest()


class _Tree:
    """Descriptor-relative inventory. A revision-only pass doesn't read file contents."""
    def __init__(self, root, output=None, *, private=False, hashing=True, expected=None, created=None):
        self.entries = {}
        self.expected = expected
        self.created = created
        self.size = self.files = self.longest = 0
        self.revision = hashlib.sha256()
        self.private = private
        self.hashing = hashing
        self._visit(root, '', True, output)

    def _visit(self, fd, path, directory, output):
        info = os.fstat(fd)
        self.revision.update(_encode([path, _revision(info)]))
        size = 0 if directory else info.st_size
        self.size += size
        self.longest = max(self.longest, len(path.encode()))
        require(self.size <= _MAX_BYTES and self.longest < 1024 and path.count('/') < 32, _LIMIT)
        entry = dict(mode=stat.S_IMODE(info.st_mode), size=size, sha256=None)
        if self.expected is not None:
            approved = self.expected.get(path)
            require(approved is not None and approved['size'] == size and approved['mode'] == entry['mode']
                    and (approved['sha256'] is None) == directory, _CHANGED)
        self.entries[path] = entry
        if directory:
            names = {}
            with os.scandir(fd) as children:
                for child in children:
                    normalized = _name(child.name)
                    key = normalized.casefold()
                    require(key not in names, _UNSAFE)
                    require(len(names) + len(self.entries) <= _MAX_ENTRIES, _LIMIT)
                    names[key] = normalized, child.name
            for normalized, name in sorted(names.values()):
                require(len(self.entries) <= _MAX_ENTRIES, _LIMIT)
                rel = path + '/' + normalized if path else normalized
                old = os.stat(name, dir_fd=fd, follow_symlinks=False)
                is_dir = stat.S_ISDIR(old.st_mode)
                with _child(fd, name, is_dir, private=self.private, old=old) as src:
                    if output is None:
                        self._visit(src, rel, is_dir, None)
                    else:
                        with _child(output, name, is_dir, create=True, created=self.created) as dst:
                            self._visit(src, rel, is_dir, dst)
        else:
            self.files += 1
            entry['sha256'] = _copy(fd, size, output) if self.hashing else ''
        require(_revision(info) == _revision(os.fstat(fd)), _CHANGED)


class _Differences:
    def __init__(self, expected, actual):
        self.missing = self.changed = self.modes = self.lost_execution = 0
        for path, entry in expected.items():
            other = actual.get(path)
            if other is None:
                self.missing += 1
                continue
            if entry['sha256'] != other['sha256'] or entry['size'] != other['size']:
                self.changed += 1
            # A changed file can also lose permissions. Directory search bits aren't file execution.
            if entry['mode'] == other['mode'] or (entry['sha256'] is None) != (other['sha256'] is None):
                continue
            self.modes += 1
            if entry['sha256'] is not None and entry['mode'] & 0o111 and not other['mode'] & 0o111:
                self.lost_execution += 1
        self.extra = len(actual) - len(expected) + self.missing
        self.contents_match = not (self.changed or self.missing or self.extra)


def _backup(root, backup_id, output=None, *, hashing=True, expected=None, created=None):
    _private(root, True)
    before = _revision(os.fstat(root))
    with os.scandir(root) as children:
        names = {'data', 'manifest.json'}
        for child in children:
            require(child.name in names, _BROKEN)
            names.remove(child.name)
        require(not names, _BROKEN)
    raw, revision = _read(root, 'manifest.json', _MAX_MANIFEST)
    require(_digest(raw) == backup_id, _BROKEN)
    manifest = _object(raw)
    require(manifest.keys() == {'version', 'nonce', 'createdAt', 'rehearsal', 'entries'}
            and type(manifest['version']) is int and manifest['version'] == 1
            and isinstance(manifest['nonce'], str) and re.fullmatch('[0-9a-f]{32}', manifest['nonce'])
            and type(manifest['rehearsal']) is bool and type(manifest['createdAt']) is int
            and 0 < manifest['createdAt'] <= 253402300799 and isinstance(manifest['entries'], dict), _BROKEN)
    # Manifest keys are never used for filesystem operations. Walk the actual tree instead.
    with _child(root, 'data', True, private=True) as data:
        tree = _Tree(data, output, private=True, hashing=hashing, expected=expected, created=created)
    require(tree.files and tree.entries.keys() == manifest['entries'].keys(), _BROKEN)
    for path, item in manifest['entries'].items():
        actual = tree.entries[path]
        require(isinstance(item, dict) and item.keys() == actual.keys()
                and type(item['mode']) is int and 0 <= item['mode'] <= 0o7777
                and type(item['size']) is int and item['size'] == actual['size']
                and (not hashing or item['sha256'] == actual['sha256']), _BROKEN)
    require(before == _revision(os.fstat(root)), _CHANGED)
    tree.revision.update(_encode([before, revision, backup_id]))
    return tree, manifest


def _space(fd, tree, path, kind):
    stats = os.fstatvfs(fd)
    count = len(tree.entries) + 2
    needed = tree.size + count * max(stats.f_frsize, 4096) + _MAX_MANIFEST + (64 << 20)
    require(stats.f_bavail * stats.f_frsize >= needed and (not stats.f_files or stats.f_favail >= count),
            '대상 볼륨에 자료와 검증용 여유 공간이 부족합니다. 이전 사본을 보존하세요.')
    require(len(path.encode()) + tree.longest + (85 if kind == 'backup' else 49) < 1024, _LIMIT)


def _volume_id(fd):
    # fgetattrlist: ATTR_VOL_INFO | ATTR_VOL_UUID, bound to the opened selection.
    attrs = (ctypes.c_uint32 * 6)(5, 0, 0x80040000, 0, 0, 0)
    reply = ctypes.create_string_buffer(20)
    require(_LIBC.fgetattrlist(fd, attrs, reply, 20, 0) == 0 and any(reply.raw[4:]), _MEDIA)
    return str(uuid.UUID(bytes=reply.raw[4:])).upper()


def _diskutil(*args):
    raw = subprocess.check_output(['/usr/sbin/diskutil', *args], stdin=subprocess.DEVNULL,
                                  stderr=subprocess.DEVNULL, timeout=10)
    try:
        obj = plistlib.loads(raw)
    except (ValueError, ExpatError, plistlib.InvalidFileException):
        raise ValueError(_MEDIA) from None
    require(isinstance(obj, dict), _MEDIA)
    return obj


def _physical(containers, volume_id, backup):
    matches = [(container, volume) for container in containers for volume in container['Volumes']
               if volume['APFSVolumeUUID'].upper() == volume_id]
    require(len(matches) == 1, _MEDIA)
    container, volume = matches[0]
    device = volume['DeviceIdentifier']
    require(re.fullmatch(r'disk[0-9]+s[0-9]+', device), _MEDIA)
    require(_diskutil('info', '-plist', device).get('GlobalPermissionsEnabled') is True, _PRIVATE)
    if backup:
        require(volume.get('FileVault') is True and not volume.get('Locked')
                and not volume.get('CryptoMigrationOn'), _MEDIA)
    disks = set()
    for store in container['PhysicalStores']:
        match = re.fullmatch(r'(disk[0-9]+)(?:s[0-9]+)?', store['DeviceIdentifier'])
        require(match, _MEDIA)
        disk = match[1]
        info = _diskutil('info', '-plist', disk)
        require(info.get('VirtualOrPhysical') == 'Physical' and (not backup or info.get('Internal') is False), _MEDIA)
        disks.add(disk)
    require(disks, _MEDIA)
    return sorted(disks)


def _media(source, destination, kind, rehearsal):
    if rehearsal:
        return 'synthetic'
    require(sys.platform == 'darwin', _MEDIA)
    try:
        source_id, destination_id = _volume_id(source), _volume_id(destination)
        require(source_id != destination_id, _MEDIA)
        containers = _diskutil('apfs', 'list', '-plist')['Containers']
        first = _physical(containers, source_id, kind == 'restore')
        second = _physical(containers, destination_id, kind == 'backup')
        require(set(first).isdisjoint(second), _MEDIA)
        return [source_id, destination_id, first, second]
    except (KeyError, AttributeError, TypeError, OSError, subprocess.SubprocessError):
        raise ValueError(_MEDIA) from None


def _clock():
    if sys.platform == 'darwin':
        boot = subprocess.check_output(['/usr/sbin/sysctl', '-n', 'kern.bootsessionuuid'],
                                       stdin=subprocess.DEVNULL, stderr=subprocess.DEVNULL, timeout=2, text=True)
    else:
        boot = Path('/proc/sys/kernel/random/boot_id').read_text('ascii')
    require(boot.strip(), _EXPIRED)
    # macOS system Python 3.9 rebases time.monotonic_ns() for every new CLI process.
    return [boot.strip(), time.time_ns(), time.clock_gettime_ns(time.CLOCK_MONOTONIC)]


def _prune(parent):
    cutoff = time.time_ns() - _TTL * 10**9
    with os.scandir(parent) as files:
        for file in files:
            if not re.fullmatch('dr-[0-9a-f]{64}', file.name):
                continue
            try:
                info = file.stat(follow_symlinks=False)
                if stat.S_ISREG(info.st_mode) and info.st_nlink == 1 and info.st_mtime_ns < cutoff:
                    os.unlink(file.name, dir_fd=parent)
            except FileNotFoundError:
                continue


def _issue(proof, backup_id, nonce, created):
    data = _encode(dict(proof=proof, backupID=backup_id, nonce=nonce, createdAt=created, clock=_clock()))
    token = _digest(data)
    with _directory(_STATE, create=True) as (parent, _):
        _private(parent, True)
        _prune(parent)
        with _child(parent, 'dr-' + _digest(token.encode()), False, create=True) as fd:
            _write(fd, data)
    return token


def _consume(token):
    require(isinstance(token, str) and re.fullmatch('[0-9a-f]{64}', token), _EXPIRED)
    name = 'dr-' + _digest(token.encode())
    try:
        with _directory(_STATE) as (parent, _):
            _private(parent, True)
            data, _ = _read(parent, name, 2048)
            require(_digest(data) == token, _EXPIRED)
            # Only the caller winning unlink may proceed, even across CLI processes.
            os.unlink(name, dir_fd=parent)
            os.fsync(parent)
    except FileNotFoundError:
        raise ValueError(_EXPIRED) from None
    plan = _object(data)
    clock = plan.get('clock')
    require(isinstance(clock, list) and len(clock) == 3 and isinstance(clock[0], str)
            and type(clock[1]) is int and type(clock[2]) is int and type(plan.get('createdAt')) is int
            and all(isinstance(plan.get(key), str) and re.fullmatch(pattern, plan[key])
                    for key, pattern in [('proof', '[0-9a-f]{64}'), ('backupID', '[0-9a-f]{64}'),
                                         ('nonce', '[0-9a-f]{32}')]), _EXPIRED)
    return plan


def _fresh(plan):
    boot, wall, mono = _clock()
    old_boot, old_wall, old_mono = plan['clock']
    elapsed, running = wall - old_wall, mono - old_mono
    require(boot == old_boot and 0 <= elapsed < _TTL * 10**9 and 0 <= running < _TTL * 10**9
            and abs(elapsed - running) < 5 * 10**9, _EXPIRED)


def _publish(parent, stage, final):
    if sys.platform == 'darwin':
        rename, flags = _LIBC.renameatx_np, 4  # RENAME_EXCL
    else:
        rename, flags = _LIBC.renameat2, 1  # RENAME_NOREPLACE
    if rename(parent, os.fsencode(stage), parent, os.fsencode(final), flags):
        raise ValueError('새 폴더를 게시하지 못했습니다. 기존 대상은 덮어쓰지 않습니다.')


def _discard(parent, name, fd, created):
    # A failed copy grants no authority to remove replacements or late additions.
    require(os.path.samestat(os.fstat(fd), os.stat(name, dir_fd=parent, follow_symlinks=False)), _CHANGED)
    for child in os.listdir(fd):
        info = os.stat(child, dir_fd=fd, follow_symlinks=False)
        require(_identity(info) in created, _CHANGED)
        if stat.S_ISDIR(info.st_mode):
            nested = os.open(child, _DIRECTORY, dir_fd=fd)
            try:
                require(os.path.samestat(os.fstat(nested), info), _CHANGED)
                _discard(fd, child, nested, created)
            finally:
                os.close(nested)
        else:
            require(stat.S_ISREG(info.st_mode) and info.st_nlink == 1, _UNSAFE)
            os.unlink(child, dir_fd=fd)
    os.rmdir(name, dir_fd=parent)


def _row(key, title, status, detail, warning=False):
    return dict(id=key, title=title, status=status, detail=detail, warning=warning)


def _result(tree, manifest, backup_id, message, **fields):
    rehearsal = manifest['rehearsal']
    stamp = time.strftime('%Y-%m-%d %H:%M:%S UTC', time.gmtime(manifest['createdAt']))
    rows = [_row('generation', '사본 세대', stamp, backup_id),
            _row('inventory', '내보내기 목록', f'{tree.files:,}개 파일', f'{tree.size:,}바이트 · SHA-256 · 빈 폴더 포함'),
            _row('scope', '검증 범위', '모의 자료 전용' if rehearsal else '파일 대조만',
                 ('매체 독립성·암호화 미검증 · 실제 자료 사용 금지 · 인수 증거 제외' if rehearsal else
                  '별도로 보관한 세대 ID와 대조하세요. 기능·권한·복구 목표는 별도 검증이 필요합니다.'), True)]
    return dict(message=message, rows=rows, backupID=backup_id, rehearsal=rehearsal, **fields)


def _report_permissions(result, diff, *, planned=False):
    title = '복원 시 예상 권한 차이' if planned else '권한 차이'
    status = f'{diff.modes:,}건'
    summary = f'{title} {status}'
    detail = '원래 내보내기와 같은 종류의 파일·폴더에서 POSIX 권한을 대조합니다. 격리 복원은 원래 권한을 적용하지 않고 파일 0600·폴더 0700으로 제한합니다.'
    if diff.lost_execution:
        impact = f'파일 {diff.lost_execution:,}개는 실행 권한을 잃어 직접 실행할 수 없습니다.'
        summary += f' · {impact}'
        detail = f'{impact} {detail}'
    result['message'] += f'\n{summary}'
    result['rows'].append(_row('modes', title, status, detail, diff.modes != 0))


def _compare(src, dst, backup_id):
    tree, manifest = _backup(src, backup_id)
    actual = _Tree(dst)
    diff = _Differences(manifest['entries'], actual.entries)
    require(tree.revision.digest() == _backup(src, backup_id, hashing=False)[0].revision.digest()
            and actual.revision.digest() == _Tree(dst, hashing=False).revision.digest(), _CHANGED)
    summary = ('파일 내용·목록 일치' if diff.contents_match else
               f'내용·종류 변경 {diff.changed:,}건 · 누락 {diff.missing:,}건 · 추가 {diff.extra:,}건')
    result = _result(tree, manifest, backup_id, f'읽기 전용 대조 · {summary}', verified=diff.contents_match)
    for key, title, count in [('changed', '내용·종류 변경', diff.changed), ('missing', '누락', diff.missing),
                              ('extra', '추가', diff.extra)]:
        result['rows'].append(_row(key, title, f'{count:,}건', '사본 목록 대비 · 파일과 폴더', count != 0))
    _report_permissions(result, diff)
    return result


def _run(action, r, src, dst, source, destination):
    kind = 'restore' if action == 'dr-compare' else r.get('kind')
    require(kind in ('backup', 'restore'), '백업 또는 격리 복원을 선택하세요.')
    backup = kind == 'backup'
    backup_id = None
    if not backup:
        match = re.fullmatch('maru-backup-([0-9a-f]{64})', Path(source).name)
        require(match, _BROKEN)
        backup_id = match[1]
    if action == 'dr-compare':
        return _compare(src, dst, backup_id)

    rehearsal = r.get('rehearsal')
    require(type(rehearsal) is bool, '모의 연습 여부를 명시하세요.')
    applying = action == 'dr-apply'
    if applying:
        require(r.get('confirmed') is True, '쓰기 중단·격리·승인 범위를 확인하세요.')
        plan = _consume(r.get('token'))
        _fresh(plan)
    media = _media(src, dst, kind, rehearsal)
    target = _revision(os.fstat(dst))
    if backup:
        tree = _Tree(src, hashing=not applying)
        require(tree.files, '일관된 내보내기 파일이 없습니다. 마운트와 원본을 확인하세요.')
    else:
        tree, manifest = _backup(src, backup_id, hashing=not applying)
        require(manifest['rehearsal'] == rehearsal, '사본과 같은 연습·실제 구분을 선택하세요. 연습 사본은 승격할 수 없습니다.')
    revision = tree.revision.hexdigest()
    proof = _digest(_encode([kind, source, destination, rehearsal, media, target, revision]))
    _space(dst, tree, destination, kind)

    def unchanged():
        current = _Tree(src, hashing=False) if backup else _backup(src, backup_id, hashing=False)[0]
        require(current.revision.hexdigest() == revision, _CHANGED)

    if not applying:
        unchanged()
        nonce = secrets.token_hex(16)
        if backup:
            manifest = dict(version=1, nonce=nonce, createdAt=int(time.time()), rehearsal=rehearsal, entries=tree.entries)
            raw = _encode(manifest)
            require(len(raw) <= _MAX_MANIFEST, _LIMIT)
            backup_id = _digest(raw)
        token = _issue(proof, backup_id, nonce, manifest['createdAt'])
        result = _result(tree, manifest, backup_id, '5분 안에 검토 후 한 번만 승인할 수 있습니다.', token=token)
        if not backup:
            # The private backup payload already has the modes enforced on isolated copies.
            _report_permissions(result, _Differences(manifest['entries'], tree.entries), planned=True)
        result['rows'].append(_row('plan', '새 사본' if backup else '빈 폴더에 격리 복원', '승인 대기',
                                   '쓰기가 멈춘 제품 내보내기만 사용하세요. 로그인·승인·실행 상태를 제외하고 통신·예약·발송을 차단하세요.', True))
        return result

    require(plan['proof'] == proof and (backup or plan['backupID'] == backup_id), _CHANGED)
    backup_id = plan['backupID']
    final = 'maru-backup-' + backup_id if backup else 'maru-restore-' + plan['nonce']
    stage = '.maru-dr-' + secrets.token_hex(16)
    _check_path(source, src)
    _check_path(destination, dst)
    require(_revision(os.fstat(dst)) == target, _CHANGED)
    _fresh(plan)
    os.mkdir(stage, 0o700, dir_fd=dst)
    root = os.open(stage, _DIRECTORY, dir_fd=dst)
    created = set()
    try:
        _private(root, True)
        require(os.fstat(root).st_dev == os.fstat(dst).st_dev and not os.listdir(root), _UNSAFE)
        if backup:
            with _child(root, 'data', True, create=True, created=created) as data:
                copied = _Tree(src, data, expected=tree.entries, created=created)
            manifest = dict(version=1, nonce=plan['nonce'], createdAt=plan['createdAt'],
                            rehearsal=rehearsal, entries=copied.entries)
            raw = _encode(manifest)
            require(_digest(raw) == backup_id and copied.revision.hexdigest() == revision, _CHANGED)
            with _child(root, 'manifest.json', False, create=True, created=created) as file:
                _write(file, raw)
            del raw
            checked = _backup(root, backup_id)[0]
        else:
            copied, manifest = _backup(src, backup_id, root, expected=tree.entries, created=created)
            require(copied.revision.hexdigest() == revision, _CHANGED)
            checked = _Tree(root, private=True)
            diff = _Differences(manifest['entries'], checked.entries)
            require(diff.contents_match, _BROKEN)
        checked_revision = checked.revision.digest()
        del copied, checked
        require(_media(src, dst, kind, rehearsal) == media, _CHANGED)
        unchanged()
        latest = _backup(root, backup_id, hashing=False)[0] if backup else _Tree(root, private=True, hashing=False)
        require(latest.revision.digest() == checked_revision, _CHANGED)
        _check_path(source, src)
        _check_path(destination, dst)
        require(os.path.samestat(os.fstat(root), os.stat(stage, dir_fd=dst, follow_symlinks=False)), _CHANGED)
        os.fsync(root)
        _publish(dst, stage, final)
    except (OSError, ValueError):
        _discard(dst, stage, root, created)
        raise
    finally:
        os.close(root)
    try:
        os.fsync(dst)
    except OSError:
        raise ValueError('새 폴더 게시 후 기록 결과 미확인 · 다시 복사하지 말고 사본을 대조하세요.') from None
    result = _result(tree, manifest, backup_id,
                     '새 사본 무결성 확인 · 복원 시험 전입니다.' if backup else '격리 복원 · 파일 내용·목록 일치 · 서비스는 시작하지 않았습니다.',
                     path=str(Path(destination) / final), verified=True, verifiedAt=int(time.time()))
    if not backup:
        _report_permissions(result, diff)
    return result


def dispatch(action, r):
    require(action in ('dr-plan', 'dr-apply', 'dr-compare') and isinstance(r, dict), '복구 요청을 확인하세요.')
    try:
        source, destination = _path(r.get('source')), _path(r.get('destination'))
        with _directory(source) as (src, first), _directory(destination) as (dst, second):
            a, b = _identity(os.fstat(src)), _identity(os.fstat(dst))
            require(a != b and a not in second and b not in first, '서로 겹치지 않는 두 폴더를 선택하세요.')
            result = _run(action, r, src, dst, source, destination)
            _check_path(source, src)
            _check_path(destination, dst)
            return result
    except (OSError, UnicodeError, subprocess.SubprocessError):
        raise ValueError('폴더 연결·링크·접근 권한·저장 공간을 확인하고 기존 결과를 대조하세요.') from None
