"""Downloads scans, user calendar scheduling and opt-in reversible isolation."""
from contextlib import contextmanager
from concurrent.futures import ThreadPoolExecutor
import ctypes
from datetime import date, datetime
import fcntl
import heapq
import json
import os
from pathlib import Path
import plistlib
import re
import stat
import subprocess
import sys
import tempfile
import time
import uuid
from xml.parsers.expat import ExpatError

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


def call(*args, timeout=30, stdin=subprocess.DEVNULL):
    return subprocess.run(args, capture_output=True, text=True, errors="replace", timeout=timeout,
                          stdin=stdin, env=dict(os.environ, LC_ALL="C"))


def check_path(path):
    # HOME is the trust boundary; never traverse redirected application directories.
    boundary = HOME if HOME in path.parents else ROOT.parent
    for item in (path, *path.parents):
        if item.is_symlink():
            raise ValueError("심볼릭 링크 경로를 사용할 수 없습니다: " + str(item))
        if item == boundary:
            break


def atomic_write(path, data):
    stream = tempfile.NamedTemporaryFile(dir=path.parent, delete=False)
    temp = Path(stream.name)
    try:
        with stream:
            stream.write(data)
        temp.replace(path)
    finally:
        temp.unlink(missing_ok=True)


def options(weekday=1, hour=9, minute=0, quarantine=0, notify=0):
    values = (weekday, hour, minute, quarantine, notify)
    ranges = (range(-1, 7), range(24), range(60), range(2), range(2))
    if any(type(n) is not int or n not in allowed for n, allowed in zip(values, ranges)):
        raise ValueError("요일 -1~6, 시 0~23, 분 0~59, 격리·알림 0 또는 1을 입력하세요.")
    return dict(weekday=weekday, hour=hour, minute=minute, quarantine=bool(quarantine), notify=bool(notify))


def specification(settings):
    calendar = dict(Hour=settings["hour"], Minute=settings["minute"])
    if settings["weekday"] != -1:
        calendar["Weekday"] = settings["weekday"]
    spec = dict(Label=LABEL, ProgramArguments=[str(APP), "--weekly-scan"],
                StartCalendarInterval=calendar, ProcessType="Background",
                LowPriorityIO=True, LimitLoadToSessionType="Aqua")
    flags = {"MARU_AV_" + key.upper(): "1" for key in ("quarantine", "notify") if settings[key]}
    if flags:
        spec["EnvironmentVariables"] = flags
    return spec


def saved_schedule():
    check_path(PLIST)
    try:
        info = PLIST.lstat()
    except FileNotFoundError:
        return None, None
    error = "다른 설정이 있는 예약 파일을 유지했습니다."
    if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1
            or info.st_mode & 0o022 or info.st_size > 16384):
        raise ValueError(error)
    raw = PLIST.read_bytes()
    try:
        spec = plistlib.loads(raw)
        calendar = spec["StartCalendarInterval"]
        flags = spec.get("EnvironmentVariables", {})
        settings = options(calendar.get("Weekday", -1), calendar["Hour"], calendar["Minute"],
                           int("MARU_AV_QUARANTINE" in flags), int("MARU_AV_NOTIFY" in flags))
        if plistlib.dumps(spec) != plistlib.dumps(specification(settings)):
            raise ValueError(error)
    except (KeyError, TypeError, AttributeError, ValueError, OverflowError, ExpatError, plistlib.InvalidFileException) as exc:
        raise ValueError(error) from exc
    return raw, settings


def active():
    result = call("/bin/launchctl", "print", DOMAIN + "/" + LABEL)
    if result.returncode:
        if result.returncode == 113 or "Could not find service" in result.stderr:
            return False
        raise ValueError(result.stderr or "예약 상태 확인 실패")
    lines = {line.strip() for line in result.stdout.splitlines()}
    if not {"path = " + str(PLIST), "program = " + str(APP), "--weekly-scan"} <= lines:
        raise ValueError("같은 이름의 다른 예약이 있습니다.")
    return True


