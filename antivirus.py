"""Read-only Downloads scan and user-level weekly scheduling."""
from datetime import datetime
import fcntl
import json
import os
from pathlib import Path
import plistlib
import re
import subprocess
import sys

HOME = Path.home()
ROOT = HOME / "Library/Application Support/MARU WorkBench/antivirus"
DB = ROOT / "db"
REPORTS = ROOT / "reports"
TARGET = HOME / "Downloads"
LABEL = "local.maru.workbench.antivirus"
PLIST = HOME / "Library/LaunchAgents" / (LABEL + ".plist")
APP = HOME / "Applications/MARU WorkBench.app/Contents/MacOS/MaruWorkbench"
DOMAIN = "gui/" + str(os.getuid())
BIN = Path("/opt/homebrew/bin")
CERTS = BIN.parent / "etc/clamav/certs"
os.umask(0o077)


def call(*args, timeout=30):
    return subprocess.run(args, capture_output=True, text=True, errors="replace", timeout=timeout,
                          stdin=subprocess.DEVNULL, env=dict(os.environ, LC_ALL="C"))


def active():
    return call("/bin/launchctl", "print", DOMAIN + "/" + LABEL).returncode == 0


def schedule(enable):
    spec = dict(Label=LABEL, ProgramArguments=[str(APP), "--weekly-scan"],
                StartCalendarInterval=dict(Weekday=1, Hour=9, Minute=0),
                ProcessType="Background", LowPriorityIO=True, LimitLoadToSessionType="Aqua")
    if PLIST.is_symlink() or (PLIST.exists() and plistlib.loads(PLIST.read_bytes()) != spec):
        raise ValueError("다른 설정이 있는 예약 파일을 유지했습니다.")
    if enable:
        if not APP.is_file() or not (BIN / "clamscan").is_file():
            raise ValueError("사용자 응용 프로그램 폴더의 MARU와 ClamAV 설치를 확인하세요.")
        PLIST.parent.mkdir(parents=True, exist_ok=True)
        if active() and not PLIST.exists():
            raise ValueError("같은 이름의 다른 예약이 있습니다.")
        if not PLIST.exists():
            with PLIST.open("xb") as file:
                plistlib.dump(spec, file)
        if not active():
            result = call("/bin/launchctl", "bootstrap", DOMAIN, PLIST)
            if result.returncode:
                PLIST.unlink()
                raise ValueError(result.stderr or "예약 등록 실패")
    elif PLIST.exists():
        if active() and call("/bin/launchctl", "bootout", DOMAIN, PLIST).returncode:
            raise ValueError("예약 해제 실패")
        PLIST.unlink()


def restriction():
    log = ROOT / "update.log"
    if not log.is_file():
        return ""
    match = re.search(r"cool-down until after: (\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)", log.read_text())
    if match and datetime.fromisoformat(match[1]) > datetime.now():
        return "서명 서버 요청 제한 · " + match[1] + " 이후 갱신 가능"
    return ""


def update():
    wait = restriction()
    if wait:
        raise ValueError(wait)
    DB.mkdir(parents=True, exist_ok=True)
    conf = ROOT / "freshclam.conf"
    if not conf.exists():
        with conf.open("x") as f:
            f.write("DatabaseMirror database.clamav.net\n")
    result = call(BIN / "freshclam", "--config-file=" + str(conf), "--datadir=" + str(DB),
                  "--cvdcertsdir=" + str(CERTS), "--stdout", timeout=600)
    (ROOT / "update.log").write_text(result.stdout + result.stderr)
    wait = restriction()
    if wait:
        raise ValueError(wait)
    if result.returncode or "cool-down" in result.stdout + result.stderr:
        raise ValueError("서명 갱신 실패 · update.log 확인")
    return "갱신 완료"


def summary(code, output):
    def count(key):
        match = re.search(r"^" + key + r":\s*(\d+)", output, re.M)
        return int(match[1]) if match else None
    files, hits = count("Scanned files"), count("Infected files")
    if code == 1 or hits:
        return "탐지 또는 검사 한도 초과 · 상세 보고서 확인"
    if code or files is None or hits is None or count("Total errors") or "WARNING:" in output:
        return "오류 또는 일부 검사 미완료"
    if not files:
        return "검사한 파일 없음"
    return f"{files}개 검사 · 탐지 없음"


