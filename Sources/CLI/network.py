"""Local-only snapshots. Only the explicit github command contacts GitHub."""
import collections
from concurrent.futures import ThreadPoolExecutor
import datetime
import fcntl
import ipaddress
import json
import os
from pathlib import Path
import re
import shutil
import stat
import subprocess
import sys
import time

BASE = Path(__file__).resolve().parent
HOME = Path.home()
ROOT = HOME / "Library/Application Support/MARU WorkBench"
STATE = ROOT / "network"
# Storage keys also identify existing history and the v1 dotfiles policies.
LABELS = {"personal":"개발환경", "si":"실행환경", "public":"운영환경"}
ENVIRONMENTS = {"development":"personal", "execution":"si", "operations":"public"}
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


def _private_read(path, limit):
    """Anchor every lookup at HOME; never follow redirects or open devices."""
    flags = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK
    directory = os.open(HOME, flags | os.O_DIRECTORY)
    try:
        device = os.fstat(directory).st_dev
        for part in path.parent.relative_to(HOME).parts:
            if part == "..":
                raise ValueError()
            child = os.open(part, flags | os.O_DIRECTORY, dir_fd=directory)
            os.close(directory)
            directory = child
            if os.fstat(directory).st_dev != device:
                raise ValueError()
        info = os.stat(path.name, dir_fd=directory, follow_symlinks=False)
        if (not stat.S_ISREG(info.st_mode) or info.st_dev != device or info.st_nlink != 1
                or info.st_uid != os.getuid() or info.st_mode & 0o077 or not 0 < info.st_size <= limit):
            raise ValueError()
        with os.fdopen(os.open(path.name, flags, dir_fd=directory), "rb") as stream:
            if not os.path.samestat(info, os.fstat(stream.fileno())):
                raise ValueError()
            data = stream.read(info.st_size)
            if len(data) != info.st_size:
                raise ValueError()
            return data.decode("utf-8"), info.st_mtime
    finally:
        os.close(directory)


def _active_key():
    try:
        return _private_read(STATE / "profile", 32)[0].strip()
    except FileNotFoundError:
        return "personal"
    except (ValueError, OSError):
        raise ValueError("네트워크 프로필을 읽을 수 없습니다. 파일 형식과 권한을 확인하고 환경을 다시 선택하세요.") from None


def _valid_timestamp(value):
    # %Z can be a name, a numeric abbreviation or a named fixed offset.
    if not isinstance(value, str):
        return False
    stamp, zone = value[:19], value[19:]
    if not re.fullmatch(r"[0-9]{4}-[0-9]{2}-[0-9]{2} [0-9]{2}:[0-9]{2}:[0-9]{2}",stamp):
        return False
    if zone and not re.fullmatch(
            r" (?:[A-Za-z]{3,10}|[+-](?:[01][0-9]|2[0-3])(?:[0-5][0-9]){0,2}"
            r"|(?:GMT|UTC)[+-](?:[01]?[0-9]|2[0-3])(?::[0-5][0-9]){0,2})",zone):
        return False
    try:
        datetime.datetime.fromisoformat(stamp)
    except ValueError:
        return False
    return True


