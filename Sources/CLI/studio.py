"""Optional development services. Inspection never launches project code."""
import argparse
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tempfile

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import code_graph
import container_tools as ct
import network
import ops
import portfolio
import runtime
import session_permissions as permissions
import workbench as w
from workbench import require

ROOT = ops.ROOT / "studio"
OPT = w.BREW.parent.parent / "opt"
PACKAGES = {"java": {"tomcat@9":"Tomcat 9", "tomcat@10":"Tomcat 10",
                     "gradle@8":"Gradle 8", "gradle":"Gradle"}}


def policy():
    file = w.BASE/"maru-studio-v1.json"
    try:
        src = w.repo("chezmoi-dotfiles")/"docs"/file.name
    except ValueError:
        pass
    else:
        if src.exists():
            file = src
    raw = runtime.read(file)
    require(raw,"설치 규격이 없습니다. 관리 → 구성 저장소에서 chezmoi-dotfiles를 연결하세요.")
    data = json.loads(raw)
    require(data["version"]==1,"dotfiles 정책을 확인하세요.")
    for page, allowed in PACKAGES.items():
        names = data.get(page,[])
        require(isinstance(names,list) and len(names)==len(set(names)) and set(names)<=set(allowed),
                "허용된 패키지 목록을 확인하세요.")
    return data


class Page:
    def __init__(self, key, folder=None, name=""):
        self.key, self.folder, self.name = key, folder, name
        self.rows, self.actions = [], {}

    def row(self, title, detail):
        self.rows.append(dict(title=title,detail=detail,buttons=[]))

    def action(self, key, label, description, perform, state=None):
        require(key not in self.actions,"작업 식별자 중복")
        self.rows[-1]["buttons"].append(dict(id=key,label=label))
        token = ops.digest([self.key,str(self.folder),self.name,key,description,state])
        self.actions[key] = (dict(message=description,token=token),perform)

    def execute(self, key, token=None):
        require(key in self.actions,"현재 사용할 수 없는 작업입니다. 새로고침하세요.")
        preview, perform = self.actions[key]
        if token is None:
            return preview
        require(token==preview["token"],"상태 변경 감지 · 다시 확인하세요.")
        return dict(message=perform() or "완료")


def brew(*args):
    env = dict(os.environ,HOMEBREW_NO_AUTO_UPDATE="1",HOMEBREW_NO_INSTALL_CLEANUP="1",
               HOMEBREW_NO_AUTOREMOVE="1")
    return w.run(w.BREW,*args,env=env)


def keg(name):
    path = OPT/name
    if path.is_dir() and path.resolve().parent==w.CELLAR/name:
        return str(path.resolve())
    return ""


def identity(name):
    location = keg(name)
    receipt = Path(location)/"INSTALL_RECEIPT.json" if location else None
    if not receipt or not receipt.is_file() or receipt.is_symlink():
        return ""
    return ops.digest([location,w.fingerprint(receipt)])


def owns(name):
    marker = identity(name)
    return bool(marker and runtime.read(ROOT/(name+".json"))==marker)


def scanner_ready(name):
    folder = keg(name)
    binary = w.BREW.parent/name
    return bool(folder and binary.is_file() and os.access(binary,os.X_OK)
                and Path(folder) in binary.resolve().parents)


def scanner_identity(name):
    require(scanner_ready(name),"도구 실행 경로와 권한을 확인하세요.")
    return ops.digest([identity(name),w.fingerprint(w.BREW.parent/name)])


def package(name, remove=False):
    record = ROOT/(name+".json")
    if remove:
        require(owns(name),"외부 설치 보호")
        brew("uninstall","--formula",name)
        require(not keg(name),"패키지 제거를 확인하세요.")
        record.unlink()
        return name+" 제거 완료"
    require(not (w.CELLAR/name).exists() and not (OPT/name).exists(),"기존 설치 보호")
    brew("install","--formula",name)
    marker = identity(name)
    require(marker,"설치 경로를 확인하세요 · "+str(OPT/name))
    if name in PACKAGES["security"]:
        require(scanner_ready(name),"설치된 실행 파일의 위치와 권한을 확인하세요 · "+str(w.BREW.parent/name))
    runtime.write(record,marker)
    return name+" 설치 완료"


