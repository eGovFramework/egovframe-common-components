"""Approved, fixed-role bootstrap over existing strict OpenSSH trust."""
import hashlib
import ipaddress
import json
from pathlib import Path
import re
import subprocess
import tempfile
import time

import brain_inventory
import local_ai
import ssh_manage as ssh
import token_runtime as tools
import workbench as w
from workbench import require

TARGETS=w.HOME/'.config/maru/token-servers.json'
WORKER=Path(__file__).with_name('token_runtime.py')
ALIASES={'brain':'maru-brain','home':'maru-agents'}


def target(role):
    require(role in ALIASES,'역할 확인 필요')
    if not TARGETS.exists() and not TARGETS.is_symlink():
        return None
    require(not TARGETS.is_symlink() and not TARGETS.stat().st_mode & 0o077,'서버 설정 권한 확인 필요')
    entry=json.loads(TARGETS.read_text()).get(role)
    if entry is not None:
        require(isinstance(entry,dict) and all(isinstance(entry.get(k),str) for k in ('name','alias')),'서버 경로 확인 필요')
        require(ipaddress.IPv4Address(entry['alias']).is_private,'알려진 호스트 별칭 확인 필요')
        ssh.filename(entry['name'])
    return entry


def connection(role):
    local_ai.allowed("http://127.0.0.1:8080/v1")
    cfg=target(role)
    if cfg:
        devices=[d for d in ssh.peers() if d['host'].lower()==f'maru-{role}-server' and d['online']]
        require(len(devices)==1,tools.ROLE_LABELS[role]+' · Tailscale 기기 연결 확인 필요')
        ip=ipaddress.IPv4Address(devices[0]['ip'])
        require(ip in ipaddress.ip_network('100.64.0.0/10'),'Tailscale 주소 확인 필요')
        user='agents' if role=='home' else 'cortex'
        args=ssh.ssh_options(ssh.filename(cfg['name']))+['-oHostKeyAlgorithms=ssh-ed25519',
              '-oHostKeyAlias='+cfg['alias'], '-oGlobalKnownHostsFile=/dev/null','-oUserKnownHostsFile='+str(ssh.SSH/'known_hosts')]
        host=user+'@'+str(ip)
    else:
        args=['/usr/bin/ssh','-oBatchMode=yes','-oStrictHostKeyChecking=yes','-oUpdateHostKeys=no',
              '-oConnectTimeout=6','-oForwardAgent=no','-oPreferredAuthentications=publickey']
        host=ALIASES[role]
    return args+['-T','-oClearAllForwardings=yes','-oControlPath=none',host,'/usr/bin/python3','-I','-B','-']


def inventory():
    try:
        args=connection('brain')
        source=Path(__file__).with_name('brain_inventory.py').read_bytes()
        result=subprocess.run(args,input=source,capture_output=True,timeout=30)
    except subprocess.TimeoutExpired:
        raise ValueError('원격 추론 서버 조회 시간 초과') from None
    except (OSError,KeyError,TypeError,AttributeError,subprocess.CalledProcessError):
        raise ValueError('원격 추론 서버 SSH 설정과 Tailscale 연결을 확인하세요.') from None
    require(result.returncode==0,'원격 추론 서버 SSH 조회 실패 · 연결, 호스트 지문과 공개키를 확인하세요.')
    require(len(result.stdout)<=4096,'원격 추론 서버 점검 응답 크기 확인 필요')
    try:
        states=json.loads(result.stdout)
    except (ValueError,RecursionError):
        raise ValueError('원격 추론 서버 점검 응답 형식 확인 필요') from None
    return brain_inventory.evidence(states)


# Schema 1: the latest check and attempt per role, never SSH output or key paths.
MAX_AGE=15*60
PROFILES={'missing':'없음','ready':'현재 설정','legacy':'이전 설정','protected':'사용자 설정 보호'}
SERVICES={'brain':('Qwen4','실시간 모니터링','자동 제어','원격 추론 관리','추론 /health'),
          'home':('local.hermes-gateway','local.knowledge-search','원격 추론 중계','추론 /health')}
