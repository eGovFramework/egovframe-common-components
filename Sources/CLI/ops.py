"""MARU local operations. Only reviewed package IDs and configuration paths are accepted."""
import datetime
import hashlib
import json
import os
from pathlib import Path
import plistlib
import re
import shutil
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import signing
import workbench as w
from workbench import require

HOME = Path.home()
ROOT = HOME / "Library/Application Support/MARU WorkBench"
STATE = ROOT / "operations"
CONFIG = HOME / ".config"
FILES = ("ghostty/config.ghostty", "ghostty/themes/Maru", "starship.toml", "herdr/config.toml")
CASKS = {"ghostty":"Ghostty", "bruno":"Bruno", "dbeaver-community":"DBeaver", "sourcetree":"Sourcetree",
         "proton-mail":"Proton Mail", "proton-pass":"Proton Pass", "proton-drive":"Proton Drive"}
PROFILES = ("personal","si","public")
REPOS = ("chezmoi-dotfiles","agent-workbench","maru-workbench")
APP = HOME / "Applications/MARU WorkBench.app"
os.umask(0o077)


def stamp():
    return datetime.datetime.now().strftime("%Y%m%d-%H%M%S-%f")


def digest(obj):
    return hashlib.sha256(json.dumps(obj,sort_keys=True).encode()).hexdigest()


def save(path, obj):
    tmp = path.with_suffix(".tmp")
    tmp.write_text(json.dumps(obj,ensure_ascii=False))
    tmp.replace(path)


def cask_path(name):
    return Path("/Applications") / (CASKS[name]+".app")


def cask_record(name):
    return w.STATE / ("cask-" + name + ".json")


def cask_state(name):
    path = cask_path(name)
    record = cask_record(name)
    if record.exists():
        if (path.is_dir() and not path.is_symlink() and (path/"Contents/Info.plist").is_file()
                and w.fingerprint(path/"Contents/Info.plist") == json.loads(record.read_text())["file"]):
            return "MARU 관리"
        return "설치 기록 확인 필요"
    if (path.exists() or path.is_symlink() or (HOME/"Applications"/path.name).exists()
            or (w.BREW.parent.parent/"Caskroom"/name).exists()):
        return "외부 관리"
    return "설치 가능" if w.BREW.is_file() else "Homebrew 필요"


def cask_change(root, action, name):
    status = cask_state(name)
    require(status == ("설치 가능" if action=="install" else "MARU 관리"), "보호된 앱입니다.")
    path = cask_path(name)
    record = cask_record(name)
    env = dict(os.environ,HOMEBREW_NO_INSTALL_CLEANUP="1",HOMEBREW_NO_AUTOREMOVE="1")
    if action=="install":
        require(declared(root,name), "앱 설치 선언 확인 필요")
        w.run(w.BREW,"install","--cask","--appdir="+str(path.parent),name,env=env)
        info = path/"Contents/Info.plist"
        require(info.is_file() and not path.is_symlink(), "설치 후 앱 경로 확인 필요")
        save(record,dict(file=w.fingerprint(info)))
    else:
        w.run(w.BREW,"uninstall","--cask",name,env=env)
        require(not path.exists(),"앱 제거를 확인하세요.")
        record.unlink()


def declared(root,name):
    if name not in CASKS:
        return w.declared(root,name)
    src = root/("Brewfile.optional" if name=="sourcetree" else "Brewfile.desktop")
    return src.is_file() and not src.is_symlink() and f'cask "{name}"' in src.read_text().splitlines()


