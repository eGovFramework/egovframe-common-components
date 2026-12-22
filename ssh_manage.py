"""SSH identity lifecycle. No shell evaluation of UI input or password collection."""
import datetime
import json
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
sys.dont_write_bytecode=True
sys.path.insert(0,str(Path(__file__).resolve().parent))
import workbench as w
from workbench import require
import runtime
import ops

SSH=Path.home()/".ssh"
STATE=ops.ROOT/"access"
os.umask(0o077)


def run(*args,data=None,timeout=15):
    return subprocess.run(args,input=data if data is not None else "",capture_output=True,
                          text=True,errors="replace",timeout=timeout,
                          env=dict(os.environ,GH_PROMPT_DISABLED="1",LC_ALL="C"))


def filename(name):
    require(re.fullmatch(r"[A-Za-z0-9][A-Za-z0-9_.-]{0,70}",name) and
            name not in ("config","config.local","authorized_keys","known_hosts","environment","rc") and
            not name.endswith(".pub") and not SSH.is_symlink(),"SSH 키 파일 이름을 확인하세요.")
    return SSH/name


def fingerprint(text):
    fields=text.split()
    require(len(fields)>=2 and len(text)<16384 and len(text.strip().splitlines())==1 and
            re.fullmatch(r"(?:ssh-ed25519|ssh-rsa|ecdsa-sha2-nistp\d+|sk-[a-z0-9-]+@openssh.com)",fields[0]),
            "지원하지 않는 공개키입니다.")
    payload=" ".join(fields[:2])
    p=run("/usr/bin/ssh-keygen","-lf","-","-E","sha256",data=payload+"\n")
    require(p.returncode==0 and len(p.stdout.split())>=2,"공개키 형식 확인 필요")
    return p.stdout.split()[1],payload


def public(name):
    filename(name)
    return fingerprint(runtime.read(SSH/(name+".pub")))


def agent():
    p=run("/usr/bin/ssh-add","-l","-E","sha256")
    return {line.split()[1] for line in p.stdout.splitlines() if len(line.split())>1} if not p.returncode else set()


def local():
    loaded=agent()
    rows=[]
    for f in sorted(SSH.glob("*.pub")):
        try:
            name=f.stem
            fp,_=public(name)
            path=filename(name)
            pair=path.is_file() and not path.is_symlink() and (path.stat().st_mode & 0o077)==0
            rows.append(dict(name=name,fp=fp,pair=pair,loaded=fp in loaded))
        except (ValueError,OSError):
            continue
    return rows


def identity(req):
    name=req["name"]
    fp,key=public(name)
    require(fp==req["fp"],"지문이 변경되었습니다. 새로고침하세요.")
    path=filename(name)
    require(path.is_file() and not path.is_symlink() and not path.stat().st_mode & 0o077,
            "로컬 개인키 경로 또는 권한을 확인하세요.")
    return path,key


def create(name):
    path=filename(name)
    require(name.startswith("maru_"),"새 키 이름은 maru_로 시작하세요.")
    require(not any(os.path.lexists(p) for p in (path,str(path)+".pub")),"기존 파일은 덮어쓰지 않습니다.")
    require(sys.stdin.isatty(),"Mac 터미널에서 실행하세요.")
    SSH.mkdir(mode=0o700,exist_ok=True)
    print("새 키의 암호를 설정하세요. 암호를 비워 두지 마세요.")
    with tempfile.TemporaryDirectory(dir=SSH) as tmp:
        out=Path(tmp)/"key"
        subprocess.run(["/usr/bin/ssh-keygen","-t","ed25519","-f",out,"-C","MARU-"+name],check=True)
        import base64
        header=base64.b64decode(b"".join(out.read_bytes().splitlines()[1:-1]))
        require(header.startswith(b"openssh-key-v1\0") and not header[15:].startswith(b"\0\0\0\4none"),
                "암호가 없는 키는 저장하지 않습니다.")
        os.link(out,path)
        try:
            os.link(str(out)+".pub",str(path)+".pub")
        except Exception:
            path.unlink()
            raise
    print("공개키 지문",public(name)[0])


