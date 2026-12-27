"""Local inventory: approved workspace children and individually connected repositories."""
import hashlib
from concurrent.futures import ThreadPoolExecutor
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import unicodedata
import container_tools as ct
from project_modules import python_test_file
import runtime
import workbench as w

MARKERS = {"pom.xml":"Maven","build.gradle":"Gradle","build.gradle.kts":"Gradle",
           "package.json":"Node","pyproject.toml":"Python","Package.swift":"Swift",
           "go.mod":"Go","Cargo.toml":"Rust","Dockerfile":"Docker",
           "CMakeLists.txt":"CMake","requirements.txt":"Python","uv.lock":"Python",
           "global.json":".NET","mise.toml":"mise",".mise.toml":"mise","Brewfile":"Homebrew",
           **dict.fromkeys(ct.COMPOSE,"Compose"),**dict.fromkeys(ct.MANIFESTS,"Kubernetes")}
# Folder keys are part of the existing workspace policy, not ownership evidence.
GROUPS = {"personal":"개인","si":"업무","public":"기여"}
SOURCE_TYPES = {".swift":"Swift",".csproj":".NET",".fsproj":".NET",".sln":".NET",
                ".c":"C",".cc":"C++",".cpp":"C++",".xcodeproj":"Xcode",".xcworkspace":"Xcode"}
MAKEFILES = {"Makefile","makefile","GNUmakefile"}
VERSION_FILES = {".nvmrc",".node-version",".java-version",".python-version",".tool-versions",
                 "mise.toml",".mise.toml","mise.local.toml",".mise.local.toml","pom.xml",
                 "build.gradle","build.gradle.kts","pyproject.toml","package.json"}
WRAPPERS = {"gradlew":"gradle/wrapper/gradle-wrapper.properties",
            "mvnw":".mvn/wrapper/maven-wrapper.properties"}
DIRECT_MARKERS = set(MARKERS)|VERSION_FILES|set(WRAPPERS)
CANONICAL_MARKERS = {name.lower():name for name in DIRECT_MARKERS}


def validate_root(folder):
    w.require(folder.is_absolute() and folder not in (w.HOME,Path("/"))
              and not any(ord(c)<32 for c in str(folder))
              and folder.resolve()==folder and not folder.is_symlink(), "프로젝트 전용 폴더를 선택하세요. 링크는 사용할 수 없습니다.")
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
        recovery = "프로젝트 설정(projects.json)을 읽을 수 없습니다. 파일을 복구하거나 ‘maru studio root reset’으로 기본 폴더를 사용하세요."
        try:
            obj = json.loads(runtime.read(path))
        except (ValueError,RecursionError):
            raise ValueError(recovery) from None
        w.require(isinstance(obj,dict) and type(obj.get("version")) is int and obj["version"]==1
                  and isinstance(obj.get("root"),str) and obj["root"],recovery)
        folder = Path(obj["root"])
    return dict(root=str(validate_root(folder)),custom=folder!=default)


def project_root():
    return Path(location([])["root"])


def roots(groups):
    yield from _roots(groups,project_root())


def _roots(groups,folder):
    for group in groups:
        w.require(group in GROUPS,"프로젝트 경로 확인 필요")
        base = folder/group
        if base.resolve()==base and base.is_dir():
            yield group,base


def _markers(folder):
    # One directory read, even for non-Git projects. Source contents do not affect the stack.
    labels,versions = set(),{}
    with os.scandir(folder) as entries:
        for entry in entries:
            name = entry.name
            # Preserve canonical-path lookups on both case-sensitive and default APFS.
            if name not in DIRECT_MARKERS:
                canonical = CANONICAL_MARKERS.get(name.lower())
                if canonical and (folder/canonical).exists() and (folder/canonical).samefile(entry.path):
                    name = canonical
            if name in MARKERS and entry.is_file():
                labels.add(MARKERS[name])
            if name in VERSION_FILES or name in WRAPPERS:
                versions[name] = entry
            # Match the root Make and unittest inputs used by project_check, not arbitrary scripts.
            if name in MAKEFILES:
                label = "Make"
            elif python_test_file(name) and not name.startswith(".") and name.isprintable():
                label = "Python"
            else:
                label = SOURCE_TYPES.get(os.path.splitext(name)[1])
            if label and (entry.is_dir(follow_symlinks=False) if label=="Xcode"
                          else entry.is_file(follow_symlinks=False)):
                labels.add(label)
    return labels,versions