def plan(root,key):
    require(key in PROFILES,"프로필 확인 필요")
    source = root/"docs/maru-install-v1.json"
    bundled = not source.exists() and not source.is_symlink()
    if bundled:
        source = Path(__file__).resolve().parent/"maru-install-v1.json"
    require(source.is_file() and not source.is_symlink() and source.stat().st_size<8192,"dotfiles 설치 규격 확인 필요")
    spec = json.loads(source.read_text())
    names = spec["profiles"][key]
    require(spec["version"]==1 and isinstance(names,list) and len(names)==len(set(names))
            and all(n in w.TOOLS or n in CASKS for n in names),"허용 목록과 설치 규격이 다릅니다.")
    rows = []
    defaults = root/"docs/maru-standards-v1.json"
    if not defaults.exists():
        defaults = Path(__file__).resolve().parent/defaults.name
    required = set()
    if defaults.is_file() and not defaults.is_symlink() and defaults.stat().st_size < 8192:
        required = set(json.loads(defaults.read_text())["profiles"][key]["required"])
    for name in names:
        status = cask_state(name) if name in CASKS else w.inspect(root,name)["status"]
        if not declared(root,name):
            status = "선언 없음"
        pending = status=="mise 필요" and any(r["id"]=="mise" and r["install"] for r in rows)
        target = cask_path(name) if name in CASKS else w.install_target(name)
        rows.append(dict(id=name,target=str(target),kind="앱" if name in CASKS else "CLI",status=status,suggested=name in required,
                         install=status=="설치 가능" or pending,remove=status=="MARU 관리" and name not in w.REQUIRED))
    receipts = {r["id"]:receipt_id(r["id"]) for r in rows if r["remove"]}
    return dict(profile=key,token=digest([str(root),key,rows,receipts]),rows=rows,bundled=bundled)


def change(root,action,name):
    require(name in w.TOOLS or name in CASKS,"지원하지 않는 도구")
    if name in CASKS:
        cask_change(root,action,name)
    else:
        w.change(root,action,name)


def receipt_id(name):
    path = cask_record(name) if name in CASKS else w.receipt(name)
    return digest([path.stat().st_ino,path.stat().st_mtime_ns,path.read_text()])


def undo(root,log,path):
    for name in reversed(list(log["installed"])):
        require(name in w.TOOLS or name in CASKS,"잘못된 설치 기록")
        try:
            require(receipt_id(name)==log["installed"][name],"설치 이력 변경")
            change(root,"remove",name)
            del log["installed"][name]
        except (ValueError,OSError,KeyError,TypeError):
            continue
        save(path,log)
    log["status"] = "복구 확인 필요" if log["installed"] else "되돌림 완료"
    if any(n in w.REQUIRED for n in log.get("completed",[])):
        log["status"] += " · 필수 도구 유지"
    save(path,log)


def apply(root,key,token,action,requested):
    view = plan(root,key)
    require(view["token"]==token,"계획이 변경되었습니다. 다시 조회하세요.")
    require(action in ("install","remove") and requested and len(set(requested))==len(requested),"적용 항목 확인 필요")
    names = [r["id"] for r in view["rows"] if r[action] and r["id"] in requested]
    require(len(names)==len(requested),"외부 관리 또는 선택 불가 항목입니다.")
    if action=="install" and "omp" in names:
        require(shutil.which("mise") or "mise" in names,"mise도 선택하세요.")
    if action=="remove":
        names.reverse()
        # Check shared dependencies before the first removal as well as at uninstall.
        for name in names:
            if name not in CASKS and name != "omp":
                users = w.run(w.BREW, "uses", "--installed", name).splitlines()
                require(not set(users).difference(names),name+"을 다른 도구가 사용합니다.")
        if "mise" in names and w.receipt("omp").exists():
            require("omp" in names,"OMP를 함께 선택하세요.")
        if "clamav" in names:
            require(not (HOME/"Library/LaunchAgents/local.maru.workbench.antivirus.plist").exists(),"백신 예약을 먼저 해제하세요.")
    path = STATE/("batch-"+stamp()+".json")
    log = dict(status="진행 중",requested=names,action=action,profile=key,installed={},completed=[],pending="")
    for name in names:
        log["pending"]=name
        save(path,log)
        try:
            change(root,action,name)
            if action=="install" and name not in w.REQUIRED:
                log["installed"][name] = receipt_id(name)
            log["completed"].append(name)
            log["pending"]=""
            save(path,log)
            if os.environ.get("MARU_BATCH_PROGRESS")=="1":
                print("@maru:"+str(len(log["completed"])),flush=True)
        except (ValueError,OSError,KeyError,TypeError) as error:
            log["status"]="일부 제거됨" if log["completed"] else "실패"
            if action=="install":
                undo(root,log,path)
            save(path,log)
            raise ValueError(f"{name} 실패 · {log['status']} · 실패한 항목은 별도 확인 필요\n{error}") from error
    log["status"]="완료"
    save(path,log)
    return ", ".join(names)+" 처리 완료"