def scan(weekly=False):
    now = datetime.now().astimezone()
    REPORTS.mkdir(parents=True, exist_ok=True)
    stamp = now.strftime("%Y%m%d-%H%M%S-%f")
    report = REPORTS / (stamp + ".txt")
    refresh = "기존 로컬 서명 사용"
    if weekly or not any(DB.glob("daily.c[lv]d")):
        try:
            refresh = update()
        except (ValueError, OSError, subprocess.TimeoutExpired) as error:
            refresh = "갱신 실패 · 로컬 서명으로 검사 시도 · " + str(error)
    code, output = 2, ""
    try:
        if TARGET.is_symlink() or not TARGET.is_dir():
            raise ValueError("다운로드 폴더 위치 또는 접근 권한 확인 필요")
        with os.scandir(TARGET) as entries:
            next(entries, None)
        result = call(BIN / "clamscan", "--database=" + str(DB), "--cvdcertsdir=" + str(CERTS),
                      "--recursive", "--infected", "--alert-exceeds-max=yes",
                      "--follow-dir-symlinks=0", "--follow-file-symlinks=0", TARGET, timeout=3600)
        code, output = result.returncode, result.stdout + result.stderr
    except (OSError, ValueError, subprocess.TimeoutExpired) as error:
        output = str(error)
    title = summary(code, output)
    kind = "정기" if weekly else "수동"
    if "Operation not permitted" in output or "Permission denied" in output:
        title = "검사 미완료 · 시스템 설정 → 개인정보 보호 및 보안 → 파일 및 폴더에서 다운로드 폴더 접근 확인"
        code = 2
    text = f"{now:%Y-%m-%d %H:%M %Z} · {kind} 검사\n{title}\n{refresh}\n"
    text += f"대상 {TARGET} · 삭제 및 격리 없음\n\n{output}"
    temp = report.with_suffix(".tmp")
    temp.write_text(text)
    temp.replace(report)
    return code if code else (2 if "실패" in refresh or "미완료" in title else 0)