def formula(page,name,extra="",allow_remove=True):
    installed = keg(name)
    owned = owns(name)
    external = bool(installed) or (w.CELLAR/name).exists() or (OPT/name).exists()
    status = ("MARU 관리" if owned else "외부 관리") if external else "미설치"
    scanner = page.key=="security"
    target = w.BREW.parent/name if scanner else OPT/name
    ready = scanner and external and scanner_ready(name)
    if scanner and external and not ready:
        status = "실행 경로 확인 필요"
    can_install = not external and w.BREW.is_file()
    if not external and not can_install:
        status = "미설치 · Homebrew 필요" if scanner else "Homebrew 필요"
    detail = " · ".join(filter(None,[status,Path(installed).name,extra,str(target)]))
    page.row(PACKAGES[page.key][name],detail)
    if scanner:
        page.rows[-1].update(kind="tool",ready=ready)
    if can_install:
        page.action("install-"+name,"설치",f"{target}\nHomebrew로 {name} 및 의존성을 설치합니다. 서버는 시작하지 않습니다.",
                    lambda:package(name))
    if owned and allow_remove:
        page.action("remove-"+name,"제거",f"{installed} 패키지를 제거합니다. 데이터는 유지합니다.",
                    lambda:package(name,True),identity(name))
    return ready


def java(page):
    folder = page.folder
    if folder:
        pom = runtime.read(folder/"pom.xml")
        gradle = "\n".join(runtime.read(folder/f) for f in ("build.gradle","build.gradle.kts"))
        for label,pattern in (
            ("전자정부 표준프레임워크",r"(?i)(?:org\.egovframe|egovframework|egovframe\.rte)"),
            ("Spring Boot",r"org\.springframework\.boot|spring-boot-starter"),
            ("Servlet API",r"(?:javax|jakarta)\.servlet")):
            found = re.search(pattern,pom+"\n"+gradle)
            if found:
                page.row(label,found[0])
        for tag,value in re.findall(r"<([\w.-]*(?:egov|spring-boot)[\w.-]*version|packaging)>([\w.+-]+)<",pom,re.I)[:8]:
            page.row(tag,value)
        parent = re.search(r"<parent>(.*?)</parent>",pom,re.S)
        if parent and "spring-boot-starter-parent" in parent[1]:
            version = re.search(r"<version>([\w.+-]+)</version>",parent[1])
            if version:
                page.row("Spring Boot Parent",version[1])
        try:
            active = runtime.current()
        except ValueError:
            active = {}
        for note in runtime.inspect(folder,active):
            page.row("프로젝트 선언",note)
        if not pom and not gradle:
            page.row("빌드 파일","선택한 폴더에 Maven 또는 Gradle 선언이 없습니다.")
    page.row("빌드 도구 선택","프로젝트의 mvnw·gradlew를 우선 확인하세요. JDK와 Maven은 개발 런타임에서 관리합니다.")
    page.row("Spring Initializr","새 프로젝트의 의존성과 버전을 선택합니다.")
    page.action("spring","열기","브라우저에서 start.spring.io를 엽니다. 프로젝트 정보는 보내지 않습니다.",
                lambda:w.run("/usr/bin/open","https://start.spring.io/"))
    for name in policy().get("java",[]):
        if name.startswith("tomcat") and keg(name):
            state = service_states().get(name,"미등록")
            port = listen(8080)
            formula(page,name,"TCP 8080 "+port+" · 서비스 "+state,
                    state=="none" and not process_id(name) and port=="리스너 미감지")
        else:
            formula(page,name)


