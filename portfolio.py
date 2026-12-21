"""Local inventory. Only direct children of approved workspace roots are inspected."""
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import subprocess
import runtime
import workbench as w

MARKERS = {"pom.xml":"Maven","build.gradle":"Gradle","build.gradle.kts":"Gradle",
           "package.json":"Node","pyproject.toml":"Python","Package.swift":"Swift",
           "go.mod":"Go","Cargo.toml":"Rust","Dockerfile":"Docker",
           "compose.yaml":"Compose","docker-compose.yml":"Compose"}
GROUPS = {"personal":"개인","si":"SI","public":"공공기관"}


def validate_root(folder):
    w.require(folder.is_absolute() and folder not in (w.HOME,Path("/"))
              and folder.resolve()==folder and not folder.is_symlink()
              and not any(ord(c)<32 for c in str(folder)), "프로젝트 전용 폴더를 선택하세요. 링크는 사용할 수 없습니다.")
    w.require(folder.is_dir() or (folder==w.HOME/"Developer" and not folder.exists()),
              "저장된 프로젝트 폴더에 접근할 수 없습니다. 설정에서 경로를 변경하세요.")
    for group in GROUPS:
        target = folder/group
        w.require(not target.is_symlink() and (not target.exists() or target.is_dir()),
                  group+" 하위 폴더를 확인하세요. 링크나 일반 파일은 사용할 수 없습니다.")
    return folder


def location(args):
    path = w.HOME/".config/maru/projects.json"
    default = w.HOME/"Developer"
    w.require(not path.is_symlink() and (not path.exists() or path.is_file()),"프로젝트 설정 경로 확인 필요")
    if args == ["reset"]:
        path.unlink(missing_ok=True)
    elif len(args)==2 and args[0]=="set":
        folder = validate_root(Path(args[1]).expanduser())
        w.require(folder.is_dir() and os.access(folder,os.R_OK|os.W_OK|os.X_OK),"읽고 쓸 수 있는 폴더를 선택하세요.")
        runtime.write(path,json.dumps({"version":1,"root":str(folder)},ensure_ascii=False))
    else:
        w.require(not args,"maru studio root [set <folder> | reset]")
    folder = default
    if path.exists():
        obj = json.loads(runtime.read(path))
        w.require(isinstance(obj,dict) and obj.get("version")==1 and isinstance(obj.get("root"),str),
                  "프로젝트 설정을 초기화하세요.")
        folder = Path(obj["root"])
    return dict(root=str(validate_root(folder)),custom=folder!=default)


def project_root():
    return Path(location([])["root"])


def roots(groups):
    folder = project_root()
    for group in groups:
        w.require(group in GROUPS,"프로젝트 경로 확인 필요")
        base = folder/group
        if base.resolve()==base and base.is_dir():
            yield group,base


def candidates(groups):
    for group,base in roots(groups):
        for folder in sorted(base.iterdir(),key=lambda p:p.name.casefold()):
            if folder.name.startswith(".") or folder.is_symlink() or not folder.is_dir():
                continue
            dotgit = folder/".git"
            if dotgit.is_symlink():
                continue
            if dotgit.exists() or any((folder/key).is_file() for key in MARKERS):
                yield group,folder


def branch(folder):
    git = folder/".git"
    if not git.is_dir() or git.is_symlink():
        return "워크트리" if git.is_file() else "Git 미확인"
    head = runtime.read(git/"HEAD").strip()
    if re.fullmatch("[0-9a-f]{40,64}",head):
        return "분리된 HEAD "+head[:8]
    if not head.startswith("ref: refs/heads/"):
        return "브랜치 미확인"
    local = head[16:]
    if not re.fullmatch("[a-zA-Z0-9._/-]{1,150}",local):
        return local[:150]
    # Local refs only. No checkout, status filters, hooks or credential prompts.
    cmd = ["/usr/bin/git","-c","core.fsmonitor=false","-c","core.hooksPath=/dev/null",
           "-C",str(folder),"for-each-ref","--format=%(upstream:track,nobracket)",head[5:]]
    try:
        proc = subprocess.run(cmd,capture_output=True,text=True,timeout=3,stdin=subprocess.DEVNULL,
                              env=dict(HOME=str(w.HOME),PATH="/usr/bin:/bin",GIT_OPTIONAL_LOCKS="0",
                                       GIT_NO_LAZY_FETCH="1",GIT_ALLOW_PROTOCOL="",LC_ALL="C"))
        if proc.returncode:
            return local+" · 비교 불가"
        difference = proc.stdout.strip().replace("ahead ","앞섬 ").replace("behind ","뒤처짐 ").replace("gone","추적 브랜치 없음")
        return local+(" · "+difference if difference else "")
    except (OSError,subprocess.TimeoutExpired):
        return local+" · 비교 불가"


def describe(pair,active):
    group,folder = pair
    item = dict(id=group+"/"+folder.name,group=group,name=folder.name,path=str(folder),
                stack=[],branch="",notes=[],attention=False)
    try:
        item["branch"] = branch(folder)
        stack = {value for key,value in MARKERS.items() if (folder/key).is_file()}
        if next(folder.glob("*.swift"),None):
            stack.add("Swift")
        if (folder/"Brewfile").is_file():
            stack.add("Homebrew")
        manifest = runtime.read(folder/"pom.xml")
        if "egov" in manifest.lower():
            stack.add("eGovFrame")
        if "spring-boot" in manifest:
            stack.add("Spring Boot")
        item["notes"] = runtime.inspect(folder,active)
        for entry in item["notes"]:
            for word,label in (("node","Node"),("python","Python"),("java","Java")):
                if word in entry.lower():
                    stack.add(label)
        item["stack"] = sorted(stack)
        item["attention"] = any("홈과 다름" in s or "홈 미설치" in s or "형식 확인" in s for s in item["notes"])
    except (OSError,ValueError):
        item.update(attention=True,notes=["파일 접근 확인 필요"])
    return item


def inventory(groups):
    try:
        active = runtime.current()
    except (ValueError,OSError):
        active = {}
    folders = list(candidates(groups))
    with ThreadPoolExecutor(max_workers=4) as pool:
        projects = list(pool.map(lambda p:describe(p,active),folders))
    return dict(projects=projects,active=active)
