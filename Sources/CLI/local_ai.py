"""User-selected OpenAI-compatible endpoints. No discovery or automatic inference."""
from contextlib import closing
import sqlite3
import ipaddress
import json
import math
import os
from time import monotonic
from pathlib import Path
import re
import subprocess
import sys
from http.client import HTTPConnection, HTTPSConnection, HTTPException, IncompleteRead
from urllib.parse import urlsplit

sys.dont_write_bytecode = True
sys.path.insert(0,str(Path(__file__).resolve().parent))
import network
import ops
import runtime
import workbench as w
import splash_auth
from workbench import require

HOME = w.HOME
LOOP = "127.0.0.1"


def address(value):
    value = value.strip()
    require(re.fullmatch(r"(?:https?://)?(?:localhost|[0-9.]+)(?::[0-9]{1,5})?(?:/v1)?/?",value),
            "로컬 또는 Tailscale IPv4 주소와 포트를 입력하세요. 키는 주소에 넣지 마세요.")
    url = urlsplit(value if "://" in value else "http://"+value)
    host = LOOP if url.hostname=="localhost" else str(ipaddress.IPv4Address(url.hostname))
    require(host==LOOP or ipaddress.ip_address(host) in ipaddress.ip_network("100.64.0.0/10"),
            "127.0.0.1 또는 Tailscale 기기만 지원합니다.")
    port = url.port if url.port is not None else (443 if url.scheme=="https" else 8080)
    require(port>0,"포트를 확인하세요.")
    return f"{url.scheme}://{host}:{port}/v1"


def binding(base):
    return HOME/".config/maru/ai-peers"/(ops.digest(base)+".json")


def require_online(*,direct=False):
    profile,policy = network.read_profile()
    require(profile=="personal" and (policy.get("valid") or (direct and policy.get("unconfigured"))),
            "유효한 개발환경 프로필에서만 연결할 수 있습니다.")
    file = HOME/".config/maru/fleet.json"
    if file.exists() or file.is_symlink():
        import ax_fleet
        cfg = ax_fleet.validate(json.loads(runtime.read(file)))
        require(not cfg.get("offline"),"기기 오프라인 모드입니다.")


def allowed(base,bind=False):
    endpoint = urlsplit(base)
    require_online(direct=endpoint.hostname == LOOP and endpoint.port != 18765)
    host = endpoint.hostname
    if host==LOOP:
        if endpoint.port==18765:
            import ssh_manage
            ssh_manage.tunnel_guard()
        return "이 Mac"
    cmd = Path("/usr/local/bin/tailscale")
    if not cmd.exists():
        cmd = Path("/opt/homebrew/bin/tailscale")
    require(cmd.is_file(),"Tailscale CLI가 필요합니다.")
    result = subprocess.run([cmd,"status","--json"],capture_output=True,timeout=6)
    require(result.returncode==0,"Tailscale 연결 확인 필요")
    data = json.loads(result.stdout)
    require(data.get("BackendState")=="Running","Tailscale 연결 확인 필요")
    require(host not in data["Self"]["TailscaleIPs"],"이 Mac의 주소입니다. 로컬 서버에는 127.0.0.1을 사용하세요.")
    for peer in data["Peer"].values():
        if host in peer.get("TailscaleIPs",[]) and peer.get("Online") is True:
            config=splash_auth.match(base)
            if config:
                require(peer.get("ID")==config["node"] and peer["HostName"]==config["host"],"등록한 원격 추론 서버가 아닙니다.")
            path=binding(base)
            if path.exists() or path.is_symlink():
                require(peer.get("ID") and json.loads(runtime.read(path))==peer["ID"],
                        "Tailscale 기기 ID가 변경되었습니다. 기존 키를 사용하지 않습니다.")
            if bind:
                require(peer.get("ID"),"기기 ID 확인 필요")
                runtime.write(path,json.dumps(peer["ID"]))
            return peer["HostName"]
    raise ValueError("온라인 Tailscale 기기에서 주소를 찾지 못했습니다.")


def service(base):
    if base=="http://127.0.0.1:18765/v1":
        return "local.maru.brain"
    return "local.maru.omp."+ops.digest(base)[:24]


class CredentialError(ValueError):
    pass


class AuthenticationNeeded(CredentialError):
    pass


