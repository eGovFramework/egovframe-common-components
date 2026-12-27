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
from xml.parsers.expat import ExpatError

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
CONFIG_LIMIT = 1 << 20
# A control byte can expand to six JSON bytes. Allow the full snapshot plus
# the fixed keys and checksums, including older backups and restore undo files.
BACKUP_LIMIT = len(FILES) * CONFIG_LIMIT * 6 + 4096
CASKS = {"ghostty":"Ghostty", "bruno":"Bruno", "dbeaver-community":"DBeaver", "sourcetree":"Sourcetree",
         "proton-mail":"Proton Mail", "proton-pass":"Proton Pass", "proton-drive":"Proton Drive"}
PROFILES = ("personal","si","public")
STANDARDS = "maru-standards-v1.json"
REPOS = ("chezmoi-dotfiles","agent-workbench","maru-workbench")
APP = HOME / "Applications/MARU WorkBench.app"
os.umask(0o077)


def stamp():
    return datetime.datetime.now().strftime("%Y%m%d-%H%M%S-%f")


def digest(obj):
    return hashlib.sha256(json.dumps(obj,sort_keys=True).encode()).hexdigest()


def save(path, obj):
    if not path.parent.is_dir():
        path.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent,mode="w",encoding="utf-8",delete=False) as tmp:
        json.dump(obj,tmp,ensure_ascii=False)
    Path(tmp.name).replace(path)


def cask_path(name):
    return Path("/Applications") / (CASKS[name]+".app")


def cask_record(name):
    return w.STATE / ("cask-" + name + ".json")


def cask_state(name):
    path = cask_path(name)
    record = w.read_receipt(cask_record(name), cask=True)
    if record == {}:
        return "설치 확인 불가"
    if record is not None:
        if (path.is_dir() and not path.is_symlink() and (path/"Contents/Info.plist").is_file()
                and w.fingerprint(path/"Contents/Info.plist") == record["file"]):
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
    if name not in CASKS or isinstance(root,w.BundledProfile):
        return w.declared(root,name)
    src = root/("Brewfile.optional" if name=="sourcetree" else "Brewfile.desktop")
    return src.is_file() and not src.is_symlink() and f'cask "{name}"' in src.read_text().splitlines()


def _version(value):
    return value if isinstance(value,str) and re.fullmatch(r"[a-zA-Z0-9][a-zA-Z0-9._+,~-]{0,95}",value) else None


def _package(root,name,suggested,mise_pending):
    app = name in CASKS
    target = cask_path(name) if app else w.install_target(name)
    version = None
    presence = "unknown"
    try:
        if app:
            status = cask_state(name)
            if status in ("MARU 관리","외부 관리"):
                path = target if target.is_dir() else HOME/"Applications"/target.name
                info = path/"Contents/Info.plist"
                if info.is_file() and info.stat().st_size <= 1048576:
                    data = plistlib.loads(info.read_bytes())
                    if isinstance(data,dict) and data.get("CFBundleIdentifier"):
                        presence = "installed"
                        version = _version(data.get("CFBundleShortVersionString"))
        else:
            item = w.inspect(root,name)
            status = item["status"]
            if status in ("MARU 관리","Homebrew 관리") or (name == "omp" and item.get("path") and item["version"]):
                presence = "installed"
                version = _version(item.get("version"))
            elif status == "외부 관리" and item.get("path"):
                binary = Path(item["path"])
                if binary.is_file():
                    presence = "installed"
                    if w.CELLAR/name in binary.resolve().parents:
                        version = _version(binary.resolve().relative_to(w.CELLAR/name).parts[0])
        if not declared(root,name):
            status = "선언 없음"
        if status in ("설치 가능","mise 필요"):
            presence = "missing"
    except (OSError,ValueError,TypeError,KeyError,plistlib.InvalidFileException,ExpatError):
        status = "설치 확인 불가"
        version = None
        presence = "unknown"
    return dict(id=name,target=str(target),kind="앱" if app else "CLI",status=status,suggested=suggested,
                presence=presence,version=version,
                install=status=="설치 가능" or (status=="mise 필요" and mise_pending),
                remove=status=="MARU 관리" and name not in w.REQUIRED)


