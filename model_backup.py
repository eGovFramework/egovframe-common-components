"""Export only an exact GGUF held by the running Brain engine, never an input path."""
import hashlib
import inspect
import json
import os
from pathlib import Path
import shutil
import subprocess
import tempfile
import time

import brain_inventory as brain
import ops
import token_servers
from workbench import require

FILES={'model':('Qwen4 35B A3B',brain.MODEL),'projector':('이미지 입력 · mmproj',brain.PROJECTOR)}
ROOT=ops.ROOT/'model-library'
CHUNK=1024*1024
LIMIT=128*1024**3


def send(key,copy,home,model,projector,files):
    # Executed by the same isolated interpreter on Brain. No arbitrary filenames.
    import sys
    name={'model':model,'projector':projector}[key]
    paths=set()
    for field in (files or b'').split(b'\0'):
        if field.startswith(b'n/') and b'\n' not in field and b'\r' not in field:
            path=Path(os.fsdecode(field[1:]))
            if path.name==name:
                paths.add(path)
    if len(paths)!=1:
        sys.exit(3)
    path=paths.pop()
    if not path.is_file() or path.resolve()!=path or home/'models' not in path.parents:
        sys.exit(3)
    with os.fdopen(os.open(path,os.O_RDONLY|os.O_NOFOLLOW),'rb') as src:
        info=os.fstat(src.fileno())
        if src.read(4)!=b'GGUF':
            sys.exit(3)
        fingerprint=[info.st_dev,info.st_ino,info.st_size,info.st_mtime_ns]
        print(json.dumps(fingerprint),flush=True)
        if not copy:
            return
        src.seek(0)
        digest=hashlib.sha256()
        while True:
            block=src.read(1024*1024)
            if not block:
                break
            digest.update(block)
            sys.stdout.buffer.write(block)
        after=path.stat()
        if fingerprint!=[after.st_dev,after.st_ino,after.st_size,after.st_mtime_ns]:
            sys.exit(4)
        sys.stdout.buffer.write(digest.hexdigest().encode('ascii'))


def prepare():
    require(ROOT.resolve()==ROOT,'보관함 링크를 확인하세요.')
    ROOT.mkdir(parents=True,exist_ok=True,mode=0o700)


def items():
    result=[]
    for key,(label,name) in FILES.items():
        file=ROOT/name
        receipt=ROOT/(name+'.sha256')
        present=file.is_file() and not file.is_symlink()
        verified=present and receipt.is_file() and not receipt.is_symlink()
        result.append(dict(id=key,label=label,filename=name,bytes=file.stat().st_size if present else 0,backedUp=verified))
    return result


def stream(src,out,size):
    digest=hashlib.sha256()
    while size:
        data=src.read(min(size,CHUNK))
        require(data,'전송이 중단되었습니다. 다시 시도하세요.')
        out.write(data)
        digest.update(data)
        size-=len(data)
    value=digest.hexdigest()
    require(src.read(64)==value.encode('ascii') and not src.read(1),'원본과 백업의 SHA-256이 다릅니다.')
    return value


def worker_source():
    return Path(brain.__file__).read_text().split("if __name__==",1)[0]


def transfer(key,token=None):
    require(key in FILES,'모델 종류를 확인하세요.')
    prepare()
    name=FILES[key][1]
    dest=ROOT/name
    receipt=ROOT/(name+'.sha256')
    require(not os.path.lexists(dest) and not os.path.lexists(receipt),'기존 백업을 덮어쓰지 않습니다. Finder에서 기존 파일과 체크섬을 함께 옮기세요.')
    args=token_servers.connection('brain')
    source=(worker_source()+'\nimport hashlib\n'+inspect.getsource(send)
            +f'\nsend({key!r},{token is not None},HOME,MODEL,PROJECTOR,listener_files())\n')
    with subprocess.Popen(args,stdin=subprocess.PIPE,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL) as proc:
        try:
            proc.stdin.write(source.encode())
            proc.stdin.close()
            line=proc.stdout.readline(256)
            require(line.endswith(b'\n'),'실행 중인 Brain 모델 파일과 SSH 연결을 확인하세요.')
            info=json.loads(line)
            require(isinstance(info,list) and len(info)==4 and all(type(n) is int and n>=0 for n in info)
                    and 4<info[2]<=LIMIT,'모델 파일 정보를 확인하세요.')
            size=info[2]
            require(shutil.disk_usage(ROOT).free>size+1024**3,'모델 크기와 추가 여유 공간 1 GiB가 필요합니다.')
            now=int(time.time())
            issued=now if token is None else int(token.partition(':')[0])
            stamp=str(issued)+':'+ops.digest([key,args,name,info,issued])
            if token is None:
                require(proc.wait(timeout=10)==0,'모델 확인에 실패했습니다.')
                return dict(token=stamp,preview=f'Brain → 이 Mac · {name}\n{size:,}바이트 · SHA-256 대조 후 보관합니다. 서버 원본은 그대로 유지합니다.')
            require(0<=now-issued<=600 and token==stamp,'파일이 바뀌었거나 승인이 만료됐습니다. 다시 확인하세요.')
            with tempfile.NamedTemporaryFile(dir=ROOT,prefix='.gguf-') as out:
                digest=stream(proc.stdout,out,size)
                require(proc.wait(timeout=10)==0,'전송 중 원본 변경 또는 연결 종료')
                out.flush()
                os.fsync(out.fileno())
                out.seek(0)
                require(out.read(4)==b'GGUF','GGUF 헤더 오류')
                out.seek(0)
                disk=hashlib.sha256()
                for block in iter(lambda:out.read(CHUNK),b''):
                    disk.update(block)
                require(disk.hexdigest()==digest,'저장 파일 무결성 오류')
                os.link(out.name,dest)
                try:
                    with receipt.open('x') as check:
                        check.write(digest+'  '+name+'\n')
                except OSError:
                    dest.unlink()
                    raise
            return dict(message=name+' · 저장 후 원본 SHA-256 일치')
        finally:
            if proc.poll() is None:
                proc.kill()
