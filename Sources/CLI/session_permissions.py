"""Local launch preferences. Mobile clients can acknowledge, never edit them."""
import hashlib
import json
import os
from pathlib import Path
import sys
import unicodedata

sys.path.insert(0,str(Path(__file__).resolve().parent))
import workbench as w
from workbench import require

LABELS = {'full':'전체 허용','develop':'개발 권한','read':'읽기 전용','ask':'직접 승인'}
OMP = {'full':'yolo','develop':'write','read':'always-ask','ask':'always-ask-cached'}


def _path():
    return w.STATE.parent/'session-permissions.json'


def load():
    file = _path()
    error = '세션 권한 설정 파일과 소유자 권한을 확인하세요.'
    require(file.resolve()==file and not file.is_symlink(),error)
    if not file.exists():
        return dict(default='ask',projects={})
    info = file.stat()
    require(info.st_uid==os.getuid() and not info.st_mode&0o077 and info.st_size<=262144 and file.is_file(),error)
    cfg = json.loads(file.read_text())
    require(isinstance(cfg,dict) and cfg.get('default') in tuple(LABELS) and isinstance(cfg.get('projects'),dict)
            and isinstance(cfg.get('predictions',False),bool)
            and all(mode in tuple(LABELS) for mode in cfg['projects'].values()),error)
    return cfg


def predictions_enabled(cfg=None):
    return (load() if cfg is None else cfg).get('predictions') is True


def preference_lock():
    import relay
    file = _path()
    require(file.parent.resolve()==file.parent,'권한 설정 경로 확인 필요')
    file.parent.mkdir(mode=0o700,parents=True,exist_ok=True)
    return relay.lock(file.with_suffix('.lock'),True)


def _key(path):
    path = Path(path)
    info = path.stat()
    return hashlib.sha256(os.fsencode(unicodedata.normalize('NFC',str(path)))+f':{info.st_dev}:{info.st_ino}'.encode()).hexdigest()


def effective(path,cfg=None):
    if cfg is None:
        cfg = load()
    return cfg['projects'].get(_key(path),cfg['default']) if cfg['projects'] else cfg['default']


def arguments(kind,mode,*,managed=False):
    require(mode in LABELS,'지원하지 않는 세션 권한입니다.')
    if kind=='omp':
        flags = ['--approval-mode',OMP[mode]]
        if mode=='full':
            flags.append('--auto-approve')
        elif mode=='read':
            flags += ['--tools','read,grep,glob']
            if not managed:
                flags.append('--no-tools')
        return flags
    if kind in ('agy','copilot','muse'):
        require(mode=='ask','이 CLI는 직접 승인에서만 시작합니다. 다른 세션 권한은 OMP 모델을 이용하세요.')
        if kind=='muse':
            return ['--approval-mode','untrusted','--approval-judge','off']
        if kind=='copilot':
            return ['--mode','interactive','--no-auto-update']
        return []
    if kind=='claude':
        if mode=='full':
            return ['--dangerously-skip-permissions']
        if mode=='read':
            return ['--permission-mode','plan','--tools','Read,Grep,Glob']
        return ['--permission-mode','acceptEdits' if mode=='develop' else 'manual']
    if kind=='codex':
        if mode=='full':
            return ['--dangerously-bypass-approvals-and-sandbox']
        sandbox = 'workspace-write' if mode=='develop' else 'read-only'
        return ['--sandbox',sandbox,'--ask-for-approval','never' if mode=='read' else 'on-request']
    return []


def command(args):
    import agent_hub,relay
    require(args in (['status'],['predictions','on'],['predictions','off']) or (len(args)==3 and args[0]=='set'),
            'maru session-permissions status | predictions on|off | set default|<프로젝트 ID> full|develop|read|ask|inherit')
    paths,issue = agent_hub.projects()
    projects = [dict(id=_key(p),path=p,label=label) for p,label in paths.items() if Path(p).is_dir()]
    if args[0]!='status':
        with preference_lock():
            cfg = load()
            if args[0]=='predictions':
                cfg['predictions']=args[1]=='on'
            elif args[1]=='default':
                require(args[2] in LABELS,'기본 권한을 선택하세요.')
                cfg['default']=args[2]
            else:
                _,key,mode = args
                require(any(row['id']==key for row in projects),'프로젝트가 변경되었습니다. 목록을 갱신하세요.')
                if mode=='inherit':
                    cfg['projects'].pop(key,None)
                else:
                    require(mode in LABELS,'프로젝트 권한을 선택하세요.')
                    cfg['projects'][key]=mode
            relay.store(_path(),cfg)
    else:
        cfg=load()
    for row in projects:
        row['mode']=cfg['projects'].get(row['id'],'inherit')
    return dict(defaultMode=cfg['default'],predictions=predictions_enabled(cfg),projects=projects,issue=issue)


if __name__=='__main__':
    try:
        print(json.dumps(command(sys.argv[1:]),ensure_ascii=False))
    except (OSError,ValueError) as e:
        sys.exit(str(e))