def config_path(name):
    path = CONFIG/name
    require(name in FILES and path.resolve()==path and not path.is_symlink(), "심볼릭 링크 설정은 제외합니다.")
    return path


def snapshot():
    values = {}
    for name in FILES:
        path = config_path(name)
        if path.exists():
            require(path.is_file() and path.stat().st_size<=1048576,"설정 파일 형식 확인 필요")
            values[name]=path.read_text()
    return values


def backup():
    values = snapshot()
    require(values,"백업할 터미널 설정이 없습니다.")
    ident = stamp()
    save(STATE/("config-"+ident+".json"),dict(files=values,checksum=digest(values)))
    return ident


def restore_plan(ident):
    require(re.fullmatch(r"\d{8}-\d{6}-\d{6}",ident),"백업 이름 확인 필요")
    path = STATE/("config-"+ident+".json")
    require(not path.is_symlink() and path.stat().st_size<10000000,"백업 확인 필요")
    data=json.loads(path.read_text())
    files=data["files"]
    require(isinstance(files,dict) and set(files).issubset(FILES) and all(isinstance(v,str) for v in files.values())
            and data["checksum"]==digest(files),"백업 무결성 확인 실패")
    before=snapshot()
    return dict(token=digest([ident,files,before]),changes=[n for n in files if before.get(n)!=files[n]]),files,before


def replace_text(name,text):
    path=config_path(name)
    path.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent,delete=False) as tmp:
        tmp.write(text.encode())
    Path(tmp.name).replace(path)


def restore(ident,token):
    preview,files,before=restore_plan(ident)
    require(preview["token"]==token and preview["changes"],"복원 계획을 다시 확인하세요.")
    if before:
        backup()
    done=[]
    try:
        for name in preview["changes"]:
            replace_text(name,files[name])
            done.append(name)
    except Exception:
        for name in reversed(done):
            if name in before:
                replace_text(name,before[name])
            elif config_path(name).read_text()==files[name]:
                config_path(name).unlink()
        raise
    return f"터미널 설정 {len(done)}개 복원 완료"


def git(root,*args):
    result=subprocess.run(["/usr/bin/git","-c","core.fsmonitor=false","-c","core.hooksPath=/dev/null",
        "-C",root,*args], stdin=subprocess.DEVNULL,capture_output=True,text=True,timeout=75,
        env=dict(os.environ,GIT_OPTIONAL_LOCKS="0",GIT_TERMINAL_PROMPT="0",GIT_SSH_COMMAND="ssh -oBatchMode=yes -oStrictHostKeyChecking=yes"))
    require(result.returncode==0,"Git 작업 실패 · 인증, 브랜치, 네트워크를 확인하세요.")
    return result.stdout.strip()


