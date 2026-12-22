"""Standalone Brain probe for /usr/bin/python3 -I -B -. Only state codes cross SSH."""
import http.client
import json
import os
from pathlib import Path
import platform
import subprocess

HOME=Path.home()
SPLASH=HOME/'splash/splash-1.8.1-arm64-macos26'
MODEL='Qwen4-35B-A3B-Heretic-Q4_K_S-f16head.gguf'
PROJECTOR='mmproj-Qwen4-35B-A3B-Heretic-BF16.gguf'
JOBS={'launchd':'local.qwen4-korean','brain-live':'local.brain-live.server',
      'brain-auto':'local.brain-auto.server','trend':'local.maru.trend.brain'}
SERVICES={'brain-live':(18764,'brain-live/brain_live.py','Brain Live · 안정성 관측'),
          'brain-auto':(18765,'brain-auto/auto_server.py','Brain Auto · 문맥 압축·라우팅'),
          'trend':(18767,'maru-trend/brain.py','MARU Trend · 추론 추이')}
EVIDENCE={
    **{key:dict(ready=f'{label} {port} 수신 중',different=label+' 정지 또는 실행 경로·포트 불일치',
                missing=label+' 미등록 또는 구성 없음') for key,(port,_,label) in SERVICES.items()},
    'launchd':dict(ready='Qwen4 기동 서비스',different='Qwen4 서비스 정지 또는 8080 소유자 불일치',missing='기동 서비스 미등록'),
    'tuning':dict(ready='NVFP4 · 동시 요청 1 · 상시 적재',different='추론 인자 불일치',missing='최적화 모듈 부족'),
    'tailscale':dict(ready='Tailscale 데몬 실행 중',different='Tailscale 데몬 미확인'),
    'apple-silicon':dict(ready='macOS arm64 확인',different='macOS arm64 아님'),
    'health':dict(ready='8080 /health HTTP 200',different='8080 /health HTTP 200 아님',missing='8080 연결 거부'),
    'splash':dict(ready='Splash 1.8.1 실행 중 · Python과 런처 확인',missing='Splash 1.8.1 구성 파일 부족',different='8080에서 Splash 1.8.1 미실행'),
    'qwen4':dict(ready='Qwen4 실행 스크립트 확인 · '+MODEL+' 사용 중',missing='Qwen4 실행 스크립트 없음',different='지정 Qwen4 모델 미확인'),
    'lora':dict(ready='별도 LoRA 실행 인자 또는 어댑터 파일 감지',missing='별도 LoRA 미감지 · 가중치 병합 여부는 판별 불가'),
    'mmproj':dict(ready=PROJECTOR+' 사용 중',different='지정 mmproj 미확인'),
}


def evidence(states):
    if not isinstance(states,dict) or states.keys()!=EVIDENCE.keys():
        raise ValueError('Brain 점검 항목 확인 필요')
    rows={}
    for key,labels in EVIDENCE.items():
        state=states[key]
        if not isinstance(state,str) or (state!='unknown' and state not in labels):
            raise ValueError('Brain 점검 상태 확인 필요')
        rows[key]=(state,labels.get(state,'조회 불가'))
    lora=rows.pop('lora')
    state,detail=rows['qwen4']
    rows['qwen4']=(state,detail+'\n'+('LoRA 조회 불가' if lora[0]=='unknown' else lora[1]))
    # The three processes and launch policy are one user-managed tool.
    parts=[rows.pop(k) for k in ('launchd','tuning','brain-auto','brain-live')]
    status=next((code for code in ('missing','different','unknown') if any(s==code for s,_ in parts)),'ready')
    rows['brain-workbench']=(status,'\n'.join(f'{name} · {detail}' for name,(_,detail) in
                                      zip(('기동','튜닝','Auto','Live'),parts)))
    return rows


def executable(path):
    return path.is_file() and os.access(path,os.X_OK)


def query(*args):
    try:
        result=subprocess.run(args,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,timeout=4)
    except (OSError,subprocess.TimeoutExpired):
        return None
    return result.stdout if result.returncode==0 else None


def jobs(pids=None):
    # Without a label, list reports only PID, status and label, not arguments or environment.
    table=query('/bin/launchctl','list')
    if not table:
        return dict.fromkeys(JOBS,'unknown')
    labels={label.encode():key for key,label in JOBS.items()}
    states=dict.fromkeys(JOBS,'missing')
    for line in table.splitlines():
        fields=line.split()
        if len(fields)==3 and fields[2] in labels:
            states[labels[fields[2]]]='ready' if fields[0].isdigit() else 'different'
            if pids is not None and fields[0].isdigit():
                pids[labels[fields[2]]]=fields[0]
    return states


def health():
    conn=http.client.HTTPConnection('127.0.0.1',8080,timeout=3)
    try:
        conn.request('GET','/health')
        return 'ready' if conn.getresponse().status==200 else 'different'
    except ConnectionRefusedError:
        return 'missing'
    except (OSError,http.client.HTTPException):
        return 'unknown'
    finally:
        conn.close()