def audit(action,fp,outcome,target):
    STATE.mkdir(parents=True,exist_ok=True)
    log=STATE/"events.jsonl"
    require(not log.is_symlink(),"기록 파일 확인 필요")
    with log.open("a") as f:
        print(json.dumps([datetime.datetime.now().isoformat(timespec="seconds"),action,fp,outcome,target]),file=f)


def purge():
    root=SSH/"maru-retired"
    require(not root.is_symlink() and not SSH.is_symlink(),"보관 경로를 확인하세요.")
    keys=[p for p in root.glob("*/*.pub") if not p.is_symlink() and not p.parent.is_symlink()]
    require(keys,"보관한 키가 없습니다.")
    for n,path in enumerate(keys,1):
        print(n,path.stem,fingerprint(runtime.read(path))[0])
    index=int(input("영구 삭제할 번호 (취소 0) > "))
    require(1<=index<=len(keys),"취소")
    pub=keys[index-1]
    private=pub.with_suffix("")
    fp=fingerprint(runtime.read(pub))[0]
    require(private.is_file() and not private.is_symlink() and fp not in agent(),"키 파일과 에이전트를 확인하세요.")
    print("이 Mac의 보관본만 삭제됩니다. 원격 키 회수와 대체 접속 확인을 먼저 마치세요.")
    require(input("삭제할 SHA256 지문 전체 입력 > ").strip()==fp,"삭제 취소")
    private.unlink()
    pub.unlink()
    audit("purge",fp,"ok","local")


def terminal():
    print("1  새 Ed25519 키 생성 및 키체인 연결\n2  기존 키를 키체인과 에이전트에 추가\n3  서버 호스트 지문 확인\n4  보관한 로컬 키 영구 삭제")
    action=input("번호 > ").strip()
    if action=="4":
        return purge()
    if action=="3":
        return trust()
    require(action in ("1","2"),"작업 취소")
    print("기존 키",", ".join(x["name"] for x in local()))
    name=input("~/.ssh/ 아래 키 이름 (예: maru_brain) > ").strip()
    if action=="1":
        create(name)
        audit("create",public(name)[0],"ok","local")
    fp=public(name)[0]
    path,_=identity(dict(name=name,fp=fp))
    subprocess.run(["/usr/bin/ssh-add","--apple-use-keychain",path],check=True)
    require(fp in agent(),"에이전트의 키 지문을 확인하세요.")
    audit("load",fp,"ok","local")
    print("키 연결 완료 · MARU에서 새로고침하세요.")


def gh(route,method="GET",body=None):
    args=["/opt/homebrew/bin/gh","api","--hostname","github.com","--method",method,route]
    if body is not None:
        args+=["--input","-"]
    result=run(*args,data=json.dumps(body) if body else None)
    require(result.returncode==0,"GitHub API 오류 · gh 로그인, SSH 키 관리 권한과 연결을 확인하세요.")
    return json.loads(result.stdout) if result.stdout.strip() else None


def github():
    account=gh("user")["login"]
    require(account=="leejongyoung","계정 불일치 · 기존 MARU 계정 설정을 확인하세요.")
    keys=[]
    for i in range(1,12):
        page=gh(f"user/keys?per_page=100&page={i}")
        for entry in page:
            keys.append(dict(id=int(entry["id"]),fp=fingerprint(entry["key"])[0]))
        if len(page)<100:
            break
    return account,keys


def ssh_options(path):
    return ["/usr/bin/ssh","-F","/dev/null","-oBatchMode=yes","-oStrictHostKeyChecking=yes",
            "-oIdentitiesOnly=yes","-oForwardAgent=no","-oUpdateHostKeys=no","-oConnectTimeout=6",
            "-oPreferredAuthentications=publickey","-oUseKeychain=yes","-i",str(path)]


def github_test(path,account):
    result=run(*ssh_options(path),"-T","git@github.com")
    require(result.returncode==1 and ("Hi "+account+"! You've successfully authenticated") in result.stderr,
            "선택한 키로 GitHub 계정을 확인하지 못했습니다. 키체인과 github.com 호스트 지문을 확인하세요.")


