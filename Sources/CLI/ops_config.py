"""Operations choices live on this Mac. Remote reads require an explicit probe."""
from contextlib import contextmanager
import fcntl
import json
import os
from pathlib import Path
import sys
import time
from urllib.parse import urlsplit

sys.dont_write_bytecode = True
sys.path.insert(0,str(Path(__file__).resolve().parent))
import ops
import ops_transport as transport
import ops_worker as worker
import runtime
import workbench as w
from workbench import require

ROOT = ops.STATE/'choices'
CATALOG = 'maru-operations-v1.json'
GROUPS = {
    'monitor': ('grafana','prometheus','uptime-kuma','beszel','loki','alloy','alertmanager','zabbix','node-exporter','beszel-agent'),
    'notify': ('ntfy','telegram','discord','mattermost','slack','teams','matrix','element','ntfy-server')
}
SITES = {'grafana.com','prometheus.io','uptime.kuma.pet','beszel.dev','www.zabbix.com','ntfy.sh','docs.ntfy.sh',
         'macos.telegram.org','discord.com','mattermost.com','slack.com','www.microsoft.com','element-hq.github.io','element.io'}


def selection(category,ids):
    require(isinstance(ids,list) and all(isinstance(k,str) and k in GROUPS[category] for k in ids)
            and len(ids)==len(set(ids)), '선택한 도구의 종류와 중복을 확인하세요.')
    return [k for k in GROUPS[category] if k in ids]


def catalog(category):
    try:
        path = w.repo('chezmoi-dotfiles')/'docs'/CATALOG
    except ValueError:
        path = None
    if not path or not (path.exists() or path.is_symlink()):
        path = w.BASE/CATALOG
    error = '운영 도구 기준 파일을 확인하세요.'
    raw = runtime.read(path)
    require(raw and len(raw)<=32768,error)
    data = json.loads(raw)
    require(data['version']==1 and set(data)=={'version',*GROUPS},error)
    group = data[category]
    require(group['target'] in transport.TARGETS and group['title'] and set(group)=={'title','tools','presets','target'},error)
    require(len(group['tools'])==len(GROUPS[category]) and {t['id'] for t in group['tools']}==set(GROUPS[category]),error)
    for tool in group['tools']:
        require(set(tool)=={'id','label','detail','license','url','hint','package'} and
                all(isinstance(s,str) and s.isprintable() and 0<len(s)<240 for s in tool.values()),error)
        url = urlsplit(tool['url'])
        require(url.scheme=='https' and url.netloc in SITES and not url.query and not url.fragment,error)
        method,package,port = worker.PACKAGES[tool['id']]
        require(tool['package']==package,'앱과 dotfiles의 패키지 기준이 다릅니다. 버전을 확인하세요.')
        tool.update(method=method,port=port)
    seen = set()
    for preset in group['presets']:
        require(set(preset)=={'id','label','detail','ids','recommendedTargets'} and
                all(isinstance(preset[k],str) and preset[k] for k in ('id','label','detail')) and
                preset['id'] not in seen and isinstance(preset['recommendedTargets'],list) and
                set(preset['recommendedTargets'])<=transport.TARGETS.keys() and selection(category,preset['ids']),error)
        seen.add(preset['id'])
    return group


@contextmanager
def exclusive():
    require(ROOT.resolve()==ROOT,'설정 저장 경로를 확인하세요.')
    ROOT.mkdir(parents=True,exist_ok=True,mode=0o700)
    with os.fdopen(os.open(ROOT/'.lock',os.O_CREAT|os.O_RDWR|os.O_NOFOLLOW,0o600),'r+') as lock:
        try:
            fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError('다른 운영 도구 작업이 진행 중입니다.') from None
        yield