def source_files(folder):
    """First file per extension in Sources and its direct child folders, plus unreadable folders.

    Links and deeper levels are not followed. An unreadable folder never hides the others.
    """
    first,unreadable = {},[]
    pending = ["Sources"] if not (folder/"Sources").is_symlink() and (folder/"Sources").is_dir() else []
    while pending:
        parent = pending.pop()
        try:
            with os.scandir(folder/parent) as entries:
                for entry in entries:
                    name = parent+"/"+entry.name
                    if entry.is_dir(follow_symlinks=False):
                        if parent=="Sources" and not entry.name.startswith("."):
                            pending.append(name)
                        continue
                    ext = os.path.splitext(entry.name)[1]
                    if (ext not in first or name<first[ext]) and entry.is_file(follow_symlinks=False):
                        first[ext] = name
        except OSError:
            unreadable.append(parent)
    return first,sorted(unreadable)


def _stack_key(folder,labels,versions,active):
    # Cache only display data. Recheck directory identity and version file metadata
    # on every scan; never use cached paths to discover or authorize projects.
    def stamp(info):
        return (info.st_dev,info.st_ino,info.st_mode,info.st_size,info.st_mtime_ns,info.st_ctime_ns)

    info = folder.stat()
    files = []
    for name,entry in sorted(versions.items()):
        if entry.is_symlink():
            return None
        files.append((name,stamp(entry.stat(follow_symlinks=False))))
        if name in WRAPPERS:
            path = folder/WRAPPERS[name]
            if path.parent.resolve()!=path.parent or path.is_symlink():
                return None
            if path.is_file():
                files.append((WRAPPERS[name],stamp(path.stat())))
    identity = (str(folder),info.st_dev,info.st_ino,sorted(labels),files,sorted(active.items()))
    return hashlib.sha256(os.fsencode(repr(identity))).hexdigest()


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


def _category_path(host, repository):
    key = hashlib.sha256((host.lower()+"/"+repository.casefold()).encode()).hexdigest()
    return w.HOME/".config/maru/repository-groups"/key


def remember_category(host, repository, group):
    w.require(group in GROUPS, "저장소 분류를 확인하세요.")
    path = _category_path(host,repository)
    w.require(path.parent.resolve()==path.parent, "저장소 분류 설정 경로를 확인하세요.")
    if runtime.read(path)!=group:
        runtime.write(path,group)


def cached_category(host, repository):
    path = _category_path(host,repository)
    if path.parent.resolve()!=path.parent:
        return None
    value = runtime.read(path)
    return value if value in GROUPS else None


def category(folder, fallback):
    # Never submit a local origin to a server. Match only the current checkout
    # against metadata previously fetched through the authenticated browser.
    if not (w.HOME/".config/maru/repository-groups").is_dir():
        return fallback
    git = folder/".git"
    if git.is_symlink() or not git.is_dir():
        return fallback
    try:
        origin = False
        for line in runtime.read(git/"config").splitlines():
            line = line.strip()
            if line.startswith("["):
                origin = bool(re.fullmatch(r'\[remote\s+"origin"\]',line,re.I))
            elif origin and (match := re.fullmatch(r'url\s*=\s*(.+)',line,re.I)):
                from git_clone import remote
                _,host,name = remote(match[1].strip('"'))
                return cached_category(host,name) or fallback
    except (OSError,ValueError,RuntimeError):
        pass
    return fallback


def personal_project(folder):
    return project_group(folder)=="personal" and category(folder,"personal")=="personal"


def candidates(groups):
    for group,folder,_ in _candidates(tuple(groups),project_root()):
        yield group,folder


def _candidates(groups,root):
    for group,base in _roots(groups,root):
        for folder in sorted(base.iterdir(),key=lambda p:p.name.casefold()):
            if folder.name.startswith(".") or folder.is_symlink() or not folder.is_dir():
                continue
            dotgit = folder/".git"
            if dotgit.is_symlink():
                continue
            try:
                markers = None if dotgit.exists() else _markers(folder)
                if markers is None or markers[0]:
                    yield group,folder,markers
            except OSError:
                continue


    seen = set()
    for group,folder in additional(root):
        key = path_key(folder)
        if key not in seen:
            seen.add(key)
            if group in groups:
                yield group,folder,None


def branch(folder):
    return _branch_info(folder)[0]


