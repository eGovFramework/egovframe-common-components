"""Versioned mise installs and non-executing project inspection."""
import hashlib
import json
import os
import pwd
from pathlib import Path
import re
import shutil
import sys
import tempfile

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import workbench as w
from runtime_checks import executable
from workbench import require

ROOT = w.STATE.parent / "runtimes"
GLOBAL = w.HOME / ".config/mise/conf.d/90-maru.toml"
INSTALLS = w.HOME / ".local/share/mise/installs"
SYSTEM_JDK = Path("/Library/Java/JavaVirtualMachines")
LAUNCHERS = {
    "java": ("bin/java","Contents/Home/bin/java"),
    "node": ("bin/node",),
    "python": ("bin/python3","bin/python","libexec/bin/python3"),
    "maven": ("bin/mvn",),
    "pnpm": ("pnpm","bin/pnpm"),
}
TOOLS = tuple(LAUNCHERS)
HEADER = "# Managed by MARU WorkBench"
# No paths, backend selectors or ranges may be written to a mise config.
PIN = r"[a-zA-Z0-9][a-zA-Z0-9._+-]{0,95}"
os.umask(0o077)


_LOOKUP_ROOT = object()


def catalog(root=_LOOKUP_ROOT):
    src = w.BASE/"maru-runtimes-v1.json"
    if root is _LOOKUP_ROOT:
        try:
            root = w.repo("chezmoi-dotfiles")
        except ValueError:
            root = None
    if root is not None:
        live = root/"docs"/src.name
        if live.exists():
            src = live
    require(src.is_file() and not src.is_symlink() and src.stat().st_size < 16384, "dotfiles 런타임 카탈로그가 필요합니다.")
    obj = json.loads(src.read_text())
    require(obj["version"] == 1 and set(obj["tools"]) == set(TOOLS), "카탈로그 규격 확인 필요")
    choices = {}
    for name, spec in obj["tools"].items():
        require(spec["default"] in spec["versions"], "기본 버전 확인 필요")
        for line, version in spec["versions"].items():
            prefix = r"(?:temurin-|zulu-)" if name == "java" else ""
            require(re.fullmatch(r"[0-9]+(?:\.[0-9]+)?", line) and
                    re.fullmatch(prefix + re.escape(line) + r"(?:\.[0-9]+)+(?:\+[0-9]+(?:\.0\.LTS)?)?", version),
                    "지원하지 않는 버전 형식")
            ident = name+"@"+line
            choices[ident] = dict(id=ident, name=name, version=version, default=line==spec["default"])
    return choices


def mise(*args):
    env = dict(os.environ,MISE_NO_CONFIG="1",MISE_AUTO_INSTALL="false",MISE_YES="1",
               MISE_DATA_DIR=str(INSTALLS.parent),MISE_PYTHON_COMPILE="false")
    try:
        return w.run(w.BREW.parent/"mise",*args,env=env)
    except ValueError:
        raise ValueError("mise 작업 실패 · 네트워크와 설치 경로를 확인하세요.") from None


def target(tool):
    return INSTALLS/tool["name"]/tool["version"]


def has_runtime(name,folder):
    # mise keeps Maven's versioned archive directory, but puts pnpm at the root.
    return (any(executable(folder/path) for path in LAUNCHERS[name]) or
            name=="maven" and executable(folder/("apache-maven-"+folder.name)/"bin/mvn"))


def receipt(tool):
    return ROOT/(tool["name"]+"@"+tool["version"]+".json")


def write(path, text):
    path.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent,delete=False) as f:
        f.write(text.encode())
    Path(f.name).replace(path)


def managed(tool,warnings=None):
    folder = target(tool)
    record = receipt(tool)
    try:
        return (record.is_file() and not record.is_symlink() and folder.is_dir() and not folder.is_symlink() and
                json.loads(record.read_text()) == w.fingerprint(folder))
    except (OSError,ValueError,RecursionError):
        if warnings is not None:
            warnings.append("런타임 설치 기록을 읽을 수 없습니다 · "+record.name)
        return False


def install(tool):
    folder = target(tool)
    require(not folder.exists() and not folder.is_symlink(),"기존 설치 경로 보호")
    mise("install",tool["name"]+"@"+tool["version"])
    require(not folder.is_symlink() and has_runtime(tool["name"],folder),
            "설치된 실행 파일을 확인할 수 없습니다 · "+str(folder))
    write(receipt(tool),json.dumps(w.fingerprint(folder)))