PAGES = {"java":java}


PACKAGES["database"] = {"postgresql@17":"PostgreSQL 17","mariadb@11.4":"MariaDB 11.4","redis":"Redis"}
PORTS = {"postgresql@17":5432,"mariadb@11.4":3306,"redis":6379}


def listen(port):
    p = subprocess.run(["/usr/sbin/lsof","-nP",f"-iTCP:{port}","-sTCP:LISTEN","-Fn"],
                       capture_output=True,text=True,timeout=5)
    if p.stderr or p.returncode not in (0,1):
        return "조회 불가"
    if not p.stdout:
        return "리스너 미감지"
    return "로컬 사용 중" if all(line.startswith(("n127.","n[::1]")) for line in p.stdout.splitlines()
                                if line.startswith("n")) else "외부 바인딩 확인 필요"


def process_id(name):
    label = f"gui/{os.getuid()}/homebrew.mxcl.{name}"
    result = subprocess.run(["/bin/launchctl","print",label],capture_output=True,text=True,timeout=4)
    m = re.search(r"^\s*pid = (\d+)",result.stdout,re.M)
    if m:
        return m[1]+":"+w.run("/bin/ps","-p",m[1],"-o","lstart=")
    return ""


def service(name,ident):
    import time
    receipt = ROOT/("service-"+name)
    if ident:
        require(ident==runtime.read(receipt)==process_id(name),"서비스 소유권을 확인하세요.")
        brew("services","stop",name)
        receipt.unlink()
        return "서비스 중지 완료"
    require(not process_id(name) and listen(PORTS[name])=="리스너 미감지","사용 중인 서비스 보호")
    brew("services","run",name)
    for _ in range(12):
        pid = process_id(name)
        if pid:
            runtime.write(receipt,pid)
            return "일시 실행 요청 완료 · 포트 상태를 확인하세요."
        time.sleep(0.25)
    raise ValueError("실행 요청 후 PID 확인 실패 · brew services list를 확인하세요.")


def service_states():
    return {row["name"]:row["status"] for row in json.loads(brew("services","list","--json"))}


def database(page):
    services = {}
    if w.BREW.is_file() and any(keg(n) for n in PORTS):
        services = service_states()
    for name in policy().get("database",[]):
        port = PORTS[name]
        state = services.get(name,"미등록")
        busy = listen(port)
        path = keg(name)
        owned = owns(name)
        pid = process_id(name) if path else ""
        idle = state=="none" and not pid and busy=="리스너 미감지"
        formula(page,name,f"TCP {port} {busy} · 서비스 {state}",idle)
        if owned and idle:
            page.action("run-"+name,"일시 실행",f"{name}을 로그인 자동 시작 없이 실행합니다. 서버 설정에 따라 외부 연결을 받을 수 있습니다.",
                        lambda n=name:service(n,""),path)
        if pid and runtime.read(ROOT/("service-"+name))==pid:
            page.action("stop-"+name,"중지",f"MARU에서 실행한 {name}을 중지합니다. 연결이 끊어집니다.",
                        lambda n=name,p=pid:service(n,p),pid)

PAGES["database"] = database


APPLICATIONS = Path("/Applications")
APP_NAMES = {"orbstack":"OrbStack"}
PACKAGES["containers"] = {"orbstack":"OrbStack"}


