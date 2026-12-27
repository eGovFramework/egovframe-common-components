"""Local continuity checklist. No account access, imports, or remote status probes."""
from contextlib import ExitStack, contextmanager
from datetime import date, datetime, timedelta, timezone
import fcntl
import json
import os
from pathlib import Path
import stat
import sys
import uuid

sys.dont_write_bytecode = True
sys.path.insert(0, str(Path(__file__).resolve().parent))
import network

ROOT = network.ROOT / "office"
APPS = [Path("/Applications"), network.HOME / "Applications"]
NAMES = {"outlook": "Outlook", "proton": "Proton", "google": "Google"}
SERVICES = {
    "outlook": [
        ("mail", "Outlook 메일", "outlook.office.com/mail/", "Microsoft Outlook"),
        ("people", "Outlook 연락처", "outlook.office.com/people/", None),
        ("calendar", "Outlook 일정", "outlook.office.com/calendar/", None)],
    "proton": [
        ("proton-mail", "Proton Mail", "mail.proton.me/", "Proton Mail"),
        ("proton-calendar", "Proton Calendar", "calendar.proton.me/", None),
        ("proton-pass", "Proton Pass", "pass.proton.me/", "Proton Pass"),
        ("proton-drive", "Proton Drive", "drive.proton.me/", "Proton Drive")],
    "google": [
        ("gmail", "Gmail", "mail.google.com/", None),
        ("contacts", "Google 연락처", "contacts.google.com/", None),
        ("google-calendar", "Google Calendar", "calendar.google.com/", None),
        ("google-drive", "Google Drive", "drive.google.com/", "Google Drive")]
}
CHECKS = {
    "outlook": [("login", "Outlook에 로그인하고 업무용 받은 편지함을 열 수 있습니다."),
                ("people", "주 연락처 목록을 조회할 수 있습니다."),
                ("calendar", "캘린더의 일정과 시간대를 확인했습니다.")],
    "proton": [("access", "Outlook 없이 Proton Mail에 로그인할 수 있습니다."),
               ("pass", "Proton Pass에 접근하고 별도 복구 수단을 확인했습니다."),
               ("drive", "Proton Drive에서 시험 파일을 내려받아 열었습니다."),
               ("calendar", "대체 캘린더에서 시험 일정을 확인했습니다.")],
    "google": [("access", "주 계정 없이 복구용 Google 계정에 로그인할 수 있습니다."),
               ("people", "복구용 연락처에서 시험 연락처를 가져와 확인했습니다."),
               ("calendar", "복구용 캘린더에서 시험 일정과 시간대를 확인했습니다."),
               ("drive", "Google Drive에서 시험 파일을 복원하고 내용을 확인했습니다."),
               ("return", "원래 업무 환경으로 돌아와 중복을 확인하고 시험 자료를 정리했습니다.")]
}


CHECK_IDS = {provider + "." + item for provider, items in CHECKS.items() for item, _ in items}
STORE_ERROR = "업무 점검 기록의 저장 위치와 권한을 확인하세요."
STATE_ERROR = "업무 점검 기록의 형식이 올바르지 않습니다. 기존 파일을 확인하세요."
READ = os.O_RDONLY | os.O_NOFOLLOW | os.O_NONBLOCK


def _directory(stack, parent, name, *, exclusive=False):
    try:
        os.mkdir(name, 0o700, dir_fd=parent)
    except FileExistsError:
        if exclusive:
            raise
    fd = os.open(name, READ | os.O_DIRECTORY, dir_fd=parent)
    stack.callback(os.close, fd)
    info = os.fstat(fd)
    if info.st_uid != os.getuid() or info.st_mode & 0o022 or info.st_dev != os.fstat(parent).st_dev:
        raise ValueError(STORE_ERROR)
    return fd


def _private(info):
    if (not stat.S_ISREG(info.st_mode) or info.st_nlink != 1
            or info.st_uid != os.getuid() or info.st_mode & 0o077):
        raise ValueError(STORE_ERROR)


