"""Compare a local environment with a reviewed dotfiles profile."""
from contextlib import ExitStack
import json
import os
import re
import subprocess
from pathlib import Path
import sys

sys.dont_write_bytecode = True
sys.path.insert(0,str(Path(__file__).resolve().parent))
import assistants
import ops
import runtime
import workbench as w
from workbench import require

PACKAGES = set(w.TOOLS)|set(ops.CASKS)
STATES = ("ready","missing","different","unknown","unconfigured")
ENVIRONMENTS = {
    "personal": {"jdk21":"개발 도구용 JDK 21", "junit":"JUnit · 단위 테스트",
                 **{key:spec["label"] for key,spec in assistants.APPS.items()}},
    "si": {"jdk17":"실행 JDK 17 이상", "rte":"eGovFrame RTE", "spring-mvc":"Spring MVC · 웹 처리",
           "mybatis":"MyBatis · 데이터 처리","was":"WAS · 웹 실행","database":"데이터베이스",
           "jpa":"JPA · 영속성","jdbc":"JDBC · DB 연결","web-server":"웹 서버",
           "container":"컨테이너","gradle":"Gradle · 빌드"},
    "public": {"curl":"curl · HTTP 점검", "log":"log · 시스템 로그", "launchctl":"launchctl · 서비스 관리",
               "monitor":"모니터링 도구", "notify":"운영 소통 도구","backup":"백업·복원","security":"보안 점검",
               "logs":"로그 통합","remote":"원격 접속","deploy":"배포 자동화","cert":"인증서 관리"},
    "llm": {"apple-silicon":"Apple Silicon · 추론 장비","splash":"Splash · 추론 엔진",
            "qwen4":"Qwen4 35B A3B · GGUF","health":"Splash API · 상태 응답",
            "brain-workbench":"원격 추론 최적화 작업대","mmproj":"mmproj · 이미지 입력",
            "trend":"MARU Trend · 헤드라인 번역·요약","tailscale":"Tailscale · 사설 연결"}
}
EXTRA = "maru-environments-v3.json"
PROFILE_NAMES = {"personal":"개발환경","si":"실행환경","public":"운영환경","llm":"원격 SSH 환경"}


def load(filename,root):
    local = root/"docs"/filename if root else None
    bundled = not local or (not local.exists() and not local.is_symlink())
    file = w.BASE/filename if bundled else local
    require(file.is_file() and not file.is_symlink() and file.stat().st_size<16384,
            "기준 파일 확인 필요 · "+filename)
    obj = json.loads(file.read_text())
    expected = ENVIRONMENTS if filename==EXTRA else ops.PROFILES
    version = 3 if filename==EXTRA else 1
    require(obj["version"]==version and set(obj["profiles"])==set(expected),"프로필 규격 확인 필요")
    return obj["profiles"],bundled


def validate(names,allowed):
    require(isinstance(names,list) and len(names)==len(set(names)) and set(names)<=set(allowed),
            "허용 목록과 프로필이 다릅니다.")
    return names


def package_state(name,root,declarations=None):
    if name in ops.CASKS:
        result = ops.cask_state(name)
    else:
        tool = w.inspect(root or w.BASE,name,declarations)
        result = tool["status"]
        if name == "omp" and tool["path"] and tool["version"]:
            return "ready",tool["version"]+" · "+result
        # A leftover keg or broken link prevents installation but is not a usable tool.
        if result=="외부 관리" and (not tool["path"] or
                (name in w.REQUIRED and not os.access(tool["path"],os.X_OK))):
            return "missing","경로 미확인"
    if result in ("MARU 관리","Homebrew 관리","외부 관리"):
        return "ready",result
    if result=="설치 기록 확인 필요":
        return "unknown",result
    return "missing","경로 미확인"


def policy_root():
    try:
        return w.repo("chezmoi-dotfiles")
    except ValueError:
        return None


def report(key):
    require(key in ops.PROFILES,"프로필을 확인하세요.")
    return local_report(key,policy_root())[0]