def policy_profiles(source,version=1):
    error = "프로필 규격 확인 필요 · "+source.name
    try:
        spec = json.loads(source.read_text())
    except (ValueError,RecursionError):
        raise ValueError(error) from None
    require(isinstance(spec,dict) and type(spec.get("version")) is int and spec["version"]==version
            and isinstance(spec.get("profiles"),dict),error)
    profiles = spec["profiles"]
    if source.name==STANDARDS:
        require(all(isinstance(profile,dict) and _packages(profile.get("required"))
                    for profile in profiles.values()),error)
    return profiles


def _packages(names):
    return (isinstance(names,list) and all(isinstance(n,str) and (n in w.TOOLS or n in CASKS) for n in names)
            and len(names)==len(set(names)))


def _profile(source,key):
    require(key in PROFILES,"프로필 확인 필요")
    require(source.is_file() and not source.is_symlink() and source.stat().st_size<8192,"dotfiles 설치 규격 확인 필요")
    names = policy_profiles(source).get(key)
    require(_packages(names),"허용 목록과 설치 규격이 다릅니다.")
    return names


def profile_root(key, *, changing=False):
    try:
        return w.repo(REPOS[0])
    except w.MissingRepository:
        # Only a new Mac can use the signed allow-list. Never bypass a saved
        # path, conflicting origin or a local checkout with missing declarations.
        if w.BASE.name != "Resources" or w.BASE.parent.name != "Contents":
            raise
        if changing:
            signing.verify_release(w.BASE.parent.parent)
        return w.BundledProfile(key,_profile(w.BASE/"maru-install-v1.json",key))


def plan(root,key,*,receipts=None):
    standalone = isinstance(root,w.BundledProfile)
    if standalone:
        require(root.key==key,"설치 프로필을 다시 선택하세요.")
        names = root.names
        bundled = True
        defaults = w.BASE/STANDARDS
    else:
        source = root/"docs/maru-install-v1.json"
        bundled = not source.exists() and not source.is_symlink()
        names = _profile(w.BASE/source.name if bundled else source,key)
        defaults = root/"docs"/STANDARDS
    rows = []
    if not defaults.exists():
        defaults = Path(__file__).resolve().parent/defaults.name
    required = set()
    if defaults.is_file() and not defaults.is_symlink() and defaults.stat().st_size < 8192:
        profiles = policy_profiles(defaults)
        require(key in profiles,"프로필 규격 확인 필요 · "+defaults.name)
        required = set(profiles[key]["required"])
    mise_pending = False
    for name in names:
        row = _package(root,name,name in required,mise_pending)
        rows.append(row)
        if name=="mise":
            mise_pending = row["install"]
    if receipts is None:
        receipts = {}
    receipts.update((r["id"],receipt_id(r["id"])) for r in rows if r["remove"])
    origin = "bundled" if standalone else str(root)
    return dict(profile=key,token=digest([origin,key,rows,receipts]),rows=rows,bundled=bundled)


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
    log["finished"] = stamp()
    log["undone"] = True
    save(path,log)


