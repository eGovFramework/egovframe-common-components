"""Mac-local model imports, backups and LoRA presets. Never mutate the running server."""
import fcntl
import json
import os
from pathlib import Path
import shutil
import stat
import struct
import subprocess
import sys
import tempfile

sys.dont_write_bytecode=True
sys.path.insert(0,str(Path(__file__).resolve().parent))
import adapter_library as adapters
import model_backup as backup
import ops_transport
from workbench import require

FIELDS={'plan':{'id'},'backup':{'id','token'},'adapter-plan':{'repo','revision'},
        'adapter-download':{'repo','revision','token'},'adapter-edit':{'id','scale','enabled'},
        'create':{'group'},'select':{'group'},'import':{'group','path'}}
LOCAL_GROUP='로컬 모델'


def groups(root):
    folder=root/'models'
    result=[adapters.DEFAULT_GROUP]
    if not folder.is_symlink() and folder.is_dir():
        result.extend(sorted((p.name for p in folder.iterdir() if adapters.valid_group(p.name)
                              and not p.is_symlink() and p.is_dir()),key=str.casefold))
    return result


def _gguf_name(path):
    return (not path.name.startswith('.') and path.suffix.lower()=='.gguf'
            and path.name.isprintable() and ':' not in path.name)


def _import(root,group,path):
    require(adapters.valid_group(group),'기본 백업 폴더에는 추가할 수 없습니다. 로컬 모델 폴더를 선택하세요.')
    require(path.is_absolute() and _gguf_name(path) and str(path).isprintable()
            and os.path.realpath(path)==str(path),'링크가 아닌 .gguf 파일을 선택하세요.')
    try:
        info=path.lstat()
    except OSError:
        raise ValueError('원본 파일 위치와 읽기 권한을 확인하세요.') from None
    require(stat.S_ISREG(info.st_mode) and info.st_nlink==1,'링크가 아닌 일반 파일만 추가할 수 있습니다.')
    require(24<info.st_size<=backup.LIMIT,'GGUF 파일이 너무 작거나 128 GiB를 초과합니다.')
    models=root/'models'
    require(not models.is_symlink(),'모델 폴더 링크를 확인하세요.')
    create=group==LOCAL_GROUP and not os.path.lexists(models/group)
    exists='같은 이름의 파일이 있습니다. 기존 파일은 덮어쓰지 않습니다.'
    if not create:
        require(not os.path.lexists(adapters.group_folder(root,group)/path.name),exists)
    changed='복사 중 원본이 변경되었습니다. 파일을 확인하고 다시 시도하세요.'
    with os.fdopen(os.open(path,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK),'rb') as src:
        require(os.path.samestat(info,os.fstat(src.fileno())),changed)
        header=src.read(24)
        require(len(header)==24 and header[:4]==b'GGUF','GGUF 헤더를 확인하세요.')
        version,tensors,metadata=struct.unpack_from('>IQQ' if header[4]==0 else '<IQQ',header,4)
        require(version in (2,3) and tensors>0 and 24*tensors+12*metadata<info.st_size-24,
                'GGUF v2·v3 모델 헤더와 파일 크기를 확인하세요.')
        require(shutil.disk_usage(root).free>info.st_size+1024**3,'모델 크기와 추가 여유 공간 1 GiB가 필요합니다.')
        with tempfile.NamedTemporaryFile(dir=root,prefix='.gguf-') as out:
            out.write(header)
            remaining=info.st_size-len(header)
            while remaining:
                block=src.read(min(remaining,backup.CHUNK))
                require(block,changed)
                out.write(block)
                remaining-=len(block)
            out.flush()
            os.fsync(out.fileno())
            after=os.fstat(src.fileno())
            require(after.st_size==info.st_size and after.st_mtime_ns==info.st_mtime_ns
                    and after.st_ctime_ns==info.st_ctime_ns and os.path.samestat(after,path.lstat()),changed)
            if create:
                require(not models.is_symlink(),'모델 폴더 링크를 확인하세요.')
                models.mkdir(mode=0o700,exist_ok=True)
                (models/group).mkdir(mode=0o700)
            folder=adapters.group_folder(root,group)
            try:
                os.link(out.name,folder/path.name)
            except FileExistsError:
                raise ValueError(exists) from None
    return dict(message=f'{group}에 {path.name} 복사 완료 · 원본은 유지하고 서버에는 적용하지 않았습니다.')