def github_op(action,req,apply):
    path,key=identity(req)
    account,keys=github()
    require(account==req["account"],"GitHub 계정 변경 감지")
    fp=req["fp"]
    ids={row["fp"]:row["id"] for row in keys}
    if action=="gh-test":
        require(fp in ids,"이 계정에 등록되지 않은 키입니다.")
        github_test(path,account)
        return "GitHub SSH 인증 일치 · "+account
    if action=="gh-add":
        require(fp not in ids,"이미 등록된 공개키입니다.")
        if apply:
            gh("user/keys","POST",dict(title="MARU "+path.name,key=key))
            require(fp in [k["fp"] for k in github()[1]],"등록 결과를 다시 확인하세요.")
            return "등록 완료 · 새 키로 인증을 시험하세요."
        return f"GitHub {account}에 공개키 등록\n{fp}"
    target=req["target"]
    require(action=="gh-revoke" and target in ids and fp in ids and target!=fp,
            "회수할 키와 다른 등록 키를 선택하세요. 마지막 키 회수는 차단됩니다.")
    if apply:
        current=runtime.read(SSH/"maru.d/github.conf")
        require(not current or "IdentityFile ~/.ssh/"+path.name in current,"GitHub 기본 키를 먼저 대체 키로 바꾸세요.")
        github_test(path,account)
        gh("user/keys/"+str(ids[target]),"DELETE")
        require(target not in [k["fp"] for k in github()[1]],"회수 결과를 다시 확인하세요.")
        return "GitHub 인증용 공개키 회수 완료 · 로컬 파일은 유지됩니다."
    return f"GitHub {account}의 인증 키 #{ids[target]} 회수\n{target}\n대체 키 인증 후 모든 기기에서 해당 키의 GitHub SSH 접근이 종료됩니다."


def peers():
    import local_ai
    local_ai.allowed("http://127.0.0.1:8080/v1")
    cmd=next((p for p in ("/usr/local/bin/tailscale","/opt/homebrew/bin/tailscale") if Path(p).is_file()),None)
    require(cmd,"Tailscale CLI가 필요합니다.")
    result=run(cmd,"status","--json")
    require(not result.returncode,"Tailscale 연결을 확인하세요.")
    data=json.loads(result.stdout)
    require(data["BackendState"]=="Running","Tailscale 연결을 확인하세요.")
    return [dict(host=p["HostName"],ip=addr,node=p["ID"],online=p.get("Online") is True)
            for p in data["Peer"].values() for addr in p["TailscaleIPs"]
            if re.fullmatch(r"100\.\d+\.\d+\.\d+",addr)]


def wifi_network():
    import ipaddress
    import local_ai
    local_ai.allowed("http://127.0.0.1:8080/v1")
    ports=run("/usr/sbin/networksetup","-listallhardwareports").stdout
    match=re.search(r"Hardware Port: (?:Wi-Fi|AirPort)\s+Device: (en[0-9]+)",ports)
    require(match,"Wi-Fi 인터페이스가 없습니다.")
    interface=match[1]
    status=run("/sbin/ifconfig",interface).stdout
    link=re.search(r"\binet ([0-9.]+) netmask (0x[0-9a-fA-F]+)",status)
    require(link and "status: active" in status,"연결된 Wi-Fi의 IPv4 주소를 확인하세요.")
    network=ipaddress.ip_interface(link[1]+"/"+str(ipaddress.IPv4Address(int(link[2],16))))
    return interface,network


def browse(interface,*args):
    # dns-sd is a continuous browser. Read only a short, interface-scoped snapshot.
    try:
        result=subprocess.run(["/usr/bin/dns-sd","-i",interface,*args],capture_output=True,
                              timeout=1.8 if args[0]=="-Z" else 1.1)
        raw=result.stdout
    except subprocess.TimeoutExpired as partial:
        raw=partial.stdout or b""
    require(len(raw)<1048576,"Bonjour 응답이 너무 큽니다.")
    return raw.decode(errors="replace")


