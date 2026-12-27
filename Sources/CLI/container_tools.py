"""Explicit project editor and local developer engine actions."""
import difflib
import json
import os
from pathlib import Path
import re
import subprocess
import tempfile
import uuid

import ops
import workbench as w
from workbench import require

COMPOSE = ("compose.yaml","compose.yml","docker-compose.yaml","docker-compose.yml")
MANIFESTS = ("deployment.yaml","deployment.yml","k8s.yaml","k8s.yml","kubernetes.yaml","kubernetes.yml")
FILES = ("Dockerfile",) + COMPOSE + MANIFESTS
LIMIT = 128 * 1024


def source(path):
    require(path.name in FILES and not path.is_symlink(),"표준 파일명을 선택하세요. 링크는 사용할 수 없습니다.")
    if not path.exists():
        return None
    require(path.is_file() and path.stat().st_size <= LIMIT,"128 KiB 이하의 일반 파일만 편집할 수 있습니다.")
    return path.read_bytes().decode("utf-8")


def template(name, data):
    app = data.get("app","web")
    image = data.get("image","nginx:alpine")
    require(re.fullmatch("[a-z][a-z0-9-]{0,47}",app) and not app.endswith("-"),"서비스 이름은 영문 소문자로 시작하고 하이픈으로 끝나지 않아야 합니다.")
    require(re.fullmatch("[a-zA-Z0-9][a-zA-Z0-9_./:@-]{0,200}",image),"이미지 이름과 태그를 확인하세요.")
    port = int(data.get("port",80))
    host = int(data.get("host",8080))
    replicas = int(data.get("replicas",1))
    require(1 <= port <= 65535 and 1 <= host <= 65535 and 1 <= replicas <= 20,"포트는 1~65535, 복제본은 1~20 사이로 입력하세요.")
    if name == "Dockerfile":
        return f"FROM {image}\nWORKDIR /app\nEXPOSE {port}\n"
    if name in COMPOSE:
        return f"""services:
  {app}:
    image: "{image}"
    ports:
      - "127.0.0.1:{host}:{port}"
    restart: unless-stopped
"""
    return f"""apiVersion: apps/v1
kind: Deployment
metadata:
  name: {app}
spec:
  replicas: {replicas}
  selector:
    matchLabels:
      app: {app}
  template:
    metadata:
      labels:
        app: {app}
    spec:
      containers:
        - name: {app}
          image: "{image}"
          ports:
            - containerPort: {port}
          resources:
            requests:
              cpu: 100m
              memory: 64Mi
            limits:
              cpu: 500m
              memory: 256Mi
"""


def validate(name, text):
    require(isinstance(text,str) and text.strip() and "\0" not in text and len(text.encode()) <= LIMIT,
            "파일은 비어 있지 않은 UTF-8 텍스트로 128 KiB 이하여야 합니다.")
    if name == "Dockerfile":
        require(re.search(r"(?im)^[ \t]*FROM[ \t]+[^\s#]+",text),"기본 검사 실패 · FROM 이미지가 필요합니다.")
        return "FROM 확인 · 빌드 전 전체 문법과 명령을 검토하세요."
    # Psych's parser builds nodes only. No YAML object deserialization or variable interpolation.
    check = """
begin
  docs = Psych.parse_stream(STDIN.read).children
  exit 2 if docs.empty?
  docs.each do |doc|
    exit 2 unless doc.root.is_a?(Psych::Nodes::Mapping)
    keys = doc.root.children.each_slice(2).map { |k,v| k.value }
    exit 2 unless (ARGV - keys).empty?
  end
rescue Psych::SyntaxError => err
  puts err.line
  exit 3
end
"""
    keys = ["services"] if name in COMPOSE else ["apiVersion","kind","metadata"]
    result = subprocess.run(["/usr/bin/ruby","--disable-gems","-rpsych","-e",check,*keys],
                            input=text,capture_output=True,text=True,timeout=6,
                            env={"PATH":"/usr/bin:/bin","LANG":"en_US.UTF-8"})
    if result.returncode == 3:
        raise ValueError("YAML 들여쓰기와 문법 확인 · "+result.stdout.strip()+"행")
    require(result.returncode == 0,"YAML 필수 항목 확인 · "+", ".join(keys))
    return "YAML 문법과 필수 항목 확인 완료"