ERRORS={'checking':'점검 중 또는 중단 · 다시 점검하세요.',
        'uncertain':'변경 진행 중 또는 전송 결과 불확실 · 재실행 전 연결 점검이 필요합니다.',
        'stale':'기준 변경 또는 점검 만료 · 실행하지 않았습니다. 다시 점검하세요.',
        'denied':'권한 없음 · SSH 공개키와 계정을 확인하세요.',
        'offline':'오프라인 또는 SSH 연결 실패 · 네트워크와 호스트 지문을 확인하세요.',
        'failed':'점검 실패 · 서버 계정, 설치 경로 및 진행 중인 작업을 확인하세요.'}


def _target(role):
    cfg=target(role)
    config=ssh.SSH/'config'
    alias=cfg['alias'] if cfg else ALIASES[role]
    # Never run ssh -G here: Match exec can run a command.
    files=[config,ssh.SSH/'known_hosts']
    registered=bool(cfg)
    if not cfg and config.is_file():
        files.extend(sorted((ssh.SSH/'maru.d').glob('*.conf')))
        for path in [config,*files[2:]]:
            text=path.read_text(errors='replace')
            # Other Include paths may declare the alias; leave explicit checks available.
            if re.search(r'(?im)^\s*include\s+',text) or any(
                    alias in line.lower().replace('"','').split()
                    for line in re.findall(r'(?im)^\s*host[ \t=]+([^#\n]+)',text)):
                registered=True
                break
    state=[cfg,role,w.fingerprint(WORKER),[w.fingerprint(p) for p in files if p.is_file()]]
    identity=hashlib.sha256(json.dumps(state,sort_keys=True).encode()).hexdigest()
    # Keep SSH transport aliases out of the presentation, even with Include-only configs.
    return cfg['alias'] if cfg else '',identity,registered


def _valid_versions(role,versions):
    return (isinstance(versions,dict) and set(versions)==set(tools.ROLES[role]) and
            all(v is None or v=='unknown' or (isinstance(v,str) and re.fullmatch(r'\d{1,8}\.\d{1,8}\.\d{1,8}',v))
                for v in versions.values()))


def _valid_updates(data):
    updates=data.get('updates')
    parallel=data.get('parallel')
    if (not isinstance(updates,dict) or not isinstance(parallel,list) or
            not all(k in ('codegraph','omp') and k in updates for k in parallel)):
        return False
    for key,target in updates.items():
        current=data['versions'].get(key)
        if (current in (None,'unknown') or target!=tools.VERSIONS[key] or
                (key in tools.NPM and data.get('node')!='ready') or
                tuple(map(int,current.split('.')))>=tuple(map(int,target.split('.')))):
            return False
    return True


def _valid(role,data):
    return (isinstance(data,dict) and _valid_versions(role,data.get('versions')) and
            data.get('profile') in (PROFILES if role=='home' else (None,)) and
            data.get('node') in (None,'missing','ready','protected') and
            _valid_updates(data) and data.get('outcome') in ('checked','restored','updated','stale','failed','partial') and
            isinstance(data.get('revision'),str) and re.fullmatch('[0-9a-f]{64}',data['revision']) and
            isinstance(data.get('services'),list) and len(data['services'])==len(SERVICES[role]) and
            all(type(v)==bool for v in data['services']))


def _cache(role):
    return w.STATE/('remote-tools-'+role+'.json')


def _load(role,identity):
    try:
        data=json.loads(_cache(role).read_text())
        if (data['schema']==1 and data['target']==identity and data.get('error') in (*ERRORS,None)
                and type(data['attempt'])==int):
            if 'result' not in data:
                return data
            if (_valid(role,data['result']) and _valid_versions(role,data['local']) and
                    type(data['checked'])==int and 0<data['checked']<2**32):
                return data
    except (OSError,ValueError,KeyError,TypeError,RecursionError):
        pass
    return dict(schema=1,target=identity)


def _save(role,data):
    path=_cache(role)
    with tempfile.TemporaryDirectory(dir=path.parent) as folder:
        tmp=Path(folder)/'result'
        tmp.write_text(json.dumps(data))
        tmp.chmod(0o600)
        tmp.replace(path)