def wifi():
    import ipaddress
    from concurrent.futures import ThreadPoolExecutor
    interface,local=wifi_network()
    zone=browse(interface,"-Z","_ssh._tcp","local.")
    services=set()
    for line in zone.splitlines():
        fields=line.split()
        if len(fields)<6 or not fields[0].endswith("._ssh._tcp") or fields[1]!="SRV":
            continue
        host=fields[5].lower()
        if not re.fullmatch(r"[a-z0-9][a-z0-9-]{0,62}\.local\.",host):
            continue
        if re.fullmatch("[0-9]{1,5}",fields[4]) and 1<=int(fields[4])<=65535:
            services.add((host,int(fields[4])))
    require(len(services)<=48,"Bonjour 기기 수가 많습니다. 개인 Wi-Fi에서 확인하세요.")

    def resolve(item):
        host,port=item
        found=set()
        for line in browse(interface,"-G","v4",host).splitlines():
            parts=line.split()
            if len(parts)<7 or parts[4].lower()!=host:
                continue
            try:
                ip=ipaddress.IPv4Address(parts[5])
            except ValueError:
                continue
            if ip not in local.network or ip in (local.ip,local.network.network_address,local.network.broadcast_address):
                continue
            if parts[1]=="Add":
                found.add(ip)
            elif parts[1]=="Rmv":
                found.discard(ip)
        return [dict(host=host[:-7],ip=str(ip),node=f"wifi:{host}:{port}:{ip}",port=port,online=True)
                for ip in sorted(found)]

    with ThreadPoolExecutor(max_workers=8) as pool:
        return [row for group in pool.map(resolve,sorted(services)) for row in group]


def discover():
    rows=[]
    notices=[]
    for label,read in (("Tailscale",peers),("Wi-Fi",wifi)):
        try:
            results=read()
            rows.extend(results)
            notices.append(label+" "+str(len(results))+"대")
        except (OSError,ValueError,KeyError,subprocess.TimeoutExpired) as error:
            notices.append(label+" · "+str(error))
    return dict(peers=rows,message="  ·  ".join(notices))


def destination(req):
    wireless=req["node"].startswith("wifi:")
    row=next((p for p in (wifi() if wireless else peers()) if p["node"]==req["node"] and p["ip"]==req["ip"] and p["online"]),None)
    require(row,"기기 주소 또는 온라인 상태 변경 · 다시 선택하세요.")
    require(re.fullmatch("[A-Za-z_][A-Za-z0-9_.-]{0,31}",req["user"]) and 1<=int(req["port"])<=65535,
            "원격 사용자 이름과 SSH 포트를 확인하세요.")
    require(not wireless or row["port"]==int(req["port"]),"Wi-Fi 서비스 포트가 변경되었습니다. 다시 조회하세요.")
    return ["-p",str(int(req["port"])),req["user"]+"@"+row["ip"]]


def trust():
    rows=[p for p in peers() if p["online"]]
    for i,item in enumerate(rows,1):
        print(i,item["host"],item["ip"])
    n=int(input("기기 번호 > "))
    require(1<=n<=len(rows),"기기 선택 취소")
    req=dict(rows[n-1],user=input("원격 사용자 > "),port=input("SSH 포트 [22] > ") or "22")
    print("서버 콘솔에서 확인한 호스트 지문과 일치할 때만 yes를 입력하세요. 호스트 등록만 진행하므로 마지막 인증 거부는 정상입니다.")
    subprocess.run(["/usr/bin/ssh","-F","/dev/null","-oStrictHostKeyChecking=ask","-oPreferredAuthentications=none",
                    "-oConnectTimeout=6","-oForwardAgent=no","-T",*destination(req),"true"])


def remote(req,task):
    path,_=identity(req)
    code=Path(__file__).with_name("authorized_edit.py").read_text()
    code+="\nprint(json.dumps(edit(Path.home()/'.ssh',json.loads("+repr(json.dumps(task))+"))))\n"
    p=run(*ssh_options(path),"-T",*destination(req),"python3","-I","-",data=code)
    require(not p.returncode,"SSH 실패 · 호스트 지문, 사용자, 키 등록, 서버 Python 3 및 파일 권한을 확인하세요.")
    return json.loads(p.stdout)