def apply(root,key,token,action,requested):
    receipts = {}
    view = plan(root,key,receipts=receipts)
    require(view["token"]==token,"계획이 변경되었습니다. 다시 조회하세요.")
    require(action in ("install","remove") and requested and len(set(requested))==len(requested),"적용 항목 확인 필요")
    names = [r["id"] for r in view["rows"] if r[action] and r["id"] in requested]
    require(len(names)==len(requested),"외부 관리 또는 선택 불가 항목입니다.")
    if action=="install" and "omp" in names:
        require(shutil.which("mise") or "mise" in names,"mise도 선택하세요.")
    approved = {r["id"]:r for r in view["rows"] if r["id"] in names}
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
    log = dict(version=2,status="진행 중",requested=names,action=action,profile=key,installed={},completed=[],pending="")
    for name in names:
        log["pending"]=name
        save(path,log)
        try:
            expected = approved[name]
            if name=="omp" and expected["status"]=="mise 필요" and "mise" in log["completed"]:
                expected = dict(expected,status="설치 가능")
            require(_package(root,name,expected["suggested"],False)==expected and
                    (action!="remove" or receipts[name]==receipt_id(name)),
                    "승인 후 설치 상태가 변경되었습니다. 다시 확인하세요.")
            change(root,action,name)
            if action=="install" and name not in w.REQUIRED:
                log["installed"][name] = receipt_id(name)
            log["completed"].append(name)
            log["pending"]=""
            save(path,log)
            if os.environ.get("MARU_BATCH_PROGRESS")=="1":
                print("@maru:"+str(len(log["completed"])),flush=True)
        except (ValueError,OSError,KeyError,TypeError) as error:
            log["status"]="일부 성공" if log["completed"] else "실패"
            log["finished"]=stamp()
            save(path,log)
            raise ValueError(f"{name} 실패 · {log['status']} · 완료 항목은 유지됩니다. 미완료 항목을 다시 확인하세요.\n{error}") from error
    log["status"]="완료"
    log["finished"]=stamp()
    save(path,log)
    return ", ".join(names)+" 처리 완료"


def config_path(name):
    path = CONFIG/name
    require(name in FILES and path.resolve()==path and not path.is_symlink(), "심볼릭 링크 설정은 제외합니다.")
    return path


def read_config(path):
    require(path.is_file() and path.stat().st_size<=CONFIG_LIMIT,"설정 파일 형식 확인 필요")
    try:
        # Line endings are part of both the approved content and the backup.
        with path.open("rb") as source:
            data = source.read(CONFIG_LIMIT+1)
        require(len(data)<=CONFIG_LIMIT,"설정 파일 형식 확인 필요")
        return data.decode("utf-8")
    except UnicodeDecodeError:
        raise ValueError("터미널 설정을 읽을 수 없습니다. 파일을 UTF-8로 저장한 뒤 다시 확인하세요.") from None


def snapshot():
    values = {}
    for name in FILES:
        path = config_path(name)
        if path.exists():
            values[name]=read_config(path)
    return values


def _backup_plan(values):
    require(values,"백업할 터미널 설정이 없습니다.")
    return dict(token=digest(values),changes=list(values))


def _save_config(ident,files,checksum):
    save(STATE/("config-"+ident+".json"),dict(files=files,checksum=checksum))


def backup(token=None):
    values = snapshot()
    checksum = _backup_plan(values)["token"]
    require(token is None or checksum==token,"터미널 설정이 변경되었습니다. 다시 확인하세요.")
    ident = stamp()
    _save_config(ident,values,checksum)
    return ident


def read_backup(path):
    require(path.resolve()==path and path.is_file() and path.stat().st_size<=BACKUP_LIMIT,"백업 확인 필요")
    try:
        data=json.loads(path.read_text())
    except (ValueError,RecursionError):
        raise ValueError("설정 백업을 읽을 수 없습니다. 다른 백업을 선택하세요.") from None
    files=data.get("files") if isinstance(data,dict) else None
    created=data.get("created",{}) if isinstance(data,dict) else None
    require(isinstance(files,dict) and isinstance(created,dict) and (files or created)
            and not files.keys() & created.keys() and files.keys() | created.keys() <= set(FILES)
            and all(isinstance(v,str) and len(v.encode())<=CONFIG_LIMIT for v in files.values())
            and all(isinstance(v,str) and re.fullmatch("[0-9a-f]{64}",v) for v in created.values())
            and data.get("checksum")==digest([files,created] if created else files),
            "백업 무결성 확인 실패 · 다른 백업을 선택하세요.")
    return files,created


def restore_plan(ident):
    require(re.fullmatch(r"\d{8}-\d{6}-\d{6}",ident),"백업 이름 확인 필요")
    files,created=read_backup(STATE/("config-"+ident+".json"))
    before=snapshot()
    changes=[n for n in files if before.get(n)!=files[n]]
    remove,keep=[],[]
    for name,checksum in created.items():
        if name in before:
            (remove if digest(before[name])==checksum else keep).append(name)
    changes.extend(remove)
    return dict(token=digest([ident,files,created,before]),changes=changes,remove=remove,keep=keep,
                previous={n:"기존 설정" if n in before else "파일 없음" for n in changes}),files,before