def uninstall(tool):
    require(managed(tool) and has_runtime(tool["name"],target(tool)),"MARU 설치 기록과 일치하지 않습니다.")
    mise("uninstall",tool["name"]+"@"+tool["version"])
    require(not target(tool).exists(),"제거 후 경로 확인 필요")
    receipt(tool).unlink()


def read(path, *, errors="replace", newline=None):
    if path.is_file() and not path.is_symlink() and path.stat().st_size <= 262144:
        with path.open(encoding="utf-8",errors=errors,newline=newline) as src:
            return src.read()
    return ""


def unique_object(pairs):
    obj = dict(pairs)
    require(len(obj)==len(pairs),"중복된 설정 항목입니다.")
    return obj


def matches(name, requested, version):
    from project_check import compatible
    if name == "java":
        if requested == "1.8":
            requested = "8"
        vendor = re.match(r"^[a-zA-Z][\w-]*?-(?=\d)", requested)
        if vendor and not version.startswith(vendor[0]):
            return False
        version = re.sub(r"^[a-zA-Z][\w-]*?-(?=\d)", "", version)
        requested = requested.removeprefix(vendor[0]) if vendor else requested
    if "+" in requested and requested != version:
        return False
    return compatible(version.split("+")[0],requested.split("+")[0])


def compare(name, requested, active):
    version = active.get(name)
    if not version:
        return " · 홈 미설치"
    same = matches(name,requested,version)
    if same is None:
        return " · 홈 비교 불가"
    return (" · 홈 일치 " if same else " · 홈과 다름 ")+version


def inspect(folder,active,requirements=None,*,include_notes=True):
    """Collect only version literals. Do not run mise, shell hooks or wrappers here."""
    from project_check import CONSTRAINT
    notes = []
    def add(filename, tool, value):
        if tool not in TOOLS or not isinstance(value,str):
            return
        value = value.strip()
        if len(value)>64 or (tool!='java' and '.LTS' in value) or not (re.fullmatch(CONSTRAINT,value) or
                (tool=="java" and re.fullmatch(r"(?:temurin|zulu|corretto|openjdk|graalvm|liberica)-\d[\d.+]*(?:LTS)?",value))):
            if include_notes:
                notes.append(f"{filename} · {tool} 버전 형식 확인 필요")
            return
        if include_notes:
            notes.append(f"{filename} · {tool} {value}"+compare(tool,value,active))
        if requirements is not None:
            requirements.setdefault(tool,{}).setdefault(value,[]).append(filename)

    for filename,tool in ((".nvmrc","node"),(".node-version","node"),(".java-version","java"),
                          (".python-version","python"),(".tool-versions",None)):
        for line in read(folder/filename).splitlines()[:16]:
            parts = line.partition("#")[0].split()
            if not parts:
                continue
            name = tool or parts.pop(0)
            for value in parts[:5]:
                add(filename,"node" if name=="nodejs" else name,value)
    for filename in ("mise.toml",".mise.toml","mise.local.toml",".mise.local.toml"):
        tools = False
        for line in read(folder/filename).splitlines():
            if line.lstrip().startswith("["):
                tools = line.partition("#")[0].strip()=="[tools]"
            if tools:
                pin = re.match(r'''^\s*(\w+)\s*=\s*["']([^"']+)["']''',line)
                if pin:
                    add(filename,pin[1],pin[2])
    pom = re.sub(r"<!--.*?-->","",read(folder/"pom.xml"),flags=re.S)
    for value in re.findall(r"<(?:java\.version|maven\.compiler\.(?:release|source|target))>\s*([\d.]+)\s*<",pom)[:8]:
        add("pom.xml","java",value)
    for filename in ("build.gradle","build.gradle.kts"):
        gradle = re.sub(r"/\*.*?\*/|//[^\n]*","",read(folder/filename),flags=re.S)
        for value in re.findall(r'''(?:JavaLanguageVersion\.of\(|jvmToolchain\(|(?:source|target)Compatibility\s*=?\s*(?:JavaVersion\.VERSION_)?["']?)\s*([\d._]+)''',gradle)[:8]:
            add(filename,"java",value.replace("_","."))
    for value in re.findall(r'''^\s*requires-python\s*=\s*["']([^"']+)["']''',read(folder/"pyproject.toml"),re.M)[:4]:
        add("pyproject.toml","python",value)
    try:
        pkg = json.loads(read(folder/"package.json") or "{}")
        add("package.json","node",pkg.get("engines",{}).get("node"))
        manager = pkg.get("packageManager")
        if isinstance(manager,str) and manager.startswith("pnpm@"):
            add("package.json","pnpm",manager[5:].split("+")[0])
    except (ValueError,AttributeError,RecursionError):
        notes.append("package.json 형식 확인 필요")
    if not include_notes:
        return []
    for script,props in (("gradlew","gradle/wrapper/gradle-wrapper.properties"),("mvnw",".mvn/wrapper/maven-wrapper.properties")):
        if (folder/script).is_file():
            path = folder/props
            match = re.search(r"(?:gradle|apache-maven)-[0-9.]+",read(path)) if path.parent.resolve()==path.parent else None
            notes.append("./"+script+" --version · "+(match[0] if match else "Wrapper 버전 미확인"))
    return list(dict.fromkeys(notes))