def app_control(page,ident):
    name = APP_NAMES[ident]
    target = APPLICATIONS/(name+".app")
    candidates = (target,w.HOME/"Applications"/target.name)
    path = next((p for p in candidates if p.exists() or p.is_symlink()),None)
    def valid(p):
        info = p/"Contents/Info.plist"
        return not p.is_symlink() and info.is_file() and not info.is_symlink() and p in info.resolve().parents
    if path:
        if not valid(path):
            page.row(name,"앱 경로 확인 필요 · "+str(path))
            return
        page.row(name,str(path))
        page.action("open-"+ident,"열기",f"{path} 실행을 요청합니다.",lambda:w.run("/usr/bin/open",path),str(path))
        return
    record = w.BREW.parent.parent/"Caskroom"/ident
    if record.exists() or record.is_symlink():
        page.row(name,"Homebrew 설치 기록 확인 필요 · "+str(record))
        return
    if not w.BREW.is_file():
        page.row(name,"Homebrew 필요")
        return
    page.row(name,"미설치 · "+str(target))
    def install():
        require(not any(p.exists() or p.is_symlink() for p in candidates),"기존 앱을 확인하세요.")
        brew("install","--cask","--appdir="+str(APPLICATIONS),ident)
        require(valid(target),"설치 후 앱을 확인할 수 없습니다 · "+str(target))
        return str(target)+" 설치 완료"
    page.action("install-"+ident,"설치…",f"{target}\nHomebrew로 {name}을 설치합니다. 로그인과 시스템 권한은 별도로 확인하세요.",install)


def docker(sock,*args):
    allowed = [w.HOME/".orbstack/run/docker.sock", w.HOME/".docker/run/docker.sock"]
    require(sock in allowed and sock.resolve()==sock and sock.is_socket(),"로컬 Docker 소켓을 확인하세요.")
    cli = next((p for p in [Path("/Applications/OrbStack.app/Contents/MacOS/xbin/docker"),
                Path("/Applications/Docker.app/Contents/Resources/bin/docker"),w.BREW.parent/"docker",
                Path("/usr/local/bin/docker")] if p.is_file()),None)
    require(cli,"Docker CLI를 찾지 못했습니다.")
    with tempfile.TemporaryDirectory() as empty:
        p = subprocess.run([cli,"--config",empty,"--host","unix://"+str(sock),*args],
                           cwd=empty,env={"PATH":os.environ["PATH"],"HOME":empty},timeout=8 if args[0]=="ps" else 60,
                           capture_output=True,text=True,stdin=subprocess.DEVNULL)
    require(p.returncode==0,"로컬 Docker 엔진 응답을 확인하세요.")
    return p.stdout


def container_rows(page,sock,engine):
    output = docker(sock,"ps","-a","--no-trunc","--format","{{json .}}")
    managed = 0
    operations = {"running":["stop","restart","pause"],"paused":["unpause"],
                  "exited":["start","rm"],"created":["start","rm"],"dead":["rm"]}
    labels = {"stop":"중지","restart":"재시작","pause":"일시 정지","unpause":"재개","start":"시작","rm":"삭제"}
    states = {"running":"실행 중","paused":"일시 정지","exited":"중지됨","created":"생성됨","dead":"오류","restarting":"재시작 중"}
    for line in output.splitlines():
        row = json.loads(line)
        ident = row["ID"]
        require(re.fullmatch("[0-9a-f]{64}",ident),"컨테이너 ID 확인 필요")
        if row["Names"].startswith("k8s_") or "io.kubernetes." in row.get("Labels",""):
            managed += 1
            continue
        state = row["State"]
        detail = [engine,states.get(state,state),row["Image"],ident[:12],row.get("Ports")]
        page.row(row["Names"]," · ".join(filter(None,detail)))
        for op in operations.get(state,[]):
            button = labels[op]
            effect = ("컨테이너의 쓰기 계층과 로그가 삭제됩니다. 이미지와 볼륨은 유지됩니다."
                      if op=="rm" else "실행 상태와 포트 연결이 변경될 수 있습니다.")
            page.action(engine+"-"+op+"-"+ident,button,
                        f"{engine} · {row['Names']} ({ident[:12]}) {button}\n{row['Image']}\n{effect}",
                        lambda cmd=op,cid=ident:docker(sock,cmd,cid).strip()[:12]+" 처리 완료",
                        [str(sock),sock.stat().st_ino,state,row["Image"]])
    if managed:
        page.row(engine+" · Kubernetes",f"관리 컨테이너 {managed}개 · Kubernetes 탭에서 워크로드를 확인하세요.")