def local_report(key,root,scope=None):
    profiles,a = load("maru-standards-v1.json",root)
    install,b = load("maru-install-v1.json",root)
    names = validate(install[key],PACKAGES)
    required = validate(profiles[key]["required"],names)
    runtimes = validate(profiles[key]["runtimes"],runtime.TOOLS)
    # Keep the organization policy API independent of the interactive assessment.
    if scope is not None:
        required=[]
        runtimes=validate(scope.get("optionalRuntimes",[]),runtime.TOOLS)
        if key=="public":
            names=[n for n in names if n!="clamav"]
    rows = []
    declarations = {}
    for name in names:
        state,detail = package_state(name,root,declarations)
        shared = [PROFILE_NAMES[k] for k in ops.PROFILES if k!=key and name in install.get(k,())
                  and not (k=="public" and name=="clamav")]
        if shared:
            detail += " · "+", ".join(shared)+" 공유"
        rows.append(dict(id=name,category="package",required=name in required,state=state,detail=detail))
    pins = {}
    active = None
    if runtimes:
        pins = {tool["name"]:tool["version"] for tool in runtime.catalog(root).values() if tool["default"]}
        try:
            active = runtime.current()
        except (OSError,ValueError,subprocess.CalledProcessError):
            active = None
        for name in runtimes:
            expected = pins[name]
            actual = (active or {}).get(name)
            state = "unknown" if active is None else ("missing" if not actual else
                    ("ready" if actual==expected else "different"))
            detail = (actual or "활성 버전 미확인")+" · 기준 "+expected
            rows.append(dict(id=name,category="runtime",required=scope is None,state=state,detail=detail))
    source = "bundled" if a or b or (runtimes and (not root or not (root/"docs/maru-runtimes-v1.json").exists())) else "dotfiles"
    revision = ops.digest([key,profiles[key],names,{n:pins[n] for n in runtimes}])[:12]
    return dict(profile=key,source=source,revision=revision,rows=rows),active


def environment(key,probe=False):
    require(key in ENVIRONMENTS and (not probe or key=="llm"),"환경을 확인하세요.")
    root = policy_root()
    policies,bundled = load(EXTRA,root)
    policy = policies[key]
    labels = ENVIRONMENTS[key]
    required = validate(policy["required"],labels)
    conditional=validate(policy.get("conditional",[]),labels)
    ids = required + conditional + validate(policy["optional"],labels)
    skipped=set()
    if key=="si":
        require(set(conditional)=={"was","database"} and set(required)=={"jdk17","rte","spring-mvc"}
                and set(policy["optionalRuntimes"])=={"maven","node","pnpm"},"실행환경 필수 기준 확인 필요")
    elif key=="public":
        require({"monitor","notify","backup","security","curl","log","launchctl"}<=set(required),"운영 기능 필수 기준 확인 필요")
    elif key=="llm":
        require("brain-workbench" in required,"최적화 작업대 필수 기준 확인 필요")
    require(required and len(ids)==len(set(ids)) and set(labels)-set(ids)<=assistants.APPS.keys()
            and not set(required).intersection(assistants.APPS),"환경 점검 항목 중복·누락 또는 비서 필수 지정")
    if key=="llm":
        data = dict(profile=key,source="dotfiles",revision="",rows=[],probed=False)
        checks = {}
        if probe:
            import token_servers
            try:
                checks = token_servers.inventory()
                require(set(checks)==set(labels),"원격 SSH 점검 응답을 확인하세요.")
                data["probed"] = True
            except (ValueError,OSError) as error:
                checks = {}
                data["notice"] = str(error)
    elif key in ("si","public"):
        import environment_choices
        data,active=local_report(key,root,policy)
        checks,settings,revision,skipped=environment_choices.assess(key,ids,labels,active)
        data["settings"]=settings
        data["scopeToken"]=ops.digest(revision[:2])  # Saved choices and exact confirmation times.
        data["revision"]=ops.digest([data["revision"],revision])
        require(set(checks)==set(ids),"환경 점검 결과 누락")
    else:
        import egov_checks
        data,active=local_report(key,root)
        checks=egov_checks.inspect([name for name in ids if name not in assistants.APPS],active)
        for name in assistants.APPS.keys() & set(ids):
            if not assistants.APPS[name]["app"]:
                checks[name] = ("unknown","웹 서비스 · 계정 상태 미확인")
            else:
                checks[name] = ("ready","Mac 앱 확인 · 계정 상태 미확인") if assistants.installed(name) else ("missing","Mac 앱 미확인 · 공식 웹 이용 가능")
        require(set(checks)==set(ids),"환경 점검 결과 누락")
    if bundled:
        data["source"] = "bundled"
    data["revision"] = ops.digest([key,data["revision"],policy])[:12]
    for name in ids:
        state,detail = checks.get(name,("unknown","원격 SSH 점검 전" if not probe else "연결 확인 필요"))
        data["rows"].append(dict(id=name,label=labels[name],category="environment",
                                 required=name in required or (name in conditional and name not in skipped),
                                 conditional=name in conditional,state=state,detail=detail))
    return data


