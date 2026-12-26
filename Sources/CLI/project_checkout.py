"""Bind command approval to a linked checkout without invoking Git or scanning unrelated refs."""
import os
import re
import stat
from pathlib import Path

_HEX = re.compile(r"[0-9a-f]{40}(?:[0-9a-f]{24})?\Z")
_BAD = re.compile(r"[\x00-\x20\x7f~^:?*\[\\]")

def _safe(n):
    if not n or n == "@" or n.startswith("/") or n.endswith(("/", ".")) or ".." in n or "@{" in n:
        return False
    if _BAD.search(n):
        return False
    return all(p and not p.startswith(".") and not p.endswith(".lock") for p in n.split("/"))

def _read(p, lim):
    fd = os.open(p, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK)
    with os.fdopen(fd, "rb") as f:
        if not stat.S_ISREG(os.fstat(f.fileno()).st_mode):
            raise OSError("not regular")
        b = f.read(lim + 1)
    if len(b) > lim:
        raise OSError("too large")
    return b

def _line(p, lim=4096):
    t = _read(p, lim).decode("utf-8")
    t = t[:-1] if t.endswith("\n") else t
    if "\n" in t or "\x00" in t:
        raise ValueError("multiline")
    return t


def linked_stamp(folder: Path, digest) -> bool:
    marker = folder / '.git'
    try:
        if not os.path.lexists(marker) or (not marker.is_symlink() and marker.is_dir()):
            return True
        if marker.is_symlink() or not marker.is_file():
            return False
        pointer = _line(marker)
        if not pointer.startswith('gitdir: '):
            return False
        admin = Path(os.path.normpath(folder / pointer[8:]))
        common = admin.parent.parent
        if (admin.parent.name != 'worktrees' or common.name != '.git' or admin.name.startswith('.')
                or admin.resolve(strict=True) != admin or not admin.is_dir() or (common/'reftable').exists()):
            return False
        if (os.path.normpath(admin / _line(admin/'gitdir')) != str(marker)
                or _line(admin/'commondir') != '../..'):
            return False
        info = admin.stat()
        head = _line(admin/'HEAD')
        digest.update(f'{info.st_dev}:{info.st_ino}:{head}\0'.encode())
        if head.startswith('ref: refs/heads/'):
            name = head.removeprefix('ref: refs/heads/')
            if not _safe(name):
                return False
            branch = common / 'refs/heads' / name
            if branch.resolve() != branch:
                return False
            try:
                oid = _line(branch, 128)
                if not _HEX.fullmatch(oid):
                    return False
                digest.update(oid.encode())
            except FileNotFoundError:
                digest.update(b'packed-or-unborn')
        elif not _HEX.fullmatch(head):
            return False
        for path in (admin/'index', common/'packed-refs'):
            try:
                info = path.lstat()
                if not stat.S_ISREG(info.st_mode):
                    return False
                digest.update(f'{info.st_ino}:{info.st_size}:{info.st_ctime_ns}\0'.encode())
            except FileNotFoundError:
                digest.update(b'absent\0')
        return True
    except (OSError, ValueError, RuntimeError):
        return False