def launch(action):
    result = call("/bin/launchctl", action, DOMAIN, PLIST)
    if result.returncode:
        raise ValueError(result.stderr or "예약 변경 실패")


def schedule(enable, settings=None):
    previous, _ = saved_schedule()
    if enable:
        check_path(APP)
        if not all(p.is_file() and os.access(p, os.X_OK) for p in (APP, BIN / "clamscan")):
            raise ValueError("사용자 응용 프로그램 폴더의 MARU와 ClamAV 설치를 확인하세요.")
        PLIST.parent.mkdir(parents=True, exist_ok=True)
    running = active()
    if running and previous is None:
        raise ValueError("같은 이름의 다른 예약이 있습니다.")
    desired = plistlib.dumps(specification(settings or options())) if enable else None
    if previous == desired and running == enable:
        return
    if running:
        launch("bootout")
    try:
        if not enable:
            PLIST.unlink()
        else:
            if previous != desired:
                atomic_write(PLIST, desired)
            launch("bootstrap")
    except (OSError, ValueError, subprocess.TimeoutExpired) as exc:
        try:
            if previous is None:
                PLIST.unlink(missing_ok=True)
            elif previous != desired:
                atomic_write(PLIST, previous)
            if running:
                launch("bootstrap")
        except (OSError, ValueError, subprocess.TimeoutExpired) as rollback:
            raise ValueError(f"{exc} · 이전 예약 복구 실패: {rollback}") from rollback
        raise


def _update_log():
    log = ROOT / "update.log"
    if log.is_symlink() or not log.is_file():
        return "", ""
    pattern = re.compile(r"cool-down until after: (\d{4}-\d\d-\d\d \d\d:\d\d:\d\d)")
    warning = "서명 갱신 기록(update.log) 일부를 읽을 수 없습니다. 서명 갱신 결과를 확인하세요."
    notice = ""
    with log.open(encoding="utf-8", errors="replace") as stream:
        for line in stream:
            if "\ufffd" in line:
                notice = warning
            match = pattern.search(line)
            if match:
                try:
                    until = datetime.fromisoformat(match[1])
                except ValueError:
                    notice = warning
                    continue
                if until > datetime.now():
                    return "서명 서버 요청 제한 · " + match[1] + " 이후 갱신 가능", notice
    return "", notice


def restriction():
    wait, _ = _update_log()
    return wait


def update():
    wait = restriction()
    if wait:
        raise ValueError(wait)
    check_path(DB)
    DB.mkdir(parents=True, exist_ok=True)
    conf = ROOT / "freshclam.conf"
    check_path(conf)
    if not conf.exists():
        with conf.open("x") as f:
            f.write("DatabaseMirror database.clamav.net\n")
    result = call(BIN / "freshclam", "--config-file=" + str(conf), "--datadir=" + str(DB),
                  "--cvdcertsdir=" + str(CERTS), "--stdout", timeout=600)
    atomic_write(ROOT / "update.log", (result.stdout + result.stderr).encode())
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


def download_path(name):
    path = Path(name)
    relative = path.relative_to(TARGET)
    if not relative.parts or ".." in relative.parts or str(path) != name or not name.isprintable():
        raise ValueError("다운로드 경로 확인 필요")
    return relative


@contextmanager
def download_parent(relative):
    flags = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW
    fd = os.open(TARGET, flags)
    try:
        for part in relative.parts[:-1]:
            child = os.open(part, flags, dir_fd=fd)
            os.close(fd)
            fd = child
        yield fd
    finally:
        os.close(fd)


def move_exclusive(src_fd, src, dst_fd, dst):
    # macOS renameatx_np(RENAME_EXCL) never replaces a concurrently created file.
    rename = ctypes.CDLL(None, use_errno=True).renameatx_np
    if rename(src_fd, os.fsencode(src), dst_fd, os.fsencode(dst), 0x00000004):
        error = ctypes.get_errno()
        raise OSError(error, os.strerror(error))