@contextmanager
def _profile(key):
    # Keep the lock and every profile operation anchored to the same directories.
    try:
        with ExitStack() as stack:
            root = os.open(network.HOME, READ | os.O_DIRECTORY)
            stack.callback(os.close, root)
            for part in ROOT.relative_to(network.HOME).parts:
                root = _directory(stack, root, part)
            flags = os.O_RDWR | os.O_CREAT | os.O_NOFOLLOW | os.O_NONBLOCK
            lock = os.open(".lock", flags, 0o600, dir_fd=root)
            stack.callback(os.close, lock)
            _private(os.fstat(lock))
            fcntl.flock(lock, fcntl.LOCK_EX)
            yield _directory(stack, root, key)
    except OSError:
        raise ValueError(STORE_ERROR) from None


def _stamp(info):
    return info.st_dev, info.st_ino, info.st_ctime_ns, info.st_size


def _state_info(directory):
    try:
        info = os.stat("state.json", dir_fd=directory, follow_symlinks=False)
    except FileNotFoundError:
        return None
    _private(info)
    return info


def _unique_object(pairs):
    obj = dict(pairs)
    if len(obj) != len(pairs):
        raise ValueError
    return obj


def _load(directory, initial):
    previous = _state_info(directory)
    if previous is None:
        return {"selected": initial, "checks": {}}, None
    if not 0 < previous.st_size <= 4096:
        raise ValueError(STATE_ERROR)
    with os.fdopen(os.open("state.json", READ, dir_fd=directory), "rb") as stream:
        info = os.fstat(stream.fileno())
        if _stamp(info) != _stamp(previous):
            raise ValueError(STORE_ERROR)
        data = stream.read(info.st_size)
    try:
        state = json.loads(data.decode(), object_pairs_hook=_unique_object)
        if (len(data) != info.st_size or not isinstance(state, dict)
                or state.keys() != {"selected", "checks"} or state["selected"] not in NAMES
                or not isinstance(state["checks"], dict) or not state["checks"].keys() <= CHECK_IDS):
            raise ValueError
        for record in state["checks"].values():
            if (not isinstance(record, dict) or record.keys() != {"date", "result"}
                    or record["result"] not in ("pass", "fail")
                    or date.fromisoformat(record["date"]).isoformat() != record["date"]):
                raise ValueError
    except (ValueError, TypeError, RecursionError):
        raise ValueError(STATE_ERROR) from None
    return state, _stamp(previous)


def _save(directory, state, previous):
    name = uuid.uuid4().hex + ".tmp"
    flags = os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW
    fd = os.open(name, flags, 0o600, dir_fd=directory)
    try:
        with os.fdopen(fd, "w") as stream:
            json.dump(state, stream)
        current = _state_info(directory)
        if (current and _stamp(current)) != previous:
            raise ValueError(STORE_ERROR)
        os.replace(name, "state.json", src_dir_fd=directory, dst_dir_fd=directory)
    finally:
        try:
            os.unlink(name, dir_fd=directory)
        except FileNotFoundError:
            pass


def policy(key):
    rc, out, _ = network.run(network.BASE / "repositories", "show", "chezmoi-dotfiles")
    try:
        lines = out.splitlines()
        if rc or lines[0] != "연결됨":
            raise ValueError()
        src = Path(lines[1]) / "docs/maru-office-v1.json"
        if src.is_symlink() or src.stat().st_size > 4096:
            raise ValueError()
        cfg = json.loads(src.read_text())
        roles = [cfg[k] for k in ("primary", "alternate", "recovery")]
        days = cfg["reviewDays"]
        allowed = cfg["profiles"][key]["openServices"]
        if (type(cfg["version"]) is not int or cfg["version"] != 1 or
                sorted(roles) != sorted(NAMES) or type(allowed) is not bool or
                type(days) is not int or not 1 <= days <= 365):
            raise ValueError()
        return roles, days, key == "personal" and allowed, True
    except (ValueError, TypeError, KeyError, IndexError, OSError):
        return list(NAMES), 90, False, False


def app_path(name):
    if name:
        for base in APPS:
            folder = base / (name + ".app")
            if (folder / "Contents/Info.plist").is_file() and not folder.is_symlink():
                return folder
    return None