def replace_text(name,text):
    path=config_path(name)
    path.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent,delete=False) as tmp:
        tmp.write(text.encode())
    Path(tmp.name).replace(path)


def restore(ident,token):
    preview,files,before=restore_plan(ident)
    require(preview["token"]==token and preview["changes"],"복원 계획을 다시 확인하세요.")
    undo=stamp()
    if before:
        _save_config(undo,before,digest(before))
    done=[]
    try:
        for name in preview["changes"]:
            file = config_path(name)
            require((read_config(file) if file.exists() else None)==before.get(name),
                    "복원 중 설정이 변경되었습니다. 다시 확인하세요.")
            if name in files:
                replace_text(name,files[name])
            else:
                file.unlink()
            done.append(name)
        # Failed restores must never authorize a future removal of an unrelated file.
        created={n:digest(files[n]) for n in done if n not in before}
        if created:
            save(STATE/("config-"+undo+".json"),
                 dict(files=before,created=created,checksum=digest([before,created])))
    except Exception:
        for name in reversed(done):
            file = config_path(name)
            if name not in files:
                if not file.exists():
                    replace_text(name,before[name])
            elif file.is_file() and file.read_bytes()==files[name].encode():
                if name in before:
                    replace_text(name,before[name])
                else:
                    file.unlink()
        raise
    return f"터미널 설정 {len(done)}개 복원 완료 · 복원 전 백업 {undo}"


def git(root,*args):
    result=subprocess.run(["/usr/bin/git","-c","core.fsmonitor=false","-c","core.hooksPath=/dev/null",
        "-C",root,*args], stdin=subprocess.DEVNULL,capture_output=True,text=True,timeout=75,
        env=dict(os.environ,GIT_OPTIONAL_LOCKS="0",GIT_TERMINAL_PROMPT="0",GIT_NO_LAZY_FETCH="1",
                 GIT_NO_REPLACE_OBJECTS="1",GIT_SSH_COMMAND="ssh -oBatchMode=yes -oStrictHostKeyChecking=yes"))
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
        git(root,"-c","fetch.fsckObjects=true","fetch","--no-tags","--no-recurse-submodules","origin","refs/heads/main:refs/remotes/origin/main")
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


def _release_info(raw):
    try:
        info = plistlib.loads(raw)
        version = _version(info["CFBundleShortVersionString"])
        build = int(info["CFBundleVersion"])
        require(version and build>0 and info["CFBundleIdentifier"]=="local.maru.workbench"
                and info["CFBundleExecutable"]=="MaruWorkbench","MARU 번들 확인 필요")
    except (plistlib.InvalidFileException,ExpatError,TypeError,KeyError,ValueError) as error:
        raise ValueError("MARU 앱 식별자와 버전 정보를 확인하세요.") from error
    return dict(version=version,build=build)


def inspect_app(path,*,candidate=False):
    require(path.is_dir() and path.resolve()==path,"앱 또는 백업 경로 확인 필요")
    signing.verify_release(path,installed=not candidate)
    # Older bundles can lack newer helpers, but an ad-hoc signature is not an identity.
    if not candidate:
        require(signing._identity(path)[0] is not None,"임시 서명입니다. 정식 앱과 서명을 확인하세요.")
    info = _release_info((path/"Contents/Info.plist").read_bytes())
    binary = path/"Contents/MacOS/MaruWorkbench"
    require(binary.is_file() and not binary.is_symlink(),"앱 실행 파일을 확인하세요.")
    signature = hashlib.sha256()
    with binary.open("rb") as stream:
        for block in iter(lambda:stream.read(1048576),b""):
            signature.update(block)
    return dict(**info,signature=signature.hexdigest(),inode=path.stat().st_ino)


