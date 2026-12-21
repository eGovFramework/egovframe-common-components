"""Local-only snapshots. Only the explicit github command contacts GitHub."""
import collections
import datetime
import fcntl
import ipaddress
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys

BASE = Path(__file__).resolve().parent
HOME = Path.home()
ROOT = HOME / "Library/Application Support/MARU WorkBench"
STATE = ROOT / "network"
LABELS = {"personal":"개인", "si":"SI 프로젝트", "public":"공공기관"}
APPS = {"Tailscale":["Tailscale"], "Proton VPN":["ProtonVPN", "Proton VPN"],
        "AdGuard":["AdGuard", "Adguard"], "LuLu":["LuLu"]}
UNKNOWN = "확인 불가"
os.umask(0o077)


def run(*args, timeout=6):
    try:
        p = subprocess.run(args, capture_output=True, text=True, errors="replace",
                           stdin=subprocess.DEVNULL, timeout=timeout,
                           env=dict(os.environ, LC_ALL="C", GH_PROMPT_DISABLED="1"))
        return p.returncode, p.stdout, p.stderr
    except (OSError, subprocess.TimeoutExpired):
        return -1, "", ""


def read_profile():
    file = STATE / "profile"
    key = file.read_text().strip() if file.exists() else "personal"
    if key not in LABELS:
        raise ValueError("프로필 확인 필요")
    rc, output, _ = run(BASE / "repositories", "show", "chezmoi-dotfiles")
    try:
        lines = output.splitlines()
        if rc or lines[0] != "연결됨":
            raise ValueError()
        src = Path(lines[1]) / "docs/maru-network-v1.json"
        if src.is_symlink() or src.stat().st_size > 4096:
            raise ValueError()
        spec = json.loads(src.read_text())[key]
        retain = spec["retain"]
        if type(retain) is not int or not 2 <= retain <= 30:
            raise ValueError()
        return key, dict(github=key == "personal" and spec["github"] is True,
                         processNames=key == "personal" and spec["processNames"] is True,
                         retain=retain, valid=True)
    except (ValueError, OSError, KeyError, TypeError, IndexError):
        return key, dict(github=False, processNames=False, retain=2, valid=False)


def service(name, extensions, vpn, running, ts):
    ids = [s.lower().replace(" ", "") for s in APPS[name]]
    def matches(line):
        return any(i in line.lower().replace(" ", "") for i in ids)
    app = any((base / (s + ".app")).is_dir() for s in APPS[name]
              for base in [Path("/Applications"), HOME / "Applications"])
    signs = []
    if app:
        signs.append("앱 확인")
    if running and any(matches(Path(p).name) for p in running.splitlines()):
        signs.append("프로세스 있음")
    ext = [line for line in (extensions or "").splitlines() if matches(line)]
    if ext:
        signs.append("확장 활성" if any("[activated enabled]" in s for s in ext) else "확장 등록")
    routes = [s for s in (vpn or "").splitlines() if matches(s)]
    if routes:
        signs.append("VPN 연결" if any("(Connected)" in s for s in routes) else "VPN 연결 미확인")
    if name == "Tailscale" and ts:
        signs.append(ts)
    if signs:
        return " · ".join(signs)
    return "미발견" if None not in (extensions, vpn, running) else UNKNOWN


def tailscale():
    tool = shutil.which("tailscale")
    if not tool:
        return ""
    rc, out, _ = run(tool, "status", "--json", timeout=3)
    try:
        if not rc:
            data = json.loads(out)
            state = {"Running":"실행 중", "Stopped":"정지", "NeedsLogin":"로그인 필요",
                     "Starting":"시작 중", "NeedsMachineAuth":"기기 승인 필요"}.get(data["BackendState"])
            if state:
                return state + (" · 출구 노드 사용" if data.get("ExitNodeStatus") else "")
    except (ValueError, KeyError, TypeError):
        pass
    return "CLI 상태 확인 불가"