EXPORTS = ops.ROOT/"standards"


def clean_report(data):
    key = data["profile"]
    require(key in ENVIRONMENTS and re.fullmatch("[0-9a-f]{12}",data["revision"]),"점검표 규격 오류")
    rows = {}
    allowed = {"environment":ENVIRONMENTS[key]}
    if key!="llm":
        allowed.update(package=PACKAGES,runtime=runtime.TOOLS)
    for row in data["rows"]:
        category = row["category"]
        require(row["id"] in allowed.get(category,()) and row["state"] in STATES and type(row["required"]) is bool,
                "점검 항목 오류")
        name = category+"/"+row["id"]
        require(name not in rows,"중복 점검 항목")
        rows[name] = {"state":row["state"],"required":row["required"]}
        if row.get("conditional"):
            rows[name]["conditional"]=True
    return dict(schema=1,profile=key,revision=data["revision"],checks=rows)


def describe(item):
    if item is None:
        return "없음"
    state = {"ready":"확인","missing":"누락","different":"버전 차이","unknown":"미확인","unconfigured":"미구성"}[item["state"]]
    if item.get("conditional"):
        return "조건부 필수 "+state if item["required"] else "조건 미적용"
    return ("필수 " if item["required"] else "선택 ")+state


def validate_report(old,key):
    require(isinstance(old,dict) and old.get("profile")==key and old.get("schema")==1
            and re.fullmatch("[0-9a-f]{12}",old["revision"]),"이전 결과 형식 오류")
    allowed = {"environment/"+n for n in ENVIRONMENTS[key]}
    if key!="llm":
        allowed |= {"package/"+n for n in PACKAGES}|{"runtime/"+n for n in runtime.TOOLS}
    retired={"personal":["ide"],"si":["tomcat"],"llm":["python3","launchd","brew","uv","mlx-lm","rtk","graphify","brain-live","brain-auto"]}
    allowed.update("environment/"+name for name in retired.get(key,[]))
    checks = old["checks"]
    require(isinstance(checks,dict) and set(checks)<=allowed,"이전 점검 항목 오류")
    for item in checks.values():
        require(isinstance(item,dict) and item["state"] in STATES and type(item["required"]) is bool
                and type(item.get("conditional",False)) is bool,"점검표 손상")


def delta(old,new):
    validate_report(old,new["profile"])
    changes = []
    left,right = old["checks"],new["checks"]
    if new["profile"]=="personal" and "environment/ide" in left:
        left={name:item for name,item in left.items() if name!="environment/ide"}
    for name in sorted(set(left)|set(right)):
        a,b = left.get(name),right.get(name)
        if a==b:
            continue
        changes.append(name+" · "+describe(a)+" → "+describe(b))
    if old["revision"]!=new["revision"]:
        changes.insert(0,"기준이 변경되었습니다.")
    return changes


def snapshots(key):
    require(key in ENVIRONMENTS,"환경을 확인하세요.")
    directory = EXPORTS/key
    require(directory.resolve()==directory,"저장 경로 확인 필요")
    return (p for p in directory.glob("*.json") if re.fullmatch(r"[0-9]{8}-[0-9]{6}-[0-9]{6}\.json",p.name))


def read_snapshot(path,key):
    try:
        data = json.loads(runtime.read(path))
        validate_report(data,key)
        return data
    except (OSError,TypeError,KeyError,ValueError,RecursionError):
        return None


def compare(previous,old,current):
    if not previous:
        return []
    if old is None:
        return ["이전 점검표를 비교할 수 없습니다."]
    return delta(old,current)