def _request(role,verb,revision):
    args=connection(role)+[role,verb]
    if revision:
        args.append(revision)
    proc=subprocess.run(args,input=WORKER.read_bytes(),capture_output=True,timeout=1800 if revision else 150)
    if proc.returncode:
        if b'Permission denied' in proc.stderr or '계정 불일치'.encode() in proc.stderr:
            raise PermissionError()
        if proc.returncode==255:
            raise ConnectionError()
        raise ValueError('원격 점검 실패')
    require(len(proc.stdout)<=8192,'점검 응답 크기 확인 필요')
    result=json.loads(proc.stdout)
    allowed={'inspect':('checked',),'restore':('restored','failed','partial','stale'),
             'update':('updated','failed','partial','stale')}
    require(_valid(role,result) and result['outcome'] in allowed[verb],'점검 응답 확인 필요')
    return {key:result[key] for key in ('versions','updates','parallel','revision','node','profile','services','outcome')}


def _summary(result,local):
    versions=result['versions']
    missing=sum(v is None for v in versions.values())
    changed=sum(v not in (None,'unknown') and local[k] not in (None,'unknown',v) for k,v in versions.items())
    issues=[]
    if missing:
        issues.append(f'누락 {missing}개')
    if changed:
        issues.append(f'이 Mac과 버전 다름 {changed}개')
    if result['updates']:
        issues.append(f"업데이트 가능 {len(result['updates'])}개")
    if 'unknown' in versions.values() or 'unknown' in local.values():
        issues.append('버전 확인 불가')
    if result['profile'] not in (None,'ready'):
        issues.append('전용 프로필 '+PROFILES[result['profile']])
    if result['node']=='protected':
        issues.append('전용 Node 확인 필요')
    if not all(result['services']):
        issues.append('서비스 확인 필요')
    outcome={'checked':'점검 완료','restored':'도구 복구 후 재확인','stale':'기준 변경 · 실행 안 함',
             'updated':'도구 업데이트 후 재확인','failed':'변경 실패','partial':'일부 변경 실패 · 남은 항목만 재검토하세요.'}[result['outcome']]
    return ' · '.join([outcome]+issues),bool(issues) or result['outcome'] in ('failed','partial','stale')


def execute(role,data,verb):
    changing=verb!='inspect'
    revision=data['result']['revision'] if changing else None
    data.update(attempt=time.time_ns(),error='uncertain' if changing else 'checking')
    _save(role,data)
    try:
        local=tools.tool_versions(tools.ROLES[role])
        if _target(role)[1]!=data['target'] or (changing and
                (local!=data['local'] or not 0<=time.time()-data['checked']<MAX_AGE)):
            data['error']='stale'
            _save(role,data)
            return tools.ROLE_LABELS[role]+' · '+ERRORS['stale']
        result=_request(role,verb,revision)
        if result['outcome']=='updated':
            require(all(result['versions'][k]==v for k,v in data['result']['updates'].items()),'업데이트 결과 불일치')
        require(_target(role)[1]==data['target'],'서버 설정 변경 감지')
        data.update(result=result,local=local,checked=int(time.time()),error=None)
    except (ConnectionError,subprocess.TimeoutExpired):
        data['error']='uncertain' if changing else 'offline'
    except PermissionError:
        data['error']='uncertain' if changing else 'denied'
    except (OSError,ValueError,KeyError,TypeError,AttributeError,RecursionError,subprocess.CalledProcessError):
        data['error']='uncertain' if changing else 'failed'
    _save(role,data)
    return tools.ROLE_LABELS[role]+' · '+(ERRORS[data['error']] if data['error'] else _summary(result,local)[0])


def _version(value):
    return '미설치' if value is None else '확인 불가' if value=='unknown' else value


def _comparison(result,local,*,restoring=False):
    lines=[]
    for key,current in result['versions'].items():
        after=' · 유지'
        if current is None and restoring:
            after=' → '+tools.VERSIONS[key]+' 설치 예정'
        elif not restoring and key in result['updates']:
            after=' → '+result['updates'][key]+(' 전용 설치 가능' if key in result['parallel'] else ' 업데이트 가능')
        lines.append(f'{key} · 이 Mac {_version(local[key])} / 원격 {_version(current)}'+after)
    if result['node']:
        lines.append('전용 Node · '+{'missing':'없음 → '+tools.VERSIONS['node']+' 설치 예정' if restoring else '없음',
                                  'ready':'유지','protected':'기존 설치 보호'}[result['node']])
    profile=result['profile']
    if profile:
        lines.append('OMP 전용 프로필 · '+PROFILES[profile]+(' → 전용 MCP 설정' if restoring and profile in ('missing','legacy') else ''))
    return '\n'.join(lines)