def _branch_info(folder):
    git = folder/".git"
    if not git.is_dir() or git.is_symlink():
        return ("워크트리" if git.is_file() else "Git 미확인"),None
    head = runtime.read(git/"HEAD").strip()
    if re.fullmatch("[0-9a-f]{40,64}",head):
        return "분리된 HEAD "+head[:8],None
    if not head.startswith("ref: refs/heads/"):
        return "브랜치 미확인",None
    local = head[16:]
    if not re.fullmatch("[a-zA-Z0-9._/-]{1,150}",local):
        return local[:150],None
    try:
        # For a single, attached checkout Git can supply the entire row in one probe.
        proc = local_git(folder,"for-each-ref","--count=1",
                         "--format=%(refname)%00%(objectname)%00%(worktreepath)%00%(upstream:track,nobracket)",head[5:])
        if proc.returncode:
            return local+" · 비교 불가",None
        if not proc.stdout:
            return local,None
        ref,commit,path,track = proc.stdout.rstrip("\n").split("\0")
        if ref!=head[5:]:
            return local,None
        difference = track.replace("ahead ","앞섬 ").replace("behind ","뒤처짐 ").replace("gone","추적 브랜치 없음")
        primary = None
        if path_key(path)==path_key(folder) and not (git/"worktrees").exists():
            primary = dict(path=path,branch=local,primary=True,commit=commit[:8],locked=False,prunable=False)
        return local+(" · "+difference if difference else ""),primary
    except (OSError,ValueError,subprocess.TimeoutExpired):
        return local+" · 비교 불가",None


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


def describe(pair,active,root=None,markers=None,cache=None):
    group,folder = pair
    key = str(folder) if root and folder.parent!=root/group else group+"/"+folder.name
    logical = category(folder,group)
    item = dict(id=key,group=logical,storageGroup=group,name=folder.name,path=str(folder),
                stack=[],branch="",notes=[],attention=False,worktrees=[],worktreeError=False)
    git = folder/".git"
    try:
        item["branch"],primary = _branch_info(folder)
    except (OSError,ValueError):
        primary = None
        item.update(attention=True,notes=["파일 접근 확인 필요"])
    if primary:
        item["worktrees"] = [primary]
    elif git.is_dir() and not git.is_symlink():
        try:
            item["worktrees"] = worktrees(folder)
        except (OSError,ValueError,subprocess.TimeoutExpired):
            item["worktreeError"] = True
    if item["attention"]:
        return item
    try:
        stack,versions = markers or _markers(folder)
        stack |= {SOURCE_TYPES[ext] for ext in source_files(folder)[0] if ext in SOURCE_TYPES}
        token = _stack_key(folder,stack,versions,active) if cache is not None else None
        saved = cache.get(token) if token else None
        if (isinstance(saved,dict) and all(isinstance(saved.get(k),list) and
                all(isinstance(v,str) for v in saved[k]) for k in ("stack","notes"))):
            item["stack"],item["notes"] = saved["stack"],saved["notes"]
        else:
            _inspect_stack(item,folder,stack,versions,active)
        if token:
            item["stackKey"] = token
        item["attention"] = any("홈과 다름" in s or "홈 미설치" in s or "형식 확인" in s for s in item["notes"])
    except (OSError,ValueError):
        item.update(attention=True,notes=["파일 접근 확인 필요"])
    return item


def _inspect_stack(item,folder,stack,versions,active):
    if "pom.xml" in versions:
        manifest = runtime.read(folder/"pom.xml")
        if "egov" in manifest.lower():
            stack.add("eGovFrame")
        if "spring-boot" in manifest:
            stack.add("Spring Boot")
    if versions:
        item["notes"] = runtime.inspect(folder,active)
        for entry in item["notes"]:
            lower = entry.lower()
            for word,label in (("node","Node"),("python","Python"),("java","Java")):
                if word in lower:
                    stack.add(label)
    item["stack"] = sorted(stack)


def inventory(groups):
    cache = None
    if os.environ.get("MARU_INVENTORY_CACHE")=="1":
        saved = json.loads(sys.stdin.buffer.read(2*1024*1024+1))
        cache = saved if isinstance(saved,dict) else {}
    groups = tuple(groups)
    root = project_root()
    folders = list(_candidates(groups,root))
    try:
        active = runtime.current()
    except (ValueError,OSError):
        active = {}
    def inspect(row):
        group,folder,markers = row
        return describe((group,folder),active,root,markers,cache)
    if len(folders)<2:
        projects = list(map(inspect,folders))
    else:
        with ThreadPoolExecutor(max_workers=4) as pool:
            projects = list(pool.map(inspect,folders))
    result = dict(projects=grouped(projects),active=active)
    if cache is not None:
        result["watch"] = dict(groups=[str(root/group) for group in groups],
                               external=[str(path) for group,path,_ in folders if path.parent!=root/group],
                               markers=sorted(set(CANONICAL_MARKERS)|set(WRAPPERS.values())|{n.lower() for n in MAKEFILES}),
                               extensions=sorted(SOURCE_TYPES.keys()|{".py"}),home=str(w.HOME))
    return result