def key(base):
    try:
        result = subprocess.run(["/usr/bin/security","find-generic-password","-s",service(base),
                                 "-a",HOME.name,"-w"],capture_output=True,timeout=30)
    except (OSError,subprocess.SubprocessError):
        raise CredentialError("API 키를 읽지 못했습니다. 키체인 접근을 확인하세요.") from None
    if result.returncode==44 or (not result.returncode and not result.stdout.strip()):
        raise AuthenticationNeeded("API 키가 필요합니다. 직접 입력해 주세요.")
    if result.returncode:
        raise CredentialError("키체인 접근을 허용하거나 API 키를 직접 입력하세요.")
    secret = result.stdout.strip()
    if not re.fullmatch(rb"[!-~]{1,4096}",secret):
        raise CredentialError("API 키 형식을 확인하세요.")
    return secret.decode("ascii")


class ModelUnavailable(ValueError):
    pass


class DiscoveryInterrupted(ModelUnavailable):
    """A transient failure of the read-only model list, never an inference."""


def check_loading(response):
    """Only explicit server startup messages distinguish loading from other 503s."""
    if response.status != 503:
        return
    try:
        raw = response.read(8193)
        if len(raw) > 8192:
            return
        text = raw.decode().strip()
        if text.startswith('{'):
            data = json.loads(text)
            error = data.get('error',data)
            text = error.get('message',error.get('status')) if isinstance(error,dict) else error
    except (HTTPException,OSError,ValueError,RecursionError):
        return
    # Never echo a provider's response: it could contain credentials or a prompt.
    if isinstance(text,str) and re.fullmatch(
            r'(?:loading(?: (?:the )?model)?|(?:the )?model (?:is )?(?:still )?loading)[. …]*',
            text.strip(),re.IGNORECASE):
        raise ModelUnavailable("모델 로딩 중 · HTTP 503 · 로딩이 끝난 뒤 다시 시도하세요.")


def _splash_commands(candidates,parents,workbenches):
    # macOS KERN_PROCARGS2: executable, padding, argc strings, then environment.
    # Never run ps with args, export command lines or decode credentials.
    import ctypes
    import os
    buf = bytearray(os.sysconf('SC_ARG_MAX'))
    output = (ctypes.c_char * len(buf)).from_buffer(buf)
    sysctl = ctypes.CDLL(None).sysctl
    for pid,parent in candidates:
        size = ctypes.c_size_t(len(buf))
        mib = (ctypes.c_int * 3)(1,49,int(pid))
        if not sysctl(mib,3,output,ctypes.byref(size),None,0) and size.value >= 5:
            if _splash_command(buf,size.value,pid in parents or parent in workbenches):
                return True
    return False


def _splash_command(buf,size,identified):
    argc = int.from_bytes(buf[:4],'little')
    pos = buf.find(0,4,size)
    if pos < 0:
        return False
    while pos < size and not buf[pos]:
        pos += 1
    def argument():
        nonlocal pos,argc
        if not argc:
            return None
        end = buf.find(0,pos,size)
        if end < 0:
            return None
        start,pos,argc = pos,end+1,argc-1
        return memoryview(buf)[start:end]

    executable = argument()
    if executable is None:
        return False
    path = bytes(executable)
    first = argument()
    while first in (b'-s',b'-u',b'-I',b'-B',b'-P'):
        first = argument()
    if first == b'-m':
        if argument()!=b'server.server' or not (identified or b'/splash/' in path or b'/splash-' in path):
            return False
    elif first == b'serve':
        if path.split(b'/')[-1]!=b'splash':
            return False
    elif first is not None and first[-len(b'/install/launcher.py'):]==b'/install/launcher.py':
        script = bytes(first)
        if not (b'/splash/' in script or b'/splash-' in script) or argument()!=b'serve':
            return False
    else:
        return False
    while argc:
        arg = argument()
        if arg is None:
            return False
        if arg in (b'--port',b'-p') and argument()!=b'8000':
            return False
        if arg[:7]==b'--port=' and arg[7:]!=b'8000':
            return False
        if arg==b'--host' and argument() not in (b'127.0.0.1',b'localhost',b'0.0.0.0'):
            return False
        if arg[:7]==b'--host=' and arg[7:] not in (b'127.0.0.1',b'localhost',b'0.0.0.0'):
            return False
    return True