def project_usage(selected, active):
    import portfolio
    import studio
    folders, warnings = {}, []
    try:
        for group,folder in portfolio.candidates(studio.policy()["projects"]):
            if str(folder).isprintable():
                folders[folder] = portfolio.GROUPS[portfolio.category(folder,group)]+" · "+folder.name
    except (OSError,ValueError,TypeError,KeyError):
        warnings.append("프로젝트 목록을 모두 읽지 못했습니다. 프로젝트 경로와 정책을 확인하세요.")
    if selected:
        folders.setdefault(selected,selected.name)
    projects,notes = [],[]
    for folder,label in folders.items():
        pins = {}
        try:
            lines = inspect(folder,active,pins,include_notes=folder==selected)
        except OSError:
            warnings.append(label+" · 버전 선언 접근 불가")
            continue
        if folder==selected:
            notes = lines
        if pins:
            projects.append(dict(path=str(folder),label=label,pins=pins))
    return projects,notes,warnings


def consumers(tool, projects):
    name = tool["name"]
    return [dict(path=p["path"],label=p["label"],version=v,sources=", ".join(dict.fromkeys(files)))
            for p in projects for v,files in p["pins"].get(name,{}).items()
            if matches(name,v,tool["version"])]


def diagnostics():
    # maru sets a fixed launch PATH. Never return arbitrary process environment values.
    shell = Path(pwd.getpwuid(os.getuid()).pw_shell).name
    shell = shell if shell in ("zsh","bash","sh","fish","tcsh","csh","dash","ksh") else "사용자 지정"
    shims = INSTALLS.parent/"shims"
    known = {Path(p) for p in ("/usr/bin","/bin","/usr/sbin","/sbin","/usr/local/bin")}
    known.update((shims,w.BREW.parent,w.HOME/".local/bin",w.HOME/".bun/bin"))
    seen,issues,paths = set(),[],[]
    for i,part in enumerate(os.environ.get("PATH","").split(os.pathsep),1):
        path = Path(part)
        label = str(path) if path in known else f"{i}번째 경로"
        if not path.is_absolute():
            issues.append(label+" · 현재 폴더 또는 상대 경로")
            continue
        if path in seen:
            issues.append(label+" · 중복")
            continue
        seen.add(path)
        if not path.is_dir():
            issues.append(label+" · 폴더 없음")
        paths.append(label)
    for path in (w.BREW.parent,shims):
        if path not in seen:
            issues.append(str(path)+" · PATH에 없음")
    commands = {}
    for cmd in ("mise","java","javac","node","npm","python3","mvn","pnpm","uv"):
        binary = shutil.which(cmd)
        if not binary:
            commands[cmd] = "찾지 못함"
            continue
        parent = Path(binary).parent
        commands[cmd] = binary if parent in known else "사용자 지정 경로"
        if parent!=shims and (shims/cmd).is_file() and shims in seen:
            issues.append(cmd+" · mise shim보다 앞선 실행 파일이 선택됩니다.")
    variables = {}
    for key in ("JAVA_HOME","MAVEN_HOME","VIRTUAL_ENV","NVM_DIR","PNPM_HOME","MISE_DATA_DIR"):
        value = os.environ.get(key)
        variables[key] = ("설정됨" if Path(value).is_absolute() and Path(value).is_dir() else "경로 확인 필요") if value else "미설정"
    files = [".zshrc",".zprofile",".bash_profile",".bashrc",".config/fish/config.fish",
             ".config/mise/config.toml",".config/starship.toml",".config/ghostty/config",
             "Library/Application Support/com.mitchellh.ghostty/config","Library/Application Support/MARU WorkBench/terminal/Maru.conf"]
    return dict(shell=shell,paths=paths,issues=issues,commands=commands,variables=variables,
                files=[str(w.HOME/f) for f in files if (w.HOME/f).is_file()])