def health():
    import time
    results = {"clear":0,"alert":0,"empty":0,"partial":0}
    failed = 0
    weekly = None
    now = time.time()
    for path in sorted(REPORTS.glob("*.txt"),reverse=True)[:30]:
        if path.is_symlink() or not path.is_file():
            continue
        with path.open(errors="replace") as stream:
            first,title,notice = [stream.readline(1024).strip() for _ in range(3)]
        if weekly is None and "정기 검사" in first:
            weekly = int((now-path.stat().st_mtime)//86400)
        if re.fullmatch(r"[1-9][0-9]*개 검사 · 탐지 없음",title):
            results["clear"] += 1
        elif title.startswith("탐지 또는"):
            results["alert"] += 1
        elif title=="검사한 파일 없음":
            results["empty"] += 1
        else:
            results["partial"] += 1
        failed += int("실패" in notice)
    dates = [p.stat().st_mtime for p in DB.glob("daily.c[lv]d") if not p.is_symlink() and p.is_file()]
    age = int((now-max(dates))//3600) if dates else None
    lines = [f"최근 {sum(results.values())}건 · 탐지 없음 {results['clear']} · 탐지 또는 한도 초과 {results['alert']}",
             f"대상 없음 {results['empty']} · 미완료 {results['partial']} · 갱신 실패 {failed}",
             "최근 정기 검사 시도 · "+(str(weekly)+"일 전" if weekly is not None else "기록 없음"),
             "서명 파일 수정 경과 · "+(str(age)+"시간" if age is not None else "파일 없음")]
    if age is None or age<0 or age>=72:
        lines.append("서명 파일 상태 확인 필요")
    if weekly is None or weekly>=8:
        lines.append("정기 검사 예약과 실행 기록 확인 필요")
    return lines


def status():
    reports = sorted(REPORTS.glob("*.txt"), reverse=True)[:30]
    dates = [p.stat().st_mtime for p in DB.glob("daily.c[lv]d")]
    date = datetime.fromtimestamp(max(dates)).strftime("%Y-%m-%d %H:%M") if dates else "설치 필요"
    installed = all((BIN/tool).is_file() and os.access(BIN/tool,os.X_OK) for tool in ("clamscan","freshclam"))
    return dict(installed=installed,health=health(),notice=restriction(), active=active(), configured=PLIST.is_file(), database=date,
                reports=[dict(path=str(p), title="\n".join(p.read_text().splitlines()[:3])) for p in reports])


def probe(*args):
    try:
        result = call(*args,timeout=4)
        return result.stdout.strip() if result.returncode == 0 else ""
    except (OSError,subprocess.TimeoutExpired):
        return ""


def xprotect_info(key):
    try:
        data = json.loads(probe("/usr/bin/xprotect",key,"--json"))
        return data if isinstance(data,dict) else {}
    except ValueError:
        return {}


def xprotect_result():
    state = xprotect_info("status")
    version = str(xprotect_info("version").get("xprotect_bundle_version",""))
    flags = [state.get("xprotect_"+key+"_scans") for key in ("launch","background")]
    if any(flag is False for flag in flags):
        return "비활성 · " + " 및 ".join(label for label,flag in zip(("실행 시 검사","백그라운드 검사"),flags) if flag is False)
    if not all(flag is True for flag in flags) or not re.fullmatch(r"[0-9]{1,9}",version):
        return "확인 불가 · 검사 설정 또는 버전"
    result = f"실행 시·백그라운드 검사 활성 · {version}"
    snapshot = ROOT.parent / "xprotect-check.json"
    try:
        if snapshot.is_file() and not snapshot.is_symlink() and snapshot.stat().st_size < 4096:
            available = json.loads(snapshot.read_text()).get("xprotect_update_version")
            if re.fullmatch(r"[0-9]{1,9}",str(available)):
                date = datetime.fromtimestamp(snapshot.stat().st_mtime).strftime("%Y-%m-%d")
                result += f" · {date} 배포 조회 {available}"
                if int(available) > int(version):
                    result += " · 업데이트 필요"
    except (OSError,ValueError,AttributeError):
        pass
    return result


def tool_rows():
    rows = [("XProtect",xprotect_result())]
    for tool in ("clamscan","freshclam"):
        args = ["--database="+str(DB)] if tool=="clamscan" else [
            "--config-file="+str(ROOT/"freshclam.conf"),"--datadir="+str(DB)]
        output = probe(BIN/tool,*args,"--cvdcertsdir="+str(CERTS),"--version")
        match = re.match(r"ClamAV ([0-9.]+)/([0-9]+)(?:/|$)",output)
        detail = f"실행 확인 · {match[1]} · 서명 {match[2]}" if match else "확인 불가 · 실행 파일, 설정 또는 서명 확인"
        if tool=="freshclam" and restriction():
            detail += " · 갱신 불가 · 서버 요청 제한"
        rows.append((tool,detail))
    return rows


def main(args):
    if args == ["tool-report"]:
        for name,detail in tool_rows():
            print(f"| {name} | {detail} |")
        return 0
    if args == ["health"]:
        print("\n".join(health()))
        return 0
    if args == ["status"]:
        print(json.dumps(status(), ensure_ascii=False))
        return 0
    ROOT.mkdir(parents=True, exist_ok=True)
    with (ROOT / ".lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            raise ValueError("검사 또는 갱신이 진행 중입니다.")
        if args in (["scan"], ["weekly"]):
            code = scan(args == ["weekly"])
            print(status()["reports"][0]["title"])
            return code
        if args == ["update"]:
            print(update())
        elif args in (["enable"], ["disable"]):
            schedule(args == ["enable"])
            print("예약 등록 완료" if args == ["enable"] else "예약 해제 완료")
        else:
            raise ValueError("maru av status | update | scan | enable | disable | weekly")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except (OSError, ValueError, subprocess.TimeoutExpired, plistlib.InvalidFileException) as error:
        sys.exit(str(error))