def repository(name,fetch=False):
    require(name in REPOS,"저장소 이름 확인 필요")
    root=w.repo("agents-workbench" if name==REPOS[1] else name)
    require(Path(git(root,"rev-parse","--show-toplevel")).resolve()==root.resolve(),"저장소 경로 확인 필요")
    origin=git(root,"remote","get-url","origin").rstrip("/").removesuffix(".git")
    names=(name,"agents-workbench") if name==REPOS[1] else (name,)
    require(origin in [prefix+"leejongyoung/"+slug for prefix in ("https://github.com/","git@github.com:","ssh://git@github.com/") for slug in names],"origin 불일치")
    if fetch:
        git(root,"fetch","--no-tags","--no-recurse-submodules","origin","refs/heads/main:refs/remotes/origin/main")
    head=git(root,"rev-parse","HEAD")
    remote=git(root,"rev-parse","refs/remotes/origin/main")
    ahead,behind=map(int,git(root,"rev-list","--left-right","--count","HEAD...refs/remotes/origin/main").split())
    clean=git(root,"branch","--show-current")=="main" and not git(root,"status","--porcelain")
    status=f"로컬 +{ahead} · 원격 +{behind}" if clean else "main 또는 변경 파일 확인 필요"
    return root,dict(id=name,head=head,remote=remote,status=status,update=clean and not ahead and bool(behind),build=clean and head==remote and name==REPOS[2])


def sync(name,head,remote):
    root,row=repository(name,True)
    require(row["update"] and (head,remote)==(row["head"],row["remote"]),"변경 사항을 다시 확인하세요.")
    git(root,"merge","--ff-only",remote)
    require(git(root,"rev-parse","HEAD")==remote,"업데이트 확인 필요")
    return name+" 업데이트 완료"


def inspect_app(path):
    require(path.is_dir() and path.resolve()==path,"백업 경로 확인 필요")
    w.run("/usr/bin/codesign","--verify","--deep","--strict",path)
    info = plistlib.loads((path/"Contents/Info.plist").read_bytes())
    require(info["CFBundleIdentifier"]=="local.maru.workbench" and info["CFBundleExecutable"]=="MaruWorkbench",
            "MARU 번들 확인 필요")
    binary = path/"Contents/MacOS/MaruWorkbench"
    return dict(version=info["CFBundleShortVersionString"],build=int(info["CFBundleVersion"]),
                signature=hashlib.sha256(binary.read_bytes()).hexdigest())


def rollback_plan(ident):
    require(re.fullmatch(r"\d{8}-\d{6}(?:-\d{6})?",ident),"백업 이름 확인 필요")
    folder = ROOT/"backups"/ident
    current = inspect_app(APP)
    old = inspect_app(folder/"previous.bundle")
    require(old["build"]<current["build"],"이전 버전만 복원할 수 있습니다.")
    require(not (folder/"restored-from.bundle").exists(),"이미 사용한 백업입니다.")
    return dict(token=digest([ident,current,old]),changes=[current["version"]+" → "+old["version"]])


def rollback(ident,token):
    require(rollback_plan(ident)["token"]==token,"백업 또는 설치본이 변경되었습니다.")
    folder=ROOT/"backups"/ident
    previous=folder/"previous.bundle"
    moved=folder/"restored-from.bundle"
    require(not moved.is_symlink(),"백업 경로 보호")
    APP.rename(moved)
    try:
        previous.rename(APP)
        inspect_app(APP)
    except Exception:
        if APP.exists():
            APP.rename(previous)
        moved.rename(APP)
        raise
    return "앱 복원 완료 · 다시 실행하세요."