def server_op(action,req,apply):
    state=remote(req,dict(op="list"))
    if action=="server-list":
        return state
    fp=req["fp"]
    target=req["target"]
    require(state["version"]==req["version"] and fp in state["keys"],"서버 키 목록이 변경됐거나 현재 키가 없습니다.")
    task=dict(version=state["version"],target=target,keep=fp)
    if action=="server-add":
        _,key=identity(dict(name=req["new"],fp=target))
        require(target not in state["keys"],"이미 등록된 키입니다.")
        task.update(op="add",key=key)
        label="추가"
    else:
        require(action=="server-revoke" and target!=fp and state["keys"].count(target)==1,
                "사용 중인 키 회수 금지 · 다른 키로 먼저 인증하세요.")
        task["op"]="remove"
        label="회수"
    if not apply:
        return f'{req["user"]}@{req["ip"]} · 서버 공개키 {label}\n{target}\n접속 유지 키 {fp}'
    result=remote(req,task)
    if label=="추가":
        try:
            test=remote(dict(req,name=req["new"],fp=target),dict(op="list"))
            require(target in test["keys"],"신규 키 인증 실패")
        except (ValueError,OSError,subprocess.TimeoutExpired):
            remote(req,dict(op="remove",version=result["version"],target=target,keep=fp))
            raise ValueError("새 키 인증 실패 · 추가한 키를 회수했습니다.") from None
    else:
        require(target not in remote(req,dict(op="list"))["keys"],"서버 회수 결과 확인 필요")
    return "서버 공개키 "+label+" 확인 완료"


def alias_op(action,req,apply):
    path,_=identity(req)
    dest=destination(req)
    alias="maru-"+req["ip"].replace(".","-")
    directory=SSH/"maru.d"
    file=directory/(alias+".conf")
    require(not directory.is_symlink() and not file.is_symlink(),"SSH 별칭 경로 확인 필요")
    previous=runtime.read(file)
    marker="# MARU "+req["node"]+"\n"
    require(not file.exists() or previous.startswith(marker),"다른 기기의 기존 SSH 설정을 유지합니다.")
    if action=="unbind":
        require(previous.startswith(marker),"등록된 별칭이 없습니다.")
        if apply:
            file.unlink()
            return "로컬 별칭 해제 완료 · 서버 키는 그대로 유지합니다."
        return f"{alias} 로컬 별칭 해제\n"+ops.digest(previous)[:12]
    text=marker+f"""Host {alias}
    HostName {req['ip']}
    User {req['user']}
    Port {dest[1]}
    IdentityFile ~/.ssh/{path.name}
    IdentitiesOnly yes
    AddKeysToAgent yes
    UseKeychain yes
    ForwardAgent no
    StrictHostKeyChecking yes
Host *
"""
    if not apply:
        return f"{alias} 등록 및 교체 · 이전 설정 {ops.digest(previous)[:12]}\n{text}"
    remote(req,dict(op="list"))
    runtime.write(file,text)
    try:
        config=run("/usr/bin/ssh","-G",alias)
        lines=config.stdout.splitlines()
        require(not config.returncode and "hostname "+req["ip"] in lines and "port "+dest[1] in lines and
                "user "+req["user"] in lines and "identityfile ~/.ssh/"+path.name in lines and
                "identitiesonly yes" in lines,"chezmoi SSH Include 설정과 기존 별칭을 확인하세요.")
    except Exception:
        if previous:
            runtime.write(file,previous)
        else:
            file.unlink()
        raise
    return "연결 설정 완료 · ssh "+alias


def control(verb):
    socket=SSH/"maru-brain.sock"
    if not socket.is_socket() or socket.is_symlink():
        return False
    return run("/usr/bin/ssh","-F","/dev/null","-S",str(socket),"-O",verb,"localhost",timeout=5).returncode==0


def tunnel(action,req,apply):
    import local_ai
    record=STATE/"brain.json"
    if action=="stop":
        require(control("check"),"관리 중인 터널이 없습니다.")
        if apply:
            require(control("exit"),"터널 종료에 실패했습니다.")
            return "터널 종료 완료"
        return "MARU가 연 Brain 터널을 종료합니다. 사용 중인 요청이 끊어질 수 있습니다."
    path,_=identity(req)
    dest=destination(req)
    require(not control("check"),"이미 관리 중인 터널이 있습니다.")
    require(not os.path.lexists(SSH/"maru-brain.sock"),"기존 제어 소켓을 확인하세요.")
    previous=json.loads(runtime.read(record) or "{}")
    require(not previous or previous["node"]==req["node"],"다른 기기에 연결된 중계기 키를 재사용할 수 없습니다.")
    if not apply:
        return f'127.0.0.1:18765 → {dest[-1]}의 루프백 18765 · 공개 포트를 열지 않습니다.'
    result=run(*ssh_options(path),"-M","-S",str(SSH/"maru-brain.sock"),"-oExitOnForwardFailure=yes",
               "-oServerAliveInterval=20","-oServerAliveCountMax=3","-fNT",
               "-L","127.0.0.1:18765:127.0.0.1:18765",*dest)
    require(not result.returncode and control("check"),"터널을 열지 못했습니다. 포트 충돌과 SSH 인증을 확인하세요.")
    try:
        status,data=local_ai.listing("http://127.0.0.1:18765/v1")
        require(status in (401,403) or (status==200 and isinstance(data,dict) and isinstance(data.get("data"),list)),
                "중계기 모델 API를 확인할 수 없습니다.")
        runtime.write(record,json.dumps({k:req[k] for k in ("node","ip","user","port","name","fp")}))
    except Exception:
        control("exit")
        raise
    return "터널 연결 확인 · 127.0.0.1:18765"+(" · API 키 필요" if status!=200 else "")


