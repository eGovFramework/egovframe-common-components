"""Local continuity checklist. No account access, imports, or remote status probes."""
from datetime import date, datetime, timedelta, timezone
import fcntl
import json
import os
from pathlib import Path
import sys
import tempfile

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


def samples(directory):
    directory.mkdir(parents=True, exist_ok=True)
    path = Path(tempfile.mkdtemp(prefix="MARU-", dir=directory))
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
    for name, lines in files.items():
        (path / name).write_bytes(("\r\n".join(lines) + "\r\n").encode())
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
    dest = ROOT / key
    dest.mkdir(parents=True, exist_ok=True)
    file = dest / "state.json"
    state = json.loads(file.read_text()) if file.exists() else {"selected":roles[0], "checks":{}}
    checks = state["checks"]
    note = ""
    if len(args) == 2 and args[0] == "select" and args[1] in NAMES:
        state["selected"] = args[1]
        network.atomic(file, json.dumps(state))
    elif len(args) == 4 and args[0] == "check" and args[1] in NAMES:
        _, provider, item, result = args
        if item not in dict(CHECKS[provider]) or result not in ("pass", "fail", "reset"):
            raise ValueError("점검 항목 또는 결과를 확인하세요.")
        ident = provider + "." + item
        if result == "reset":
            checks.pop(ident, None)
        else:
            checks[ident] = dict(date=date.today().isoformat(), result=result)
        network.atomic(file, json.dumps(state))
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
        note = str(samples(dest / "samples"))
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
    ROOT.mkdir(parents=True, exist_ok=True)
    with (ROOT / ".lock").open("a") as lock:
        fcntl.flock(lock, fcntl.LOCK_EX)
        print(execute(args or ["status"]))


if __name__ == "__main__":
    try:
        main(sys.argv[1:])
    except (OSError, ValueError, KeyError, TypeError) as error:
        sys.exit(str(error))