def render(values):
    return HEADER+"\n[tools]\n"+"".join(f'{k} = "{v}"\n' for k,v in sorted(values.items()))


def _managed_pins(text,error):
    if text is None:
        return {}
    require(isinstance(text,str),error)
    # Validate the same universal-newline form as before, never the backup payload verbatim.
    text = text.replace("\r\n","\n").replace("\r","\n")
    values = dict(re.findall(r'^([a-z]+) = "('+PIN+r')"$',text,re.M))
    require(set(values)<=set(TOOLS) and text==render(values),error)
    return values


def _settings(path):
    require(not path.is_symlink(),"심볼릭 링크 보호")
    text = read(path,newline="") if path.exists() else None
    return _managed_pins(text,"기존 설정 보호 · "+str(path)),text


def owned(path):
    return _settings(path)[0]


def current():
    require((w.BREW.parent/"mise").is_file(),"개발 도구에서 mise를 먼저 설치하세요.")
    env = dict(os.environ,MISE_AUTO_INSTALL="false",MISE_OFFLINE="1")
    try:
        data = json.loads(w.run(w.BREW.parent/"mise","ls","--current","--json",env=env))
    except ValueError:
        raise ValueError("mise 홈 버전을 읽을 수 없습니다. 전역 설정을 확인하세요.") from None
    return {name:row["version"] for name,rows in data.items() if name in TOOLS
            for row in reversed(rows) if row.get("installed") and row.get("active")
            and re.fullmatch(PIN,row["version"])
            and has_runtime(name,Path(row.get("install_path") or INSTALLS/name/row["version"]))}


def inventory():
    try:
        choices = catalog()
        warning = ""
    except (OSError,ValueError,KeyError,TypeError):
        choices = {}
        warning = "dotfiles 런타임 카탈로그를 확인하세요. 설치된 버전만 표시합니다."
    pinned = {(t["name"],t["version"]) for t in choices.values()}
    for name in TOOLS:
        base = INSTALLS/name
        if not base.is_dir():
            continue
        for path in sorted(base.iterdir(),key=lambda p:p.name):
            # mise creates aliases like 17/latest alongside actual installations.
            if (name,path.name) in pinned or not re.fullmatch(PIN,path.name) or not re.search(r"\d",path.name):
                continue
            if not path.is_dir() or (path.is_symlink() and path.resolve().parent==base.resolve()):
                continue
            ident = name+"@installed:"+path.name
            choices[ident] = dict(id=ident,name=name,version=path.name,default=False)
    return choices,warning


def external_installs():
    """Read installed keg names and JDK metadata; never execute a discovered binary."""
    if w.CELLAR.is_dir():
        for formula in sorted(w.CELLAR.iterdir()):
            name = formula.name.partition("@")[0]
            if name not in ("node","python","maven","pnpm","openjdk") or not formula.is_dir():
                continue
            for keg in sorted(formula.iterdir()):
                version = keg.name.partition("_")[0]
                if re.fullmatch(r"\d+(?:\.\d+)+",version) and keg.is_dir():
                    yield "java" if name=="openjdk" else name,version,keg,"Homebrew"
    for base in (SYSTEM_JDK,w.HOME/"Library/Java/JavaVirtualMachines"):
        if not base.is_dir():
            continue
        for bundle in sorted(base.iterdir()):
            if bundle.is_symlink() or not bundle.is_dir():
                continue
            home = bundle/"Contents/Home"
            if home.resolve()!=home:
                continue
            release = re.search(r'^JAVA_VERSION="([\d._]+)"$',read(home/"release"),re.M)
            if release:
                version = release[1].replace("_",".").removeprefix("1.")
                yield "java",version,home,"macOS JDK"


def configured(path):
    try:
        return owned(path)
    except (ValueError,OSError):
        # Foreign files are not a MARU setting and cannot be replaced.
        return {}


