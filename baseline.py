"""Compare a local environment with a reviewed dotfiles profile."""
import json
import os
import re
from pathlib import Path
import sys

sys.dont_write_bytecode = True
sys.path.insert(0,str(Path(__file__).resolve().parent))
import ops
import runtime
import workbench as w
from workbench import require

PACKAGES = set(w.TOOLS)|set(ops.CASKS)
STATES = ("ready","missing","different","unknown")


def load(filename,root):
    local = root/"docs"/filename if root else None
    bundled = not local or not local.exists()
    file = w.BASE/filename if bundled else local
    require(file.is_file() and not file.is_symlink() and file.stat().st_size<16384,
            "기준 파일 확인 필요 · "+filename)
    obj = json.loads(file.read_text())
    require(obj["version"]==1 and set(obj["profiles"])==set(ops.PROFILES),"프로필 규격 확인 필요")
    return obj["profiles"],bundled


def validate(names,allowed):
    require(isinstance(names,list) and len(names)==len(set(names)) and set(names)<=set(allowed),
            "허용 목록과 프로필이 다릅니다.")
    return names


def package_state(name,root):
    if name in ops.CASKS:
        result = ops.cask_state(name)
    else:
        tool = w.inspect(root or w.BASE,name)
        result = tool["status"]
        # A leftover keg or broken link prevents installation but is not a usable tool.
        if result=="외부 관리" and (not tool["path"] or
                (name in w.REQUIRED and not os.access(tool["path"],os.X_OK))):
            return "missing","경로 미확인"
    if result in ("MARU 관리","Homebrew 관리","외부 관리"):
        return "ready",result
    if result=="설치 기록 확인 필요":
        return "unknown",result
    return "missing","경로 미확인"


def report(key):
    require(key in ops.PROFILES,"프로필을 확인하세요.")
    try:
        root = w.repo("chezmoi-dotfiles")
    except ValueError:
        root = None
    profiles,a = load("maru-standards-v1.json",root)
    install,b = load("maru-install-v1.json",root)
    names = validate(install[key],PACKAGES)
    required = validate(profiles[key]["required"],names)
    runtimes = validate(profiles[key]["runtimes"],runtime.TOOLS)
    rows = []
    for name in names:
        state,detail = package_state(name,root)
        rows.append(dict(id=name,category="package",required=name in required,state=state,detail=detail))
    pins = {}
    if runtimes:
        pins = {tool["name"]:tool["version"] for tool in runtime.catalog().values() if tool["default"]}
        try:
            active = runtime.current()
        except (OSError,ValueError):
            active = None
        for name in runtimes:
            expected = pins[name]
            actual = (active or {}).get(name)
            state = "unknown" if active is None else ("missing" if not actual else
                    ("ready" if actual==expected else "different"))
            detail = (actual or "활성 버전 미확인")+" · 기준 "+expected
            rows.append(dict(id=name,category="runtime",required=True,state=state,detail=detail))
    source = "bundled" if a or b or (runtimes and (not root or not (root/"docs/maru-runtimes-v1.json").exists())) else "dotfiles"
    revision = ops.digest([key,profiles[key],names,{n:pins[n] for n in runtimes}])[:12]
    return dict(profile=key,source=source,revision=revision,rows=rows)


EXPORTS = ops.ROOT/"standards"


def clean_report(data):
    key = data["profile"]
    require(key in ops.PROFILES and re.fullmatch("[0-9a-f]{12}",data["revision"]),"점검표 규격 오류")
    rows = {}
    for row in data["rows"]:
        category = row["category"]
        allowed = {"package":PACKAGES,"runtime":runtime.TOOLS}[category]
        require(row["id"] in allowed and row["state"] in STATES and type(row["required"]) is bool,
                "점검 항목 오류")
        name = category+"/"+row["id"]
        require(name not in rows,"중복 점검 항목")
        rows[name] = {"state":row["state"],"required":row["required"]}
    return dict(schema=1,profile=key,revision=data["revision"],checks=rows)


def delta(old,new):
    require(old["profile"]==new["profile"] and old["schema"]==1,"이전 결과 형식 오류")
    changes = []
    allowed = {"package/"+n for n in PACKAGES}|{"runtime/"+n for n in runtime.TOOLS}
    left,right = old["checks"],new["checks"]
    require(isinstance(left,dict) and set(left)<=allowed,"이전 점검 항목 오류")
    for name in sorted(set(left)|set(right)):
        a,b = left.get(name),right.get(name)
        if a==b:
            continue
        def describe(item):
            if item is None:
                return "없음"
            require(item["state"] in STATES and type(item["required"]) is bool,"점검표 손상")
            state = {"ready":"확인","missing":"누락","different":"버전 차이","unknown":"미확인"}[item["state"]]
            return ("필수 " if item["required"] else "선택 ")+state
        changes.append(name+" · "+describe(a)+" → "+describe(b))
    if old["revision"]!=new["revision"]:
        changes.insert(0,"기준이 변경되었습니다.")
    return changes


def audit(data,token=None):
    key = data["profile"]
    cleaned = clean_report(data)
    directory = EXPORTS/key
    require(directory.resolve()==directory,"저장 경로 확인 필요")
    previous = sorted(directory.glob("*.json"),reverse=True)
    last = next((p for p in previous if re.fullmatch(r"\d{8}-\d{6}-\d{6}\.json",p.name)),None)
    changes = []
    if last:
        try:
            changes = delta(json.loads(runtime.read(last)),cleaned)
        except (OSError,TypeError,KeyError,ValueError):
            changes = ["이전 점검표를 비교할 수 없습니다."]
    fingerprint = ops.digest([cleaned,str(last)])
    saved = None
    if token is not None:
        require(token==fingerprint,"점검 결과가 바뀌었습니다. 다시 확인하세요.")
        directory.mkdir(parents=True,exist_ok=True)
        dest = directory/(ops.stamp()+".json")
        with dest.open("x") as file:
            json.dump(cleaned,file,indent=2,sort_keys=True)
            file.write("\n")
        saved = str(dest)
    return dict(**data,token=fingerprint,previous=last.stem if last else None,changes=changes,saved=saved)


def main(args):
    require(len(args)==1 or (len(args)==3 and args[1]=="export"),"maru baseline personal|si|public [export TOKEN]")
    return audit(report(args[0]),args[2] if len(args)==3 else None)


if __name__=="__main__":
    try:
        print(json.dumps(main(sys.argv[1:]),ensure_ascii=False))
    except (OSError,ValueError,KeyError,IndexError,TypeError) as error:
        sys.exit(str(error))