def _capacity(folder,required):
    parent=folder
    while not parent.exists():
        parent=parent.parent
    require(folder.resolve()==folder and parent.is_dir() and parent.stat().st_dev==APP.stat().st_dev,
            "앱과 같은 볼륨에 있는 백업 경로를 확인하세요.")
    require(os.access(parent,os.W_OK) and os.access(APP.parent,os.W_OK),"앱 및 백업 폴더 쓰기 권한을 확인하세요.")
    available=shutil.disk_usage(parent).free >> 20
    require(available>=required,f"여유 공간 부족 · {available} MiB 사용 가능 · {required} MiB 필요")
    return f"여유 공간 {available} MiB · 최소 {required} MiB"


def _label(info):
    return f"{info['version']} (빌드 {info['build']})"


# Keep removal reversible without walking user data or deleting arbitrary files.
WRAPPER = b'#!/bin/bash\nexec "$HOME/Applications/MARU WorkBench.app/Contents/Resources/maru" "$@"\n'


def _retirement():
    current = inspect_app(APP)
    cli = HOME/'.local/bin/maru'
    folder = ROOT/'removed'
    require(cli.resolve()==cli and cli.is_file() and cli.stat().st_size==len(WRAPPER) and cli.read_bytes()==WRAPPER,
            "사용자가 변경한 CLI 또는 다른 설치 경로입니다. 자동 제거하지 않습니다.")
    require(cli.stat().st_dev==APP.stat().st_dev and os.access(cli.parent,os.W_OK),"CLI 위치와 쓰기 권한을 확인하세요.")
    capacity = _capacity(folder,1)
    token = digest([current,str(cli),cli.stat().st_ino,str(folder)])
    changes = [f"설치본 · {_label(current)} · 개인 서명 확인",f"앱 · {APP}",f"CLI · {cli}",
               f"설치 위치에서 제거 → {folder} 아래 시각별 폴더로 이동",capacity]
    return dict(token=token,changes=changes),cli,folder


def retire(token):
    with signing.node_access(ROOT,replacing=True):
        return _retire(token)


def _retire(token):
    plan,cli,folder = _retirement()
    require(token==plan['token'],"설치본이 변경됐습니다. 다시 확인하세요.")
    destination = folder/stamp()
    destination.mkdir(mode=0o700,parents=True)
    require(destination.resolve()==destination,"보관 위치를 확인하세요.")
    saved = destination/'previous.bundle'
    APP.rename(saved)
    try:
        cli.rename(destination/'maru')
    except OSError:
        saved.rename(APP)
        raise
    return f"앱과 CLI 제거 완료 · 보관 위치 {destination}"


def rollback_plan(ident):
    require(re.fullmatch(r"\d{8}-\d{6}(?:-\d{6})?",ident),"백업 이름 확인 필요")
    folder = ROOT/"backups"/ident
    current = inspect_app(APP)
    old = inspect_app(folder/"previous.bundle")
    require(old["build"]<current["build"],"이전 버전만 복원할 수 있습니다.")
    require(not os.path.lexists(folder/"restored-from.bundle"),"이미 사용한 백업입니다.")
    return dict(token=digest([ident,current,old]),changes=[_label(current)+" → "+_label(old),
                f"앱만 복원 · {APP}",f"백업 · {folder}","설치본과 백업 서명 일치",_capacity(folder,1)])


def rollback(ident,token):
    with signing.node_access(ROOT,replacing=True):
        return _rollback(ident,token)


def _rollback(ident,token):
    require(rollback_plan(ident)["token"]==token,"백업 또는 설치본이 변경되었습니다.")
    folder=ROOT/"backups"/ident
    previous=folder/"previous.bundle"
    moved=folder/"restored-from.bundle"
    APP.rename(moved)
    try:
        previous.rename(APP)
        require(digest([ident,inspect_app(moved),inspect_app(APP)])==token,"복원할 앱이 변경되었습니다.")
    except BaseException:
        if APP.exists():
            APP.rename(previous)
        moved.rename(APP)
        raise
    return "앱 복원 완료 · 다시 실행하세요."