def containers(page):
    if page.section == "kube":
        ct.kubernetes(page)
        return
    if page.section == "docker":
        for ident in policy().get("containers",[]):
            app_control(page,ident)
    elif not page.folder:
        page.row("프로젝트 선택","위에서 프로젝트 폴더를 먼저 선택하세요.")
        return
    else:
        files = [name for name in ct.FILES if (page.folder/name).is_file()]
        page.row("프로젝트 파일"," · ".join(files) or "편집기에서 파일을 새로 만들 수 있습니다.")
    engines = 0
    for engine,rel in [("OrbStack",".orbstack/run/docker.sock"),("Docker",".docker/run/docker.sock")]:
        sock = w.HOME/rel
        if not sock.is_socket():
            if page.section=="docker":
                page.row(engine+" 엔진","로컬 소켓 미감지")
            continue
        try:
            engines += 1
            if page.section == "files":
                page.row(engine+" 엔진","로컬 소켓 감지")
                ct.project_actions(page,sock,engine)
                continue
            count = len(page.rows)
            container_rows(page,sock,engine)
            if len(page.rows)==count:
                page.row(engine,"컨테이너 없음")
        except (OSError,ValueError,subprocess.TimeoutExpired) as e:
            page.row(engine,str(e))

    if not engines and page.section=="files":
        page.row("엔진 꺼짐","파일 편집은 가능합니다. 빌드와 서비스 관리에는 로컬 엔진을 시작하세요.")

PAGES["containers"] = containers


GROUPS = portfolio.GROUPS


def scaffold(name,lang):
    require(re.fullmatch("[a-z][a-z0-9-]{0,49}",name),"이름은 영문 소문자로 시작하고 소문자·숫자·하이픈을 사용하세요.")
    defaults = {t["name"]:t["version"] for t in runtime.catalog().values() if t["default"]}
    files = {"README.md":"# "+name+"\n",".gitignore":".DS_Store\n.env\n.env.*\n*.pem\n*.key\n.mise.local.toml\nmise.local.toml\nnode_modules/\ntarget/\n.gradle/\nbuild/\n.venv/\n__pycache__/\n"}
    tools = {"java":["java","maven"],"node":["node","pnpm"],"python":["python"]}[lang]
    files["mise.toml"] = "[tools]\n"+"".join(f'{key} = "{defaults[key]}"\n' for key in tools)
    if lang=="java":
        major = re.search(r"\d+",defaults["java"])[0]
        files["pom.xml"] = f"""<project xmlns="http://maven.apache.org/POM/4.0.0">
  <modelVersion>4.0.0</modelVersion>
  <groupId>local.maru</groupId><artifactId>{name}</artifactId><version>0.1.0</version>
  <properties><maven.compiler.release>{major}</maven.compiler.release>
    <project.build.sourceEncoding>UTF-8</project.build.sourceEncoding></properties>
</project>
"""
        files["src/main/java/App.java"] = 'public class App { public static void main(String[] args) { System.out.println("MARU"); } }\n'
    elif lang=="node":
        files["package.json"] = json.dumps(dict(name=name,private=True,version="0.1.0",
            packageManager="pnpm@"+defaults["pnpm"],scripts={"start":"node index.js"}),indent=2)+"\n"
        files["index.js"] = 'console.log("MARU")\n'
    else:
        files["pyproject.toml"] = f'[project]\nname = "{name}"\nversion = "0.1.0"\n'
        files["main.py"] = 'print("MARU")\n'
    return files


