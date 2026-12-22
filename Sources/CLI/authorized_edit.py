"""Run via an already authenticated SSH session as the owner of authorized_keys."""
import base64
import fcntl
import hashlib
import json
import os
from pathlib import Path
import shlex
import tempfile


def check(ok):
    if not ok:
        raise ValueError("unsafe or changed authorized_keys")


def identify(line):
    if not line.strip() or line.lstrip().startswith(b"#"):
        return None
    # Options may contain quoted spaces. Never match a key in a comment.
    try:
        fields=shlex.split(line.decode("utf-8","surrogateescape"))
        for index in (0,1):
            if fields[index].startswith(("ssh-","ecdsa-","sk-")):
                data=base64.b64decode(fields[index+1],validate=True)
                size=int.from_bytes(data[:4],"big")
                if data[4:4+size]==fields[index].encode():
                    return "SHA256:"+base64.b64encode(hashlib.sha256(data).digest()).decode().rstrip("=")
                return None
    except (ValueError,IndexError):
        pass
    return None


def edit(folder,request):
    os.umask(0o077)
    if not folder.exists() and request["op"]=="list":
        return dict(keys=[],version="absent")
    folder.mkdir(mode=0o700,exist_ok=True)
    check(not folder.is_symlink() and folder.stat().st_uid==os.getuid() and not folder.stat().st_mode & 0o022)
    path=folder/"authorized_keys"
    lock=os.open(folder,os.O_RDONLY)
    try:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        check(not path.is_symlink())
        if path.exists():
            st=path.stat()
            check(path.is_file() and st.st_nlink==1 and st.st_uid==os.getuid() and st.st_size<=1048576 and not st.st_mode & 0o022)
            raw=path.read_bytes()
        else:
            raw=b""
        lines=raw.splitlines(keepends=True)
        ids=[identify(row) for row in lines]
        version=hashlib.sha256(raw).hexdigest()
        if request["op"]=="list":
            return dict(keys=[x for x in ids if x],version=version)
        check(request["version"]==version)
        fp=request["target"]
        if request["op"]=="add":
            key=request["key"].encode()
            check(b"\n" not in key and len(key.split())==2 and identify(key)==fp and fp not in ids)
            updated=raw+(b"\n" if raw and not raw.endswith(b"\n") else b"")+key+b" MARU\n"
        else:
            check(request["op"]=="remove" and ids.count(fp)==1 and request["keep"]!=fp and request["keep"] in ids)
            updated=b"".join(line for line,id_ in zip(lines,ids) if id_!=fp)
        with tempfile.NamedTemporaryFile(dir=folder,delete=False) as temp:
            temp.write(updated)
            temp.flush()
            os.fsync(temp.fileno())
        try:
            check(not path.is_symlink() and (path.read_bytes() if path.exists() else b"")==raw)
            os.replace(temp.name,path)
        finally:
            if os.path.exists(temp.name):
                os.unlink(temp.name)
        return dict(version=hashlib.sha256(updated).hexdigest())
    finally:
        os.close(lock)