def _deployment(head,changes,fetch=False):
    backups = ROOT/"backups"
    changes.extend([f"설치 경로 · {APP}",f"백업 경로 · {backups}"])
    root,row=repository(REPOS[2],fetch)
    require(row["build"] and row["head"]==head,"원격 main과 일치하는 깨끗한 로컬 소스가 필요합니다.")
    source=_release_info(git(root,"show",head+":Resources/Info.plist").encode())
    changes.append(f"배포 · {root} (main {head[:12]}) · {_label(source)}")
    try:
        git(root,"fsck","--no-reflogs","--no-dangling","--no-progress",head)
    except ValueError as error:
        raise ValueError("배포 원본 Git 객체 무결성 확인 실패") from error
    changes.append("배포 원본 무결성 확인 · 로컬 main과 마지막으로 받은 origin/main 일치")
    installed=_release_info((APP/"Contents/Info.plist").read_bytes())
    changes.append("설치본 · "+_label(installed))
    changes.append(_capacity(backups,1024))
    require(source["build"]>=installed["build"],"설치본보다 낮은 빌드는 배포하지 않습니다.")
    signing.require_personal_key()
    current=inspect_app(APP)
    require(installed["build"]==current["build"] and installed["version"]==current["version"],
            "설치본이 변경되었습니다. 다시 확인하세요.")
    changes.extend(["설치본과 배포 인증서 일치 · macOS 권한 유지는 보장되지 않습니다.",
                    "승인 후 원격 main과 다운로드 무결성 확인 · 교체 전 빌드와 서명 재검증"])
    token=digest([str(root),head,source,current,str(backups)])
    return token,root,source


def _deploy_plan(head):
    changes=[]
    try:
        token,_,_=_deployment(head,changes)
    except (OSError,ValueError,subprocess.TimeoutExpired) as error:
        return dict(token="",changes=changes+[str(error)],blocked=True)
    return dict(token=token,changes=changes,blocked=False)


def deploy(head,token):
    approved,root,source=_deployment(head,[],True)
    require(token==approved,"배포 계획이 변경되었습니다. 다시 확인하세요.")
    with tempfile.TemporaryDirectory() as tmp:
        archive=Path(tmp)/"source.tar"
        git(root,"archive","-o",archive,head)
        w.run("/usr/bin/tar","-xf",archive,"-C",tmp)
        w.run("/bin/bash",Path(tmp)/"build.sh")
        bundle=Path(tmp)/APP.name
        backups=ROOT/"backups"
        backups.mkdir(parents=True,exist_ok=True)
        with tempfile.TemporaryDirectory(dir=backups) as stage, signing.node_access(ROOT,replacing=True):
            candidate=Path(stage)/APP.name
            w.run("/usr/bin/ditto",bundle,candidate)
            staged=inspect_app(candidate,candidate=True)
            require(all(staged[k]==v for k,v in source.items()),"승인한 배포 버전과 빌드가 다릅니다.")
            require(_deployment(head,[])[0]==token,"빌드 중 설치본 또는 배포 계획이 변경되었습니다.")
            previous=backups/stamp()/"previous.bundle"
            previous.parent.mkdir()
            APP.rename(previous)
            try:
                candidate.rename(APP)
                require(inspect_app(APP,candidate=True)==staged,"교체한 앱이 검증된 빌드와 다릅니다.")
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
    versions = {r["id"]:r["version"] for r in current["rows"] if r["remove"] and r["version"]}
    payload = dict(version=1,profile=key,packages=names,versions=versions)
    save(STATE/f"selection-{key}-{ident}.json",dict(data=payload,checksum=digest(payload)))
    return f"{len(names)}개 관리 항목 저장 · {ident}"


def _operation_record(path,limit):
    require(not path.is_symlink() and path.is_file() and path.stat().st_size<=limit,"작업 기록 확인 필요")
    try:
        record = json.loads(path.read_text())
    except (ValueError,RecursionError):
        raise ValueError("작업 기록을 읽을 수 없습니다. 파일 형식을 확인하세요.") from None
    require(isinstance(record,dict),"작업 기록 확인 필요")
    return record


