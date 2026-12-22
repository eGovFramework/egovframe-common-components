"""Offline 5.0 contract exercise. No transport, credentials, shell commands or inference."""
from datetime import datetime, timezone
import argparse
import json
from pathlib import Path
import re

LEVELS = ("OK","INFO","UNKNOWN","WARN","FAIL")


def load(file):
    if not file or file.is_symlink() or not file.is_file() or file.stat().st_size>262144:
        return {}
    with file.open("rb") as stream:
        data = json.loads(stream.read(262145))
    return data if isinstance(data,dict) else {}


def summary(role,data,now):
    default = dict(role=role,status="UNKNOWN",counts={})
    if data.get("role")!=role:
        return default
    try:
        age = (now-datetime.fromisoformat(data["ts"].replace("Z","+00:00"))).total_seconds()
        counts = data["counts"]
        if not isinstance(counts,dict) or not counts or not set(counts)<=set(LEVELS):
            return default
        if not all(type(n) is int and 0<=n<=10000 for n in counts.values()) or not sum(counts.values()):
            return default
        status = next((name for name in ("FAIL","WARN","UNKNOWN") if counts.get(name)),"OK")
        if status!=data["overall"] or age < -60:
            return default
        return dict(role=role,status=status if age<=900 else "STALE",counts=counts)
    except (KeyError,TypeError,ValueError,AttributeError):
        return default


def evaluate(home,brain,models,selected,now):
    devices = [summary("home",home,now),summary("brain",brain,now)]
    identifiers = models.get("data",[])
    listed = (isinstance(identifiers,list) and isinstance(selected,str)
              and re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._/-]{0,119}",selected)
              and any(isinstance(row,dict) and row.get("id")==selected for row in identifiers))
    return dict(devices=devices,modelListed=bool(listed),
                eligibleForLiveCheck=bool(listed and devices[1]["status"]=="OK"),
                externalFallback=False)


def main():
    parser = argparse.ArgumentParser()
    for name in ("home","brain","models"):
        parser.add_argument("--"+name,type=Path)
    parser.add_argument("--model-id",default="")
    args = parser.parse_args()
    try:
        data = [load(p) for p in (args.home,args.brain,args.models)]
    except (ValueError,OSError,RecursionError):
        parser.error("상태 파일 형식을 확인하세요.")
    print(json.dumps(evaluate(*data,args.model_id,datetime.now(timezone.utc)),indent=2))


if __name__=="__main__":
    main()
