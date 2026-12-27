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
V1_GROUPS = {
    'monitor': ('grafana','prometheus','uptime-kuma','beszel','loki','alloy','alertmanager','zabbix','node-exporter','beszel-agent'),
    'notify': ('ntfy','telegram','discord','mattermost','slack','teams','matrix','element','ntfy-server')
}
GROUPS = {**V1_GROUPS, 'logs': ('alloy','vector','loki','grafana'), 'cert': ('caddy','certbot','lego')}
VERIFY = {'monitor':'지표 수집과 경보', 'notify':'시험 알림 수신', 'logs':'로그 수집과 검색', 'cert':'인증서 발급·적용과 갱신'}
SITES = {'grafana.com','prometheus.io','uptime.kuma.pet','beszel.dev','www.zabbix.com','ntfy.sh','docs.ntfy.sh',
         'macos.telegram.org','discord.com','mattermost.com','slack.com','www.microsoft.com','element-hq.github.io','element.io'}
# Additional categories are bundled, never read from an extended dotfiles policy.
BUILTIN_SITES = {'grafana.com','vector.dev','caddyserver.com','certbot.eff.org','go-acme.github.io'}
BUILTIN_TOOLS = {
    'alloy': ('Grafana Alloy','로그 수집·전달','Apache-2.0','https://grafana.com/oss/alloy/',
              '수집할 파일과 전송할 Loki 주소를 지정하고 민감한 필드는 제외하세요.'),
    'vector': ('Vector','로그 변환·전달','MPL-2.0','https://vector.dev/',
               '입력과 필터, 전송할 저장소를 지정하고 버퍼 크기를 제한하세요.'),
    'loki': ('Grafana Loki','로그 저장·검색','AGPL-3.0','https://grafana.com/oss/loki/',
             '수집기, 접근 제어와 로그 보존 기간을 설정하세요. 실제 공간은 수집량에 따라 달라집니다.'),
    'grafana': ('Grafana','로그 대시보드','AGPL-3.0','https://grafana.com/oss/grafana/',
                'Loki를 데이터 소스로 연결하고 조회 권한을 지정하세요.'),
    'caddy': ('Caddy','리버스 프록시와 자동 HTTPS','Apache-2.0','https://caddyserver.com/',
              '도메인과 프록시 대상을 설정하세요. 기본 TCP 80·443과 로컬 관리 포트 2019를 확인하세요.'),
    'certbot': ('Certbot','기존 웹 서버용 인증서 발급·갱신','Apache-2.0','https://certbot.eff.org/',
                '웹 루트 또는 DNS 인증을 선택하고 갱신 일정과 서버 재적용 절차를 설정하세요.'),
    'lego': ('lego','경량 ACME 클라이언트','MIT','https://go-acme.github.io/lego/',
             'DNS 인증 권한을 제한하고 인증서 저장 위치, 갱신 일정과 배포 절차를 설정하세요.')
}
EXTRA_PRESETS = {
    'monitor': (
        ('exporter','지표 전달 전용','장비 지표만 별도 서버에서 수집',['node-exporter'],['brain']),
        ('local','단일 장비형','Docker 없이 허브와 에이전트를 한 장비에 배치',['beszel','beszel-agent'],['mac']),
        ('metrics','지표 관제형','Docker 없이 장비 지표 수집과 대시보드 구성',['grafana','prometheus','node-exporter'],['home'])),
    'notify': (
        ('push','자체 푸시형','데스크톱 앱 없이 자체 푸시 서버 운영',['ntfy-server','ntfy'],['home']),),
    'logs': (
        ('forward','전달 전용','기존 Loki로 로그 전송',['alloy'],['mac','brain']),
        ('filter','경량 가공형','필요한 기록만 추려 외부 저장소로 전달',['vector'],['brain']),
        ('store','저장 전용','다른 장비의 수집기에서 전송한 로그 저장',['loki'],['home']),
        ('collect','수집·저장형','한 장비에서 로그 수집과 보관',['alloy','loki'],['home']),
        ('dashboard','통합 조회형','수집부터 저장·검색·시각화까지 한 장비에 배치',['alloy','loki','grafana'],['home'])),
    'cert': (
        ('https','자동 HTTPS','새 웹 서비스의 프록시와 인증서 관리 통합',['caddy'],['home']),
        ('webroot','기존 웹 서버형','현재 웹 서버를 유지하며 인증서만 관리',['certbot'],['mac','home']),
        ('dns','경량 DNS 인증형','장비에 인바운드 웹 포트를 열지 않고 DNS로 인증',['lego'],['brain']))
}