def tunnel_guard():
    record=STATE/"brain.json"
    if record.exists() or record.is_symlink():
        require(control("check"),"MARU Brain 터널을 먼저 연결하세요.")
        destination(json.loads(runtime.read(record)))


def local_op(action,req,apply):
    path,key=identity(req)
    fp=req["fp"]
    if action=="unload":
        if apply:
            require(not run("/usr/bin/ssh-add","-d",str(path)+".pub").returncode,"에이전트에서 제거하지 못했습니다.")
            return "에이전트에서 해제했습니다. 키체인과 원격 등록은 유지됩니다."
        return "현재 SSH 에이전트에서만 키를 해제합니다.\n"+fp
    require(action=="retire","지원하지 않는 작업")
    require(fp not in agent(),"에이전트에서 먼저 해제하세요.")
    for alias in (SSH/"maru.d").glob("*.conf"):
        require("IdentityFile ~/.ssh/"+path.name not in runtime.read(alias).splitlines() and
                not any(line.strip()=="IdentityFile ~/.ssh/"+path.name for line in runtime.read(alias).splitlines()),
                "먼저 이 키를 사용하는 MARU 별칭을 교체하거나 해제하세요.")
    target=SSH/"maru-retired"
    require(not target.is_symlink() and path.stat().st_nlink==1,"키 파일 또는 보관 위치 확인 필요")
    with path.open("rb") as f:
        require(re.fullmatch(rb"-----BEGIN (?:OPENSSH|RSA|EC|ENCRYPTED |) ?PRIVATE KEY-----",f.readline(100).strip()),
                "SSH 개인키 형식 확인 필요")
    if not apply:
        return f"{path.name} 키 쌍을 .ssh/maru-retired에 보관합니다. 연결이 중단될 수 있습니다. 원격 등록은 따로 회수하세요.\n{fp}"
    target.mkdir(mode=0o700,exist_ok=True)
    require(not target.stat().st_mode & 0o077,"보관 폴더 권한 확인 필요")
    dest=Path(tempfile.mkdtemp(dir=target))
    path.rename(dest/path.name)
    try:
        (SSH/(path.name+".pub")).rename(dest/(path.name+".pub"))
    except Exception:
        (dest/path.name).rename(path)
        raise
    return "로컬 키 분리 완료 · "+str(dest)


def github_binding(action,req,apply):
    path,_=identity(req)
    account,keys=github()
    require(req["account"]==account and req["fp"] in {k["fp"] for k in keys},"등록 계정을 확인하세요.")
    directory=SSH/"maru.d"
    file=directory/"github.conf"
    previous=runtime.read(file)
    marker="# MARU GitHub authentication\n"
    require(not file.is_symlink() and not directory.is_symlink() and
            (not file.exists() or previous.startswith(marker)),"기존 GitHub 사용자 설정 보호")
    if action=="gh-unbind":
        require(previous.startswith(marker),"MARU가 지정한 GitHub 키가 없습니다.")
        if apply:
            file.unlink()
            return "GitHub 기본 키 지정 해제 · 원격 등록 유지"
        return "MARU의 github.com 키 지정을 해제합니다.\n"+ops.digest(previous)[:12]
    if not apply:
        return "github.com 인증 시험 후 이 Mac의 기본 SSH 키로 설정합니다.\n"+req["fp"]+"\n기존 설정 "+ops.digest(previous)[:12]
    github_test(path,account)
    text=marker+f"""Host github.com
    User git
    IdentityFile ~/.ssh/{path.name}
    IdentitiesOnly yes
    AddKeysToAgent yes
    UseKeychain yes
    ForwardAgent no
    StrictHostKeyChecking yes
Host *
"""
    runtime.write(file,text)
    try:
        config=run("/usr/bin/ssh","-G","github.com").stdout.splitlines()
        require("hostname github.com" in config and "user git" in config and "identitiesonly yes" in config and
                [line for line in config if line.startswith("identityfile ")]==["identityfile ~/.ssh/"+path.name],
                "다른 GitHub 키 설정과 충돌합니다. 기존 설정으로 복원합니다.")
    except Exception:
        if previous:
            runtime.write(file,previous)
        else:
            file.unlink()
        raise
    return "GitHub 기본 SSH 키 지정 완료"