def read_state(category):
    path = ROOT/(category+'.json')
    require(ROOT.resolve()==ROOT and not path.is_symlink(),'저장 경로에 링크를 사용할 수 없습니다.')
    if not path.exists():
        return dict(selections={},checks={})
    state = json.loads(runtime.read(path))
    require(isinstance(state,dict) and set(state)=={'target','selections','checks'} and state['target'] in transport.TARGETS
            and isinstance(state['selections'],dict) and isinstance(state['checks'],dict),'운영 설정 형식을 확인하세요.')
    for target,ids in state['selections'].items():
        require(target in transport.TARGETS and selection(category,ids),'저장된 대상과 도구를 확인하세요.')
    return state


def remember_check(state,target,report):
    states = {key:item['state'] for key,item in report['tools'].items()}
    state['checks'][target] = dict(at=int(time.time()),states=states)


def record(state,target,ids):
    state['target'] = target
    if ids:
        state['selections'][target] = ids
    else:
        state['selections'].pop(target,None)
        state['checks'].pop(target,None)


def summary(category):
    try:
        state = read_state(category)
        if not state['selections']:
            return 'unconfigured','구성에서 대상과 도구를 선택하세요.',{}
        lines = []
        verdict = 'ready'
        for key,ids in state['selections'].items():
            check = state['checks'].get(key)
            prefix = transport.TARGETS[key]+' · '+', '.join(ids)
            if not check or not set(ids)<=check['states'].keys() or not 0<=time.time()-check['at']<3600:
                lines.append(prefix+' · 대상 점검 필요')
                if verdict=='ready':
                    verdict = 'unknown'
                continue
            counts = [check['states'][k] for k in ids]
            when = time.strftime('%H:%M',time.localtime(check['at']))
            lines.append(f"{prefix} · {when} 준비 {counts.count('ready')}/{len(ids)}")
            if 'missing' in counts:
                verdict = 'missing'
            elif verdict=='ready' and any(v!='ready' for v in counts):
                verdict = 'unknown'
        return verdict,'\n'.join(lines),state['selections']
    except (OSError,ValueError,TypeError,KeyError,AttributeError):
        return 'unknown','저장된 운영 도구 설정을 확인하세요.',{}


def plan(group,target,ids,report):
    lines = [transport.TARGETS[target]+' · 누락된 도구만 설치하고 선택을 저장합니다.']
    errors = []
    missing = []
    for tool in group['tools']:
        key = tool['id']
        if key not in ids:
            continue
        check = report['tools'][key]
        label = tool['label']
        if check['state']=='ready':
            lines.append(label+' · 기존 설치 유지')
        elif check['state']=='blocked':
            errors.append(label+' · '+check['detail'])
        else:
            missing.append(key)
            action = {'formula':'Homebrew 패키지','cask':'Homebrew 앱','image':'Docker 이미지 받기'}[tool['method']]
            lines.append(f"{label} · {action} · {tool['package']}\n{tool['hint']}")
            if tool['port'] in report['used']:
                errors.append(f"{label} · 기본 TCP {tool['port']} 사용 중")
    if missing:
        floor = 1024*len(missing)
        if report['free'] < floor:
            errors.append(f'디스크 여유 권장 하한 {floor} MiB 미만')
        if report['memory'] < 4096:
            errors.append('총 메모리 4 GiB 미만')
        if not transport.network_allowed():
            errors.append('설치는 온라인 개발환경 네트워크 프로필에서만 가능합니다.')
        lines.append('여유 공간 기준은 누락 도구당 1 GiB입니다. 실제 크기는 달라질 수 있습니다. Homebrew 의존성이 함께 설치될 수 있습니다.')
    else:
        lines.append('새로 설치할 패키지가 없습니다.')
    if errors:
        lines.append('설치 차단 · 아래 항목을 해결하거나 선택에서 제외하세요.\n'+'\n'.join(errors))
    return '\n\n'.join(lines),missing,bool(errors)


def approval(category,target,ids,group,args,state,report,token=None):
    now = int(time.time())
    if token is not None:
        require(isinstance(token,str) and token.partition(':')[0].isdigit(),'설치 미리보기를 다시 확인하세요.')
        issued = int(token.partition(':')[0])
        require(0<=now-issued<=600,'승인이 만료되었습니다. 다시 확인하세요.')
    else:
        issued = now
    # Free space varies on every probe. Recheck the threshold, not the byte count.
    stamp = ops.digest([issued,category,target,ids,group,args,state['selections'],report['memory'],
                        report['tools'],report['used'],w.fingerprint(Path(worker.__file__))])
    return str(issued)+':'+stamp