def create_project(path,files):
    require(path.resolve()==path and not path.is_symlink(),"심볼릭 링크 경로 보호")
    path.mkdir(parents=True,exist_ok=False)
    try:
        with tempfile.TemporaryDirectory(dir=path.parent) as tmp:
            temp = Path(tmp)
            for name,content in files.items():
                runtime.write(temp/name,content)
            env = {k:v for k,v in os.environ.items() if not k.startswith("GIT_")}
            w.run("/usr/bin/git","init","--quiet","--template=","-b","main",temp,env=env)
            temp.rename(path)
    except Exception:
        if path.is_dir() and not any(path.iterdir()):
            path.rmdir()
        raise
    return str(path)+" 생성 완료"


def projects(page):
    if page.folder:
        folder = page.folder
        head = runtime.read(folder/".git/HEAD").strip().replace("ref: refs/heads/","")[:90]
        page.row(folder.name,"Git · "+(head or "일반 저장소 HEAD 미확인"))
        for line in runtime.inspect(folder,runtime.current()):
            page.row("프로젝트 선언",line)
    root = portfolio.project_root()
    for group in policy()["projects"]:
        require(group in GROUPS,"작업 영역 확인 필요")
        base = root/group
        require(base.resolve()==base,"작업 영역 심볼릭 링크 보호")
        count = sum(1 for d in base.iterdir() if not d.is_symlink() and (d/".git").exists()) if base.is_dir() else 0
        page.row(GROUPS[group],f"{base} · Git 저장소 {count}개")
        for lang,title in [("java","Java · Maven"),("node","Node · pnpm"),("python","Python")]:
            def prepare(target=base,language=lang):
                files = scaffold(page.name,language)
                path = target/page.name

                return path,files
            key = group+"-"+lang
            if not page.name:
                page.action(key,title,"이름 입력 필요",lambda:None)
            else:
                path,files = prepare()
                if path.exists() or path.is_symlink():
                    continue
                page.action(key,title,f"{path}\nGit main · 원격 연결 없음\n"+files["mise.toml"],
                            lambda p=path,f=files:create_project(p,f),files)

PAGES["projects"] = projects


GHOST = Path("/Applications/Ghostty.app")


def launch(folder,tool,permission=None):
    cmd = ["/usr/bin/open","-na",GHOST,"--args","--working-directory="+str(folder)]
    if tool:
        path = shutil.which(tool)
        require(path,"실행 파일이 없습니다.")
        if tool=="herdr":
            return w.launch_terminal(tool,"ghostty",folder,path)
        cmd += ["-e","/usr/bin/env","-C",folder,"PATH="+os.environ["PATH"],path]
        if tool=="omp":
            cmd += permissions.arguments(tool,permission or permissions.effective(folder))
    w.run(*cmd)
    return "Ghostty 실행 요청 완료"


def development(page):
    folder = page.folder
    try:
        active = runtime.current()
    except (ValueError,OSError):
        active = {}
    project = portfolio.describe((folder.parent.name,folder),active)
    summary = [project["branch"], " · ".join(project["stack"]) or "기술 스택 미확인"]
    summary.extend(project["notes"] or ["런타임 선언 없음"])
    summary.extend(f"TCP {port} · {listen(port)}" for port in PORTS.values())
    page.row("개발 시작 전 확인","\n".join(summary))
    if not GHOST.is_dir() or not shutil.which("herdr"):
        page.row("준비 필요","Ghostty와 Herdr 설치를 확인하세요.")
        return

    def start(omp,mode):
        launch(folder,"herdr")
        if omp:
            launch(folder,"omp",mode)
        return "Herdr 작업 공간 준비 완료" + (" · 별도 Ghostty 창에서 OMP 실행 요청" if omp else "")

    for omp in (False,True):
        if omp and not shutil.which("omp"):
            continue
        title = "개발 시작" + (" + OMP" if omp else "")
        tools = ["herdr","omp"] if omp else ["herdr"]
        snapshot = [project,folder.stat().st_ino,[shutil.which(tool) for tool in tools]]
        message = f"{folder}\n" + "\n".join(summary) + "\n신뢰하는 프로젝트에서만 Ghostty와 " + " · ".join(tools) + " 실행을 승인하세요. 서비스는 자동 시작하지 않습니다."
        mode = permissions.effective(folder) if omp else None
        if mode:
            message += "\n세션 권한 · "+permissions.LABELS[mode]
        page.action("develop-omp" if omp else "develop",title,message,lambda enabled=omp,m=mode:start(enabled,m),snapshot)