def _splash_starting():
    if sys.platform!='darwin':
        return False
    try:
        options = dict(capture_output=True,timeout=2,env={'LC_ALL':'C'})
        processes = subprocess.run(['/bin/ps','-xww','-o','pid=,ppid=,etime=,state=,comm='],**options)
        if processes.returncode:
            return False
        candidates = []
        parents = set()
        workbenches = set()
        for row in processes.stdout.splitlines():
            fields = row.split(None,4)
            if len(fields)!=5:
                continue
            pid,parent,age,state,path = fields
            if state[:1] in (b'Z',b'T',b'X'):
                continue
            if path.endswith(b'.app/Contents/MacOS/MaruWorkbench'):
                workbenches.add(pid)
                continue
            if path.endswith(b'/engine/splash'):
                parents.add(parent)
                continue
            name = path.rsplit(b'/',1)[-1]
            if (name in (b'Python',b'splash') or name.startswith(b'python')) and re.fullmatch(rb'(?:00:)?0?[0-4]:[0-5]\d',age):
                candidates.append((pid,parent))
        if not candidates or not _splash_commands(candidates,parents,workbenches):
            return False
        listener = subprocess.run(['/usr/sbin/lsof','-nP','-a','-iTCP:8000','-sTCP:LISTEN','-Fp'],**options)
        return listener.returncode==1 and not listener.stdout and not listener.stderr
    except (OSError,ValueError,subprocess.TimeoutExpired):
        return False


def _check_preparation(base,error):
    if base=='http://127.0.0.1:8000/v1' and isinstance(error,ConnectionRefusedError) and _splash_starting():
        raise ModelUnavailable('Splash API 준비 중 · 포트 8000 수신을 시작한 뒤 다시 시도하세요.') from None


def listing(base,secret=None,*,path="/v1/models"):
    url = urlsplit(base)
    client = (HTTPSConnection if url.scheme=="https" else HTTPConnection)(url.hostname,url.port,timeout=6 if path=="/v1/models" else 2)
    try:
        client.request("GET",path,headers={"Authorization":"Bearer "+secret} if secret else {})
        response = client.getresponse()
        if response.status!=200:
            if path=="/v1/models" and response.status in (408,502,503,504):
                check_loading(response)
                raise DiscoveryInterrupted(f"모델 목록 요청 실패 · HTTP {response.status} · 서버 상태를 확인한 뒤 다시 시도하세요.")
            return response.status,None
        raw = response.read(1048577)
        require(len(raw)<=1048576,"모델 목록 크기 초과")
        return response.status,raw.decode() if path=="/metrics" else json.loads(raw)
    except (HTTPException,OSError) as error:
        if path=="/v1/models":
            _check_preparation(base,error)
            if isinstance(error,(ConnectionError,TimeoutError,IncompleteRead)):
                raise DiscoveryInterrupted("모델 API 연결 실패 · 네트워크와 서버 상태를 확인한 뒤 다시 시도하세요.") from None
            raise ModelUnavailable("모델 API 연결 실패 · 주소, 포트와 서버 상태를 확인하세요.") from None
        raise ValueError("모델 API 연결 실패 · 주소, 포트와 서버 상태를 확인하세요.") from None
    finally:
        client.close()


def valid_model_id(value):
    return isinstance(value,str) and re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9._:/-]{0,159}",value) is not None