def status(folder):
    choices,warning = inventory()
    try:
        active = current()
        ready = True
    except (ValueError,OSError):
        active,ready = {},False
    projects,notes,warnings = project_usage(folder,active)
    if warning:
        warnings.append(warning)
    if not ready:
        warnings.append("mise 홈 활성 버전을 읽을 수 없습니다. mise 설치 및 설정을 확인하세요.")
    rows = []
    for t in choices.values():
        path = target(t)
        installed = has_runtime(t["name"],path)
        if not installed and (path.exists() or path.is_symlink()):
            warnings.append("기존 설치 경로에서 실행 파일을 확인할 수 없습니다 · "+str(path))
            if "@installed:" in t["id"]:
                continue
        rows.append(dict(t,installed=installed,managed=installed and managed(t,warnings),
                         active=installed and active.get(t["name"])==t["version"],path=str(path),
                         source="mise",usage=consumers(t,projects)))
    try:
        for name,version,path,source in external_installs():
            if not has_runtime(name,path):
                continue
            t = dict(id=str(path),name=name,version=version,default=False)
            rows.append(dict(t,installed=True,managed=False,active=False,path=str(path),
                             source=source,usage=consumers(t,projects)))
    except OSError:
        warnings.append("Homebrew 또는 macOS JDK 경로를 모두 읽지 못했습니다.")
    return dict(rows=rows,notes=notes,home=active,uv=bool(shutil.which("uv")),
                globalPins=configured(GLOBAL),projectPins=configured(folder/".mise.local.toml") if folder else {},
                warnings=warnings,ready=ready,diagnostics=diagnostics(),projects=projects)


def digest(obj):
    return hashlib.sha256(json.dumps(obj,sort_keys=True).encode()).hexdigest()


def project_identity(folder):
    info = folder.lstat()
    return [info.st_dev,info.st_ino,getattr(info,"st_birthtime",None)]


def read_backup(path):
    error = "런타임 백업을 확인하세요."
    require(not path.is_symlink() and path.is_file(), error)
    try:
        record = json.loads(path.read_text(encoding="utf-8"),object_pairs_hook=unique_object)
    except (OSError, ValueError, RecursionError) as exc:
        raise ValueError(error) from exc
    require(isinstance(record, dict) and "project" in record, error)
    dest = record.get("dest")
    require(isinstance(dest, str) and "\0" not in dest and Path(dest).is_absolute()
            and path.name == digest(dest)+".backup", error)
    project = record["project"]
    if dest == str(GLOBAL):
        require(project is None, error)
    else:
        require(Path(dest).name == ".mise.local.toml" and isinstance(project, list) and len(project) == 3
                and type(project[0]) is int and type(project[1]) is int
                and (project[2] is None or type(project[2]) in (int, float)), error)
    for key in ("before", "after"):
        values = record.get(key)
        require(isinstance(values, dict) and set(values) <= set(TOOLS)
                and all(isinstance(v, str) and re.fullmatch(PIN, v) for v in values.values()), error)
    if "beforeText" in record:
        require(_managed_pins(record["beforeText"],error)==record["before"],error)
    else:
        # Older backups represented both a missing file and an empty table as {}.
        record["beforeText"] = render(record["before"]) if record["before"] else None
    return record