def recovery(current,path):
    key = current["profile"]
    match = re.fullmatch(r"selection-"+key+r"-(\d{8}-\d{6}-\d{6})\.json",path.name)
    require(match,"복구 기록 경로 확인 필요")
    record = _operation_record(path,8192)
    data = record["data"]
    names = data["packages"]
    require(data["version"]==1 and data["profile"]==key and _packages(names) and digest(data)==record["checksum"],
            "복구 목록 무결성 확인 실패")
    versions = data.get("versions",{})
    require(isinstance(versions,dict) and set(versions).issubset(names) and
            all(_version(v) for v in versions.values()),"복구 버전 확인 필요")
    allowed = {r["id"]:r for r in current["rows"]}
    missing = [n for n in allowed if n in names and allowed[n]["install"]]
    skipped = [n for n in names if n not in allowed or (not allowed[n]["install"] and not allowed[n]["remove"])]
    return dict(id=match[1],total=len(names),packages=names,versions=versions,missing=missing,skipped=skipped)


def _batch_record(path):
    log = _operation_record(path,65536)
    require(log.get("status") in ("진행 중","중단","완료","일부 성공","실패","되돌림 완료","복구 확인 필요",
                                  "되돌림 완료 · 필수 도구 유지","복구 확인 필요 · 필수 도구 유지"),
            "작업 기록 확인 필요 · "+path.name)
    return log


def batch_status(path,current):
    log = _batch_record(path)
    require(isinstance(log.get("installed"),dict),"설치 기록 확인 필요")
    action = log["action"]
    require(action in ("install","remove"),"작업 유형 확인 필요")
    completed = log["completed"]
    pending = log["pending"]
    status = log["status"]
    require(log["profile"] in PROFILES and isinstance(completed,list)
            and isinstance(pending,str)
            and ("finished" not in log or re.fullmatch(r"\d{8}-\d{6}-\d{6}",log["finished"])),
            "작업 항목 확인 필요")
    # Older batches recorded only the completed prefix and the in-flight item.
    requested = log["requested"] if "requested" in log else completed+([pending] if pending else [])
    count = len(completed)
    require(requested and _packages(requested) and completed==requested[:count]
            and (not pending or (count<len(requested) and pending==requested[count]))
            and (status!="완료" or count==len(requested))
            and (not log["installed"] or (action=="install" and all(n in completed for n in log["installed"]))),
            "작업 항목 확인 필요")
    if status=="진행 중" and not w.package_busy():
        status="중단"
    retry = []
    if (log["profile"]==current["profile"] and status not in ("완료","진행 중")
            and action=="install" and not log.get("undone")):
        retry = [row["id"] for row in current["rows"] if row["install"]
                 and row["id"] in requested and row["id"] not in completed]
    owned = []
    for row in current["rows"]:
        name = row["id"]
        if row["remove"] and name in log["installed"]:
            try:
                if receipt_id(name)==log["installed"][name]:
                    owned.append(name)
            except OSError:
                pass
    reversible = bool(owned) and len(owned)==len(log["installed"]) and log["profile"]==current["profile"]
    return dict(id=path.stem[6:],summary=status+(" · "+", ".join(completed) if completed else ""),
                status=status,action=action,profile=log["profile"],completed=completed,requested=requested,
                finished=log.get("finished"),undo=reversible,
                undoToken=digest([path.name,current["token"],log]) if reversible else None,
                pending=pending,retry=retry,owned=owned)


