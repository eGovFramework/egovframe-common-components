import argparse
import hashlib
import json
import os
import re
import stat
import sys
import unicodedata
from contextlib import contextmanager


READ = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
LINE = re.compile(r'[ \t]*(\\?)([0-9a-fA-F]{64})[ \t][ *](.+)')


def key(name):
    return unicodedata.normalize('NFC', name)


@contextmanager
def selected(path, create=False):
    # Walk each component relative to its pinned parent, never following links.
    if '..' in path.split('/'):
        raise ValueError('상위 폴더 이동이 포함된 경로입니다.')
    path = os.path.abspath(path)
    parts = path.strip('/').split('/')
    if not parts[0] or path == os.path.expanduser('~'):
        raise ValueError('홈이나 디스크 전체가 아닌 대상 폴더를 선택하세요.')
    if sys.platform == 'darwin' and parts[0] in ('tmp', 'var', 'etc'):
        parts.insert(0, 'private')  # macOS system aliases
    fd = os.open('/', READ | os.O_DIRECTORY)
    try:
        for part in parts[:-1]:
            child = os.open(part, READ | os.O_DIRECTORY, dir_fd=fd)
            os.close(fd)
            fd = child
        flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW if create else READ
        child = os.open(parts[-1], flags, 0o600, dir_fd=fd)
        try:
            yield child, fd
        finally:
            os.close(child)
    finally:
        os.close(fd)


def parse(data, crlf=True, current=()):
    entries = {}
    lines = data.decode('utf-8-sig').split('\n')
    for number, line in enumerate(lines, 1):
        if not line or line == '\r' or line.startswith('#'):
            continue
        match = LINE.fullmatch(line)
        if not match:
            raise ValueError(f'{number}행: SHA-256 목록 형식이 아닙니다.')
        escaped, digest, name = match.groups()
        if escaped:
            if not re.fullmatch(r'(?:[^\\]|\\[\\n])*', name):
                raise ValueError(f'{number}행: 잘못된 파일명 이스케이프입니다.')
            name = re.sub(r'\\([\\n])', lambda m: '\n' if m[1] == 'n' else '\\', name)
        if name.startswith('./'):
            name = name[2:]
        # A literal CR can end a filename. Resolve each terminated line
        # separately: lists can mix LF, CRLF and an unterminated final line.
        if crlf and number < len(lines) and name.endswith('\r') and key(name) not in current:
            name = name[:-1]
        if ('\0' in name or any(p in ('', '.', '..') for p in name.split('/'))
                or key(name) in entries):
            raise ValueError(f'{number}행: 안전하지 않거나 중복된 상대경로입니다.')
        entries[key(name)] = (name, digest.lower())
    if not entries:
        raise ValueError('목록에 SHA-256 항목이 없습니다.')
    return entries


def format_line(name, digest):
    if name == '-':
        name = './-'
    escaped = name.replace('\\', '\\\\').replace('\n', '\\n')
    return ('\\' if escaped != name else '') + digest + '  ' + escaped + '\n'


def checksum(fd, info):
    if not stat.S_ISREG(info.st_mode):
        raise ValueError('일반 파일만 검사할 수 있습니다.')
    digest = hashlib.sha256()
    while True:
        block = os.read(fd, 1024 * 1024)
        if not block:
            break
        digest.update(block)
    if os.fstat(fd).st_mtime_ns != info.st_mtime_ns:
        raise ValueError('검사 중 파일이 변경되었습니다. 다시 검사하세요.')
    return digest.hexdigest()


def manifest_entry(parts, name):
    # Prefer the exact directory entry on case- or normalization-sensitive volumes.
    if name in parts:
        return name
    normalized = key(name)
    lower = normalized.lower()
    folded = normalized.casefold()
    alias = None
    rank = 0
    for part in parts:
        candidate = key(part)
        if candidate == normalized:
            return part
        # Full folding can conflate separate entries such as MASS and Maß.
        if candidate.casefold() == folded:
            priority = 2 if candidate.lower() == lower else 1
            if priority > rank:
                alias, rank = part, priority
            elif priority == rank:
                alias = None
    return alias