def latest():
    # Only an initial display hint. Never wait behind diagnostics or repair state.
    try:
        key = _active_key()
        if key not in LABELS:
            return None
        data, updated = _private_read(STATE / (key + ".json"), 1 << 20)
        entry = json.loads(data)[0]
        if not _valid_timestamp(entry["date"]):
            return None
        path = Path(entry["path"])
        if (path.parent != HOME / "Library/Logs/dotfiles-security" or str(path) != entry["path"]
                or not re.fullmatch(r"[0-9]{8}-[0-9]{6}\.[A-Za-z0-9]{6}\.md", path.name)):
            return None
        text, modified = _private_read(path, 1 << 20)
        now = time.time()
        if not (0 <= now - updated <= 300 and 0 <= now - modified <= 300):
            return None
        # A copied or touched file must not turn an old observation into a fresh one.
        started = time.mktime(time.strptime(path.name[:15], "%Y%m%d-%H%M%S"))
        finished = time.mktime(time.strptime(entry["date"][:19], "%Y-%m-%d %H:%M:%S"))
        observed = time.mktime(time.strptime(text.split("\n", 3)[2][:19], "%Y-%m-%d %H:%M:%S"))
        if not now - 300 <= started <= observed <= finished <= now or type(entry["weekly"]) is not bool:
            return None
        heading = "## " + ("정기" if entry["weekly"] else "수동") + " 통합 점검 · " + LABELS[key]
        if (not text.startswith("# Mac 보안 설정 점검\n\n")
                or "\n" + heading + "\n" not in text
                or not text.endswith("LuLu 차단 이력이나 전체 트래픽을 나타내지 않습니다.\n")
                or key != _active_key()):
            return None
        return path
    except (ValueError, OSError, KeyError, IndexError, TypeError, RecursionError, OverflowError):
        return None