def login_file():
    return Path.home()/"Library/LaunchAgents/local.maru.brain-tunnel.plist"


def login_op(action,apply):
    import plistlib
    path=login_file()
    spec=dict(Label="local.maru.brain-tunnel",RunAtLoad=True,LimitLoadToSessionType="Aqua",
              ProgramArguments=[str(Path.home()/"Applications/MARU WorkBench.app/Contents/Resources/maru"),"ssh","resume"])
    require(not path.is_symlink() and (not path.exists() or path.read_bytes()==plistlib.dumps(spec)),
            "같은 이름의 다른 자동 실행 설정을 유지합니다.")
    if action=="login-off":
        require(path.is_file(),"자동 시작 설정이 없습니다.")
        if apply:
            path.unlink()
            return "다음 로그인부터 자동 연결하지 않습니다."
        return "로그인 시 터널 자동 시작 해제 · 현재 세션 유지"
    tunnel_guard()
    require((STATE/"brain.json").is_file() and control("check"),"Brain 터널 연결 후 설정하세요.")
    if apply:
        runtime.write(path,plistlib.dumps(spec).decode())
        return "다음 로그인부터 마지막으로 검증한 Brain 연결을 시도합니다."
    return "Mac 로그인 시 검증한 Brain에 SSH 터널을 자동 연결합니다. 질문은 전송하지 않습니다."


def dispatch(action,req,apply):
    if action in ("gh-bind","gh-unbind"):
        return github_binding(action,req,apply)
    if action in ("login-on","login-off"):
        return login_op(action,apply)
    if action in ("unload","retire"):
        return local_op(action,req,apply)
    if action in ("gh-test","gh-add","gh-revoke"):
        return github_op(action,req,apply)
    if action in ("server-list","server-add","server-revoke"):
        return server_op(action,req,apply)
    if action in ("start","stop"):
        return tunnel(action,req,apply)
    require(action in ("bind","unbind"),"지원하지 않는 SSH 작업")
    return alias_op(action,req,apply)


def interactive_command(req,action):
    require(action in ("connect","password"),"인증 방식을 확인하세요.")
    dest=destination(req)
    cmd=["/usr/bin/ssh","-F","/dev/null","-oStrictHostKeyChecking=ask","-oUpdateHostKeys=no",
         "-oForwardAgent=no","-oClearAllForwardings=yes","-oConnectTimeout=8",
         "-oNumberOfPasswordPrompts=1","-oPasswordAuthentication=yes","-oKbdInteractiveAuthentication=yes"]
    if action=="connect":
        path,_=identity(req)
        cmd+=["-oIdentitiesOnly=yes","-oUseKeychain=yes","-i",str(path),
              "-oPreferredAuthentications=publickey,keyboard-interactive,password"]
    else:
        cmd+=["-oPubkeyAuthentication=no","-oPreferredAuthentications=keyboard-interactive,password"]
    return cmd+dest