def change(action,ident,folder,token=None):
    choices,warning = inventory()
    require(action!="defaults" or not warning,warning)
    require(action in ("install","remove","default","project","restore","defaults"),"작업 확인 필요")
    require(action=="restore" or bool(folder)==(action=="project"),"프로젝트 경로 확인 필요")
    project = project_identity(folder) if folder else None
    dest = folder/".mise.local.toml" if folder else GLOBAL
    key = digest(str(dest))
    history = ROOT/(key+".backup")
    active = current()
    batch = [t for t in choices.values() if t["default"]] if action=="defaults" else []
    if action not in ("defaults","restore"):
        require(ident in choices,"버전 목록이 변경되었습니다. 새로고침하세요.")
        batch = [choices[ident]]
    else:
        require(ident=="all","all 지정 필요")
    before = after = None
    before_text = after_text = None
    if action in ("project","default","defaults","restore"):
        before,before_text = _settings(dest)
        if action=="restore":
            require(history.is_file(),"복원할 기록이 없습니다.")
            record = read_backup(history)
            require(record["project"]==project and before_text==render(record["after"]) and record["dest"]==str(dest),
                    "변경된 프로젝트 또는 설정 보호")
            after = record["before"]
            after_text = record["beforeText"]
            # Restores check the exact saved versions, even if no longer in the catalog.
            batch = [dict(name=name,version=version) for name,version in after.items()]
        else:
            if folder:
                require(not (folder/"mise.local.toml").exists(),"기존 mise.local.toml 보호")
            after = before.copy()
            after.update({t["name"]:t["version"] for t in batch})
            after_text = render(after)
    missing = [t for t in batch if not has_runtime(t["name"],target(t))]
    if action=="restore":
        require(not missing,"복원할 버전의 실행 파일을 확인할 수 없습니다. 설치 상태를 확인하세요.")
    else:
        require(not any("@installed:" in t["id"] or target(t).is_symlink() or target(t).exists() for t in missing),
                "기존 설치 경로에서 실행 파일을 확인할 수 없습니다. 설치 상태를 확인하세요.")
    if before==after and after is not None:
        require(missing,"이미 같은 설정입니다.")
        after = None
    if action=="install":
        require(missing,"이미 설치되었습니다.")
    if action=="remove":
        t = batch[0]
        require(managed(t) and active.get(t["name"])!=t["version"],"활성 버전 또는 외부 설치 보호")
        projects,_,warnings = project_usage(None,active)
        require(not warnings,"프로젝트의 사용 여부를 모두 확인할 수 없어 제거할 수 없습니다.")
        require(not consumers(t,projects),"프로젝트가 요구하는 버전이므로 제거할 수 없습니다.")
        for config in [GLOBAL,GLOBAL.with_name("20-maru.toml")]:
            require(t["version"] not in read(config),"전역 설정에서 사용 중입니다.")
        for file in ROOT.glob("*.backup"):
            rec = read_backup(file)
            require(t["version"] not in read(Path(rec["dest"])) and t["version"] not in rec["before"].values(),"설정 또는 백업에서 사용 중입니다.")
    labels = dict(install="설치만",remove="제거",default="전역 지정",project="프로젝트 지정",
                  defaults="전역 기준 적용",restore="프로젝트 복원" if folder else "전역 복원")
    preview = [labels[action]+(" · "+str(folder) if folder else "")]
    preview += ["설치 · "+str(target(t)) for t in missing]
    if action=="remove":
        preview += [str(target(t)),"다른 프로젝트의 사용 여부를 확인하세요. 삭제 후 재설치가 필요합니다."]
    if after is not None:
        preview += [str(dest)]+[k+" · "+before.get(k,"상속")+" → "+after.get(k,"상속")
                                for k in TOOLS if before.get(k)!=after.get(k)]
    if missing:
        preview.append("설치는 이 Mac에 공유됩니다. 설정 복원 시 설치 파일은 유지됩니다.")
    if folder and after:
        preview.append("팀 저장소에 커밋하지 말고 신뢰할 수 있는 설정만 승인하세요.")
    installed = [w.fingerprint(target(t)) for t in batch if t not in missing]
    state = digest([preview,batch,before_text,after_text,active,str(dest),project,installed])
    if token is None:
        return dict(token=state,message="\n".join(preview))
    require(token==state,"상태가 변경되었습니다. 다시 확인하세요.")
    added = []
    try:
        for t in missing:
            install(t)
            added.append(t)
        if action=="remove":
            uninstall(batch[0])
        if after is not None:
            if folder:
                require(project_identity(folder)==project,"프로젝트 폴더 변경 감지")
            require(_settings(dest)[1]==before_text,"설정 변경 감지")
            if action!="restore":
                write(history,json.dumps(dict(dest=str(dest),project=project,before=before,after=after,
                                              beforeText=before_text)))
            if after_text is not None:
                write(dest,after_text)
            else:
                dest.unlink()
            if action=="restore":
                history.unlink()
    except Exception:
        for t in reversed(added):
            uninstall(t)
        raise
    return dict(message="완료")


def main(args):
    verb = args.pop(0)
    if verb=="diagnostics":
        require(not args,"runtime diagnostics")
        return diagnostics()
    token = args.pop(0) if verb=="apply" else None
    require(verb in ("plan","apply","status"),"status | plan | apply")
    size = 0 if verb=="status" else 2
    require(len(args) in (size,size+1),"작업 및 경로 확인 필요")
    folder = Path(args.pop()).expanduser().resolve(strict=True) if len(args)>size else None
    if folder:
        require(folder.is_dir() and folder!=w.HOME and folder.parent!=folder,"프로젝트 폴더를 선택하세요.")
    if verb=="status":
        return status(folder)
    w.STATE.mkdir(parents=True,exist_ok=True)
    if verb=="plan":
        return change(*args,folder)
    with w.package_change():
        return change(*args,folder,token)


if __name__=="__main__":
    try:
        print(json.dumps(main(sys.argv[1:]),ensure_ascii=False))
    except (OSError,ValueError,KeyError,IndexError,TypeError) as error:
        sys.exit(str(error) or "인수 확인 필요")