def check(value,candidate=None,*,inspect_models=None,benchmark_model=None,for_completion=False):
    base = address(value)
    device = allowed(base)
    status,data = listing(base)
    auth = status in (401,403)
    if candidate is not None:
        require(auth and re.fullmatch("[!-~]{1,4096}",candidate),"인증이 필요하지 않거나 키 형식이 잘못되었습니다.")
    if auth:
        candidate = candidate if candidate is not None else key(base)
        status,data = listing(base,candidate)
    if status in (401,403):
        raise AuthenticationNeeded(f"API 키 인증 거부 · HTTP {status}")
    if status!=200:
        raise ModelUnavailable(f"모델 목록 요청 실패 · HTTP {status} · 서버 설정을 확인하세요.")
    require(isinstance(data,dict) and isinstance(data.get("data"),list),"OpenAI 모델 목록 형식 확인 필요")
    models = sorted({item["id"] for item in data["data"] if isinstance(item,dict) and valid_model_id(item.get("id"))})
    require(0<len(models)<=512,"사용 가능한 모델 ID가 없거나 512개를 초과합니다.")
    result = dict(base=base,device=device,auth=auth,models=models)
    if for_completion or benchmark_model is not None:
        result['entries'] = data['data']
    if benchmark_model in models:
        # Only probe likely LM Studio servers. An OpenAI owner or port alone is not proof.
        result['studio'] = any(isinstance(row,dict) and row.get('id')==benchmark_model and
                               str(row.get('owned_by','')).lower() in ('organization_owner','lmstudio','lm studio','system')
                               for row in data['data']) and _studio_model(base,benchmark_model,candidate)
    if inspect_models is not None:
        import inference_metrics
        def get(path):
            try:
                status,extra = listing(base,candidate,path=path)
                return extra if status==200 else {}
            except (ValueError,RecursionError):
                return {}
        selected = [model for model in inspect_models if model in models]
        result['metrics'] = inference_metrics.collect(selected,data['data'],get,base=base) if selected else {}
        usage_models = set(selected)
        for metric in result['metrics'].values():
            usage_models.update(metric.get('aliases',()))
            if 'original' in metric:
                usage_models.add(metric['original'])
        usage_models.intersection_update(models)
        result['usage'] = _usage(base,usage_models)
    return result


def connect(base,automatic):
    try:
        return check(base)
    except AuthenticationNeeded:
        config=splash_auth.match(base)
        if not config or automatic is not True:
            raise
    try:
        return splash_auth.import_verified(base,config)
    except ModelUnavailable:
        raise
    except (OSError,ValueError,KeyError,subprocess.SubprocessError):
        raise ValueError("원격 자동 인증 실패 · SSH 연결과 키체인 권한을 확인하거나 API 키를 직접 입력하세요.") from None


BENCH_PROMPT = 'List the integers from 1 to 100 separated by spaces.'


def _studio_model(base,model,secret):
    allowed(base)
    try:
        status,data = listing(base,secret,path='/api/v0/models')
    except (ValueError,RecursionError):
        return False
    rows = data.get('data') if status==200 and isinstance(data,dict) else None
    return isinstance(rows,list) and any(
        isinstance(row,dict) and row.get('id')==model and row.get('type')=='llm'
        and row.get('state') in ('loaded','not-loaded') and row.get('compatibility_type') in ('gguf','mlx')
        for row in rows)


def _ollama_model(base,model):
    if base!='http://127.0.0.1:11434/v1':
        return False
    allowed(base)
    try:
        status,data = listing(base,path='/api/tags')
    except (ValueError,RecursionError):
        return False
    rows = data.get('models') if status==200 and isinstance(data,dict) else None
    return isinstance(rows,list) and any(isinstance(row,dict) and row.get('name')==model for row in rows)


def _usage(base,models,measurement=None):
    """Local WorkBench requests only. Never persist text, credentials or model names."""
    if not models or transport(base)!='loopback':
        return {}
    path = HOME/'Library/Application Support/MARU WorkBench/llm-usage.sqlite3'
    try:
        if measurement is not None:
            prompt,output = measurement['input'],measurement['output']
            if prompt is None or output is None:
                return {}
            path.parent.mkdir(mode=0o700,parents=True,exist_ok=True)
        elif not path.is_file():
            return {}
        with closing(sqlite3.connect(path,timeout=1)) as db, db:
            if measurement is not None:
                db.execute('CREATE TABLE IF NOT EXISTS totals (id TEXT PRIMARY KEY, requests INTEGER, input INTEGER, output INTEGER)')
                db.execute('''INSERT INTO totals VALUES (?,1,?,?) ON CONFLICT(id) DO UPDATE SET
                              requests=requests+1, input=input+excluded.input, output=output+excluded.output
                              WHERE typeof(input+excluded.input)='integer' AND typeof(output+excluded.output)='integer' ''',
                           (ops.digest([base,models[0]]),prompt,output))
                return {}
            result = {}
            for model in models:
                row = db.execute('SELECT requests,input,output FROM totals WHERE id=?',
                                 (ops.digest([base,model]),)).fetchone()
                if row:
                    result[model] = dict(requests=row[0],input=row[1],output=row[2])
            return result
    except (OSError,sqlite3.Error):
        # A failed accounting write must never replay or discard a completed inference.
        return {}


