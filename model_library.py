"""Mac-local model backups and LoRA presets. Never mutate the running server."""
import fcntl
import json
import os
from pathlib import Path
import subprocess
import sys

sys.dont_write_bytecode=True
sys.path.insert(0,str(Path(__file__).resolve().parent))
import adapter_library as adapters
import model_backup as backup
import ops_transport
from workbench import require

FIELDS={'plan':{'id'},'backup':{'id','token'},'adapter-plan':{'repo','revision'},
        'adapter-download':{'repo','revision','token'},'adapter-edit':{'id','scale','enabled'}}


def action(verb,body):
    root=backup.ROOT
    require(verb in FIELDS and isinstance(body,dict) and set(body)==FIELDS[verb],'보관함 요청 형식 오류')
    for key in FIELDS[verb]-{'scale','enabled'}:
        require(isinstance(body[key],str) and 0<len(body[key])<=512,'입력값을 확인하세요.')
    if verb=='adapter-edit':
        adapters.edit(root,body['id'],body['scale'],body['enabled'])
        return dict(message='프리셋과 adapter_config.scaled.json을 저장했습니다. 서버에는 적용하지 않았습니다.')
    require(ops_transport.network_allowed(),'온라인 개인 네트워크 프로필이 필요합니다.')
    if verb in ('plan','backup'):
        return backup.transfer(body['id'],body.get('token'))
    if verb=='adapter-plan':
        return adapters.plan(root,body['repo'],body['revision'])
    adapters.download(root,body['repo'],body['revision'],body['token'])
    return dict(message='LoRA를 보관했습니다. 서버에 적용하지 않았습니다.')


def main(args):
    require(len(args)==1,'maru models status|plan|backup|adapter-plan|adapter-download|adapter-edit')
    verb=args[0]
    backup.prepare()
    root=backup.ROOT
    result={'message':''}
    if verb!='status':
        request=sys.stdin.buffer.read(8193)
        require(len(request)<=8192,'입력 크기를 확인하세요.')
        with os.fdopen(os.open(root/'.lock',os.O_RDWR|os.O_CREAT|os.O_NOFOLLOW,0o600),'r+') as lock:
            try:
                fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
            except BlockingIOError:
                raise ValueError('다른 보관함 작업이 진행 중입니다.') from None
            result=action(verb,json.loads(request))
    result.update(folder=str(root),models=backup.items(),adapters=adapters.adapters(root),links=ops_transport.network_allowed())
    return result


if __name__=='__main__':
    try:
        print(json.dumps(main(sys.argv[1:]),ensure_ascii=False,allow_nan=False))
    except (ValueError,TypeError,KeyError,OSError,subprocess.SubprocessError,RecursionError) as error:
        sys.exit(str(error) if type(error) is ValueError else '보관함 작업 실패 · 네트워크·파일·디스크 여유를 확인하세요.')
