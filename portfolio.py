"""Local inventory: approved workspace children and individually connected repositories."""
import hashlib
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import subprocess
import unicodedata
import container_tools as ct
import runtime
import workbench as w

MARKERS = {"pom.xml":"Maven","build.gradle":"Gradle","build.gradle.kts":"Gradle",
           "package.json":"Node","pyproject.toml":"Python","Package.swift":"Swift",
           "go.mod":"Go","Cargo.toml":"Rust","Dockerfile":"Docker",
           "CMakeLists.txt":"CMake","requirements.txt":"Python","uv.lock":"Python",
           "global.json":".NET","mise.toml":"mise",".mise.toml":"mise","Brewfile":"Homebrew",
           **dict.fromkeys(ct.COMPOSE,"Compose"),**dict.fromkeys(ct.MANIFESTS,"Kubernetes")}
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


def source_markers(folder):
    # Only inspect direct children, including projects without a Git checkout.
    result = set()
    types = {".swift":"Swift",".csproj":".NET",".fsproj":".NET",".sln":".NET",
             ".c":"C",".cc":"C++",".cpp":"C++",".xcodeproj":"Xcode",".xcworkspace":"Xcode"}
    for entry in folder.iterdir():
        label = types.get(entry.suffix)
        if label and not entry.is_symlink() and (entry.is_dir() if label=="Xcode" else entry.is_file()):
            result.add(label)
    return result


def clone_records():
    return w.HOME/".config/maru/clones"


def record_clone(folder,group,source):
    # Register the exact directory identity, never grant access to its siblings.
    base = clone_records()
    w.require(base.resolve()==base and group in GROUPS,"복제 목록 경로 확인 필요")
    info = source.stat()
    key = hashlib.sha256(os.fsencode(folder)).hexdigest()+f"-{info.st_dev}-{info.st_ino}"
    runtime.write(base/(key+".json"),json.dumps(dict(path=str(folder),group=group,
                                                    device=info.st_dev,inode=info.st_ino)))


def connected():
    base = clone_records()
    if base.is_dir() and base.resolve()==base:
        for entry in sorted(base.glob("*.json")):
            try:
                row = json.loads(runtime.read(entry))
                folder = Path(row["path"])
                info = folder.stat()
                if row["group"] in GROUPS and (info.st_dev,info.st_ino)==(row["device"],row["inode"]):
                    yield row["group"],folder
            except (OSError,ValueError,TypeError,KeyError):
                continue


    import essential
    for role in essential.ROLES:
        try:
            folder = essential.connected(role)
            if folder:
                yield "personal",folder
        except (OSError,ValueError,RuntimeError,subprocess.TimeoutExpired):
            continue


def additional(root):
    for group,folder in connected():
        try:
            if (folder.parent.parent==root and folder.parent.name in GROUPS or
                folder in (w.HOME,Path("/")) or folder.name.startswith(".") or
                not folder.is_absolute() or folder.resolve()!=folder or
                (folder/".git").is_symlink() or not (folder/".git").is_dir()):
                continue
            yield group,folder
        except (OSError,RuntimeError):
            continue


def project_group(folder):
    root = project_root()
    if folder.parent.parent==root and folder.parent.name in GROUPS:
        return folder.parent.name
    return next((group for group,path in additional(root) if path==folder),"")


def candidates(groups):
    groups = tuple(groups)
    for group,base in roots(groups):
        for folder in sorted(base.iterdir(),key=lambda p:p.name.casefold()):
            if folder.name.startswith(".") or folder.is_symlink() or not folder.is_dir():
                continue
            dotgit = folder/".git"
            if dotgit.is_symlink():
                continue
            try:
                if dotgit.exists() or any((folder/key).is_file() for key in MARKERS) or source_markers(folder):
                    yield group,folder
            except OSError:
                continue


    seen = set()
    for group,folder in additional(project_root()):
        key = path_key(folder)
        if key not in seen:
            seen.add(key)
            if group in groups:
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
    try:
        proc = local_git(folder,"for-each-ref","--format=%(upstream:track,nobracket)",head[5:])
        if proc.returncode:
            return local+" · 비교 불가"
        difference = proc.stdout.strip().replace("ahead ","앞섬 ").replace("behind ","뒤처짐 ").replace("gone","추적 브랜치 없음")
        return local+(" · "+difference if difference else "")
    except (OSError,subprocess.TimeoutExpired):
        return local+" · 비교 불가"