def deploy(head):
    root,row=repository(REPOS[2],True)
    require(row["build"] and row["head"]==head,"원격 main과 일치하는 깨끗한 로컬 소스가 필요합니다.")
    signing.require_personal_key()
    signing.verify_release(APP,installed=True)
    with tempfile.TemporaryDirectory() as tmp:
        archive=Path(tmp)/"source.tar"
        git(root,"archive","-o",archive,head)
        w.run("/usr/bin/tar","-xf",archive,"-C",tmp)
        w.run("/bin/bash",Path(tmp)/"build.sh")
        bundle=Path(tmp)/APP.name
        backups=ROOT/"backups"
        backups.mkdir(parents=True,exist_ok=True)
        with tempfile.TemporaryDirectory(dir=backups) as stage:
            candidate=Path(stage)/APP.name
            w.run("/usr/bin/ditto",bundle,candidate)
            signing.verify_release(candidate)
            info=plistlib.loads((candidate/"Contents/Info.plist").read_bytes())
            current=plistlib.loads((APP/"Contents/Info.plist").read_bytes())
            require(info["CFBundleIdentifier"]=="local.maru.workbench" and
                    info["CFBundleExecutable"]=="MaruWorkbench" and
                    int(info["CFBundleVersion"])>=int(current["CFBundleVersion"]),"앱 식별자 또는 버전을 확인하세요.")
            previous=backups/stamp()/"previous.bundle"
            previous.parent.mkdir()
            APP.rename(previous)
            try:
                candidate.rename(APP)
                signing.verify_release(APP)
            except BaseException:
                if APP.exists():
                    APP.rename(candidate)
                previous.rename(APP)
                raise
    return "설치 완료 · MARU를 종료 후 다시 열어 주세요."


def checkpoint(root,key,token):
    current = plan(root,key)
    require(current["token"]==token,"프로필을 다시 확인하세요.")
    names = [r["id"] for r in current["rows"] if r["remove"]]
    require(names,"저장할 MARU 관리 도구가 없습니다.")
    ident = stamp()
    payload = dict(version=1,profile=key,packages=names)
    save(STATE/f"selection-{key}-{ident}.json",dict(data=payload,checksum=digest(payload)))
    return f"{len(names)}개 관리 항목 저장 · {ident}"


def recovery(current,path):
    key = current["profile"]
    match = re.fullmatch(r"selection-"+key+r"-(\d{8}-\d{6}-\d{6})\.json",path.name)
    require(match and not path.is_symlink() and path.is_file() and path.stat().st_size<=8192,"복구 기록 경로 확인 필요")
    record = json.loads(path.read_text())
    data = record["data"]
    names = data["packages"]
    require(data["version"]==1 and data["profile"]==key and digest(data)==record["checksum"] and
            isinstance(names,list) and len(names)==len(set(names)) and
            all(n in w.TOOLS or n in CASKS for n in names),"복구 목록 무결성 확인 실패")
    allowed = {r["id"]:r for r in current["rows"]}
    missing = [n for n in allowed if n in names and allowed[n]["install"]]
    skipped = [n for n in names if n not in allowed or (not allowed[n]["install"] and not allowed[n]["remove"])]
    return dict(id=match[1],total=len(names),missing=missing,skipped=skipped)


def batch_status(path,current):
    require(not path.is_symlink() and path.is_file() and path.stat().st_size<=65536,"작업 기록 확인 필요")
    log = json.loads(path.read_text())
    require(isinstance(log,dict) and isinstance(log.get("installed"),dict),"설치 기록 확인 필요")
    action = log["action"]
    require(action in ("install","remove"),"작업 유형 확인 필요")
    retry = []
    if log["profile"]==current["profile"] and log["status"]!="완료" and action=="install":
        requested = log.get("requested",[log["pending"]])
        retry = [row["id"] for row in current["rows"] if row["install"] and row["id"] in requested]
    owned = []
    for row in current["rows"]:
        name = row["id"]
        if row["remove"] and name in log["installed"]:
            try:
                if receipt_id(name)==log["installed"][name]:
                    owned.append(name)
            except OSError:
                pass
    summary = log["status"]+" · "+", ".join(log["completed"])
    return dict(id=path.stem[6:],summary=summary,undo=bool(owned) and len(owned)==len(log["installed"])
                and log["profile"]==current["profile"],pending=log["pending"],retry=retry,owned=owned)


