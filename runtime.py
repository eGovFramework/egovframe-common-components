"""Versioned mise installs and non-executing project inspection."""
import fcntl
import hashlib
import json
import os
from pathlib import Path
import re
import shutil
import sys
import tempfile

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import workbench as w
from workbench import require

ROOT = w.STATE.parent / "runtimes"
GLOBAL = w.HOME / ".config/mise/conf.d/90-maru.toml"
INSTALLS = w.HOME / ".local/share/mise/installs"
TOOLS = ("java","node","python","maven","pnpm")
HEADER = "# Managed by MARU WorkBench"
os.umask(0o077)


def catalog():
    src = w.BASE/"maru-runtimes-v1.json"
    try:
        live = w.repo("chezmoi-dotfiles")/"docs"/src.name
    except ValueError:
        pass
    else:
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
    return w.run(w.BREW.parent/"mise",*args,env=env)


def target(tool):
    return INSTALLS/tool["name"]/tool["version"]


def receipt(tool):
    return ROOT/(tool["name"]+"@"+tool["version"]+".json")


def write(path, text):
    path.parent.mkdir(parents=True,exist_ok=True)
    with tempfile.NamedTemporaryFile(dir=path.parent,delete=False) as f:
        f.write(text.encode())
    Path(f.name).replace(path)


def managed(tool):
    folder = target(tool)
    record = receipt(tool)
    return (record.is_file() and folder.is_dir() and not folder.is_symlink() and
            json.loads(record.read_text()) == w.fingerprint(folder))


def install(tool):
    folder = target(tool)
    require(not folder.exists() and not folder.is_symlink(),"기존 설치 경로 보호")
    mise("install",tool["name"]+"@"+tool["version"])
    require(folder.is_dir() and not folder.is_symlink(),"설치 위치 확인 필요 · "+str(folder))
    write(receipt(tool),json.dumps(w.fingerprint(folder)))


def uninstall(tool):
    require(managed(tool),"MARU 설치 기록과 일치하지 않습니다.")
    mise("uninstall",tool["name"]+"@"+tool["version"])
    require(not target(tool).exists(),"제거 후 경로 확인 필요")
    receipt(tool).unlink()


def read(path):
    if path.is_file() and not path.is_symlink() and path.stat().st_size <= 262144:
        return path.read_text(errors="replace")
    return ""


def compare(name, requested, active):
    version = active.get(name)
    if not version:
        return " · 홈 미설치"
    line = re.fullmatch(r"(?:temurin-|zulu-|v)?(\d+(?:\.\d+)*)",requested.strip())
    if not line:
        return " · 홈 "+version
    expected = line[1]
    if name=="java" and expected=="1.8":
        expected = "8"
    actual = re.sub("^(temurin-|zulu-)","",version)
    same = actual==expected or actual.startswith(expected+".")
    return (" · 홈 일치 " if same else " · 홈과 다름 ")+version


def inspect(folder,active):
    notes = []
    for filename in (".nvmrc",".node-version",".java-version",".python-version",".tool-versions"):
        lines = read(folder/filename).strip().splitlines()
        for line in lines[:5]:
            tool = {".nvmrc":"node",".node-version":"node",".java-version":"java",".python-version":"python"}.get(filename)
            notes.append(filename+" · "+line[:90]+(compare(tool,line,active) if tool else ""))
    for filename,pattern in (
        ("pom.xml",r"<(?:java.version|maven.compiler.release|maven.compiler.source)>([^<]+)"),
        ("build.gradle",r"(?:sourceCompatibility|JavaLanguageVersion.of)[^\n]*"),
        ("build.gradle.kts",r"(?:jvmToolchain|JavaLanguageVersion.of)[^\n]*"),
        ("pyproject.toml",r"requires-python\s*=.*"),
        ("mise.toml",r"^(?:java|node|python|maven|pnpm)\s*=.*"),
        (".mise.toml",r"^(?:java|node|python|maven|pnpm)\s*=.*"),
        ("mise.local.toml",r"^(?:java|node|python|maven|pnpm)\s*=.*"),
        (".mise.local.toml",r"^(?:java|node|python|maven|pnpm)\s*=.*")):
        for line in re.findall(pattern,read(folder/filename),re.M)[:8]:
            hint = ""
            if filename=="pom.xml":
                hint = compare("java",line,active)
            elif filename.endswith("mise.toml") or filename.endswith("mise.local.toml"):
                key,value = line.split("=",1)
                hint = compare(key.strip(),value.strip().strip(chr(34)+chr(39)),active)
            notes.append(filename+" · "+line[:100]+hint)
    try:
        pkg = json.loads(read(folder/"package.json") or "{}")
        for key,val in [("node",pkg.get("engines",{}).get("node")),("packageManager",pkg.get("packageManager"))]:
            if val:
                notes.append("package.json · "+key+" "+str(val)[:90])
    except (ValueError,AttributeError,RecursionError):
        notes.append("package.json 형식 확인 필요")
    for script,props in (("gradlew","gradle/wrapper/gradle-wrapper.properties"),("mvnw",".mvn/wrapper/maven-wrapper.properties")):
        if (folder/script).is_file():
            match = re.search(r"(?:gradle|apache-maven)-[0-9.]+",read(folder/props))
            notes.append("./"+script+" --version · "+(match[0] if match else "Wrapper 버전 미확인"))
    return notes