def dashboard(key,fetch=False):
    errors=[]
    try:
        root=profile_root(key)
        result=plan(root,key)
        if isinstance(root,w.BundledProfile):
            errors.append("구성 저장소 미연결 · 앱에 포함된 설치 목록을 사용하며 실행 전 개인 서명을 확인합니다.")
        elif result["bundled"]:
            errors.append("dotfiles에 설치 규격이 없어 배포본에 포함된 프로필을 사용합니다.")
    except (ValueError,OSError,KeyError,TypeError) as error:
        result=dict(profile=key,rows=[],token="")
        errors.append(str(error))
    repos=[]
    unlinked=[]
    for name in REPOS:
        try:
            repos.append(repository(name,fetch)[1])
        except (OSError,ValueError,subprocess.TimeoutExpired) as error:
            if isinstance(error,w.MissingRepository):
                unlinked.append(name)
            message = str(error).replace("agents-workbench 저장소", "agent-workbench 저장소")
            if not message.startswith(name + " "):
                message = name + " · " + message
            if message not in errors:
                errors.append(message)
    backups=[p.stem[7:] for p in sorted(STATE.glob("config-*.json"),reverse=True)
             if not p.is_symlink() and p.is_file() and re.fullmatch(r"config-\d{8}-\d{6}-\d{6}",p.stem)]
    batches=[]
    for p in sorted(STATE.glob("batch-*.json"),reverse=True):
        try:
            batches.append(batch_status(p,result))
        except (ValueError,OSError,KeyError,TypeError):
            errors.append("작업 기록 확인 필요 · "+p.name)
        if len(batches)>=10:
            break
    selections = []
    for file in sorted(STATE.glob(f"selection-{key}-*.json"),reverse=True):
        try:
            selections.append(recovery(result,file))
        except (OSError,KeyError,TypeError,ValueError):
            errors.append("복구 목록 확인 필요 · "+file.name)
        if len(selections)>=5:
            break
    return dict(**result,selections=selections,repos=repos,backups=backups,batches=batches,errors=errors,
                unlinked=unlinked,fetchRequested=fetch,observed=datetime.datetime.now().timestamp())


def execute(args):
    if args==["versions"]:
        return [p.parent.name for p in sorted((ROOT/"backups").glob("*/previous.bundle"),reverse=True)
                if re.fullmatch(r"\d{8}-\d{6}(?:-\d{6})?",p.parent.name) and p.is_dir()
                and not p.parent.is_symlink() and not p.is_symlink() and not os.path.lexists(p.parent/"restored-from.bundle")]
    if args==["retire-plan"]:
        return _retirement()[0]
    if len(args)==2 and args[0]=="retire":
        return retire(args[1])
    if len(args)==2 and args[0]=="rollback-plan":
        return rollback_plan(args[1])
    if len(args)==3 and args[0]=="rollback":
        return rollback(*args[1:])
    if len(args)==3 and args[0]=="checkpoint":
        return checkpoint(profile_root(args[1],changing=True),args[1],args[2])
    if len(args)==2 and args[0] in ("plan","fetch") and args[1] in PROFILES:
        return dashboard(args[1],args[0]=="fetch")
    if args==["backup-plan"]:
        return _backup_plan(snapshot())
    if args==["backup"] or (len(args)==2 and args[0]=="backup"):
        return "백업 완료 · "+backup(*args[1:])
    if len(args)==2 and args[0]=="preview":
        return restore_plan(args[1])[0]
    if len(args)==3 and args[0]=="restore":
        return restore(*args[1:])
    if len(args)==4 and args[0]=="sync":
        return sync(*args[1:])
    if len(args)==2 and args[0]=="deploy-plan":
        return _deploy_plan(args[1])
    if len(args)==3 and args[0]=="deploy":
        return deploy(*args[1:])
    if len(args)>=5 and args[0]=="apply":
        return apply(profile_root(args[1],changing=True),*args[1:4],args[4:])
    if len(args)==3 and args[0]=="undo" and re.fullmatch(r"\d{8}-\d{6}-\d{6}",args[1]):
        path=STATE/("batch-"+args[1]+".json")
        log = _batch_record(path)
        root = profile_root(log["profile"],changing=True)
        current = plan(root,log["profile"])
        require(batch_status(path,current)["undoToken"]==args[2] and digest([path.name,current["token"],log])==args[2],
                "소유권이나 설치 기록이 변경되었습니다.")
        undo(root,log,path)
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
    if args in (["versions"],["backup-plan"],["retire-plan"]) or (len(args)==2 and args[0] in ("preview","rollback-plan","deploy-plan")):
        return execute(args)
    with w.package_change():
        return execute(args)


if __name__=="__main__":
    try:
        result = dispatch(sys.argv[1:])
        print(result if isinstance(result,str) else json.dumps(result,ensure_ascii=False))
    except (OSError,ValueError,KeyError,TypeError,subprocess.TimeoutExpired) as error:
        sys.exit(str(error))