def launch_session(req):
    import time
    fields=("action","node","ip","user","port","name","fp")
    ticket={k:req.get(k,"") for k in fields}
    require(all(isinstance(v,str) and len(v)<=256 for v in ticket.values()),"접속 정보 형식 오류")
    # One short-lived handoff to a fixed executable, without shell interpolation.
    path=STATE/"session.json"
    with w.package_change():
        require(not STATE.is_symlink() and not path.is_symlink(),"터미널 요청 경로를 확인하세요.")
        if path.exists():
            require(time.time()-path.stat().st_mtime>=45 or json.loads(runtime.read(path))["expires"]<time.time(),
                    "이미 접속 창을 열고 있습니다. 터미널을 확인하세요.")
        runtime.write(path,json.dumps(dict(ticket,expires=time.time()+45)))
        try:
            result=run("/usr/bin/open","-a","Terminal",str(Path(__file__).with_name("ssh-connect.command")))
            require(not result.returncode,"터미널을 열 수 없습니다.")
        except Exception:
            path.unlink(missing_ok=True)
            raise
    return dict(message="터미널에 접속을 요청했습니다. 인증 결과는 터미널에서 확인하세요.")


def take_session():
    import time
    with w.package_change():
        path=STATE/"session.json"
        require(path.is_file() and not path.is_symlink() and not path.stat().st_mode & 0o077,
                "기기를 다시 선택해 주세요.")
        ticket=json.loads(runtime.read(path))
        path.unlink()
    require(0<ticket["expires"]-time.time()<=45,"요청이 만료되었습니다. 기기를 다시 선택해 주세요.")
    return ticket


def session():
    require(sys.stdin.isatty() and sys.stdout.isatty(),"터미널에서만 접속할 수 있습니다.")
    req=take_session()
    print("접속 대상과 네트워크를 다시 확인합니다…",flush=True)
    cmd=interactive_command(req,req["action"])
    print(f'SSH · {cmd[-1]} · 포트 {int(req["port"])}')
    print("처음 연결할 때는 서버 관리자가 제공한 호스트 지문과 대조하세요.")
    print("비밀번호를 요청하면 원격 계정의 비밀번호를 입력하세요. 글자가 표시되지 않습니다.",flush=True)
    os.execv(cmd[0],cmd)


def main(args):
    if args==["session"]:
        return session()
    if args==["open"]:
        return launch_session(json.loads(sys.stdin.read(8192)))
    if args==["resume"]:
        import time
        for delay in (0,10,30):
            time.sleep(delay)
            require(login_file().is_file(),"자동 연결 해제 상태")
            if control("check"):
                return
            try:
                with w.package_change():
                    return dict(message=tunnel("start",json.loads(runtime.read(STATE/"brain.json")),True))
            except (ValueError,OSError,subprocess.TimeoutExpired):
                if delay==30:
                    raise
    if args==["terminal"]:
        terminal()
        return
    if args==["list"]:
        events=runtime.read(STATE/"events.jsonl").splitlines()[-10:]
        return dict(local=local(),tunnel=control("check"),login=login_file().is_file(),events=events[::-1])
    if args==["github"]:
        account,keys=github()
        return dict(account=account,keys=[k["fp"] for k in keys])
    if args==["discover"]:
        return discover()
    if args==["peers"]:
        return dict(peers=peers())
    require(args in (["plan"],["apply"],["read"]),"maru ssh list | terminal | github | peers | discover | open | read | plan | apply")
    req=json.loads(sys.stdin.read(8192))
    action=req["action"]
    if args==["read"]:
        require(action in ("server-list","gh-test","copy"),"조회 작업만 지원합니다.")
        if action=="copy":
            return dict(message=identity(req)[1])
        data=dispatch(action,req,False)
        return data if isinstance(data,dict) else dict(message=data)
    require(action not in ("server-list","gh-test"),"read로 실행하세요.")
    token=req.pop("token",None)
    with w.package_change():
        message=dispatch(action,req,False)
        expected=ops.digest([req,message])
        if args==["plan"]:
            return dict(message=message,token=expected)
        require(token==expected,"등록 상태가 변경되었습니다. 다시 확인하세요.")
        fp=req["target"] if action.endswith("revoke") else req.get("fp","")
        target="github" if action.startswith("gh-") else "device" if action not in ("unload","retire") else "local"
        try:
            result=dispatch(action,req,True)
        except Exception:
            audit(action,fp,"failed",target)
            raise
        audit(action,fp,"ok",target)
        return dict(message=result)


if __name__=="__main__":
    try:
        item=main(sys.argv[1:])
        if item is not None:
            print(json.dumps(item,ensure_ascii=False))
    except (ValueError,OSError,KeyError,TypeError,AttributeError,subprocess.SubprocessError) as error:
        sys.exit(str(error))
