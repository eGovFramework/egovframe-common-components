"""Mac-local model backups and LoRA presets. Never mutate the running server."""
import fcntl
import json
import os
from pathlib import Path
import stat
import subprocess
import sys

sys.dont_write_bytecode=True
sys.path.insert(0,str(Path(__file__).resolve().parent))
import adapter_library as adapters
import model_backup as backup
import ops_transport
from workbench import require

FIELDS={'plan':{'id'},'backup':{'id','token'},'adapter-plan':{'repo','revision'},
        'adapter-download':{'repo','revision','token'},'adapter-edit':{'id','scale','enabled'},
        'create':{'group'},'select':{'group'}}


def groups(root):
    folder=root/'models'
    result=[adapters.DEFAULT_GROUP]
    if not folder.is_symlink() and folder.is_dir():
        result.extend(sorted((p.name for p in folder.iterdir() if adapters.valid_group(p.name)
                              and not p.is_symlink() and p.is_dir()),key=str.casefold))
    return result


def local_items(folder):
    result=[]
    for path in sorted(folder.iterdir()):
        if path.name.startswith('.') or path.suffix.lower()!='.gguf' or not path.name.isprintable() or ':' in path.name:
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
        require(isinstance(body[key],str) and 0<len(body[key])<=512,'입력값을 확인하세요.')
    group=body.get('group',adapters.DEFAULT_GROUP)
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
    require(len(args)==1,'maru models status|select|create|plan|backup|adapter-plan|adapter-download|adapter-edit')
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
                  models=backup.items() if folder==root else local_items(folder),
                  adapters=adapters.adapters(root,group),links=ops_transport.network_allowed())
    return result


if __name__=='__main__':
    try:
        print(json.dumps(main(sys.argv[1:]),ensure_ascii=False,allow_nan=False))
    except (ValueError,TypeError,KeyError,OSError,subprocess.SubprocessError,RecursionError) as error:
        sys.exit(str(error) if type(error) is ValueError else '보관함 작업 실패 · 네트워크·파일·디스크 여유를 확인하세요.')