def terminal(page):
    folder = page.folder or w.HOME
    page.row("작업 폴더",str(folder))
    if page.folder:
        development(page)
    if GHOST.is_dir():
        for tool in ("","herdr","omp"):
            if page.folder and tool=="herdr":
                continue
            if not tool or shutil.which(tool):
                label = tool.upper() if tool else "Ghostty"
                mode = permissions.effective(folder) if tool=="omp" else None
                page.action("open-"+(tool or "ghostty"),label,f"{folder}\n{label} 실행 · 신뢰하는 폴더인지 확인하세요.",
                            lambda value=tool,m=mode:launch(folder,value,m),mode)
    for tool in ("herdr","omp","starship"):
        page.row(tool,shutil.which(tool) or "개발 도구에서 설치하세요.")
    code_graph.panel(page)

PAGES["terminal"] = terminal


def ssh_review(base):
    config = base/"config"
    if base.is_symlink() or config.is_symlink():
        return "연결된 경로 · 자동 점검 제외"
    if not config.is_file():
        return "사용자 config 없음 · 시스템 기본 설정 확인 필요"
    if config.stat().st_size>262144:
        return "설정 파일이 커서 수동 검토 필요"
    data = runtime.read(config)
    flags = []
    if config.stat().st_mode & 0o022 or base.stat().st_mode & 0o022:
        flags.append("그룹 또는 기타 사용자 쓰기 권한")
    for key,pattern in (("호스트 키 확인 완화",r"StrictHostKeyChecking\s+(no|off|false)"),
                        ("에이전트 전달",r"ForwardAgent\s+yes"),
                        ("추가 설정 파일",r"Include\s+"),
                        ("프록시 지정",r"Proxy(Command|Jump)\s+")):
        if re.search(r"(?im)^\s*"+pattern,data.replace("="," ")):
            flags.append(key)
    count = len(re.findall(r"(?im)^\s*Host\s+",data))
    return f"Host 선언 {count}개 · " + (" / ".join(flags) or "점검 대상 설정 미감지")


def access(page):
    page.row("OpenSSH",ssh_review(w.HOME/".ssh"))
    page.row("SSH 에이전트","소켓 경로 설정됨" if os.environ.get("SSH_AUTH_SOCK") else "소켓 경로 미설정")
    if getattr(page,"compact",False):
        return
    key,opts = network.read_profile()
    page.row("진단 범위",network.LABELS[key]+" · "+("GitHub 연결 확인 가능" if opts["github"] else "GitHub 연결 확인 제한"))
    if opts["github"]:
        page.action("github","인증 확인","github.com으로 GitHub CLI 및 SSH 인증을 시도합니다. 사용자 SSH 설정이 사용됩니다.",
                    network.github,key)
    history, notice = network.read_history(key, 5)
    if notice:
        page.row("진단 기록",notice)
    if history:
        latest = history[0]
        page.row("최근 네트워크 기록",latest["date"])
        for label in [*network.APPS,"DNS 유형"]:
            page.row(label,latest["values"].get(label,"확인 불가"))
        for item in history:
            changes = [line for line in item["changes"] if line.split(" · ")[0] in (*network.APPS,"DNS 유형","IPv4","IPv6")]
            if changes:
                page.row(item["date"],"\n".join(changes))
    elif not notice:
        page.row("진단 기록","네트워크에서 새로 점검하세요.")

PAGES["access"] = access


import ax_fleet
PAGES['fleet'] = ax_fleet.panel


import ax_agents
PAGES['agents'] = ax_agents.panel


import ax_delivery
PAGES['delivery'] = ax_delivery.panel