def read_profile():
    key = _active_key()
    if key not in LABELS:
        raise ValueError("프로필 확인 필요")
    rc, output, _ = run(BASE / "repositories", "show", "chezmoi-dotfiles")
    try:
        lines = output.splitlines()
        if rc == 0 and lines[:1] == ["연결 대기"] and len(lines) == 2:
            # Only an unconfigured, absent repository reports this state. A broken link is an error.
            return key, dict(github=False,processNames=False,retain=2,valid=False,unconfigured=True)
        if rc or lines[0] != "연결됨":
            raise ValueError()
        src = Path(lines[1]) / "docs/maru-network-v1.json"
        if src.is_symlink() or src.stat().st_size > 4096:
            raise ValueError()
        config = json.loads(src.read_text())
        spec = config[key]
        version = config.get("version", 1)
        retain = spec["retain"]
        if (type(version) is not int or version != 1 or
                type(retain) is not int or not 2 <= retain <= 30 or
                type(spec["github"]) is not bool or type(spec["processNames"]) is not bool):
            raise ValueError()
        return key, dict(github=key == "personal" and spec["github"],
                         processNames=key == "personal" and spec["processNames"],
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


def _observations(pool):
    ext = pool.submit(local, "/usr/bin/systemextensionsctl", "list")
    vpn = pool.submit(local, "/usr/sbin/scutil", "--nc", "list")
    running = pool.submit(local, "/bin/ps", "-A", "-o", "comm=")
    ts = pool.submit(tailscale)
    dns = pool.submit(local, "/usr/sbin/scutil", "--dns")
    tcp = pool.submit(sockets)
    return ext, vpn, running, ts, dns, tcp


def snapshot(check, observations):
    ext, vpn, running, ts, dns, counts = (job.result() for job in observations)
    values = {n:service(n, ext, vpn, running, ts) for n in APPS}
    values["DNS 유형"] = dns_summary(dns)
    for key, label in [("default.inet", "IPv4"), ("default.inet6","IPv6"),
                       ("dns.fingerprint","DNS 지문"), ("nwi.fingerprint","네트워크 지문")]:
        values[label] = check.get(key, UNKNOWN).replace("unavailable", UNKNOWN)
    values["TCP 소켓"] = UNKNOWN if counts is None else str(sum(counts.values()))
    return values


def _environment(key, values, previous, report):
    if key == "personal":
        for tool, label in (("git", "Git 명령"), ("ssh", "SSH 명령")):
            match = re.search(rf"^{tool}=(on-path|not-on-path)$", report, re.M)
            values[label] = (UNKNOWN if not match else
                             "경로에 있음" if match[1] == "on-path" else "경로에 없음")
    elif key == "si":
        raw = local("/usr/sbin/scutil", "--proxy")
        flags = set(re.findall(r"^\s*(\w+Enable)\s*:\s*1\s*$", raw or "", re.M))
        names = {"HTTPEnable":"HTTP", "HTTPSEnable":"HTTPS", "SOCKSEnable":"SOCKS",
                 "FTPEnable":"FTP", "RTSPEnable":"RTSP", "GopherEnable":"Gopher",
                 "ProxyAutoConfigEnable":"PAC", "ProxyAutoDiscoveryEnable":"자동 검색"}
        enabled = [name for flag, name in names.items() if flag in flags]
        values["시스템 프록시"] = " · ".join(enabled) or ("활성 항목 없음" if "<dictionary>" in (raw or "") else UNKNOWN)
    elif key == "public":
        raw = local("/usr/libexec/ApplicationFirewall/socketfilterfw", "--getglobalstate")
        match = re.search(r"\bState\s*=\s*([012])\b", raw or "")
        values["macOS 앱 방화벽"] = {"0":"꺼짐", "1":"켜짐", "2":"모든 수신 연결 차단"}[match[1]] if match else UNKNOWN
        notes = []
        if values["macOS 앱 방화벽"] == "꺼짐":
            notes.append("macOS 앱 방화벽이 꺼져 있습니다. 운영 보안 기준을 확인하세요.")
        drift = [k for k in ("IPv4", "IPv6", "DNS 지문", "네트워크 지문")
                 if k in previous and previous[k] != values[k]]
        if drift:
            notes.append("직전 운영 점검과 다릅니다. 예정된 변경인지 확인하세요: " + ", ".join(drift))
        return notes
    return []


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


def _valid_snapshot(entry):
    def text(value):
        return isinstance(value,str) and not re.search(r"[\ud800-\udfff]",value)

    return (isinstance(entry, dict)
            and _valid_timestamp(entry.get("date"))
            and text(entry.get("path")) and entry["path"]
            and type(entry.get("weekly")) is bool
            and isinstance(entry.get("values"), dict)
            and all(text(k) and text(v) for k,v in entry["values"].items())
            and all(isinstance(entry.get(k), list) and all(map(text,entry[k]))
                    for k in ("changes", "notes")))


def read_history(key, retain):
    try:
        data, _ = _private_read(STATE / (key + ".json"), 1 << 20)
        entries = json.loads(data)
    except FileNotFoundError:
        return [], ""
    except (ValueError, OSError, RecursionError):
        return [], "네트워크 점검 기록을 읽을 수 없습니다. 기록 파일의 형식과 권한을 확인하고 다시 점검하세요."
    warning = "손상된 네트워크 점검 기록을 제외했습니다. 네트워크에서 다시 점검하세요."
    if not isinstance(entries, list):
        return [], warning
    history = []
    notice = ""
    for entry in entries:
        if not _valid_snapshot(entry):
            notice = warning
            continue
        # Do not forward unchecked extension fields to the UTF-8 writer.
        if len(entry)>6:
            entry={k:entry[k] for k in ("date","path","weekly","values","changes","notes")}
        history.append(entry)
        if len(history) == retain:
            break
    return history, notice


def collect(key, policy, history, weekly, notice=""):
    with ThreadPoolExecutor(max_workers=6) as pool:
        report = pool.submit(run, BASE / "security-report", timeout=35)
        antivirus = pool.submit(run, sys.executable, "-I", BASE / "antivirus.py", "network-health")
        office = pool.submit(run, sys.executable, "-I", BASE / "office.py", "summary", key)
        observations = _observations(pool)
        rc, out, _ = report.result()
    if rc:
        raise ValueError("기본 보안 보고서 생성 실패")
    path = Path(out.strip())
    text, _ = _private_read(path, 1 << 20)
    check = dict(re.findall(r"^(default\.inet6?|(?:dns|nwi)\.fingerprint)=(.*)$", text, re.M))
    values = snapshot(check, observations)
    previous = history[0]["values"] if history else {}
    notes = hints(values)
    if notice:
        notes.append("읽을 수 없는 이전 네트워크 점검 기록을 제외했습니다. 기존 보고서 파일을 확인하세요.")
    if policy["valid"]:
        notes.extend(_environment(key, values, previous, text))
    else:
        notes.append("진단 정책을 확인할 수 없어 공통 항목만 점검했습니다.")
    diff = changes(previous, values)
    now = datetime.datetime.now().astimezone().strftime("%Y-%m-%d %H:%M:%S %Z")
    entry = dict(date=now, values=values, changes=diff, notes=notes, path=str(path), weekly=weekly)
    rc, health, _ = antivirus.result()
    av, _, health = health.partition("\n") if not rc else ("확인 불가", "", "")
    extra = ["", "## " + ("정기" if weekly else "수동") + " 통합 점검 · " + LABELS[key],
             "", "최근 ClamAV 기록 · " + av, "", "### 네트워크 관측"]
    extra[-1:-1] = ["### ClamAV 추이", health.strip() or "검사 이력 집계 실패", ""]
    rc, summary, _ = office.result()
    if not rc and re.fullmatch(r"[A-Za-z0-9 /·]+", summary.strip()):
        extra[-1:-1] = ["최근 업무 복구 직접 점검 · " + summary.strip(), ""]
    extra += [f"- {k} · {v}" for k,v in values.items()]
    extra += ["", "### 같은 프로필의 직전 점검과 비교"]
    extra += ["- " + s for s in (diff or (["변경 없음"] if history else ["첫 점검"]))]
    extra += ["- " + s for s in entry["notes"]]
    extra += ["", "TCP는 점검 시점의 관측값입니다. LuLu 차단 이력이나 전체 트래픽을 나타내지 않습니다."]
    atomic(path, text.replace("로컬 설정 스냅샷만 수집했습니다. 악성코드 검사, 취약점 검사, 외부 통신, 복구 훈련은 수행하지 않았습니다.", "기본 점검은 로컬 상태를 조회합니다.") + "\n".join(extra) + "\n")
    history.insert(0,entry)
    del history[policy["retain"]:]
    atomic(STATE / (key + ".json"), json.dumps(history, ensure_ascii=False))
    print(path)


def main(args):
    # network-check is also called inside the locked security-report collection.
    if args == ["scope"]:
        key, policy = read_profile()
        print(key if policy["valid"] else "restricted")
        return
    if args == ["latest"]:
        path = latest()
        if path is not None:
            print(path)
        return
    STATE.mkdir(parents=True, exist_ok=True)
    with (STATE / ".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        if len(args) == 2 and args[0] == "profile":
            selected = ENVIRONMENTS.get(args[1], args[1])
            if selected not in LABELS:
                raise ValueError("profile development/execution/operations")
            atomic(STATE/"profile", selected)
            args = ["status"]
        key, policy = read_profile()
        if args in (["collect"], ["weekly"], ["status"]):
            history, notice = read_history(key, policy["retain"])
            if args == ["status"]:
                status = dict(profile=key, policy=policy, history=history)
                if notice:
                    status["notice"] = notice
                print(json.dumps(status, ensure_ascii=False))
            else:
                collect(key, policy, history, args == ["weekly"], notice)
        elif args == ["github"] and policy["github"]:
            print(github())
        elif args == ["processes"] and policy["processNames"]:
            counts = sockets(names=True)
            print(UNKNOWN if counts is None else "\n".join(f"{k} · {n}" for k,n in counts.most_common(15)))
        else:
            raise ValueError("프로필 제한 또는 잘못된 요청 · status | latest | profile development/execution/operations | github | processes")


if __name__ == "__main__":
    try:
        main(sys.argv[1:] or ["status"])
    except (ValueError, OSError, KeyError, TypeError) as error:
        sys.exit(str(error))
