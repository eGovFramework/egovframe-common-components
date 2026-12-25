"""Approved, fixed-role bootstrap over existing strict OpenSSH trust."""
import ipaddress
import json
from pathlib import Path
import subprocess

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
    if not TARGETS.exists():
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


def execute(role,verb):
    require(verb in ('check','setup'),'작업 확인 필요')
    args=connection(role)+[role,verb]
    result=subprocess.run(args,input=WORKER.read_bytes(),capture_output=True,timeout=1800 if verb=='setup' else 110)
    if result.returncode==255:
        raise ValueError(tools.ROLE_LABELS[role]+' SSH 연결 실패 · 계정, Tailscale, 기존 호스트 지문과 공개키를 확인하세요.')
    require(result.returncode==0,tools.ROLE_LABELS[role]+' 설정 실패 · '+result.stderr.decode(errors='replace').strip()[-220:])
    return tools.ROLE_LABELS[role]+' · '+('설정 결과' if verb=='setup' else '점검 결과')+'\n'+result.stdout.decode(errors='replace').strip()[:1300]


def panel(page):
    for role,toolnames in tools.ROLES.items():
        label=tools.ROLE_LABELS[role]
        description=('RTK와 원격 추론 상태를 점검합니다. 모델과 추론 설정은 바꾸지 않습니다.' if role=='brain' else
                     'RTK, Context Mode, QMD, CodeGraph, OMP 전용 프로필과 원격 추론 서버 연결을 확인합니다.')
        try:
            cfg=target(role)
        except (OSError,ValueError,TypeError,AttributeError):
            page.row(label+' 서버','token-servers.json 형식과 권한 확인 필요')
            continue
        via=label+(' · Tailscale 및 SSH' if cfg else ' · SSH 별칭')
        page.row(label+' 서버',via+'\n'+description)
        for verb,title in [('check','연결 점검'),('setup','도구 재설정')]:
            message=via+'\n'+description+'\n'
            if verb=='setup':
                message+='빠진 도구만 사용자 폴더에 다운로드합니다. 이미 설치한 도구, 기본 프로필, 인증, 서비스와 데이터는 유지합니다. 서버 초기화나 서비스 복원이 아닙니다.'
            else:
                message+='SSH로 도구 버전, launchd 상태와 원격 추론 서버의 /health를 확인합니다.'
            page.action(role+'-'+verb,label+' '+title,message,lambda r=role,v=verb:execute(r,v),
                        [cfg,w.fingerprint(WORKER),[tools.VERSIONS[n] for n in toolnames]])