def local_git(folder,*args):
    # Read local Git metadata without network access, optional locks or repository hooks.
    cmd = ["/usr/bin/git","-c","core.fsmonitor=false","-c","core.hooksPath=/dev/null",
           "-C",str(folder),*args]
    return subprocess.run(cmd,capture_output=True,text=True,errors="replace",timeout=3,
                          stdin=subprocess.DEVNULL,env=dict(HOME=str(w.HOME),PATH="/usr/bin:/bin",
                          GIT_OPTIONAL_LOCKS="0",GIT_NO_LAZY_FETCH="1",GIT_ALLOW_PROTOCOL="",LC_ALL="C"))


def path_key(path):
    # macOS Git may precompose a path supplied in decomposed form by Foundation.
    return unicodedata.normalize("NFC",str(path))


def worktrees(folder):
    proc = local_git(folder,"worktree","list","--porcelain","-z")
    if proc.returncode:
        raise ValueError("워크트리 조회 실패")
    rows = []
    for record in proc.stdout.split("\0\0"):
        if not record:
            continue
        fields = {}
        for line in record.split("\0"):
            key,_,value = line.partition(" ")
            fields[key] = value
        path = fields.get("worktree","")
        if not Path(path).is_absolute() or "bare" in fields:
            continue
        ref = fields.get("branch","")
        head = fields.get("HEAD","")
        label = ref[11:] if ref.startswith("refs/heads/") else (
            "분리된 HEAD" if "detached" in fields else "브랜치 미확인")
        rows.append(dict(path=path,branch=label,primary=path_key(path)==path_key(folder),
                         commit=head[:8] if head.strip("0") else "",
                         locked="locked" in fields,prunable="prunable" in fields))
    if not any(t["primary"] for t in rows):
        raise ValueError("기본 워크트리 확인 필요")
    return rows


def grouped(projects):
    # Collapse only direct siblings whose own gitfile points back to this checkout.
    candidates = {path_key(row["path"]):row["path"] for row in projects}
    linked = set()
    for row in projects:
        root = Path(row["path"])
        for tree in row["worktrees"]:
            path = Path(tree["path"])
            if tree["primary"] or tree["prunable"] or path_key(path.parent) != path_key(root.parent) or path_key(path) not in candidates:
                continue
            try:
                target = runtime.read(path/".git").rstrip("\n")
                if target.startswith("gitdir: ") and path_key((path/target[8:]).resolve().parent) == path_key(root/".git/worktrees"):
                    linked.add(candidates[path_key(path)])
            except (OSError,RuntimeError,ValueError):
                continue
    return [row for row in projects if row["path"] not in linked]


def describe(pair,active,root=None):
    group,folder = pair
    key = str(folder) if root and folder.parent!=root/group else group+"/"+folder.name
    item = dict(id=key,group=group,name=folder.name,path=str(folder),
                stack=[],branch="",notes=[],attention=False,worktrees=[],worktreeError=False)
    git = folder/".git"
    if git.is_dir() and not git.is_symlink():
        try:
            item["worktrees"] = worktrees(folder)
        except (OSError,ValueError,subprocess.TimeoutExpired):
            item["worktreeError"] = True
    try:
        item["branch"] = branch(folder)
        stack = {value for key,value in MARKERS.items() if (folder/key).is_file()}
        stack.update(source_markers(folder))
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
    root = project_root()
    folders = list(candidates(groups))
    with ThreadPoolExecutor(max_workers=4) as pool:
        projects = list(pool.map(lambda p:describe(p,active,root),folders))
    return dict(projects=grouped(projects),active=active)