def sample(result,seconds,*,ollama=False):
    def count(value):
        return value if type(value) is int and 0 <= value < 2**63 else None
    if ollama:
        prompt = count(result.get('prompt_eval_count'))
        output = count(result.get('eval_count'))
        nanos = count(result.get('eval_duration'))
        decode = output*1_000_000_000/nanos if output and nanos else None
    else:
        usage = result.get('usage')
        usage = usage if isinstance(usage,dict) else {}
        prompt = count(usage.get('prompt_tokens'))
        output = count(usage.get('completion_tokens'))
        timings = result.get('timings')
        decode = timings.get('predicted_per_second') if isinstance(timings,dict) else None
        stats = result.get('stats')
        if decode is None and isinstance(stats,dict):
            decode = stats.get('tokens_per_second')
    if type(decode) not in (int,float) or not 0 < decode < 1e12 or not math.isfinite(decode):
        decode = None
    return dict(input=prompt,output=output,seconds=seconds,
                tps=output/seconds if output is not None and seconds>0 else None,decodeTPS=decode)


def _response_alias(model,reported,entries,base,secret):
    """Only accept aliases linked to the selected ID by this provider."""
    if not valid_model_id(reported):
        return False
    rows = {row['id']:row for row in entries if isinstance(row,dict) and valid_model_id(row.get('id'))}
    selected = rows.get(model,{})
    owner = str(selected.get('owned_by','')).lower()
    if owner=='splash':
        root = selected.get('root',model)
        return (valid_model_id(root) and root in rows and rows[root].get('root',root)==root
                and reported in rows and rows[reported].get('root',reported)==root
                and all(str(rows[key].get('owned_by','')).lower()=='splash' for key in (root,reported)))
    if owner=='ollama':
        return (':' not in model and reported==model+':latest') or (':' not in reported and model==reported+':latest')
    if not base or owner not in ('organization_owner','lmstudio','lm studio','system'):
        return False
    # LM Studio's instance IDs are linked to the model key only in the native inventory.
    allowed(base)
    status,data = listing(base,secret,path='/api/v1/models')
    models = data.get('models') if status==200 and isinstance(data,dict) else None
    for row in models if isinstance(models,list) else ():
        if not isinstance(row,dict) or not isinstance(row.get('loaded_instances'),list):
            continue
        key = row.get('key') or row.get('id')
        if key in (model,reported):
            alias = reported if key==model else model
            if any(isinstance(item,dict) and item.get('id')==alias for item in row['loaded_instances']):
                return True
    return False


def completion_text(result,model,*,benchmark,ollama=False,entries=(),base=None,secret=None):
    require(isinstance(result,dict),"모델 응답 형식을 확인하세요.")
    reported = result.get('model',model)
    require(reported==model or _response_alias(model,reported,entries,base,secret),
            "응답 모델이 선택한 모델과 다릅니다. 모델 설정을 확인하세요.")
    try:
        message = result['message'] if ollama else result['choices'][0]['message']
    except (KeyError,TypeError,IndexError):
        raise ValueError("모델 응답 형식을 확인하세요.") from None
    require(isinstance(message,dict),"모델 응답 형식을 확인하세요.")
    if benchmark:
        fields = ('content','thinking') if ollama else ('content','reasoning_content','reasoning')
        require((not ollama or result.get('done') is True) and
                any(isinstance(message.get(key),str) and message[key].strip() for key in fields),
                '벤치마크 응답에 생성 결과가 없습니다.')
        return
    answer = message.get('content')
    require(isinstance(answer,str) and answer.strip(),"모델이 빈 답변을 반환했습니다.")
    return answer