def samples(directory, key):
    path = ROOT / key / "samples" / ("MARU-" + uuid.uuid4().hex)
    now = datetime.now(timezone.utc)
    start = (now + timedelta(days=7)).replace(hour=1, minute=0)
    stamp = "%Y%m%dT%H%M%SZ"
    files = {
        "maru.vcf": ["BEGIN:VCARD","VERSION:3.0","N:Test;MARU;;;","FN:MARU Test",
                     "EMAIL:maru@example.invalid","END:VCARD"],
        "maru.ics": ["BEGIN:VCALENDAR","VERSION:2.0","PRODID:-//MARU//Practice//KO","BEGIN:VEVENT",
                     "UID:" + path.name + "@example.invalid", "DTSTAMP:" + now.strftime(stamp),
                     "DTSTART:" + start.strftime(stamp), "DTEND:" + (start + timedelta(minutes=15)).strftime(stamp),
                     "SUMMARY:MARU 복구 연습","END:VEVENT","END:VCALENDAR"],
        "maru.txt": ["MARU 복구 연습용 문서", path.name, "다시 내려받은 파일에서 위 식별자를 비교하세요."]}
    with ExitStack() as stack:
        parent = _directory(stack, directory, "samples")
        folder = _directory(stack, parent, path.name, exclusive=True)
        for name, lines in files.items():
            fd = os.open(name, os.O_WRONLY | os.O_CREAT | os.O_EXCL, 0o600, dir_fd=folder)
            with os.fdopen(fd, "wb") as stream:
                stream.write(("\r\n".join(lines) + "\r\n").encode())
    return path


def review(record, days):
    if not record:
        return "미점검"
    when = date.fromisoformat(record["date"])
    if record["result"] == "fail":
        return "조치 필요"
    if record["result"] != "pass" or not 0 <= (date.today() - when).days < days:
        return "재점검"
    return "확인"


def execute(args):
    key, net = network.read_profile()
    if len(args) == 2 and args[0] == "summary":
        if args[1] != key:
            raise ValueError("프로필 변경 중")
        args = ["summary"]
    roles, days, enabled, valid = policy(key)
    valid = valid and net["valid"]
    enabled = enabled and valid
    note = ""
    with _profile(key) as directory:
        state, previous = _load(directory, roles[0])
        checks = state["checks"]
        if len(args) == 2 and args[0] == "select" and args[1] in NAMES:
            state["selected"] = args[1]
            _save(directory, state, previous)
        elif len(args) == 4 and args[0] == "check" and args[1] in NAMES:
            _, provider, item, result = args
            ident = provider + "." + item
            if ident not in CHECK_IDS or result not in ("pass", "fail", "reset"):
                raise ValueError("점검 항목 또는 결과를 확인하세요.")
            if result == "reset":
                checks.pop(ident, None)
            else:
                checks[ident] = dict(date=date.today().isoformat(), result=result)
            _save(directory, state, previous)
        elif len(args) == 3 and args[0] == "open":
            if not enabled:
                raise ValueError("현재 프로필에서 서비스 열기가 제한됩니다.")
            choices = {s[0]:s for group in SERVICES.values() for s in group}
            if args[1] not in choices or args[2] not in ("app","web"):
                raise ValueError("지원하지 않는 서비스입니다.")
            _, _, domain, app = choices[args[1]]
            target = "https://" + domain if args[2] == "web" else app_path(app)
            if not target or network.run("/usr/bin/open", target)[0]:
                raise ValueError("서비스를 열 수 없습니다. 설치 상태를 확인하세요.")
        elif args == ["samples"]:
            note = str(samples(directory, key))
        elif args not in (["status"], ["summary"]):
            raise ValueError("maru office status | select <서비스> | check <서비스> <항목> pass/fail/reset | open <ID> web/app | samples")
    groups = []
    for name, role in zip(roles, ("주 업무", "대체 업무", "재해복구")):
        rows = []
        for item, label in CHECKS[name]:
            rec = checks.get(name + "." + item, {})
            rows.append(dict(id=item, label=label, status=review(rec, days), date=rec.get("date","")))
        links = [dict(id=i, label=l, domain=d, installed=bool(app_path(a)), native=bool(a))
                 for i,l,d,a in SERVICES[name]]
        groups.append(dict(id=name, role=role, name=NAMES[name], links=links, checks=rows,
                           passed=sum(r["status"] == "확인" for r in rows)))
    if args == ["summary"]:
        return " · ".join(g["name"] + " " + str(g["passed"]) + "/" + str(len(g["checks"])) for g in groups)
    return json.dumps(dict(selected=state["selected"], profile=network.LABELS[key], enabled=enabled,
                           valid=valid, days=days, groups=groups, samples=note), ensure_ascii=False)


def main(args):
    print(execute(args or ["status"]))


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except (OSError, ValueError, KeyError, TypeError) as error:
        sys.exit(str(error))
