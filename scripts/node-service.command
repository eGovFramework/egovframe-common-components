#!/usr/bin/python3 -I
"""현장 관리자 전용. 사용자 앱이나 배포 폴더에서 관리자 권한으로 실행하지 않는다."""
from contextlib import contextmanager
import ctypes
import fcntl
import grp
import hashlib
import json
import os
from pathlib import Path
import plistlib
import pwd
import re
import shutil
import stat
import subprocess
import sys
import tempfile
import time
import uuid
from xml.parsers.expat import ExpatError


LABEL = "local.maru.workbench.node"
USER = "_marunode"
LEAF = "80d6a63714d443d06a8322bbd2e62f3aa7860f3f3d9e874432362a3ae899d4b4"
ADMIN = Path("/private/var/root/maru-node")
BINARY = Path("/Library/PrivilegedHelperTools") / LABEL
PLIST = Path("/Library/LaunchDaemons") / (LABEL + ".plist")
BASE = Path("/Library/Application Support/MARU WorkBench Node")
ACTIONS = ("install", "update", "remove", "recover", "reset-budget")
TERMINAL = "/System/Applications/Utilities/Terminal.app/Contents/MacOS/Terminal"


def require(ok, message):
    if not ok:
        raise ValueError(message)


def run(*args):
    return subprocess.run(args, stdin=subprocess.DEVNULL, capture_output=True, timeout=15,
                          cwd="/", text=True, encoding="utf-8", errors="replace",
                          env={"PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C",
                               "HOME": "/private/var/root"})


def apple_terminal(pid):
    # Compare the kernel's executable path, not an argv[0] chosen by the caller.
    path = ctypes.create_string_buffer(4096)
    proc = ctypes.CDLL("/usr/lib/libproc.dylib")
    return proc.proc_pidpath(pid, path, len(path)) > 0 and path.value == os.fsencode(TERMINAL)


def local_operator():
    require(sys.platform == "darwin" and os.getuid() == os.geteuid() == 0 and
            sys.flags.isolated and sys.flags.no_site and sys.flags.dont_write_bytecode and
            sys.stdin.isatty() and sys.stdout.isatty(), "현장 관리자 전용 실행 절차를 이용하세요.")
    owner = os.stat("/dev/console").st_uid
    console = pwd.getpwuid(owner)
    require(owner >= 501 and 80 in os.getgrouplist(console.pw_name, console.pw_gid),
            "콘솔에 로그인한 관리자가 필요합니다.")
    # A pseudo-terminal alone is not evidence of a local session (e.g. SSH).
    pid = os.getppid()
    for _ in range(16):
        if pid <= 1:
            break
        result = run("/bin/ps", "-p", str(pid), "-o", "ppid=,uid=")
        fields = result.stdout.split()
        if result.returncode or len(fields) != 2 or fields[1] not in ("0", str(owner)):
            break
        if fields[1] == str(owner) and apple_terminal(pid):
            return
        if not fields[0].isdigit():
            break
        pid = int(fields[0])
    raise ValueError("이 Mac의 관리자 계정에서 Apple 터미널을 직접 열어 실행하세요.")


def account():
    try:
        info, group = pwd.getpwnam(USER), grp.getgrnam(USER)
    except KeyError as error:
        raise ValueError("기존 전용 계정과 그룹이 필요합니다.") from error
    uid, gid = info.pw_uid, info.pw_gid
    require(info.pw_name == group.gr_name == USER and 200 <= uid < 500 and
            200 <= gid < 500 and gid == group.gr_gid and not set(group.gr_mem) - {USER} and
            pwd.getpwuid(uid).pw_name == grp.getgrgid(gid).gr_name == USER and
            info.pw_dir == "/var/empty" and info.pw_shell in ("/usr/bin/false", "/sbin/nologin") and
            set(os.getgrouplist(USER, gid)) <= {gid, 12, 61},
            "전용 비로그인 계정과 그룹·권한을 확인하세요.")
    # Check the local directory node, not just the effective search path.
    for path, expected in (("/Users/", {"UniqueID": uid, "PrimaryGroupID": gid}),
                           ("/Groups/", {"PrimaryGroupID": gid})):
        result = run("/usr/bin/dscl", "-plist", ".", "-read", path + USER, *expected)
        require(result.returncode == 0, "로컬 계정과 그룹을 확인하세요.")
        try:
            record = plistlib.loads(result.stdout.encode())
        except (plistlib.InvalidFileException, ExpatError) as error:
            raise ValueError("로컬 계정과 그룹을 확인할 수 없습니다.") from error
        require(isinstance(record, dict) and all(record.get("dsAttrTypeStandard:" + key) == [str(value)]
                                                 for key, value in expected.items()),
                "전용 로컬 계정 또는 그룹이 일치하지 않습니다.")
    return uid, gid


