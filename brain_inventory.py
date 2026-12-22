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
TOOLS={
    'tailscale':Path('/opt/homebrew/bin/tailscale'), 'python3':Path('/usr/bin/python3'),
    'brew':Path('/opt/homebrew/bin/brew'), 'uv':Path('/opt/homebrew/bin/uv'),
    'rtk':HOME/'.local/share/maru-tools/bin/rtk', 'mlx-lm':HOME/'.local/bin/mlx_lm.server',
    'graphify':HOME/'.local/bin/graphify',
}
JOBS={'launchd':'local.qwen4-korean','brain-live':'local.brain-live.server','brain-auto':'local.brain-auto.server'}
EVIDENCE={
    **{key:dict(ready='실행 파일 확인',missing='지정 경로에 실행 파일 없음') for key in TOOLS},
    **{key:dict(ready=label+' 실행 중',different=label+' 정지',missing=label+' 미등록') for key,label in JOBS.items()},
    'apple-silicon':dict(ready='macOS arm64 확인',different='macOS arm64 아님'),
    'health':dict(ready='8080 /health HTTP 200',different='8080 /health HTTP 200 아님',missing='8080 연결 거부'),
    'splash':dict(ready='Splash 1.8.1 실행 중 · Python과 런처 확인',missing='Splash 1.8.1 구성 파일 부족',different='8080에서 Splash 1.8.1 미실행'),
    'qwen4':dict(ready='Qwen4 실행 스크립트 확인 · '+MODEL+' 사용 중',missing='Qwen4 실행 스크립트 없음',different='지정 Qwen4 모델 미확인'),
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
    return rows


def executable(path):
    return path.is_file() and os.access(path,os.X_OK)


def query(*args):
    try:
        result=subprocess.run(args,stdin=subprocess.DEVNULL,stdout=subprocess.PIPE,stderr=subprocess.DEVNULL,timeout=4)
    except (OSError,subprocess.TimeoutExpired):
        return None
    return result.stdout if result.returncode==0 else None


def jobs():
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


def listener_files():
    listeners=query('/usr/sbin/lsof','-nP','-iTCP:8080','-sTCP:LISTEN','-Fp')
    if not listeners:
        return None
    pids={line[1:] for line in listeners.splitlines() if line.startswith(b'p') and line[1:].isdigit()}
    if len(pids)!=1:
        return None
    listener=pids.pop()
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
    return query('/usr/sbin/lsof','-nP','-p',engines[0].decode('ascii'),'-Ffn0')


def serving():
    states=dict.fromkeys(('splash','qwen4','mmproj'),'unknown')
    files=listener_files()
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


def collect():
    states={key:'ready' if executable(path) else 'missing' for key,path in TOOLS.items()}
    states['apple-silicon']='ready' if platform.system()=='Darwin' and platform.machine()=='arm64' else 'different'
    states.update(jobs())
    states.update(serving())
    states['health']=health()
    return states


if __name__=='__main__':
    print(json.dumps(collect()))
