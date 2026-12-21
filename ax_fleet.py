"""Explicit, read-only SSH probes and authenticated loopback inference."""
from datetime import datetime, timezone
from http.client import HTTPConnection, HTTPException
import json
import os
from pathlib import Path
import re
import subprocess
import network
import ops
import runtime
import workbench as w
from workbench import require
from prototypes.fleet import summary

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
    return obj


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
    p = subprocess.run(["/usr/bin/security","find-generic-password","-s","local.maru.brain",
                        "-a",os.environ.get("USER",w.HOME.name),"-w"],capture_output=True,timeout=30)
    require(p.returncode==0 and p.stdout.strip(),"키체인에 local.maru.brain 항목을 등록하세요.")
    return p.stdout.decode().strip()


def request(path,secret,body=None):
    client = HTTPConnection("127.0.0.1",PORT,timeout=60 if body else 6)
    try:
        raw = json.dumps(body).encode() if body else None
        client.request("POST" if body else "GET","/v1/"+path,raw,
                       {"Authorization":"Bearer "+secret,"Content-Type":"application/json"})
        response = client.getresponse()
        require(response.status==200,"중계기 응답 "+str(response.status))
        data = response.read(1048577)
        require(len(data)<=1048576,"응답 크기 초과")
        return json.loads(data)
    except (HTTPException,OSError):
        raise ValueError("기존 루프백 터널 및 Brain 중계기를 확인하세요.")
    finally:
        client.close()


def infer(config,prompt=None):
    profile,policy = network.read_profile()
    require(profile=="personal" and policy.get("valid"),"개인 프로필에서만 사용할 수 있습니다.")
    item = next(d for d in config["devices"] if d["id"]==config["brain"])
    data = json.loads(runtime.read(cached(item)) or "{}")
    require(state(item,data)["status"]=="OK","정상 상태의 최근 Brain 기록이 필요합니다.")
    secret = token()
    selected = config["model"]
    listing = request("models",secret)
    require(any(m.get("id")==selected for m in listing["data"]),"등록 모델 미발견 · 대체 호출 없음")
    queue = request("queue",secret)
    if prompt is None:
        counts = {k:v for k,v in queue.items() if type(v) in (float,int) and re.fullmatch("[a-z_]{1,32}",k)}
        return selected+" 연결 확인 · 대기열 "+(json.dumps(counts) if counts else "응답 수신")
    require(prompt.strip(),"질문을 입력하세요.")
    result = request("chat/completions",secret,dict(model=selected,stream=False,max_tokens=512,
        brain_fact_check="off",messages=[dict(role="user",content=prompt)]))
    reply = result["choices"][0]["message"]["content"]
    require(isinstance(reply,str),"응답 형식 확인 필요")
    return reply


def panel(page):
    memory = int(w.run("/usr/sbin/sysctl","-n","hw.memsize"))//2**30
    page.row("이 Mac",f"메모리 {memory} GB · macOS "+w.run("/usr/bin/sw_vers","-productVersion"))
    if not CONFIG.exists():
        page.row("기기 등록","~/.config/maru/fleet.json에 등록한 Home·Brain만 표시합니다.")
        return
    cfg = validate(json.loads(runtime.read(CONFIG)))
    for device in cfg["devices"]:
        record = json.loads(runtime.read(cached(device)) or "{}")
        health = state(device,record)
        page.row(device["id"]+" · "+device["role"],health["status"]+" · "+record.get("ts","기록 없음")+" · "+
                 " ".join(f"{k} {v}" for k,v in health["counts"].items()))
        if page.folder or "host" in device:
            source = str(page.folder/(device["id"]+".json")) if page.folder else device["host"]
            page.action("refresh-"+device["id"],"기록 읽기","승인한 장치의 요약 상태를 읽습니다. "+source,
                        lambda d=device:refresh(d,page.folder),device)
    if cfg.get("brain"):
        page.row("Splash · "+cfg["brain"],cfg["model"]+" · 로컬 중계기 전용")
        if network.read_profile()[0]=="personal":
            page.action("probe","모델 및 대기열","키체인으로 로컬 중계기 모델과 대기열을 조회합니다.",
                        lambda:infer(cfg),cfg)
            page.action("ask","질문 전송","기존 터널을 통해 "+cfg["model"]+"에 입력한 질문만 전송합니다.",
                        lambda:infer(cfg,page.name),cfg)