def panel(page):
    blocked=''
    try:
        local_ai.allowed('http://127.0.0.1:8080/v1')
    except (OSError,ValueError,KeyError,TypeError,AttributeError) as e:
        blocked='기기 오프라인 모드' if '오프라인' in str(e) else '연결 제한 · 개발환경 프로필 확인 필요'
    for role,label in tools.ROLE_LABELS.items():
        try:
            alias,identity,registered=_target(role)
        except (OSError,ValueError,TypeError,AttributeError,RecursionError):
            page.row(label,'token-servers.json 형식과 권한 확인 필요')
            page.rows[-1].update(role=role,alias=label,status='등록 확인 실패',warning=True)
            continue
        title=f'{label} · {alias}' if alias else label
        data=_load(role,identity)
        result=data.get('result')
        status=blocked or ERRORS.get(data.get('error'),'')
        if not registered:
            status='미등록 · 연결에서 SSH 별칭과 신뢰 설정을 확인하세요.'
        detail=[]
        warning=bool(data.get('error'))
        if result:
            summary,attention=_summary(result,data['local'])
            if not 0<=time.time()-data['checked']<MAX_AGE:
                status=status or '오래된 결과 · 다시 점검하세요.'
            detail+=['마지막 결과 · '+time.strftime('%Y-%m-%d %H:%M:%S',time.localtime(data['checked']))+' · '+summary,
                     _comparison(result,data['local']),
                     ' / '.join(key+(' 정상' if ok else ' 확인 필요') for key,ok in zip(SERVICES[role],result['services']))]
            warning=warning or (not status and attention)
        page.row(title,'\n'.join(([status] if status else [])+detail) or '미확인 · 점검을 승인하면 SSH로 연결합니다.')
        page.rows[-1].update(role=role,alias=alias or label,status=status or (summary if result else '미확인'),
                             checked=data.get('checked'),warning=warning,ready=bool(result and not status))
        if blocked or not registered:
            continue
        state=[identity,data.get('attempt')]
        page.action(role+'-check','연결 점검',title+'\n이 Mac과 원격의 도구 버전, 원격 서비스와 추론 /health를 조회합니다. 설치하거나 설정을 바꾸지 않습니다.',
                    lambda r=role,d=data:execute(r,d,'inspect'),state)
        if status or not result:
            continue
        if result['updates']:
            changes=[f"{key} · 원격 {result['versions'][key]} → {target}"+
                     (' · 별도 설치' if key in result['parallel'] else ' · 관리 경로 전환')
                     for key,target in result['updates'].items()]
            if result['parallel']:
                changes.append('기존 명령은 그대로 두고 WorkBench는 ~/.local/share/maru-tools/bin을 우선합니다. '
                               '셸에서 새 버전을 쓰려면 이 경로를 PATH 맨 앞에 두세요.')
                if 'codegraph' in result['parallel']:
                    changes.append('기존 전용 프로필의 CodeGraph 연결은 설치 후 복구 계획에서 별도로 검토하세요.')
            message=(title+' · 관리 도구 업데이트\n'+'\n'.join(changes)+
                     '\n이전 버전은 보관합니다. 누락 도구·외부 설치·프로필은 변경하지 않습니다. 설치 후 버전을 다시 확인합니다.')
            page.action(role+'-update','업데이트 검토',message,lambda r=role,d=data:execute(r,d,'update'),[state,result['revision']])
        if ('unknown' in result['versions'].values() or
                'protected' in (result['profile'],result['node']) or
                (None not in result['versions'].values() and result['profile'] not in ('missing','legacy'))):
            continue
        message=(title+' · 원격 도구 복구\n'+_comparison(result,data['local'],restoring=True)+
                 '\n서버 전체 백업이나 서비스·데이터 복원이 아닙니다. 원격 사용자 권한으로 누락 도구만 내려받아 사용자 폴더에 설치합니다. '
                 '기본 프로필·인증·모델·이 Mac은 변경하지 않습니다. 자동 복구는 없으며 전용 경로를 백업한 뒤 수동 분리해야 합니다.')
        page.action(role+'-setup','복구 계획 검토',message,lambda r=role,d=data:execute(r,d,'restore'),[state,result['revision']])