def completion(base,model,prompt,secret,*,benchmark=False,backend=None,entries=()):
    ollama = benchmark and backend=='ollama'
    url=urlsplit(base)
    client=(HTTPSConnection if url.scheme=="https" else HTTPConnection)(url.hostname,url.port,timeout=120)
    headers={"Content-Type":"application/json"}
    body=dict(model=model,messages=[dict(role="user",content=prompt)],stream=False)
    if ollama:
        path="/api/chat"
        body["options"]=dict(num_predict=64)
    else:
        path="/api/v0/chat/completions" if benchmark and backend=='studio' else "/v1/chat/completions"
        body["max_tokens"]=64 if benchmark else 1024
        if secret:
            headers["Authorization"]="Bearer "+secret
    start=monotonic()
    try:
        client.request("POST",path,json.dumps(body).encode(),headers)
        response=client.getresponse()
        check_loading(response)
        action = "벤치마크" if benchmark else "질문 전송"
        require(response.status==200,f"{action} 실패 · HTTP {response.status} · 다른 모델로 전송하지 않았습니다.")
        raw=response.read(1048577)
        require(len(raw)<=1048576,"모델 응답 크기 초과")
        elapsed=monotonic()-start
        result=json.loads(raw,object_pairs_hook=runtime.unique_object)
        answer=completion_text(result,model,benchmark=benchmark,ollama=ollama,entries=entries,base=base,secret=secret)
        if benchmark:
            return sample(result,elapsed,ollama=ollama)
        if isinstance(result.get('usage'),dict):
            _usage(base,[model],sample(result,elapsed))
        return answer
    except (HTTPException,OSError) as error:
        _check_preparation(base,error)
        raise ValueError("모델 응답을 받지 못했습니다. 전송 여부가 불확실해 자동 재시도하지 않습니다.") from None
    except (TypeError,IndexError,KeyError,json.JSONDecodeError):
        raise ValueError("모델 응답 형식을 확인하세요.") from None
    finally:
        client.close()


def benchmark(endpoint,model):
    base = endpoint['base']
    require(model in endpoint['models'],'등록된 모델을 선택하세요.')
    tunnel = endpoint['transport']=='tunnel'
    current = check(base,benchmark_model=None if tunnel else model)
    require(model in current['models'],'서버의 모델 목록이 변경되었습니다. 다시 확인하세요.')
    if tunnel:
        import ax_fleet
        cfg = ax_fleet.validate(json.loads(runtime.read(ax_fleet.CONFIG)))
        require(cfg.get('brain'),'원격 추론 중계기 등록을 확인하세요.')
    else:
        secret = key(base) if current['auth'] else None
        backend = 'studio' if current['studio'] else None
        if not backend and not current['auth'] and _ollama_model(base,model):
            backend = 'ollama'
    samples = []
    for _ in range(3):
        require(model in registered(base),'모델 등록이 변경되어 측정을 중지했습니다.')
        allowed(base)
        if tunnel:
            result,seconds = ax_fleet.infer(dict(cfg,model=model),BENCH_PROMPT,benchmark=True)
            samples.append(sample(result,seconds))
        else:
            measurement = completion(base,model,BENCH_PROMPT,secret,benchmark=True,backend=backend,entries=current['entries'])
            _usage(base,[model],measurement)
            samples.append(measurement)
    return dict(samples=samples,usage=_usage(base,[model]).get(model))


def ask(base,data):
    import portfolio
    prompt=data["prompt"]
    selected=data["model"]
    require(data.get("confirmed")==base and isinstance(prompt,str) and prompt.strip() and
            len(prompt.encode())<=8192,"대상을 확인하고 질문을 8 KiB 이내로 입력하세요.")
    if data.get("folder"):
        folder=Path(data["folder"]).resolve()
        require(folder.is_dir() and folder.parent==portfolio.project_root()/"personal" and portfolio.personal_project(folder),
                "개인 프로젝트를 선택하거나 작업 폴더를 해제하세요.")
    result=check(base,for_completion=True)
    require(selected in result["models"] and result["auth"] is data["auth"],
            "모델 목록 또는 인증 상태 변경 · 연결을 다시 확인하세요.")
    if base=="http://127.0.0.1:18765/v1":
        import ax_fleet
        cfg=ax_fleet.validate(json.loads(runtime.read(ax_fleet.CONFIG)))
        require(cfg.get("brain"),"원격 추론 중계기 등록을 확인하세요.")
        answer=ax_fleet.infer(dict(cfg,model=selected),prompt)
    else:
        secret=key(base) if data["auth"] else None
        allowed(base)
        answer=completion(base,selected,prompt,secret,entries=result['entries'])
    return dict(model=selected,answer=answer)