def scan(path, manifest=None, single=False, expected=None):
    baseline = {}
    excluded = None
    if manifest:
        with selected(manifest) as (fd, parent):
            excluded = os.fstat(fd)
            manifest_dir = os.fstat(parent)
            if not stat.S_ISREG(excluded.st_mode):
                raise ValueError('일반 목록 파일을 선택하세요.')
            with os.fdopen(fd, 'rb', closefd=False) as stream:
                data = stream.read()
                baseline = parse(data, crlf=False)
                if b'\r\n' not in data:
                    data = None
    current = {}
    skipped = 0

    def collect(fd, name, selected_entry):
        nonlocal skipped
        info = os.fstat(fd)
        if stat.S_ISDIR(info.st_mode):
            parts = os.listdir(fd)
            omit = None
            if excluded is not None and os.path.samestat(info, manifest_dir):
                omit = manifest_entry(parts, os.path.basename(manifest))
            for part in parts:
                entry = os.stat(part, dir_fd=fd, follow_symlinks=False)
                if not (stat.S_ISDIR(entry.st_mode) or stat.S_ISREG(entry.st_mode)):
                    skipped += 1
                    continue
                child = os.open(part, READ, dir_fd=fd)
                try:
                    collect(child, name + '/' + part if name else part, part == omit)
                finally:
                    os.close(child)
        elif not (selected_entry and os.path.samestat(info, excluded)):
            if key(name) in current:
                raise ValueError('유니코드 정규화 후 중복되는 파일명이 있습니다.')
            current[key(name)] = (name, checksum(fd, info))

    with selected(path) as (fd, _):
        folder = stat.S_ISDIR(os.fstat(fd).st_mode)
        if folder and single:
            raise ValueError('단일 파일을 선택하세요.')
        filename = os.path.basename(path)
        if expected is not None:
            if not re.fullmatch('[0-9a-fA-F]{64}', expected):
                raise ValueError('SHA-256은 64자리 16진수입니다.')
            baseline[key(filename)] = (filename, expected.lower())
        collect(fd, '' if folder else filename, excluded is not None and not folder)
    if not folder and not current:
        raise ValueError('목록 자체는 검사 대상으로 사용할 수 없습니다.')
    if manifest:
        if data and any(name.endswith('\r') and name not in current for name in baseline):
            baseline = parse(data, current=current)
        if not folder and (len(baseline) != 1 or key(filename) not in baseline):
            raise ValueError('선택한 파일과 같은 이름의 단일 항목 목록을 선택하세요.')

    # Imported names are comparison keys only, never filesystem arguments.
    rows = []
    lines = []
    for item in sorted(current.keys() | baseline.keys()):
        name, old = baseline.get(item, (None, None))
        name, digest = current.get(item, (name, None))
        if digest:
            lines.append(format_line(name, digest))
        status = ('계산' if not baseline else '누락' if not digest else '추가' if not old
                  else '정상' if old == digest else '변경')
        rows.append(dict(path=name, status=status, actual=digest, expected=old))
    return dict(folder=folder, rows=rows, skipped=skipped, text=''.join(lines))


def save(path, data):
    if os.path.basename(path) != 'SHA256SUMS' and not path.lower().endswith('.txt'):
        raise ValueError('TXT 파일로 저장하세요.')
    items = parse(data, crlf=False)
    with selected(path, create=True) as (fd, _), os.fdopen(fd, 'wb', closefd=False) as stream:
        for name, digest in items.values():
            stream.write(format_line(name, digest).encode('utf-8'))


def main():
    parser = argparse.ArgumentParser()
    commands = parser.add_subparsers(dest='action', required=True)
    for action, optional in [('scan', 'manifest'), ('file', 'expected'), ('save', None)]:
        command = commands.add_parser(action)
        command.add_argument('path')
        if optional:
            command.add_argument(optional, nargs='?')
    args = parser.parse_args()
    try:
        if args.action == 'save':
            save(args.path, sys.stdin.buffer.read())
        else:
            result = (scan(args.path, single=True, expected=args.expected)
                      if args.action == 'file' else scan(args.path, args.manifest))
            sys.stdout.buffer.write(json.dumps(result, ensure_ascii=False).encode('utf-8'))
    except FileExistsError:
        sys.exit('기존 파일은 덮어쓰지 않습니다. 새 이름을 선택하세요.')
    except UnicodeError:
        sys.exit('파일명과 목록은 UTF-8이어야 합니다.')
    except (OSError, RecursionError) as error:
        sys.exit(f'경로·읽기/쓰기 권한·심볼릭 링크를 확인하세요. {error}')
    except ValueError as error:
        sys.exit(str(error))


if __name__ == '__main__':
    main()