def local_items(folder):
    result=[]
    for path in sorted(folder.iterdir()):
        if not _gguf_name(path):
            continue
        info=path.lstat()
        if not stat.S_ISREG(info.st_mode) or info.st_nlink!=1:
            continue
        with os.fdopen(os.open(path,os.O_RDONLY|os.O_NOFOLLOW|os.O_NONBLOCK),'rb',buffering=0) as src:
            if src.read(4)!=b'GGUF':
                continue
        projector='mmproj' in path.stem.casefold()
        result.append(dict(id=path.name,label='이미지 입력 · mmproj' if projector else '모델 본체 · GGUF',
                           filename=path.name,bytes=info.st_size,backedUp=False,projector=projector))
    return result


def action(verb,body):
    root=backup.ROOT
    require(verb in FIELDS and isinstance(body,dict),'보관함 요청 형식 오류')
    fields=FIELDS[verb]
    if verb.startswith('adapter-') and 'group' in body:
        fields=fields|{'group'}
    require(set(body)==fields,'보관함 요청 형식 오류')
    for key in fields-{'scale','enabled'}:
        require(isinstance(body[key],str) and 0<len(body[key])<=(1024 if key=='path' else 512),'입력값을 확인하세요.')
    group=body.get('group',adapters.DEFAULT_GROUP)
    if verb=='import':
        return _import(root,group,Path(body['path']))
    if verb=='create':
        require(adapters.valid_group(group),'모델 이름은 한글·영문·숫자로 시작하고 공백, 점, 밑줄, 하이픈을 포함해 64자까지 가능합니다. Qwen4는 기본 모델입니다.')
        folder=root/'models'
        require(not folder.is_symlink(),'모델 폴더 링크를 확인하세요.')
        folder.mkdir(mode=0o700,exist_ok=True)
        require(not os.path.lexists(folder/group),'같은 이름의 모델 폴더가 있습니다.')
        (folder/group).mkdir(mode=0o700)
        return dict(message='모델 폴더를 만들었습니다. Finder에서 GGUF 파일을 넣고 목록을 새로고침하세요.')
    if group!=adapters.DEFAULT_GROUP:
        adapters.group_folder(root,group)
    if verb=='select':
        return dict(message='')
    if verb=='adapter-edit':
        adapters.edit(root,body['id'],body['scale'],body['enabled'],group)
        return dict(message='프리셋과 adapter_config.scaled.json을 저장했습니다. 서버에는 적용하지 않았습니다.')
    require(ops_transport.network_allowed(),'온라인 개발환경 네트워크 프로필이 필요합니다.')
    if verb in ('plan','backup'):
        return backup.transfer(body['id'],body.get('token'))
    if verb=='adapter-plan':
        return adapters.plan(root,body['repo'],body['revision'])
    adapters.download(root,body['repo'],body['revision'],body['token'],group)
    return dict(message='LoRA를 보관했습니다. 서버에 적용하지 않았습니다.' if group==adapters.DEFAULT_GROUP
                else '공용 LoRA를 보관했습니다. 이 모델에 연결하려면 프리셋을 저장하세요.')


def main(args):
    require(len(args)==1,'maru models status|select|create|import|plan|backup|adapter-plan|adapter-download|adapter-edit')
    verb=args[0]
    backup.prepare()
    root=backup.ROOT
    result={'message':''}
    body={}
    if verb!='status':
        request=sys.stdin.buffer.read(8193)
        require(len(request)<=8192,'입력 크기를 확인하세요.')
        body=json.loads(request)
        with os.fdopen(os.open(root/'.lock',os.O_RDWR|os.O_CREAT|os.O_NOFOLLOW,0o600),'r+') as lock:
            try:
                fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
            except BlockingIOError:
                raise ValueError('다른 보관함 작업이 진행 중입니다.') from None
            result=action(verb,body)
    group=body.get('group',adapters.DEFAULT_GROUP)
    folder=adapters.group_folder(root,group)
    result.update(folder=str(root),group=group,groups=groups(root),modelFolder=str(folder),
                  importGroup=LOCAL_GROUP if folder==root else group,
                  models=backup.items() if folder==root else local_items(folder),
                  adapters=adapters.adapters(root,group),links=ops_transport.network_allowed())
    return result


if __name__=='__main__':
    try:
        print(json.dumps(main(sys.argv[1:]),ensure_ascii=False,allow_nan=False))
    except (ValueError,TypeError,KeyError,OSError,subprocess.SubprocessError,RecursionError) as error:
        sys.exit(str(error) if type(error) is ValueError else '보관함 작업 실패 · 네트워크·파일·디스크 여유를 확인하세요.')
