"""A single opt-in Brain connection. Do not return credentials to the caller."""
import json
from pathlib import Path
import re
import subprocess
import ipaddress
import runtime
import ssh_manage as ssh
from workbench import require

FILE=Path.home()/".config/maru/splash-ssh.json"


def profile():
    if not FILE.exists():
        return None
    require(not FILE.is_symlink() and not FILE.stat().st_mode & 0o077,"원격 추론 서버 연결 설정 권한을 확인하세요.")
    config=json.loads(runtime.read(FILE))
    require(isinstance(config,dict) and all(isinstance(config.get(k),str) and config[k]
            for k in ("node","host","ip","alias","name","fp","hostfp","user")),"원격 추론 서버 연결 설정 확인 필요")
    require(ipaddress.IPv4Address(config["ip"]) in ipaddress.ip_network("100.64.0.0/10") and
            ipaddress.IPv4Address(config["alias"]).is_private and
            re.fullmatch("[A-Za-z_][A-Za-z0-9_.-]{0,31}",config["user"]),"원격 추론 서버 주소 또는 계정 확인 필요")
    return config


def base_of(config):
    return "http://"+config["ip"]+":8080/v1"


def match(base):
    config=profile()
    return config if config and base_of(config)==base else None


def resolve(value):
    import local_ai
    config=profile()
    if config and re.fullmatch(r"(?:http://)?"+re.escape(config["alias"])+r"(?::8080)?(?:/v1)?/?",value.strip()):
        # The Wi-Fi IP is a shortcut only. Never send a credential to a DHCP address.
        return base_of(config)
    return local_ai.address(value)


def verify(config):
    import local_ai
    local_ai.allowed(base_of(config))
    require(any(p["node"]==config["node"] and p["ip"]==config["ip"] and p["host"]==config["host"] and p["online"]
                for p in ssh.peers()),"등록한 원격 추론 기기와 일치하지 않습니다.")


def read_service(config):
    path,_=ssh.identity(config)
    alias=config["alias"]
    records=ssh.run("/usr/bin/ssh-keygen","-F",alias,"-f",str(ssh.SSH/"known_hosts"))
    pins=[ssh.fingerprint(line.split(" ",1)[1])[0] for line in records.stdout.splitlines()
          if not line.startswith("#") and " ssh-ed25519 " in line]
    require(pins==[config["hostfp"]],"원격 추론 서버 호스트 지문이 변경되었습니다.")
    # Only the authenticated service account's designated Splash client file.
    command='f="$HOME/.config/qwen4/api-key"; test -f "$f" && test ! -L "$f" && test -r "$f" && /usr/bin/head -c 4098 "$f"'
    args=ssh.ssh_options(path)+["-T","-oHostKeyAlgorithms=ssh-ed25519","-oHostKeyAlias="+alias,
        "-oGlobalKnownHostsFile=/dev/null","-oUserKnownHostsFile="+str(ssh.SSH/"known_hosts"),
        config["user"]+"@"+config["ip"],command]
    result=subprocess.run(args,stdin=subprocess.DEVNULL,capture_output=True,timeout=15)
    material=result.stdout.rstrip(b"\r\n")
    require(not result.returncode and re.fullmatch(rb"[!-~]{1,4096}",material),"원격 SSH 또는 Splash 접근 권한 확인 필요")
    return material.decode("ascii")


def store(base,credential):
    import local_ai
    helper=Path(__file__).resolve().parent.parent/"Helpers/MaruKeyStore"
    require(helper.is_file(),"설치된 MARU 앱에서 키 저장을 실행하세요.")
    result=subprocess.run([helper,local_ai.service(base),base],input=credential.encode("ascii"),
                          capture_output=True,timeout=60)
    require(not result.returncode,"키체인 저장을 승인해 주세요.")


def import_verified(base,config):
    import local_ai
    require(config==match(base) and config is not None,"자동 인증 대상이 아닙니다.")
    verify(config)
    credential=read_service(config)
    verify(config)
    result=local_ai.check(base,credential)
    verify(config)
    local_ai.allowed(base,bind=True)
    store(base,credential)
    return dict(result,source="ssh")