def catalog(*,for_write=False):
    directory = HOME/".omp/agent"
    path = directory/"models.yml"
    require(not directory.is_symlink() and not directory.parent.is_symlink() and not path.is_symlink(),
            "omp 설정 링크는 변경하지 않습니다.")
    for other in ("models.yaml","models.json"):
        require(not (directory/other).exists(),"기존 omp 모델 설정을 확인하세요. 자동 변경을 중지했습니다.")
    if not path.exists():
        return None,{"providers":{}}
    if for_write:
        require(path.stat().st_mode & 0o222 and os.access(path,os.W_OK),
                "models.yml 쓰기 권한이 없어 기존 설정을 보존했습니다.")
    try:
        # Listings may recover readable IDs, but a rewrite must never discard bytes or keys.
        raw = runtime.read(path,errors="strict" if for_write else "replace",newline="")
        data = json.loads(raw,object_pairs_hook=runtime.unique_object if for_write else None)
    except (ValueError,RecursionError):
        raise ValueError("기존 models.yml은 JSON 호환 형식이 아니므로 보존했습니다.") from None
    require(isinstance(data,dict) and isinstance(data.setdefault("providers",{}),dict),"omp 설정 형식 확인 필요")
    return raw,data


def save(raw,data):
    text = json.dumps(data,ensure_ascii=False,indent=2,allow_nan=False)+"\n"
    require(len(text.encode())<=262144 and catalog(for_write=True)[0]==raw,"omp 설정 크기 또는 변경 여부 확인 필요")
    runtime.write(HOME/".omp/agent/models.yml",text)


def provider(base):
    return "maru-"+base.split("://")[1].split("/")[0].replace(".","-").replace(":","-")


def _provider_entry(base,rows,auth,legacy):
    credential = '!/usr/bin/security find-generic-password -s '+service(base)+' -a "$(/usr/bin/id -un)" -w'
    if not legacy:
        credential='!"$HOME/.local/bin/maru" ai guard '+base+' >/dev/null && '+credential[1:]
    return dict(baseUrl=base,api="openai-completions",apiKey=credential if auth else "maru-local",models=rows)


def _model_entry(model):
    return dict(id=model,name=model,input=["text"])


def entry(base,models,auth,legacy=False):
    return _provider_entry(base,[_model_entry(m) for m in models],auth,legacy)


def _registered_models(name,item):
    """Keep readable IDs separate from permission to replace an entire provider."""
    try:
        base = address(item["baseUrl"])
        rows = item["models"]
        auth = item["apiKey"]!="maru-local"
    except (ValueError,KeyError,TypeError,AttributeError):
        return []
    if name!=provider(base) or not isinstance(rows,list) or not any(
            item==_provider_entry(base,rows,auth,legacy) for legacy in (False,True)):
        return []
    models = []
    for row in rows:
        if not isinstance(row,dict) or not valid_model_id(row.get("id")):
            continue
        if row!=_model_entry(row["id"]):
            return []
        models.append(row["id"])
    return models


def owned(name,item):
    models = _registered_models(name,item)
    return bool(models) and len(models)==len(item["models"])


def registered(base):
    try:
        name=provider(base)
        item=catalog()[1]["providers"].get(name)
        if isinstance(item,dict) and item.get("baseUrl")==base:
            return _registered_models(name,item)
    except (ValueError,OSError):
        pass
    return []


def open_model(base,model,auth):
    require(model in registered(base),"선택한 모델을 omp에 먼저 추가하세요.")
    current=check(base)
    require(model in current["models"] and current["auth"] is auth,"연결 또는 모델이 변경되었습니다.")
    selector=provider(base)+"/"+model
    w.open_omp(selector)
    return dict(selector=selector)


def register(value,model,auth):
    current = check(value)
    base = current["base"]
    require(model in current["models"] and current["auth"] is auth,"모델 또는 인증 상태가 변경됐습니다. 다시 확인하세요.")
    name = provider(base)
    raw,data = catalog(for_write=True)
    providers = data["providers"]
    models = []
    if name in providers:
        original = providers[name]
        require(owned(name,original) and original["baseUrl"]==base and
                (original["apiKey"]!="maru-local")==auth,"기존 공급자 설정을 보호했습니다.")
        models = [m["id"] for m in original["models"]]
    require(model not in models,"이미 등록된 모델입니다.")
    providers[name] = entry(base,models+[model],auth)
    save(raw,data)
    return dict(provider=name,selector=name+"/"+model)


