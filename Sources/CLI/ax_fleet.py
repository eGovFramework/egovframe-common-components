"""Explicit, read-only SSH probes and authenticated loopback inference."""
from datetime import datetime, timezone
from http.client import HTTPConnection, HTTPException
import json
from time import monotonic
import os
from pathlib import Path
import re
import subprocess
import network
import ops
import portfolio
import runtime
import workbench as w
from workbench import require
from prototypes.fleet import summary
from token_runtime import ROLE_LABELS

CONFIG = w.HOME/".config/maru/fleet.json"
CACHE = ops.ROOT/"devices"
PORT = 18765


def validate(obj):
    devices = obj["devices"]
    require(isinstance(devices,list) and 0<len(devices)<=32,"장치 수 확인 필요")
    names = set()
    for item in devices:
        name = item["id"]
        require(re.fullmatch("[a-z][a-z0-9-]{0,31}",name) and name not in names,"장치 ID 확인 필요")
        names.add(name)
        require(item["role"] in ("home","brain"),"장치 역할 확인 필요")
        if "host" in item:
            require(re.fullmatch("[a-zA-Z0-9][a-zA-Z0-9.-]{0,120}",item["host"]) and
                    re.fullmatch(r"/[a-zA-Z0-9_./-]+/latest\.json",item["path"]) and ".." not in item["path"],
                    "SSH 별칭과 절대 경로 확인 필요")
    if obj.get("brain"):
        require(any(x["role"]=="brain" and x["id"]==obj["brain"] for x in devices)
                and re.fullmatch("[a-zA-Z0-9][a-zA-Z0-9._/-]{0,119}",obj["model"]),"모델과 기기 ID 확인 필요")
    require(type(obj.get("offline",False)) is bool,"오프라인 설정 확인 필요")
    projects = obj.get("projectModels",{})
    require(isinstance(projects,dict) and len(projects)<=128 and all(
        re.fullmatch(r"personal/[a-zA-Z0-9_.-]{1,120}",key) and key.split("/")[1] not in (".","..")
        and isinstance(value,str) and re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._/-]{0,119}",value)
        for key,value in projects.items()),"프로젝트 모델 설정 확인 필요")
    return obj


def selected_config(config,folder):
    if not folder or folder.parent!=portfolio.project_root()/"personal" or not portfolio.personal_project(folder):
        return config
    model = config.get("projectModels",{}).get("personal/"+folder.name)
    return dict(config,model=model) if model else config


def cached(device):
    return CACHE/(ops.digest(device)+".json")


def state(device,data):
    return summary(device["role"],data,datetime.now(timezone.utc))


def refresh(device,folder):
    if folder:
        f = folder/(device["id"]+".json")
        data = json.loads(runtime.read(f))
    else:
        command = ["/usr/bin/ssh","-T","-oBatchMode=yes","-oStrictHostKeyChecking=yes",
                   "-oUpdateHostKeys=no","-oClearAllForwardings=yes","-oForwardAgent=no",
                   "-oConnectTimeout=5",device["host"],"cat",device["path"]]
        result = subprocess.run(command,capture_output=True,timeout=10,stdin=subprocess.DEVNULL)
        require(result.returncode==0 and len(result.stdout)<=262144,"호스트 또는 읽기 권한을 확인하세요.")
        data = json.loads(result.stdout)
    require(isinstance(data,dict) and state(device,data)["counts"],"역할 또는 상태 기록 불일치")
    runtime.write(cached(device),json.dumps({k:data[k] for k in ("role","overall","counts","ts")}))
    return device["id"]+" 기록 갱신 완료"


def token():
    import ssh_manage
    ssh_manage.tunnel_guard()
    p = subprocess.run(["/usr/bin/security","find-generic-password","-s","local.maru.brain",
                        "-a",os.environ.get("USER",w.HOME.name),"-w"],capture_output=True,timeout=30)
    require(p.returncode==0 and p.stdout.strip(),"모델 관리에서 원격 추론 서버의 키체인 인증을 설정하세요.")
    return p.stdout.decode().strip()


def request(path,secret,body=None):
    client = HTTPConnection("127.0.0.1",PORT,timeout=60 if body else 6)
    try:
        raw = json.dumps(body).encode() if body else None
        client.request("POST" if body else "GET","/v1/"+path,raw,
                       {"Authorization":"Bearer "+secret,"Content-Type":"application/json"})
        response = client.getresponse()
        if response.status==503:
            import local_ai
            local_ai.check_loading(response)
        require(response.status==200,"중계기 응답 "+str(response.status))
        data = response.read(1048577)
        require(len(data)<=1048576,"응답 크기 초과")
        return json.loads(data)
    except (HTTPException,OSError):
        raise ValueError("기존 루프백 터널 및 원격 추론 중계기를 확인하세요.")
    finally:
        client.close()