def present(path):
    try:
        path.lstat()
        return True
    except FileNotFoundError:
        return False


def secure(path, mode=None, *, directory=False, owner=(0, 0)):
    st = path.lstat()
    kind = stat.S_ISDIR(st.st_mode) if directory else stat.S_ISREG(st.st_mode) and st.st_nlink == 1
    # System ancestors may use group admin, but must not grant write access.
    rights = (st.st_uid == 0 and not st.st_mode & 0o022 if mode is None else
              (st.st_uid, st.st_gid) == owner and stat.S_IMODE(st.st_mode) == mode)
    require(kind and rights, "설치 경로의 종류·소유자·권한 또는 링크를 확인하세요.")
    acl = run("/bin/ls", "-lde", path)
    lines = acl.stdout.splitlines()
    require(not acl.returncode and lines and all(" deny " in line and " allow " not in line
                                                for line in lines[1:]), "설치 경로의 ACL을 확인하세요.")
    return st


def ancestors(path):
    for parent in reversed(path.parents):
        secure(parent, directory=True)


@contextmanager
def maintenance_lock():
    fd = os.open(ADMIN, os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        yield
    finally:
        os.close(fd)


def daemon():
    return plistlib.dumps(dict(Label=LABEL, ProgramArguments=[str(BINARY)], UserName=USER,
                                GroupName=USER, RunAtLoad=True, StartInterval=60, ThrottleInterval=30,
                                ProcessType="Background", WorkingDirectory="/", Umask=0o022))


def digest(path):
    h = hashlib.sha256()
    with path.open("rb") as fp:
        for block in iter(lambda: fp.read(128 * 1024), b""):
            h.update(block)
    return h.hexdigest()


def signed(path, mode=0o755):
    secure(path, mode)
    result = run("/usr/bin/codesign", "--verify", "--all-architectures", "--strict",
                 '-R=identifier "' + LABEL + '" and certificate leaf = H"fa0c3403b8a58f21aa4c3ce724ba94d19eb4c3bd"', path)
    require(result.returncode == 0, "노드 실행 파일의 서명과 식별 조건이 일치하지 않습니다.")
    with tempfile.TemporaryDirectory(dir=ADMIN) as tmp:
        result = run("/usr/bin/codesign", "--display", "--extract-certificates=" + tmp + "/cert", path)
        leaf = Path(tmp) / "cert0"
        require(not result.returncode and leaf.is_file() and digest(leaf) == LEAF,
                "노드 실행 파일의 배포 인증서가 일치하지 않습니다.")
    return digest(path)


def check_plist(path):
    secure(path, 0o644)
    require(path.read_bytes() == daemon(), "다른 서비스 설정은 변경하지 않습니다.")


def write(path, content, mode):
    with path.open("xb") as fp:
        fp.write(content)
        fp.flush()
        os.fchmod(fp.fileno(), mode)
        os.fsync(fp.fileno())
    secure(path, mode)


def copy_probe(source, target, expected):
    with source.open("rb") as src, target.open("xb") as dest:
        shutil.copyfileobj(src, dest)
        dest.flush()
        os.fchmod(dest.fileno(), 0o755)
        os.fsync(dest.fileno())
    require(signed(target) == expected, "노드 실행 파일 사본 검증 실패")


def recovery_id():
    return (str(uuid.uuid4()) + "\n").encode("ascii")


def storage(owner, create):
    if create and not present(BASE):
        # Never follow, chown, read or remove entries inside the worker's directory.
        with tempfile.TemporaryDirectory(dir=ADMIN) as tmp:
            root = Path(tmp) / "node"
            root.mkdir()
            root.chmod(0o755)
            write(root / "recovery", recovery_id(), 0o644)
            state = root / "state"
            state.mkdir()
            os.chown(state, *owner)
            state.chmod(0o755)
            root.rename(BASE)
    secure(BASE, 0o755, directory=True)
    secure(BASE / "state", 0o755, directory=True, owner=owner)
    epoch = BASE / "recovery"
    secure(epoch, 0o644)
    require(re.fullmatch(rb"[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}\n", epoch.read_bytes()),
            "복구 승인 표식을 확인하세요.")


def registration():
    result = run("/bin/launchctl", "print", "system/" + LABEL)
    if result.returncode:
        require(result.returncode == 113 and "Could not find service" in result.stderr and LABEL in result.stderr,
                "서비스 등록 여부를 확인할 수 없습니다.")
        return None
    fields = dict(re.findall(r"^\t(path|program|state|pid|last exit code) = ([^\r\n]+)$", result.stdout, re.M))
    require(result.stdout.startswith("system/" + LABEL + " = {") and fields.get("path") == str(PLIST) and
            fields.get("program") == str(BINARY) and fields.get("state"),
            "같은 이름의 다른 서비스 또는 알 수 없는 등록입니다.")
    return fields


def idle(fields):
    return fields is not None and fields["state"] in ("not running", "waiting", "exited") and "pid" not in fields


def bootout():
    check_plist(PLIST)
    require(idle(registration()), "실행 중인 점검이 종료된 뒤 다시 확인하세요.")
    result = run("/bin/launchctl", "bootout", "system", PLIST)
    require(not result.returncode and registration() is None, "서비스 해제 확인 실패")


def bootstrap(*, observe):
    check_plist(PLIST)
    require(registration() is None, "서비스가 이미 등록되어 있습니다.")
    result = run("/bin/launchctl", "bootstrap", "system", PLIST)
    require(not result.returncode, "서비스 등록 실패")
    fields = registration()
    require(fields is not None, "서비스 등록 확인 실패")
    if observe:
        # RunAtLoad must actually finish; registration alone is not a successful observation.
        deadline = time.monotonic() + 15
        while fields is not None and time.monotonic() < deadline:
            if idle(fields) and re.fullmatch(r"-?\d+", fields.get("last exit code", "")):
                require(fields["last exit code"] == "0", "첫 점검 실패 또는 복구 대기 중입니다.")
                return
            time.sleep(0.25)
            fields = registration()
        raise ValueError("첫 점검의 종료를 확인하지 못했습니다.")


def archive(pending):
    name = "backup-" + str(uuid.uuid4())
    pending.rename(ADMIN / name)
    return name


def restore(pending):
    """Replay only the validated pre-change state. Unknown files/jobs remain untouched."""
    secure(pending, 0o700, directory=True)
    secure(pending / "plan", 0o600)
    plan = json.loads((pending / "plan").read_bytes())
    require(isinstance(plan, dict) and set(plan) == {"old", "new", "loaded"}, "복구 기록 형식 오류")
    old, new, loaded = plan["old"], plan["new"], plan["loaded"]
    require(all(isinstance(value, str) and re.fullmatch(r"[0-9a-f]{64}|", value) for value in (old, new))
            and old != new and type(loaded) is bool and (old or not loaded), "복구 대상 정보 오류")
    if old:
        require(signed(pending / "MaruNodeProbe") == old, "이전 실행 파일 검증 실패")
        check_plist(pending / PLIST.name)
    current = ""
    if present(BINARY):
        secure(BINARY, 0o755)
        current = digest(BINARY)
        require(current in (old, new), "교체 후 실행 파일이 달라져 복구를 중단합니다.")
    configured = present(PLIST)
    if configured:
        check_plist(PLIST)
    registered = registration() is not None
    require(not registered or (configured and current), "등록 상태와 설치본이 달라 복구를 중단합니다.")
    if registered and (current != old or not loaded):
        bootout()
        registered = False
    if old:
        with tempfile.TemporaryDirectory(dir=ADMIN) as tmp:
            if current != old:
                saved = Path(tmp) / "MaruNodeProbe"
                copy_probe(pending / "MaruNodeProbe", saved, old)
                saved.replace(BINARY)
            if not configured:
                cfg = Path(tmp) / PLIST.name
                write(cfg, daemon(), 0o644)
                cfg.replace(PLIST)
        require(signed(BINARY) == old, "이전 설치본 복구 확인 실패")
        check_plist(PLIST)
        if loaded and not registered:
            bootstrap(observe=False)
    else:
        PLIST.unlink(missing_ok=True)
        BINARY.unlink(missing_ok=True)
    require((registration() is not None) == loaded, "등록 상태 복구 확인 실패")
    return archive(pending)


def deploy(action, owner):
    pending = ADMIN / "pending"
    if action == "recover":
        require(present(pending), "중단된 교체 기록이 없습니다.")
        storage(owner, False)
        return restore(pending)
    require(not present(pending), "중단된 교체가 있습니다. 현장에서 확인 후 recover를 실행하세요.")
    installed = present(BINARY)
    require(installed == present(PLIST) and (action == "reset-budget" or installed == (action != "install")),
            "설치본과 요청한 작업이 맞지 않습니다. 부분 설치는 먼저 복구하세요.")
    old = ""
    if installed:
        check_plist(PLIST)
        old = signed(BINARY)
    job = registration()
    require((installed or job is None) and (job is not None or action in ("install", "remove", "reset-budget")),
            "등록 상태가 설치본과 다릅니다. 현장 확인이 필요합니다.")
    require(job is None or idle(job), "진행 중인 점검이 끝난 뒤 다시 실행하세요.")
    if action == "reset-budget":
        storage(owner, False)
        with tempfile.TemporaryDirectory(dir=ADMIN) as tmp:
            epoch = Path(tmp) / "recovery"
            write(epoch, recovery_id(), 0o644)
            epoch.replace(BASE / "recovery")
        return "복구 승인 표식만 교체했습니다. 대기 시간과 다음 점검 결과를 확인하세요."

    source = ADMIN / "MaruNodeProbe"
    new = signed(source, 0o700) if action != "remove" else ""
    require(old != new, "동일한 실행 파일로 교체할 수 없습니다.")
    with tempfile.TemporaryDirectory(dir=ADMIN) as tmp:
        stage = Path(tmp)
        if old:
            copy_probe(BINARY, stage / "MaruNodeProbe", old)
            write(stage / PLIST.name, daemon(), 0o644)
        if new:
            copy_probe(source, stage / "replacement", new)
            if not old:
                write(stage / "replacement.plist", daemon(), 0o644)
        write(stage / "plan", json.dumps(dict(old=old, new=new, loaded=job is not None)).encode(), 0o600)
        storage(owner, not installed)
        require(shutil.disk_usage(ADMIN).free >= (BINARY.stat().st_size if old else 0) + 16 * 1024 * 1024,
                "이전 실행 파일을 복구할 저장 공간이 부족합니다.")
        stage.rename(pending)
    try:
        if job is not None:
            bootout()
        if new:
            (pending / "replacement").replace(BINARY)
            if not old:
                (pending / "replacement.plist").replace(PLIST)
            require(signed(BINARY) == new, "교체한 실행 파일 확인 실패")
            bootstrap(observe=True)
        else:
            PLIST.unlink()
            BINARY.unlink()
            require(registration() is None, "서비스 제거 확인 실패")
        return archive(pending)
    except (ValueError, OSError, subprocess.SubprocessError, KeyboardInterrupt) as error:
        try:
            restore(pending)
        except (ValueError, OSError, subprocess.SubprocessError, KeyboardInterrupt) as failed:
            raise ValueError("복구 미확인 · 보관본을 유지합니다. 현장 대조 후 recover를 실행하세요.") from failed
        raise ValueError("변경 실패 · 변경 전 실행 파일과 등록 상태를 복구했습니다.") from error


def main():
    require(len(sys.argv) == 2 and sys.argv[1] in ACTIONS, "작업을 하나만 지정하세요: " + " / ".join(ACTIONS))
    action = sys.argv[1]
    local_operator()
    require(Path(__file__) == ADMIN / "node-service.command", "관리자 전용 위치에서만 실행하세요.")
    ancestors(ADMIN)
    secure(ADMIN, 0o700, directory=True)
    secure(Path(__file__), 0o600)
    with maintenance_lock():
        owner = account()
        for path in (BASE, PLIST, BINARY.parent):
            ancestors(path)
        require(input("이 Mac의 노드 점검 서비스 작업을 승인하려면 " + action + " 입력: ") == action,
                "취소했습니다.")
        if action == "install" and not present(BINARY.parent):
            BINARY.parent.mkdir()
            BINARY.parent.chmod(0o755)
        secure(BINARY.parent, directory=True)
        require(all(path.stat().st_dev == ADMIN.stat().st_dev for path in (BASE.parent, PLIST.parent, BINARY.parent)),
                "같은 로컬 볼륨에서만 안전하게 교체할 수 있습니다.")
        print("처리 완료 ·", deploy(action, owner))


if __name__ == "__main__":
    os.umask(0o077)
    try:
        main()
    except ValueError as error:
        sys.exit(str(error))
    except (KeyError, OSError, EOFError, subprocess.SubprocessError, plistlib.InvalidFileException, KeyboardInterrupt):
        sys.exit("작업 중단 · 관리자 권한·전용 계정·설치 경로와 중단된 교체 기록을 확인하세요.")