# Suggested small deployment budgets, not hard install minima. Match tool sets,
# not editable preset names. Earlier eligible choices take priority within a role.
GUIDES = {
    frozenset(ids.split()): (index,roles.split(),memory,disk,condition)
    for index,(ids,roles,memory,disk,condition) in enumerate((
        ('grafana prometheus uptime-kuma loki alloy alertmanager','home',16,32,'Docker · 로그 보존 정책과 경보 수신처'),
        ('grafana prometheus uptime-kuma','home',8,12,'Docker · 서비스 주소와 수집 대상'),
        ('grafana prometheus node-exporter','home',8,8,'지표 보존 기간과 접근 제어 설정'),
        ('beszel uptime-kuma','mac home',8,4,'Docker · 감시 대상에 에이전트 필요'),
        ('beszel beszel-agent','mac home',4,2,'허브와 에이전트 간 키 등록'),
        ('node-exporter','brain mac home',4,1,'별도 Prometheus 수집 서버'),
        ('zabbix grafana','',16,24,'Docker · 별도 PostgreSQL과 Zabbix 웹 화면'),
        ('ntfy telegram','mac',8,2,'Telegram 계정과 비공개 토픽'),
        ('ntfy-server ntfy','home',8,4,'Docker · 접근 제어와 TLS 설정'),
        ('mattermost ntfy','home mac',8,3,'기존 Mattermost 서버와 계정'),
        ('ntfy','brain home mac',4,1,'별도 푸시 서버와 비공개 토픽'),
        ('discord ntfy','mac',8,3,'채널과 웹훅 권한'),
        ('slack','mac',8,2,'조직 워크스페이스와 앱 승인'),
        ('teams','mac',8,2,'조직 계정 · 관리자 승인 후 직접 설치'),
        ('matrix element','',16,16,'Docker · 도메인과 TLS, 영속 저장소'),
        ('alloy loki grafana','home',16,24,'조회 권한과 로그 보존 정책'),
        ('alloy loki','home',8,12,'수집량에 맞춰 보존 기간 제한'),
        ('loki','home',8,8,'별도 수집기와 로그 보존 정책'),
        ('alloy','mac brain home',4,1,'기존 Loki 주소와 전송 권한'),
        ('vector','mac brain home',4,1,'기존 저장소와 전송 규칙'),
        ('caddy','home',4,2,'도메인 연결 · TCP 80·443, 로컬 2019'),
        ('certbot','mac home',4,2,'웹 루트 접근 또는 별도 DNS 인증 설정'),
        ('lego','brain mac home',4,1,'DNS 레코드 변경 권한 · 갱신 예약')
    ))
}


def selection(category,ids):
    require(isinstance(ids,list) and all(isinstance(k,str) and k in GROUPS[category] for k in ids)
            and len(ids)==len(set(ids)), '선택한 도구의 종류와 중복을 확인하세요.')
    return [k for k in GROUPS[category] if k in ids]


def v1_catalog(category):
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
    require(data['version']==1 and set(data)=={'version',*V1_GROUPS},error)
    return data[category]


def catalog(category):
    error = '운영 도구 기준 파일을 확인하세요.'
    if category in V1_GROUPS:
        group = v1_catalog(category)
        sites = SITES
    else:
        tools = []
        for key in GROUPS[category]:
            label,detail,license,url,hint = BUILTIN_TOOLS[key]
            tools.append(dict(id=key,label=label,detail=detail,license=license,url=url,hint=hint,package=worker.PACKAGES[key][1]))
        group = dict(title={'logs':'로그 통합','cert':'인증서 관리'}[category],target='home',tools=tools,presets=[])
        sites = BUILTIN_SITES
    require(group['target'] in transport.TARGETS and group['title'] and set(group)=={'title','tools','presets','target'},error)
    require(len(group['tools'])==len(GROUPS[category]) and {t['id'] for t in group['tools']}==set(GROUPS[category]),error)
    for tool in group['tools']:
        require(set(tool)=={'id','label','detail','license','url','hint','package'} and
                all(isinstance(s,str) and s.isprintable() and 0<len(s)<240 for s in tool.values()),error)
        url = urlsplit(tool['url'])
        require(url.scheme=='https' and url.netloc in sites and not url.query and not url.fragment,error)
        method,package,port = worker.PACKAGES[tool['id']]
        require(tool['package']==package,'앱과 dotfiles의 패키지 기준이 다릅니다. 버전을 확인하세요.')
        tool.update(method=method,port=port)
    seen = set()
    for key,label,detail,ids,targets in EXTRA_PRESETS[category]:
        group['presets'].append(dict(id=key,label=label,detail=detail,ids=ids,recommendedTargets=targets))
    for preset in group['presets']:
        require(set(preset)=={'id','label','detail','ids','recommendedTargets'} and
                all(isinstance(preset[k],str) and preset[k] for k in ('id','label','detail')) and
                preset['id'] not in seen and isinstance(preset['recommendedTargets'],list) and
                set(preset['recommendedTargets'])<=transport.TARGETS.keys() and selection(category,preset['ids']),error)
        seen.add(preset['id'])
    return group