def infer(config,prompt=None,*,benchmark=False):
    require(not config.get("offline"),"오프라인 모드 · 외부 호출 없음")
    profile,policy = network.read_profile()
    require(profile=="personal" and policy.get("valid"),"개발환경 프로필에서만 사용할 수 있습니다.")
    item = next(d for d in config["devices"] if d["id"]==config["brain"])
    data = json.loads(runtime.read(cached(item)) or "{}")
    require(state(item,data)["status"]=="OK","정상 상태의 최근 원격 추론 서버 기록이 필요합니다.")
    secret = token()
    selected = config["model"]
    listing = request("models",secret)
    require(isinstance(listing,dict) and isinstance(listing.get("data"),list),"모델 목록 형식 확인 필요")
    available = [m["id"] for m in listing["data"] if isinstance(m,dict) and isinstance(m.get("id"),str)
                 and re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._/-]{0,119}",m["id"])]
    require(selected in available,"등록 모델 미발견 · fleet.json 모델 ID 확인 필요 · 대체 호출 없음")
    queue = request("queue",secret)
    require(isinstance(queue,dict),"대기열 응답 형식 확인 필요")
    if prompt is None:
        counts = {k:v for k,v in queue.items() if type(v) in (float,int) and re.fullmatch("[a-z_]{1,32}",k)}
        return selected+" 연결 확인\n사용 가능 · "+", ".join(available[:32])+"\n대기열 "+(json.dumps(counts) if counts else "응답 수신")
    require(prompt.strip(),"질문을 입력하세요.")
    start = monotonic()
    result = request("chat/completions",secret,dict(model=selected,stream=False,max_tokens=64 if benchmark else 512,
        brain_fact_check="off",messages=[dict(role="user",content=prompt)]))
    elapsed = monotonic()-start
    try:
        reply = result["choices"][0]["message"]["content"]
    except (KeyError,TypeError,IndexError):
        raise ValueError("응답 형식 확인 필요") from None
    require(isinstance(reply,str) and (not benchmark or reply.strip()),"응답 형식 확인 필요")
    return (result,elapsed) if benchmark else reply


def panel(page):
    import local_ai
    local_ai.panel(page)
    if not CONFIG.exists():
        page.row("기기 등록","SSH 상태를 기록하려면 ~/.config/maru/fleet.json에 원격 서비스와 원격 추론 서버를 등록하세요.")
        return
    cfg = selected_config(validate(json.loads(runtime.read(CONFIG))),page.folder)
    offline = cfg.get("offline",False)
    workspace = page.folder and page.folder.parent in [portfolio.project_root()/g for g in ("personal","si","public")]
    if offline:
        page.row("오프라인 모드","저장된 기록과 파일만 읽습니다. SSH와 추론은 중지됩니다.")
    brain_status = "UNKNOWN"
    for device in cfg["devices"]:
        record = json.loads(runtime.read(cached(device)) or "{}")
        health = state(device,record)
        page.row(device["id"]+" · "+ROLE_LABELS[device["role"]],health["status"]+" · "+record.get("ts","기록 없음")+" · "+
                 " ".join(f"{k} {v}" for k,v in health["counts"].items()))
        if device["id"]==cfg.get("brain"):
            brain_status = health["status"]
        if not workspace and (page.folder or ("host" in device and not offline)):
            source = str(page.folder/(device["id"]+".json")) if page.folder else device["host"]
            page.action("refresh-"+device["id"],"기록 읽기","승인한 장치의 요약 상태를 읽습니다. "+source,
                        lambda d=device:refresh(d,page.folder),device)
    if cfg.get("brain"):
        page.row("Splash · "+cfg["brain"],cfg["model"]+" · 로컬 중계기 전용")
        profile,policy = network.read_profile()
        if offline or profile!="personal" or not policy.get("valid") or (workspace and not portfolio.personal_project(page.folder)):
            page.row("질문 전송 중지","개발환경 프로필과 개인 프로젝트에서만 연결을 허용합니다.")
        elif brain_status!="OK":
            page.row("기록 갱신 필요","원격 추론 서버의 최신 상태를 읽으세요. 15분 이내 정상 기록과 기존 로컬 터널이 필요합니다.")
        else:
            page.action("probe","모델 및 대기열","키체인으로 로컬 중계기 모델과 대기열을 조회합니다.",
                        lambda:infer(cfg),cfg)
            page.action("ask","질문 전송","기존 터널을 통해 "+cfg["model"]+"에 입력한 질문만 전송합니다.",
                        lambda:infer(cfg,page.name),cfg)