def editor(verb, data):
    folder = Path(data["folder"])
    name = data["file"]
    require(folder.is_absolute() and folder.resolve()==folder and folder.is_dir() and folder not in (w.HOME,Path("/"))
            and name in FILES,"프로젝트와 파일 이름을 확인하세요.")
    path = folder/name
    project = folder.lstat()
    old = source(path)
    revision = ops.digest([str(path),project.st_dev,project.st_ino,getattr(project,"st_birthtime",None),old])
    if verb == "read":
        return dict(text=old if old is not None else template(name,{}),revision=revision,exists=old is not None)
    if verb == "template":
        return dict(text=template(name,data))
    changed = "프로젝트 폴더 또는 파일이 변경되었습니다. 다시 열어 주세요."
    require(verb in ("check","save") and data["revision"]==revision,changed)
    text = data["text"]
    message = validate(name,text)
    token = ops.digest([revision,text])
    if verb == "check":
        diff = "".join(difflib.unified_diff((old or "").splitlines(True),text.splitlines(True),
                                            fromfile=name,tofile=name,lineterm="\n"))
        return dict(message=message,diff=diff,token=token)
    require(text != old and data.get("token")==token,"변경 내용을 다시 확인하세요.")
    # Keep creation, replacement and cleanup in the approved directory even if it moves.
    directory = os.open(folder,os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        require(os.path.samestat(project,os.fstat(directory)),changed)
        temp = "."+uuid.uuid4().hex+".tmp"
        fd = os.open(temp,os.O_WRONLY | os.O_CREAT | os.O_EXCL,0o600,dir_fd=directory)
        try:
            with os.fdopen(fd,"wb") as tmp:
                tmp.write(text.encode())
                if old is not None:
                    os.fchmod(tmp.fileno(),os.stat(name,dir_fd=directory,follow_symlinks=False).st_mode & 0o777)
            require(source(path)==old and os.path.samestat(project,folder.lstat()),changed)
            message = name+" 저장 완료"
            if old is None:
                os.link(temp,name,src_dir_fd=directory,dst_dir_fd=directory)
            else:
                backup = ops.ROOT/"backups"/("containers-"+ops.stamp())/name
                backup.parent.mkdir(parents=True,mode=0o700)
                with backup.open("xb") as handle:
                    handle.write(old.encode())
                os.replace(temp,name,src_dir_fd=directory,dst_dir_fd=directory)
                message += " · 원본 백업 "+str(backup)
            return dict(message=message)
        finally:
            try:
                os.unlink(temp,dir_fd=directory)
            except FileNotFoundError:
                pass
    finally:
        os.close(directory)


def binary(tool):
    for base in (Path("/Applications/OrbStack.app/Contents/MacOS/xbin"),
                 Path("/Applications/Docker.app/Contents/Resources/cli-plugins"),
                 Path("/Applications/Docker.app/Contents/Resources/bin"),
                 w.BREW.parent, Path("/usr/local/bin"),w.BREW.parent.parent/"lib/docker/cli-plugins"):
        if (base/tool).is_file() and os.access(base/tool,os.X_OK):
            return base/tool
    raise ValueError(tool+" 실행 파일을 찾을 수 없습니다.")


def engine_env(sock,empty):
    require(sock in (w.HOME/".orbstack/run/docker.sock",w.HOME/".docker/run/docker.sock")
            and sock.resolve()==sock and sock.is_socket(),"로컬 Docker 소켓을 확인하세요.")
    return dict(PATH="/usr/bin:/bin:/usr/local/bin:/opt/homebrew/bin",HOME=empty,DOCKER_CONFIG=empty,
                DOCKER_HOST="unix://"+str(sock),COMPOSE_DISABLE_ENV_FILE="1")


def project_command(sock,path,operation,value):
    with tempfile.TemporaryDirectory() as empty:
        env = engine_env(sock,empty)
        if path.name == "Dockerfile":
            command = [binary("docker-buildx"),"build","--load","--file",str(path),"--tag",value,"."]
        else:
            command = [binary("docker-compose"),"--project-directory",str(path.parent),"-f",str(path)]
            commands = {"check":["config","--quiet"],"up":["up","-d","--no-build","--pull","never"],
                        "stop":["stop"],"restart":["restart"],"pull":["pull","--ignore-buildable"],"compose-build":["build"]}
            command.extend(commands[operation])
            if value and operation!="check":
                command.append(value)
        result = subprocess.run(command,env=env,cwd=path.parent,timeout=600 if operation in ("build","pull","compose-build") else 120,
                                stdin=subprocess.DEVNULL,stdout=subprocess.DEVNULL,stderr=subprocess.DEVNULL)
        require(result.returncode==0,{"check":"Compose 구성과 환경 변수 참조를 확인하세요.",
            "up":"로컬 이미지, 포트 충돌과 서비스 이름을 확인하세요.",
            "build":"이미지 빌드에 실패했습니다. Dockerfile, 기본 이미지와 빌드 경로를 확인하세요."}.get(operation,
                "Compose 서비스와 엔진 상태를 확인하세요."))
    return path.name+" · "+{"check":"구성 검증 완료","up":"시작 완료","stop":"중지 완료","restart":"재시작 완료","build":value+" 빌드 완료","compose-build":"서비스 빌드 완료","pull":"이미지 받기 완료"}[operation]


def project_actions(page,sock,engine):
    folder = page.folder
    for name in ("Dockerfile",)+COMPOSE:
        path = folder/name
        if not path.is_file() or path.is_symlink():
            continue
        try:
            text = source(path)
        except (OSError,ValueError):
            page.row(name,"파일 크기와 접근 권한을 확인하세요.")
            continue
        slug = re.sub("[^a-z0-9-]","-",folder.name.lower()).strip("-")[:48] or "app"
        if name == "Dockerfile":
            value = page.tag or "maru/"+slug+":dev"
            page.row(name,engine+" · "+value)
            if not re.fullmatch("[a-z0-9][a-z0-9._/-]{0,119}(:[A-Za-z0-9_][A-Za-z0-9_.-]{0,63})?",value):
                page.rows[-1]["detail"] = "이미지 태그를 확인하세요. 예시 maru/web:dev"
                continue
            options = [("build","이미지 빌드","프로젝트 폴더를 빌드 컨텍스트로 전송합니다. Dockerfile 명령이 실행되며 같은 태그가 교체될 수 있습니다. .dockerignore를 확인하세요.")]
        else:
            value = page.service
            page.row(name,engine+" · "+(value or "전체 서비스"))
            if value and not re.fullmatch("[a-zA-Z0-9][a-zA-Z0-9_.-]{0,127}",value):
                page.rows[-1]["detail"] = "서비스 이름을 확인하세요."
                continue
            options = [("check","구성 검증","Compose 구성과 참조 파일을 읽습니다."),
                       ("pull","이미지 받기","레지스트리에서 이미지를 받습니다. 직접 빌드하는 서비스는 제외합니다."),
                       ("compose-build","서비스 빌드","빌드 컨텍스트와 Dockerfile의 명령을 사용해 서비스 이미지를 만듭니다."),
                       ("up","시작·적용","로컬 이미지로 서비스와 의존성을 시작합니다. 설정에 따라 컨테이너를 다시 만들거나 호스트 폴더와 포트를 연결할 수 있습니다."),
                       ("stop","중지","서비스를 중지하고 컨테이너와 볼륨을 유지합니다."),
                       ("restart","재시작","기존 컨테이너를 재시작합니다. 변경된 설정은 시작·적용으로 반영하세요.")]
        for op,label,effect in options:
            page.action(f"project-{engine}-{name}-{op}",label,
                        f"{engine} · {label} · {value or '전체 서비스'}\n{path}\n{effect}\n신뢰하는 프로젝트에서만 진행하세요.",
                        lambda p=path,k=op,v=value:project_command(sock,p,k,v),
                        [text,sock.stat().st_ino])


def kubectl(*args,text=None):
    config = w.HOME/".kube/config"
    require(config.is_file() and not config.is_symlink(),"기본 kubeconfig 파일을 확인하세요.")
    proc = subprocess.run([binary("kubectl"),"--kubeconfig",str(config),"--request-timeout=10s",*args],
                          capture_output=True,text=True,input=text or "",timeout=35,cwd="/",
                          env={"HOME":str(w.HOME),"PATH":"/usr/bin:/bin"})
    require(proc.returncode==0,"kubectl 요청 실패 · 로컬 클러스터, 네임스페이스, 리소스 설정을 확인하세요.")
    return proc.stdout


def local_context(data):
    context = data.get("current-context")
    require(context in ("orbstack","docker-desktop"),"OrbStack 또는 Docker Desktop의 로컬 컨텍스트를 선택하세요.")
    def find(kind,name):
        return next((entry[kind] for entry in data.get(kind+"s") or [] if entry["name"]==name),{})
    selected = find("context",context)
    cluster = find("cluster",selected.get("cluster"))
    user = find("user",selected.get("user"))
    server = cluster.get("server","")
    require(re.fullmatch(r"https://(?:127\.0\.0\.1|localhost|\[::1\])(?::[0-9]{1,5})?/?",server)
            and not cluster.get("proxy-url") and not cluster.get("insecure-skip-tls-verify")
            and user and not any(k in user for k in ("exec","auth-provider","tokenFile")),
            "TLS가 적용된 로컬 루프백 클러스터와 내장 인증 정보만 지원합니다.")
    return context,server


def kubernetes(page):
    namespace = page.namespace
    require(re.fullmatch("[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?",namespace),"네임스페이스 이름을 확인하세요.")
    context,server = local_context(json.loads(kubectl("config","view","-o","json")))
    prefix = ("--context",context,"--server",server,"--namespace",namespace)
    label = f"{context} · {namespace}"
    protected = namespace.startswith("kube-")
    page.row(label,server+(" · 시스템 영역 읽기 전용" if protected else " · 로컬 클러스터"))
    items = json.loads(kubectl(*prefix,"get","deployments,pods","-o","json"))["items"]
    if page.folder and not protected:
        for name in MANIFESTS:
            path = page.folder/name
            if path.is_symlink() or not path.is_file():
                continue
            content = source(path)
            def deploy(dry,body=content):
                # Restrict apply to workload/service manifests before sending a server dry run.
                names = kubectl(*prefix,"create","--dry-run=client","--validate=false","-f","-","-o","name",text=body).splitlines()
                require(names and all(re.fullmatch(r"(deployment\.apps|service)/[a-z0-9.-]+",n) for n in names),
                        "Deployment와 Service만 적용할 수 있습니다.")
                args = ("--dry-run=server",) if dry else ()
                result = kubectl(*prefix,"apply",*args,"-f","-","-o","name",text=body)
                return ("서버 검증 완료 · " if dry else "적용 요청 완료 · ")+", ".join(result.splitlines())
            page.row(name,label+" · Deployment / Service")
            for dry,verb in ((True,"서버 검증"),(False,"적용")):
                key = ("validate-" if dry else "apply-")+name
                extra = ""
                if not dry and getattr(page,"request","")==key:
                    extra = "\n"+deploy(True)
                page.action(key,verb,f"{label} · {verb}\n{server}\n{path}"+extra+
                            ("\n서버에 제출하되 저장하지 않습니다." if dry else "\n워크로드와 서비스가 변경됩니다. 신뢰하는 파일만 적용하세요."),
                            lambda fn=deploy,mode=dry:fn(mode),[content,prefix])
    if not items:
        page.row("워크로드 없음","이 네임스페이스에 Deployment와 Pod가 없습니다.")
    for item in items:
        meta,status = item["metadata"],item.get("status",{})
        name = meta["name"]
        if item["kind"]=="Pod":
            ready = sum(bool(c.get("ready")) for c in status.get("containerStatuses",[]))
            page.row(name,f"Pod · {status.get('phase','—')} · 준비 {ready}/{len(item['spec']['containers'])}")
            continue
        if item["kind"]!="Deployment":
            continue
        replicas = item["spec"].get("replicas",1)
        version = meta["resourceVersion"]
        page.row(name,f"Deployment · 준비 {status.get('readyReplicas',0)} / {replicas}")
        if protected:
            continue
        resource = "deployment/"+name
        for delta in (1,-1,0):
            target = replicas+delta
            if delta and not 0<=target<=20:
                continue
            if delta:
                verb = f"복제본 {target}개로"
                args = ("scale",resource,"--replicas="+str(target),"--current-replicas="+str(replicas),"--resource-version="+version)
            else:
                verb = "롤링 재시작"
                args = ("rollout","restart",resource)
            def change(command=args):
                kubectl(*prefix,*command)
                return "Deployment 변경 요청 완료"
            page.action(f"deploy-{name}-{delta}",verb,
                        f"{label} · {resource}\n{server}\n현재 {replicas}개 → {verb}"+
                        (" · 서비스가 중단됩니다." if target==0 else ""),change,[prefix,meta["uid"],version])