def dns_summary(raw):
    if not raw:
        return UNKNOWN
    kinds = set()
    for addr in re.findall(r"nameserver\[\d+\]\s*:\s*(\S+)", raw):
        try:
            ip = ipaddress.ip_address(addr.split("%")[0])
        except ValueError:
            continue
        kinds.add("로컬" if ip.is_loopback else "Tailscale" if addr == "100.100.100.100"
                  else "공인" if ip.is_global else "내부")
    return " · ".join(sorted(kinds)) or "서버 미확인"


def hints(values):
    notes = []
    if "VPN 연결" in values["Proton VPN"].split(" · ") and "실행 중" in values["Tailscale"]:
        notes.append("VPN 두 개가 동작합니다. 출구 노드와 기본 경로의 우선순위를 확인하세요.")
    if "Tailscale" in values["DNS 유형"] and "정지" in values["Tailscale"]:
        notes.append("Tailscale이 정지된 상태로 전용 DNS가 남아 있습니다. DNS 설정을 확인하세요.")
    if "로컬" in values["DNS 유형"] and "확장 활성" in values["AdGuard"]:
        notes.append("로컬 DNS와 AdGuard 확장이 함께 관측됩니다. 이름 해석 문제가 있다면 DNS 보호 설정을 확인하세요.")
    if values["DNS 유형"] == "서버 미확인":
        notes.append("DNS 서버를 확인하지 못했습니다. 현재 연결과 DNS 설정을 확인하세요.")
    if values["IPv4"] == values["IPv6"] == UNKNOWN:
        notes.append("기본 경로를 읽지 못했습니다. 네트워크 연결 상태부터 확인하세요.")
    return notes


def local(*cmd):
    rc, out, _ = run(*cmd)
    return None if rc else out


def sockets(names=False):
    rc, data, _ = run("/usr/sbin/lsof", "-nP", "-iTCP", "-sTCP:ESTABLISHED", "-Fpcf" if names else "-Ff")
    if rc:
        return None
    counts = collections.Counter()
    name = None if names else "total"
    for line in data.splitlines():
        if names and line.startswith("c"):
            name = line[1:65]
        elif line.startswith("f") and name:
            counts[name] += 1
    return counts


def snapshot(check):
    ext = local("/usr/bin/systemextensionsctl", "list")
    vpn = local("/usr/sbin/scutil", "--nc", "list")
    running = local("/bin/ps", "-A", "-o", "comm=")
    ts = tailscale()
    values = {n:service(n, ext, vpn, running, ts) for n in APPS}
    values["DNS 유형"] = dns_summary(local("/usr/sbin/scutil", "--dns"))
    for key, label in [("default.inet", "IPv4"), ("default.inet6","IPv6"),
                       ("dns.fingerprint","DNS 지문"), ("nwi.fingerprint","네트워크 지문")]:
        values[label] = check.get(key, UNKNOWN).replace("unavailable", UNKNOWN)
    counts = sockets()
    values["TCP 소켓"] = UNKNOWN if counts is None else str(sum(counts.values()))
    return values


def changes(old, new):
    if not old:
        return []
    return [f"{k} · {old[k]} → {v}" for k,v in new.items() if k in old and old[k] != v]


def github():
    rc, _, _ = run("gh", "api", "--hostname", "github.com", "user", "--silent", timeout=12)
    ssh, out, err = run("/usr/bin/ssh", "-T", "-oBatchMode=yes", "-oStrictHostKeyChecking=yes",
                        "-oUpdateHostKeys=no", "-oConnectTimeout=7", "-oClearAllForwardings=yes",
                        "-oForwardAgent=no", "git@github.com", timeout=12)
    if ssh == 1 and "successfully authenticated" in out + err:
        result = "인증 성공"
    elif "Host key verification failed" in err or "IDENTIFICATION HAS CHANGED" in err:
        result = "호스트 키 확인 필요"
    elif "Permission denied" in err:
        result = "SSH 키 인증 실패"
    elif "resolve hostname" in err:
        result = "DNS 확인 필요"
    else:
        result = "연결 확인 불가"
    return "GitHub API · " + ("인증 성공" if not rc else "네트워크 또는 gh 로그인 확인 필요") + "\nSSH · " + result