def rate_presets(result,target):
    """Rate only the current response, never a saved or different target's probe."""
    report = result.get('report')
    best = None
    score = None
    for preset in result['presets']:
        ids = preset['ids']
        guide = GUIDES.get(frozenset(ids))
        rank,roles,memory,disk,condition = guide or (0,(),4,len(ids),'맞춤 조합 · 도구별 운영 조건 확인 필요')
        preset.update(requirements=f'권장 총 메모리 {memory} GiB · 여유 {disk} GiB · {condition}',
                      fit='unchecked',reason='대상 점검으로 자원과 설치 상태를 확인하세요.')
        if not report or not all(key in report['tools'] for key in ids):
            continue
        tools = report['tools']
        issues = []
        missing = 0
        for key in ids:
            if tools[key]['state']=='blocked':
                issues.append(key+' 차단 · '+tools[key]['detail'])
            elif tools[key]['state']=='missing':
                missing += 1
            for port in worker.ports(key):
                if port in report['used']:
                    issues.append(f'{key} TCP {port} 사용 중 · 사용 주체 확인 필요')
        if missing and not result['links']:
            issues.append('오프라인 정책으로 설치 불가')
        if report['memory'] < memory*1024:
            issues.append(f"총 메모리 {report['memory']} MiB · 권장 미만")
        if report['free'] < disk*1024:
            issues.append(f"디스크 여유 {report['free']} MiB · 권장 미만")
        if issues:
            preset.update(fit='limited',reason=' / '.join(issues))
        else:
            reason = f'{transport.TARGETS[target]} · 권장 자원 충족 · 패키지 준비 {len(ids)-missing}/{len(ids)}'
            preset.update(fit='alternate',reason=reason)
            # Prefer a prepared stack within the target's intended role.
            candidate = (missing>0,rank)
            if target in roles and (score is None or candidate < score):
                score,best = candidate,preset
    if best:
        best['fit'] = 'recommended'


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


def operating_warning(ids,report):
    guide = GUIDES.get(frozenset(ids))
    if guide:
        _,_,memory,disk,condition = guide
        if report['memory'] < memory*1024 or report['free'] < disk*1024:
            return f'운영 권장 사양 미달 · 총 메모리 {memory} GiB, 디스크 여유 {disk} GiB 권장 · {condition}'
    return ''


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
            for port in worker.ports(key):
                if port in report['used']:
                    errors.append(f"{label} · 기본 TCP {port} 사용 중")
    if missing:
        floor = 1024*len(missing)
        if report['free'] < floor:
            errors.append(f'디스크 여유 권장 하한 {floor} MiB 미만')
        if report['memory'] < 4096:
            errors.append('총 메모리 4 GiB 미만')
        if not transport.network_allowed():
            errors.append('설치는 온라인 개발환경 네트워크 프로필에서만 가능합니다.')
        lines.append('여유 공간 기준은 누락 도구당 1 GiB입니다. 실제 크기는 달라질 수 있습니다. Homebrew 의존성이 함께 설치될 수 있습니다.')
    elif not errors:
        lines.append('새로 설치할 패키지가 없습니다.')
    warning = operating_warning(ids,report)
    if warning:
        lines.append(warning)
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
                        report['tools'],report['used'],operating_warning(ids,report),w.fingerprint(Path(worker.__file__))])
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
            result['message'] = '설치 점검 완료 · 1시간 동안 판정에 사용합니다. 별도 확인 필요: '+VERIFY[category]
            state.setdefault('target',group['target'])
            remember_check(state,target,report)
            persist = True
        else:
            preview,missing,blocked = plan(group,target,ids,report)
            preview += '\n\n패키지만 준비합니다. 별도 확인 필요: '+VERIFY[category]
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
                result['message'] = f'새로 준비한 도구 {len(missing)}개 · 선택을 저장했습니다. 서비스 시작·설정 변경 없음. 별도 확인 필요: '+VERIFY[category]
        result['report'] = report
    if persist:
        runtime.write(ROOT/(category+'.json'),json.dumps(state,sort_keys=True))
    result.update(target=target,ids=ids,saved=target in saved,selections=saved)
    rate_presets(result,target)
    return result


def main(args):
    require(len(args)==2,'maru configure status|probe|save|reset|plan|apply monitor|notify|logs|cert')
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