def dashboard(key,fetch=False):
    errors=[]
    try:
        result=plan(w.repo(REPOS[0]),key)
        if result["bundled"]:
            errors.append("dotfiles에 설치 규격이 없어 배포본에 포함된 프로필을 사용합니다.")
    except (ValueError,OSError,KeyError,TypeError) as error:
        result=dict(profile=key,rows=[],token="")
        errors.append(str(error))
    repos=[]
    for name in REPOS:
        try:
            repos.append(repository(name,fetch)[1])
        except (OSError,ValueError,subprocess.TimeoutExpired) as error:
            message = str(error).replace("agents-workbench 저장소", "agent-workbench 저장소")
            if not message.startswith(name + " "):
                message = name + " · " + message
            if message not in errors:
                errors.append(message)
    backups=[p.stem[7:] for p in sorted(STATE.glob("config-*.json"),reverse=True)]
    batches=[]
    for p in sorted(STATE.glob("batch-*.json"),reverse=True):
        try:
            batches.append(batch_status(p,result))
        except (ValueError,OSError,KeyError,TypeError):
            errors.append("작업 기록 확인 필요 · "+p.name)
        if len(batches)>=10:
            break
    selections = []
    for file in sorted(STATE.glob(f"selection-{key}-*.json"),reverse=True)[:5]:
        try:
            selections.append(recovery(result,file))
        except (OSError,KeyError,TypeError,ValueError):
            errors.append("복구 목록 확인 필요 · "+file.name)
    return dict(**result,selections=selections,repos=repos,backups=backups,batches=batches,errors=errors)


def execute(args):
    if args==["versions"]:
        return [p.parent.name for p in sorted((ROOT/"backups").glob("*/previous.bundle"),reverse=True)]
    if len(args)==2 and args[0]=="rollback-plan":
        return rollback_plan(args[1])
    if len(args)==3 and args[0]=="rollback":
        return rollback(*args[1:])
    if len(args)==3 and args[0]=="checkpoint":
        return checkpoint(w.repo(REPOS[0]),args[1],args[2])
    if len(args)==2 and args[0] in ("plan","fetch") and args[1] in PROFILES:
        return dashboard(args[1],args[0]=="fetch")
    if args==["backup"]:
        return "백업 완료 · "+backup()
    if len(args)==2 and args[0]=="preview":
        return restore_plan(args[1])[0]
    if len(args)==3 and args[0]=="restore":
        return restore(*args[1:])
    if len(args)==4 and args[0]=="sync":
        return sync(*args[1:])
    if len(args)==2 and args[0]=="deploy":
        return deploy(args[1])
    if len(args)>=5 and args[0]=="apply":
        return apply(w.repo(REPOS[0]),*args[1:4],args[4:])
    if len(args)==2 and args[0]=="undo" and re.fullmatch(r"\d{8}-\d{6}-\d{6}",args[1]):
        path=STATE/("batch-"+args[1]+".json")
        require(not path.is_symlink() and path.stat().st_size<=65536,"작업 기록 확인 필요")
        log=json.loads(path.read_text())
        current = plan(w.repo(REPOS[0]),log["profile"])
        require(batch_status(path,current)["undo"],"소유권이나 설치 기록이 변경되었습니다.")
        undo(w.repo(REPOS[0]),log,path)
        return log["status"]
    raise ValueError("maru ops plan|fetch <personal/si/public> · backup · preview · restore · apply · undo · sync · deploy")


def dispatch(args):
    if len(args)==2 and args[0]=="plan" and args[1] in PROFILES:
        active = w.package_busy()
        result = execute(args)
        result["changing"] = active or w.package_busy()
        if result["changing"]:
            result["token"] = ""
        return result
    if args==["busy"]:
        return dict(changing=w.package_busy())
    if args==["versions"] or (len(args)==2 and args[0] in ("preview","rollback-plan")):
        return execute(args)
    with w.package_change():
        return execute(args)


if __name__=="__main__":
    try:
        STATE.mkdir(parents=True,exist_ok=True)
        w.STATE.mkdir(parents=True,exist_ok=True)
        result = dispatch(sys.argv[1:])
        print(result if isinstance(result,str) else json.dumps(result,ensure_ascii=False))
    except (OSError,ValueError,KeyError,TypeError,subprocess.TimeoutExpired) as error:
        sys.exit(str(error))