def atomic(file, data):
    temp = file.with_suffix(".tmp")
    temp.write_text(data)
    temp.replace(file)


def collect(key, policy, history, weekly):
    rc, out, _ = run(BASE / "security-report", timeout=35)
    if rc:
        raise ValueError("기본 보안 보고서 생성 실패")
    path = Path(out.strip())
    text = path.read_text()
    check = dict(line.split("=", 1) for line in text.splitlines() if "=" in line)
    values = snapshot(check)
    diff = changes(history[0]["values"] if history else {}, values)
    now = datetime.datetime.now().astimezone().strftime("%Y-%m-%d %H:%M:%S %Z")
    entry = dict(date=now, values=values, changes=diff, notes=hints(values), path=str(path), weekly=weekly)
    reports = sorted((ROOT / "antivirus/reports").glob("*.txt"))
    av = "기록 없음"
    if reports:
        rows = reports[-1].read_text().splitlines()
        av = " · ".join(rows[:2])
        if len(rows) > 2:
            av += " · " + ("서명 갱신 실패" if "실패" in rows[2] else rows[2].split(" · ")[0])
    extra = ["", "## " + ("정기" if weekly else "수동") + " 통합 점검 · " + LABELS[key],
             "", "최근 ClamAV 기록 · " + av, "", "### 네트워크 관측"]
    rc, health, _ = run(sys.executable,"-I",BASE/"antivirus.py","health")
    extra[-1:-1] = ["### ClamAV 추이", health.strip() if not rc else "검사 이력 집계 실패", ""]
    rc, summary, _ = run(sys.executable, "-I", BASE / "office.py", "summary", key)
    if not rc and re.fullmatch(r"[A-Za-z0-9 /·]+", summary.strip()):
        extra[-1:-1] = ["최근 업무 복구 직접 점검 · " + summary.strip(), ""]
    extra += [f"- {k} · {v}" for k,v in values.items()]
    extra += ["", "### 같은 프로필의 직전 점검과 비교"]
    extra += ["- " + s for s in (diff or (["변경 없음"] if history else ["첫 점검"]))]
    extra += ["- " + s for s in entry["notes"]]
    extra += ["", "TCP는 점검 시점의 관측값입니다. LuLu 차단 이력이나 전체 트래픽을 나타내지 않습니다."]
    atomic(path, text.replace("로컬 설정 스냅샷만 수집했습니다. 악성코드 검사, 취약점 검사, 외부 통신, 복구 훈련은 수행하지 않았습니다.", "기본 점검은 로컬 상태를 조회합니다.") + "\n".join(extra) + "\n")
    history.insert(0,entry)
    atomic(STATE / (key + ".json"), json.dumps(history[:policy["retain"]], ensure_ascii=False))
    print(path)


def main(args):
    STATE.mkdir(parents=True, exist_ok=True)
    with (STATE / ".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if len(args) == 2 and args[0] == "profile" and args[1] in LABELS:
            atomic(STATE/"profile", args[1])
            args = ["status"]
        key, policy = read_profile()
        path = STATE / (key + ".json")
        history = json.loads(path.read_text()) if path.exists() else []
        if args in (["collect"], ["weekly"]):
            collect(key,policy,history,args == ["weekly"])
        elif args == ["status"]:
            print(json.dumps(dict(profile=key, policy=policy, history=history), ensure_ascii=False))
        elif args == ["github"] and policy["github"]:
            print(github())
        elif args == ["processes"] and policy["processNames"]:
            counts = sockets(names=True)
            print(UNKNOWN if counts is None else "\n".join(f"{k} · {n}" for k,n in counts.most_common(15)))
        else:
            raise ValueError("프로필 제한 또는 잘못된 요청 · status | profile personal/si/public | github | processes")


if __name__ == "__main__":
    try:
        main(sys.argv[1:] or ["status"])
    except (ValueError, OSError, KeyError, TypeError) as error:
        sys.exit(str(error))