def history(key):
    # Compare adjacent snapshots locally, without probing even the LLM host.
    entries = []
    previous = old = None
    for path in sorted(snapshots(key)):
        current = read_snapshot(path,key)
        entry = dict(id=path.stem,previous=previous,changes=[])
        if current is not None:
            required = [item for item in current["checks"].values() if item["required"]]
            entry.update(revision=current["revision"],required=len(required),
                         ready=sum(item["state"]=="ready" for item in required),
                         changes=compare(previous,old,current),json=str(path))
            md = path.with_suffix(".md")
            if md.is_file() and not md.is_symlink():
                entry["markdown"] = str(md)
        entries.append(entry)
        previous,old = path.stem,current
    entries.reverse()
    return entries


def markdown(report,stamp):
    lines = ["# "+PROFILE_NAMES[report["profile"]]+" 점검표","",stamp+" · 기준 `"+report["revision"]+"`",
             "","| 항목 | 판정 |","| --- | --- |"]
    for name,item in report["checks"].items():
        lines.append("| `"+name+"` | "+describe(item)+" |")
    lines.extend(["","## 이전 점검표와 비교",""])
    if report.get("previous"):
        lines.extend([report["previous"],""])
        lines.extend("- "+change for change in report["changes"] or ["변경 없음"])
    else:
        lines.append("첫 점검표입니다.")
    return "\n".join(lines)+"\n"


def audit(data,token=None):
    key = data["profile"]
    cleaned = clean_report(data)
    last = max(snapshots(key),default=None)
    previous = last.stem if last else None
    old = read_snapshot(last,key) if last else None
    changes = compare(previous,old,cleaned)
    fingerprint = ops.digest([cleaned,previous,changes])
    saved = None
    if token is not None:
        require(token==fingerprint,"점검 결과가 바뀌었습니다. 다시 확인하세요.")
        directory = EXPORTS/key
        directory.mkdir(parents=True,exist_ok=True)
        dest = directory/(ops.stamp()+".json")
        report = dict(cleaned,previous=previous,changes=changes) if previous else cleaned
        # Publish JSON last; a partial pair must not become the next comparison base.
        with ExitStack() as rollback:
            for path,text in ((dest.with_suffix(".md"),markdown(report,dest.stem)),
                              (dest,json.dumps(report,indent=2,sort_keys=True,ensure_ascii=False)+"\n")):
                with path.open("x",encoding="utf-8") as file:
                    rollback.callback(path.unlink,missing_ok=True)
                    file.write(text)
            rollback.pop_all()
        saved = str(dest)
        fingerprint = ops.digest([cleaned,dest.stem,[]])
    return dict(**data,token=fingerprint,previous=previous,changes=changes,saved=saved)


def main(args):
    if len(args)==2 and args[1]=="history":
        return history(args[0])
    if args == ["si","jars"]:
        import egov_checks
        return egov_checks.jar_inventory()
    if args[:2] == ["si","mybatis"]:
        import egov_checks
        if args[2:] == ["preview"]:
            return egov_checks.prepare_mybatis()
        require(len(args)==4 and args[2]=="apply" and args[3],"MyBatis 설치 계획을 먼저 확인하세요.")
        with w.package_change():
            return egov_checks.prepare_mybatis(args[3])
    if len(args)==2 and args[1]=="scope":
        import environment_choices
        require(args[0] in ("si","public"),"제품 설정 대상이 아닙니다.")
        request=sys.stdin.buffer.read(8193)
        require(len(request)<=8192,"설정 크기 확인 필요")
        body=json.loads(request)
        with w.package_change():
            if "scopeToken" in body:
                require(body["scopeToken"]==ops.digest(environment_choices.load(args[0])),
                        "점검 범위가 바뀌었습니다. 새로고침 후 다시 확인하세요.")
            environment_choices.save(args[0],body)
        args=args[:1]
    probe = args[:2]==["llm","probe"]
    if probe:
        args = args[:1]+args[2:]
    require(len(args)==1 or (len(args)==3 and args[1]=="export"),"maru baseline personal|si|public|llm history | [probe] [export TOKEN] · si jars | si mybatis preview | si mybatis apply TOKEN")
    data = environment(args[0],probe)
    if len(args)==3 and args[0]=="llm":
        require(data["probed"],data.get("notice","원격 추론 서버 연결을 확인하세요."))
    return audit(data,args[2] if len(args)==3 else None)


if __name__=="__main__":
    try:
        print(json.dumps(main(sys.argv[1:]),ensure_ascii=False))
    except (OSError,ValueError,KeyError,IndexError,TypeError) as error:
        sys.exit(str(error))
