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


def status():
    reports = sorted(REPORTS.glob("*.txt"), reverse=True)[:30]
    dates = [p.stat().st_mtime for p in DB.glob("daily.c[lv]d")]
    date = datetime.fromtimestamp(max(dates)).strftime("%Y-%m-%d %H:%M") if dates else "설치 필요"
    return dict(notice=restriction(), active=active(), configured=PLIST.is_file(), database=date,
                reports=[dict(path=str(p), title="\n".join(p.read_text().splitlines()[:3])) for p in reports])


def main(args):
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