def identity(info):
    if not stat.S_ISREG(info.st_mode) or info.st_nlink != 1 or info.st_uid != os.getuid():
        raise ValueError("사용자 소유의 단일 일반 파일이 아닙니다.")
    return [info.st_dev, info.st_ino, info.st_size, info.st_mtime_ns]


def isolate(path, signature, timeout):
    relative = download_path(path)
    with download_parent(relative) as parent:
        fd = os.open(relative.name, os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK, dir_fd=parent)
        with os.fdopen(fd, "rb") as stream:
            fingerprint = identity(os.fstat(fd))
            # Never act on paths in scanner text alone: recheck the pinned file as stdin.
            result = call(BIN / "clamscan", "--database=" + str(DB), "--cvdcertsdir=" + str(CERTS),
                          "--no-summary", "--infected", "--heuristic-alerts=no", "-",
                          stdin=stream, timeout=timeout)
            if (result.returncode != 1 or result.stderr.strip()
                    or result.stdout.strip() != f"stdin: {signature} FOUND"):
                raise ValueError("동일한 서명으로 재확인되지 않음")
            vault = ROOT / "quarantine"
            check_path(vault)
            vault.mkdir(mode=0o700, exist_ok=True)
            key = uuid.uuid4().hex
            folder = vault / key
            folder.mkdir(mode=0o700)
            record = dict(id=key, path=path, signature=signature, identity=fingerprint,
                          date=datetime.now().strftime("%Y-%m-%d %H:%M"))
            metadata = folder / "record.json"
            try:
                atomic_write(metadata, json.dumps(record).encode())
                dest = os.open(folder, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
                try:
                    current = os.stat(relative.name, dir_fd=parent, follow_symlinks=False)
                    if identity(current) != fingerprint:
                        raise ValueError("재검사 중 파일 변경")
                    move_exclusive(parent, relative.name, dest, "payload")
                finally:
                    os.close(dest)
            except (ValueError, OSError):
                metadata.unlink(missing_ok=True)
                folder.rmdir()
                raise


def quarantine(output):
    hits = re.findall(r"^(.+): ([A-Za-z0-9_.-]+) FOUND$", output, re.M)
    total = re.findall(r"^Infected files:\s*(\d+)\s*$", output, re.M)
    if (total != [str(len(hits))] or not hits or "WARNING:" in output or "ERROR:" in output
            or re.search(r" ERROR$|^Total errors:\s*[1-9]", output, re.M)):
        return "격리 보류 · 검사 결과 확인 필요"
    moved = 0
    deadline = time.monotonic() + 300
    for path, signature in hits:
        remaining = deadline - time.monotonic()
        if remaining <= 0:
            break
        if signature.lower().startswith(("heuristics.", "pua.", "phishing.")) or signature.endswith(".UNOFFICIAL"):
            continue
        try:
            isolate(path, signature, min(remaining, 60))
            moved += 1
        except (OSError, ValueError, subprocess.TimeoutExpired):
            continue
    return f"격리 {moved}개 · 보류 {len(hits) - moved}개"


def quarantine_record(key):
    if not re.fullmatch("[a-f0-9]{32}", key):
        raise ValueError("잘못된 격리 번호")
    folder = ROOT / "quarantine" / key
    metadata = folder / "record.json"
    check_path(metadata)
    info = metadata.lstat()
    if (not stat.S_ISREG(info.st_mode) or info.st_uid != os.getuid() or info.st_nlink != 1
            or info.st_mode & 0o022 or info.st_size > 65536):
        raise ValueError("격리 기록 확인 필요")
    record = json.loads(metadata.read_bytes())
    if (not isinstance(record, dict) or record.get("id") != key
            or not all(isinstance(record.get(k), str) for k in ("path", "signature", "date"))
            or record.get("identity") != identity((folder / "payload").lstat())):
        raise ValueError("격리 파일이 변경되었습니다.")
    download_path(record["path"])
    return record


def quarantined():
    vault = ROOT / "quarantine"
    if vault.is_symlink():
        return []
    records = []
    for folder in vault.glob("*"):
        try:
            records.append(quarantine_record(folder.name))
        except (ValueError, OSError):
            continue
    return sorted(records, key=lambda r: r["date"], reverse=True)


def restore(key):
    record = quarantine_record(key)
    relative = download_path(record["path"])
    folder = ROOT / "quarantine" / key
    with download_parent(relative) as parent:
        source = os.open(folder, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
        try:
            if identity(os.stat("payload", dir_fd=source, follow_symlinks=False)) != record["identity"]:
                raise ValueError("격리 파일이 변경되었습니다.")
            move_exclusive(source, "payload", parent, relative.name)
        except FileExistsError as exc:
            raise ValueError("원래 위치에 다른 파일이 있어 복원하지 않았습니다.") from exc
        finally:
            os.close(source)
    (folder / "record.json").unlink()
    folder.rmdir()


def notify(message):
    script = ('on run argv\n display notification (item 1 of argv) '
              'with title "MARU WorkBench · 정기 검사"\nend run')
    try:
        return call("/usr/bin/osascript", "-e", script, message, timeout=10).returncode == 0
    except (OSError, subprocess.TimeoutExpired):
        return False


def scan(weekly=False):
    settings = options()
    if weekly:
        _, saved = saved_schedule()
        settings = saved or settings
    check_path(REPORTS)
    check_path(DB)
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
    action = "격리 없음"
    if settings["quarantine"] and code == 1:
        action = quarantine(output)
    if settings["notify"] and not notify(title + " · " + action):
        refresh += " · 알림 전송 불가"
    text = f"{now:%Y-%m-%d %H:%M %Z} · {kind} 검사\n{title}\n{refresh} · {action}\n"
    text += f"대상 {TARGET} · 삭제 없음\n\n{output}"
    atomic_write(report, text.encode())
    return code if code else (2 if "실패" in refresh or "미완료" in title else 0)


def report_date(name):
    if not re.match(r"[0-9]{8}-", name):
        return None
    try:
        return date(int(name[:4]), int(name[4:6]), int(name[6:8]))
    except ValueError:
        return None


def _history():
    check_path(REPORTS)
    check_path(DB)
    headers = []
    try:
        with os.scandir(REPORTS) as entries:
            names = heapq.nlargest(30, (item.name for item in entries if item.name.endswith(".txt")
                                       and report_date(item.name) is not None and item.is_file(follow_symlinks=False)))
    except FileNotFoundError:
        names = []
    for name in names:
        path = REPORTS / name
        info = path.lstat()
        if not stat.S_ISREG(info.st_mode):
            continue
        with path.open(errors="replace") as stream:
            headers.append((path, info.st_mtime, *(stream.readline(1024).rstrip() for _ in range(3))))
    modified = None
    for path in DB.glob("daily.c[lv]d"):
        try:
            info = path.lstat()
        except FileNotFoundError:
            continue  # freshclam may rotate the daily database during a read.
        if stat.S_ISREG(info.st_mode) and (modified is None or info.st_mtime > modified):
            modified = info.st_mtime
    return headers, modified


def scan_kind(title):
    title = title.strip()
    if re.fullmatch(r"[1-9][0-9]*개 검사 · 탐지 없음", title):
        return "clear"
    if title.startswith("탐지 또는"):
        return "alert"
    if title == "검사한 파일 없음":
        return "empty"
    return "partial"


def _health(headers, modified):
    results = {"clear":0,"alert":0,"empty":0,"partial":0}
    failed = 0
    weekly = None
    now = time.time()
    for _, timestamp, first, title, notice in headers:
        if weekly is None and "정기 검사" in first:
            weekly = int((now-timestamp)//86400)
        results[scan_kind(title)] += 1
        failed += int("실패" in notice)
    age = int((now-modified)//3600) if modified is not None else None
    lines = [f"최근 {sum(results.values())}건 · 탐지 없음 {results['clear']} · 탐지 또는 한도 초과 {results['alert']}",
             f"대상 없음 {results['empty']} · 미완료 {results['partial']} · 갱신 실패 {failed}",
             "최근 정기 검사 시도 · "+(str(weekly)+"일 전" if weekly is not None else "기록 없음"),
             "서명 파일 수정 경과 · "+(str(age)+"시간" if age is not None else "파일 없음")]
    if age is None or age<0 or age>=72:
        lines.append("서명 파일 상태 확인 필요")
    if weekly is None or weekly>=8:
        lines.append("정기 검사 예약과 실행 기록 확인 필요")
    return lines


def health():
    return _health(*_history())


def _network_health():
    headers, modified = _history()
    latest = "기록 없음"
    if headers:
        _, _, date, title, notice = headers[0]
        refresh = "서명 갱신 실패" if "실패" in notice else notice.partition(" · ")[0]
        latest = " · ".join(filter(None, (date, title, refresh)))
    return [latest, *_health(headers, modified)]


def status():
    headers, modified = _history()
    reports = [dict(path=str(path), title="\n".join(lines)) for path, _, *lines in headers]
    date = datetime.fromtimestamp(modified).strftime("%Y-%m-%d %H:%M") if modified is not None else "설치 필요"
    installed = all((BIN/tool).is_file() and os.access(BIN/tool,os.X_OK) for tool in ("clamscan","freshclam"))
    notice = "\n".join(filter(None, _update_log()))
    saved, running = None, False
    try:
        _, saved = saved_schedule()
        running = active()
    except (OSError, ValueError, subprocess.TimeoutExpired) as error:
        notice = "\n".join(filter(None, [notice, str(error)]))
    return dict(installed=installed, health=_health(headers, modified), notice=notice, active=running,
                configured=saved is not None, database=date, reports=reports,
                schedule=saved or options(), quarantined=quarantined())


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


def _tool_row(tool):
    if tool == "XProtect":
        return tool, xprotect_result()
    args = ["--database="+str(DB)] if tool=="clamscan" else [
        "--config-file="+str(ROOT/"freshclam.conf"),"--datadir="+str(DB)]
    output = probe(BIN/tool,*args,"--cvdcertsdir="+str(CERTS),"--version")
    match = re.match(r"ClamAV ([0-9.]+)/([0-9]+)(?:/|$)",output)
    detail = f"실행 확인 · {match[1]} · 서명 {match[2]}" if match else "확인 불가 · 실행 파일, 설정 또는 서명 확인"
    if tool=="freshclam" and restriction():
        detail += " · 갱신 불가 · 서버 요청 제한"
    return tool, detail


def tool_rows():
    with ThreadPoolExecutor(max_workers=3) as pool:
        return list(pool.map(_tool_row, ("XProtect", "clamscan", "freshclam")))


def main(args):
    if args == ["tool-report"]:
        for name,detail in tool_rows():
            print(f"| {name} | {detail} |")
        return 0
    if args in (["health"], ["network-health"]):
        print("\n".join(health() if args == ["health"] else _network_health()))
        return 0
    if args == ["status"]:
        print(json.dumps(status(), ensure_ascii=False))
        return 0
    check_path(ROOT / ".lock")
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
        elif len(args) == 2 and args[0] == "restore":
            restore(args[1])
            print("원래 위치로 복원 완료")
        elif args == ["disable"]:
            schedule(False)
            print("예약 해제 완료")
        elif args[:1] == ["enable"] and len(args) in (1, 6):
            schedule(True, options(*map(int, args[1:])))
            print("예약 등록 완료")
        else:
            raise ValueError("maru av status | update | scan | enable [요일(-1 매일, 0 일~6 토) 시 분 격리(0|1) 알림(0|1)] | disable | weekly | restore ID")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except (OSError, ValueError, subprocess.TimeoutExpired, plistlib.InvalidFileException) as error:
        sys.exit(str(error))