def remove(name,previous):
    raw,data = catalog(for_write=True)
    require(raw==previous and owned(name,data["providers"].get(name)),"설정이 변경되었습니다. 다시 확인하세요.")
    del data["providers"][name]
    save(raw,data)
    return "omp 연결 제거 완료 · 키체인 항목은 유지됩니다."


def panel(page):
    try:
        raw,data = catalog()
    except ValueError as error:
        page.row("omp 모델 설정",str(error))
        return
    for name,item in data["providers"].items():
        ids = _registered_models(name,item)
        if not ids:
            continue
        models = ", ".join(ids)
        page.row("omp · "+name,item["baseUrl"]+" · "+models)
        page.rows[-1]["environment"] = "local" if transport(item["baseUrl"]) == "loopback" else "remote"
        if len(ids)==len(item["models"]):
            page.action("unlink-"+name,"연결 제거","omp에서 이 주소의 등록 모델을 제거합니다. "+models,
                        lambda n=name:remove(n,raw),ops.digest(raw))


def transport(base):
    endpoint = urlsplit(base)
    if endpoint.hostname != LOOP:
        return "tailscale"
    return "tunnel" if endpoint.port == 18765 else "loopback"


def environments():
    """Read the same MARU-owned registrations as model management, never credentials."""
    for name,item in catalog()[1]["providers"].items():
        models = _registered_models(name,item)
        if models:
            base = item["baseUrl"]
            yield dict(base=base,transport=transport(base),models=models)


def main(args):
    if args == ["gateway-guard"]:
        require_online()
        return True
    if args == ["environments"]:
        return list(environments())
    if (len(args)==2 and args[0]=="inspect") or (len(args)==3 and args[0]=='benchmark'):
        endpoint=next((row for row in environments() if row["base"]==args[1]),None)
        require(endpoint is not None,"등록이 변경되었습니다. 환경 목록을 새로고침하세요.")
        if args[0]=='benchmark':
            return benchmark(endpoint,args[2])
        return check(endpoint['base'],inspect_models=endpoint['models'])
    if len(args)==2 and args[0]=="guard":
        allowed(address(args[1]))
        return True
    require(len(args)==1,"maru ai check | ask | add | open | key")
    data = json.loads(sys.stdin.read(16384))
    base = splash_auth.resolve(data["address"])
    if args==["check"]:
        return dict(connect(base,data.get("automatic",True)),registered=registered(base))
    if args==["open"]:
        return open_model(base,data["model"],data["auth"])
    if args==["ask"]:
        return ask(base,data)
    if args==["add"]:
        with w.package_change():
            return register(base,data["model"],data["auth"])
    if args==["key"]:
        require(bool(data.get("candidate")),"API 키를 입력하세요.")
        allowed(base,bind=True)
        result=check(base,data["candidate"])
        return dict(result,service=service(base),registered=registered(base))
    if args==["key-status"]:
        result=subprocess.run(["/usr/bin/security","find-generic-password","-s",service(base),"-a",HOME.name],
                              stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=10)
        return dict(present=result.returncode==0,base=base)
    if args==["forgotten"]:
        result=subprocess.run(["/usr/bin/security","find-generic-password","-s",service(base),"-a",HOME.name],
                              stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL,timeout=10)
        require(result.returncode==44,"키체인 삭제 결과를 확인하세요.")
        if binding(base).is_file():
            binding(base).unlink()
        return dict(removed=True)
    if args==["forget"]:
        require(all(v.get("baseUrl")!=base for v in catalog()[1]["providers"].values() if isinstance(v,dict)),
                "omp 연결을 먼저 제거하세요.")
        return dict(service=service(base),base=base)
    raise ValueError("maru ai check | ask | add | open | key")


if __name__=="__main__":
    try:
        print(json.dumps(main(sys.argv[1:])))
    except (OSError,ValueError,KeyError,AttributeError,TypeError,subprocess.TimeoutExpired,RecursionError) as error:
        sys.exit(str(error))