def render(values):
    return HEADER+"\n[tools]\n"+"".join(f'{k} = "{v}"\n' for k,v in sorted(values.items()))


def owned(path):
    require(not path.is_symlink(),"심볼릭 링크 보호")
    if not path.exists():
        return {}
    text = read(path)
    values = dict(re.findall(r'^([a-z]+) = "([a-z0-9.+-]+)"$',text,re.M))
    require(set(values)<=set(TOOLS) and text==render(values),"기존 설정 보호 · "+str(path))
    return values


def current():
    require((w.BREW.parent/"mise").is_file(),"개발 도구에서 mise를 먼저 설치하세요.")
    env = dict(os.environ,MISE_AUTO_INSTALL="false",MISE_OFFLINE="1")
    data = json.loads(w.run(w.BREW.parent/"mise","ls","--current","--json",env=env))
    return {name:row["version"] for name,rows in data.items() if name in TOOLS
            for row in rows if row.get("installed") and row.get("active")}


def status(folder):
    active = current()
    rows = []
    for t in catalog().values():
        rows.append(dict(t,installed=target(t).is_dir(),managed=managed(t),
                         active=active.get(t["name"])==t["version"],path=str(target(t))))
    notes = inspect(folder,active) if folder else []
    return dict(rows=rows,notes=notes,home=active,uv=bool(shutil.which("uv")))


def digest(obj):
    return hashlib.sha256(json.dumps(obj,sort_keys=True).encode()).hexdigest()


def change(action,ident,folder,token=None):
    choices = catalog()
    require(action in ("install","remove","default","project","restore","defaults"),"작업 확인 필요")
    require(action=="restore" or bool(folder)==(action=="project"),"프로젝트 경로 확인 필요")
    dest = folder/".mise.local.toml" if folder else GLOBAL
    key = digest(str(dest))
    history = ROOT/(key+".backup")
    active = current()
    batch = [t for t in choices.values() if t["default"]] if action=="defaults" else []
    if action not in ("defaults","restore"):
        batch = [choices[ident]]
    else:
        require(ident=="all","all 지정 필요")
    before = after = None
    if action in ("project","default","defaults","restore"):
        before = owned(dest)
        after = before.copy()
        if action=="restore":
            require(history.is_file(),"복원할 기록이 없습니다.")
            record = json.loads(history.read_text())
            require(before==record["after"] and record["dest"]==str(dest),"변경된 설정 보호")
            after = record["before"]
            require(set(after)<=set(TOOLS) and all(re.fullmatch("[a-z0-9.+-]+",v) for v in after.values()),"백업 오류")
        else:
            if folder:
                require(not (folder/"mise.local.toml").exists(),"기존 mise.local.toml 보호")
            after.update({t["name"]:t["version"] for t in batch})
        require(before!=after,"이미 같은 설정입니다.")
    missing = [t for t in batch if not target(t).exists()]
    if action=="install":
        require(missing,"이미 설치되었습니다.")
    if action in ("default","project"):
        require(not missing,"먼저 설치하세요.")
    if action=="remove":
        t = batch[0]
        require(managed(t) and active.get(t["name"])!=t["version"],"활성 버전 또는 외부 설치 보호")
        for config in [GLOBAL,GLOBAL.with_name("20-maru.toml")]:
            require(t["version"] not in read(config),"전역 설정에서 사용 중입니다.")
        for file in ROOT.glob("*.backup"):
            rec = json.loads(file.read_text())
            require(t["version"] not in read(Path(rec["dest"])) and t["version"] not in rec["before"].values(),"설정 또는 백업에서 사용 중입니다.")
    preview = [action+" · "+ident]
    preview += ["설치 · "+str(target(t)) for t in missing]
    if action=="remove":
        preview += [str(target(t)),"다른 프로젝트의 사용 여부를 확인하세요. 삭제 후 재설치가 필요합니다."]
    if after is not None:
        preview += [str(dest)]+[k+" · "+before.get(k,"상속")+" → "+after.get(k,"상속")
                                for k in TOOLS if before.get(k)!=after.get(k)]
    state = digest([preview,batch,before,after,active,str(dest)])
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
            require(owned(dest)==before,"설정 변경 감지")
            if action!="restore":
                write(history,json.dumps(dict(dest=str(dest),before=before,after=after)))
            if after:
                write(dest,render(after))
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
    with (w.STATE/".lock").open("a") as lock:
        fcntl.flock(lock,fcntl.LOCK_EX|fcntl.LOCK_NB)
        return change(*args,folder,token)


if __name__=="__main__":
    try:
        print(json.dumps(main(sys.argv[1:]),ensure_ascii=False))
    except (OSError,ValueError,KeyError,IndexError,TypeError) as error:
        sys.exit(str(error) or "인수 확인 필요")