def owner(port):
    listeners=query('/usr/sbin/lsof','-nP',f'-iTCP:{port}','-sTCP:LISTEN','-Fp')
    if not listeners:
        return None
    pids={line[1:] for line in listeners.splitlines() if line.startswith(b'p') and line[1:].isdigit()}
    if len(pids)!=1:
        return None
    return pids.pop()


def listener_files(running=None):
    listener=owner(8080)
    if not listener:
        return None
    if running is not None:
        running['listener']=listener
    # Splash's Python launcher owns port 8080. Only its own direct engine
    # child, not an unrelated or idle installation, can supply model evidence.
    processes=query('/bin/ps','-axo','pid=,ppid=,comm=')
    if not processes:
        return None
    engines=[]
    for line in processes.splitlines():
        fields=line.split(None,2)
        if len(fields)!=3:
            continue
        pid,parent,command=fields
        if pid.isdigit() and (pid==listener or parent==listener) and command.endswith(b'/engine/splash'):
            engines.append(pid)
    if len(engines)!=1:
        return None
    if running is not None:
        running['engine']=engines[0]
    return query('/usr/sbin/lsof','-nP','-p',engines[0].decode('ascii'),'-Ffn0')


def serving(running=None):
    states=dict.fromkeys(('splash','qwen4','mmproj'),'unknown')
    files=listener_files(running)
    if files:
        # NUL-terminated fields prevent newlines in filenames from forging records.
        engine=None
        models=set()
        text=False
        for field in files.split(b'\0'):
            if field.startswith(b'\nf'):
                text=field==b'\nftxt'
            elif field.startswith(b'n/') and b'\n' not in field and b'\r' not in field:
                name=os.fsdecode(field[1:])
                if text and name.endswith('/engine/splash'):
                    engine=name
                elif running is not None and (name.endswith('/adapter_model.safetensors') or
                                              name.lower().endswith('.gguf') and 'lora' in os.path.basename(name).lower()):
                    running['adapter']=True
                elif name.endswith('.gguf'):
                    models.add(os.path.basename(name))
        states['splash']='ready' if engine==str(SPLASH/'engine/splash') else 'different'
        if engine:
            states['qwen4']='ready' if MODEL in models else 'different'
            states['mmproj']='ready' if PROJECTOR in models else 'different'
    if not (executable(SPLASH/'engine/splash') and executable(SPLASH/'python/bin/python3') and (SPLASH/'install/launcher.py').is_file()):
        states['splash']='missing'
    if not (HOME/'bin/qwen4-serve.sh').is_file():
        states['qwen4']='missing'
    return states


def arguments(pid):
    # Filter on the target. Nothing from the command line is serialized.
    raw=query('/bin/ps','-ww','-p',pid.decode('ascii'),'-o','args=')
    return raw.split() if raw else []


def tuning(args):
    root=HOME/'.local/share'
    modules=('brain-auto/context_pack.py','brain-auto/dispatch.py','brain-auto/search_route.py',
             'brain-live/stability.py')
    if not all((root/name).is_file() for name in modules):
        return 'missing'
    if not args:
        return 'unknown'
    for flag,value in ((b'--kv-format',b'nvfp4'),(b'--max-concurrent-requests',b'1'),(b'--idle-release',b'off')):
        if args.count(flag)!=1 or args[args.index(flag)+1:args.index(flag)+2]!=[value]:
            return 'different'
    return 'ready'


def service(key,pid):
    port,relative,_=SERVICES[key]
    path=HOME/'.local/share'/relative
    if not path.is_file():
        return 'missing'
    args=arguments(pid)
    if not args:
        return 'unknown'
    return 'ready' if os.fsencode(path) in args and owner(port)==pid else 'different'


def collect():
    running={}
    states=jobs(running)
    states['apple-silicon']='ready' if platform.system()=='Darwin' and platform.machine()=='arm64' else 'different'
    states.update(serving(running))
    if 'launchd' in running and running['launchd']!=running.get('listener'):
        states['launchd']='different' if 'listener' in running else 'unknown'
    for key in SERVICES:
        if key in running:
            states[key]=service(key,running[key])
    engine=arguments(running['engine']) if 'engine' in running else []
    launcher=arguments(running['listener']) if 'listener' in running else []
    flags=(b'--lora',b'--lora-scaled',b'--adapter',b'--lora-adapter')
    states['lora']='unknown'
    if running.get('adapter') or any(arg.split(b'=',1)[0] in flags for arg in engine+launcher):
        states['lora']='ready'
    elif engine and launcher and states['qwen4']=='ready':
        states['lora']='missing'
    states['tuning']=tuning(engine)
    processes=query('/bin/ps','-axo','comm=')
    states['tailscale']=('ready' if any(line.endswith(b'/tailscaled') for line in processes.splitlines())
                         else 'different') if processes else 'unknown'
    states['health']=health()
    return states


if __name__=='__main__':
    print(json.dumps(collect()))