def execute(verb,category,body):
    require(category in GROUPS and verb in ('status','probe','plan','apply','save','reset'),'운영 도구 작업을 확인하세요.')
    group = catalog(category)
    state = read_state(category)
    saved = state['selections']
    target = state.get('target',group['target'])
    ids = saved.get(target,[])
    result = dict(group,category=category,message='',links=transport.network_allowed())
    if verb!='status':
        fields = {'target','ids','token'} if verb=='apply' else {'target','ids'}
        require(isinstance(body,dict) and set(body)==fields and body['target'] in transport.TARGETS,'요청 형식을 확인하세요.')
        target = body['target']
        ids = selection(category,body['ids'])
    persist = False
    if verb in ('reset','save'):
        if verb=='reset':
            ids = []
        record(state,target,ids)
        persist = True
        result['message'] = '선택을 저장했습니다. 설치나 서버 접속은 하지 않았습니다.' if ids else '이 대상의 선택을 지웠습니다. 도구는 삭제하지 않았습니다.'
    elif verb!='status':
        require(verb=='probe' or ids,'설치할 도구를 선택하세요.')
        try:
            args = transport.command(target)
            report = transport.execute(args,list(GROUPS[category]) if verb=='probe' else ids)
        except (ValueError,OSError):
            if state['checks'].pop(target,None):
                runtime.write(ROOT/(category+'.json'),json.dumps(state,sort_keys=True))
            raise
        if verb=='probe':
            result['message'] = '점검 완료 · 1시간 동안 판정에 사용합니다. 가동·계정 연동은 별도입니다.'
            state.setdefault('target',group['target'])
            remember_check(state,target,report)
            persist = True
        else:
            preview,missing,blocked = plan(group,target,ids,report)
            if verb=='plan':
                result.update(preview=preview,blocked=blocked)
                if not blocked:
                    result['token'] = approval(category,target,ids,group,args,state,report)
            else:
                token = body['token']
                require(not blocked and token and token==approval(category,target,ids,group,args,state,report,token),
                        '설치 대상·선택 또는 점검 결과가 바뀌었습니다. 미리보기를 다시 확인하세요.')
                if missing:
                    if state['checks'].pop(target,None):
                        runtime.write(ROOT/(category+'.json'),json.dumps(state,sort_keys=True))
                    transport.execute(args,missing,install=True)
                    report = transport.execute(args,ids)
                require(all(item['state']=='ready' for item in report['tools'].values()),'설치 후 확인 실패 · 선택은 변경하지 않았습니다. 다시 점검하세요.')
                record(state,target,ids)
                remember_check(state,target,report)
                persist = True
                result['message'] = f'새로 준비한 도구 {len(missing)}개 · 선택을 저장했습니다. 서비스는 시작하지 않았습니다.'
        result['report'] = report
    if persist:
        runtime.write(ROOT/(category+'.json'),json.dumps(state,sort_keys=True))
    result.update(target=target,ids=ids,saved=target in saved,selections=saved)
    return result


def main(args):
    require(len(args)==2,'maru configure status|probe|save|reset|plan|apply monitor|notify')
    verb,category = args
    if verb=='status':
        return execute(verb,category,None)
    body = sys.stdin.buffer.read(8193)
    require(len(body)<=8192,'요청이 너무 큽니다.')
    with exclusive():
        if verb=='apply':
            with w.package_change():
                return execute(verb,category,json.loads(body))
        return execute(verb,category,json.loads(body))


if __name__=='__main__':
    try:
        print(json.dumps(main(sys.argv[1:]),ensure_ascii=False))
    except (ValueError,OSError,KeyError,TypeError,AttributeError,RecursionError) as exc:
        sys.exit(str(exc) if type(exc) is ValueError else '운영 도구 설정과 연결을 확인하세요.')