import ax_security
PACKAGES["security"] = ax_security.TOOLS
PAGES['security'] = ax_security.panel


import ax_knowledge
PAGES['knowledge'] = ax_knowledge.panel


import ax_control
PAGES['control'] = ax_control.panel

import token_tools
PAGES['tokens'] = token_tools.panel


def main(args):
    if len(args)==2 and args[0]=="container-file":
        data = json.loads(sys.stdin.buffer.read(1024*1024))
        require(isinstance(data,dict),"편집 요청 확인 필요")
        return ct.editor(args[1],data)
    if args[:1]==["root"]:
        return portfolio.location(args[1:])
    if args==["inventory"]:
        return portfolio.inventory(policy()["projects"])
    parser = argparse.ArgumentParser()
    parser.add_argument("page",choices=PAGES)
    parser.add_argument("verb",choices=["status","plan","apply"],nargs="?",default="status")
    parser.add_argument("params",nargs="*")
    parser.add_argument("--section",choices=("docker","files","kube"),default="docker")
    parser.add_argument("--tab",choices=("tools","agents","index","stats","servers","lab","solve","repair","history"),default="tools")
    parser.add_argument("--catalog",action="store_true")
    parser.add_argument("--model-a",default="")
    parser.add_argument("--model-b",default="")
    parser.add_argument("--service",default="")
    parser.add_argument("--tag",default="")
    parser.add_argument("--namespace",default="default")
    parser.add_argument("--compact",action="store_true")
    parser.add_argument("--folder",type=Path)
    parser.add_argument("--name",default="")
    parser.add_argument("--stdin",action="store_true")
    a = parser.parse_args(args)
    if a.stdin:
        a.name = sys.stdin.buffer.read(8193).decode().strip()
        require(len(a.name.encode())<=8192,"입력 길이 확인 필요")
    require(len(a.params)=={"status":0,"plan":1,"apply":2}[a.verb],"인수 확인 필요")
    folder = a.folder.expanduser().resolve(strict=True) if a.folder else None
    require(not folder or (folder.is_dir() and folder!=w.HOME and folder.parent!=folder),"프로젝트 폴더 확인 필요")
    page = Page(a.page,folder,a.name if a.verb!="status" else "")
    page.section,page.service,page.tag,page.namespace = a.section,a.service,a.tag,a.namespace
    page.compact = a.compact
    page.tab = a.tab
    page.model_a,page.model_b = a.model_a,a.model_b
    page.request = a.params[0] if a.params else ""
    if a.page=="projects" and a.verb!="status":
        require(a.name,"새 프로젝트 이름을 입력하세요.")
    if a.catalog:
        require(a.page=="fleet" and a.verb=="status","모델 목록은 모델 관리에서만 조회할 수 있습니다.")
        import lab_inference
        models,error = lab_inference.collaboration_catalog()
        return dict(models=models,message=error)
    if a.verb=="status":
        PAGES[a.page](page)
        result = dict(rows=page.rows)
        if hasattr(page,"matrix"):
            result["matrix"] = page.matrix
        if hasattr(page,"models"):
            result["models"] = page.models
        return result
    w.STATE.mkdir(parents=True,exist_ok=True)
    ROOT.mkdir(parents=True,exist_ok=True)
    if a.verb=="plan":
        PAGES[a.page](page)
        return page.execute(*a.params)
    if a.page=="tokens" and a.tab in ("lab","solve","repair"):
        import lab
        with lab.session_lock():
            PAGES[a.page](page)
            return page.execute(*a.params)
    with w.package_change():
        PAGES[a.page](page)
        return page.execute(*a.params)


if __name__=="__main__":
    try:
        print(json.dumps(main(sys.argv[1:]),ensure_ascii=False))
    except (ValueError,OSError,TypeError,KeyError,IndexError,subprocess.TimeoutExpired) as error:
        sys.exit(str(error))
