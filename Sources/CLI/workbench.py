"""MARU's local package receipts and workbench adapter. No shell evaluation."""
import fcntl
import hashlib
import tempfile
import re
from contextlib import contextmanager
import json
import os
from pathlib import Path
import shutil
import stat
import shlex
import plistlib
import subprocess
import sys
import time

BASE = Path(__file__).resolve().parent
HOME = Path.home()
STATE = HOME / "Library/Application Support/MARU WorkBench/packages"
BREW = Path("/opt/homebrew/bin/brew")
CELLAR = BREW.parent.parent / "Cellar"
OMP = "github:can1357/oh-my-pi"
LINK = HOME / ".local/bin/omp"
PLUGINS = ("zsh-autosuggestions","zsh-syntax-highlighting")
REQUIRED = ("gh", "chezmoi", "git")
GIT_TOOLS = ("glab", "git-lfs", "git-delta", "lazygit")
TOOLS = ("herdr", "mise", "omp", "starship", "clamav", "uv") + REQUIRED + PLUGINS + GIT_TOOLS
BINARIES = {"clamav":"clamscan", "git-delta":"delta"}
os.umask(0o077)


def require(ok, message):
    if not ok:
        raise ValueError(message)


COLLABORATION_DENIED = '이 모델은 프로젝트 협업 권한이 없습니다. 모델 접근 설정을 확인하세요.'


def require_collaboration(selector):
    import model_access
    require(model_access.permits(selector,'collaboration'), COLLABORATION_DENIED)


@contextmanager
def package_change(timeout=8):
    """Serialize writers across all MARU processes, including older bundles."""
    STATE.mkdir(parents=True,exist_ok=True)
    with (STATE/".lock").open("a") as lock:
        deadline = time.monotonic() + timeout
        while True:
            try:
                fcntl.flock(lock,fcntl.LOCK_EX | fcntl.LOCK_NB)
                break
            except BlockingIOError:
                if time.monotonic() >= deadline:
                    raise ValueError("다른 작업이 진행 중입니다. 이번 변경은 실행하지 않았습니다. 완료 후 다시 선택하세요.") from None
                time.sleep(0.2)
        yield


def package_busy():
    try:
        with (STATE/".lock").open("r") as lock:
            fcntl.flock(lock,fcntl.LOCK_SH | fcntl.LOCK_NB)
    except FileNotFoundError:
        return False
    except BlockingIOError:
        return True
    return False


def run(*args, env=None):
    result = subprocess.run(args, cwd=HOME, env=env, stdin=subprocess.DEVNULL,
                            capture_output=True, text=True, errors="replace")
    require(result.returncode == 0, (result.stderr or result.stdout).strip()[-900:] or "명령 실패")
    return result.stdout.strip()


class MissingRepository(ValueError):
    """Unconfigured repository, distinct from a missing saved path or a conflict."""


class BundledProfile:
    def __init__(self, key, names):
        self.key = key
        self.names = tuple(names)


def repo(name):
    lines = run(BASE / "repositories", "show", name).splitlines()
    if lines and lines[0] == "연결 대기":
        raise MissingRepository(name + " 저장소를 연결하세요.")
    require(lines and lines[0] == "연결됨", name + " 저장소를 연결하세요.")
    return Path(lines[1])


def declared(root, name, declarations=None):
    if isinstance(root, BundledProfile):
        return name in root.names
    if name == "omp":
        path, line = root / "dot_config/mise/config.toml", '"' + OMP + '" = "latest"'
    else:
        path = root / ("Brewfile.optional" if name in ("glab", "lazygit") else
                       "Brewfile.desktop" if name == "herdr" else "Brewfile")
        line = 'brew "' + name + '"'
    if declarations is None:
        return path.is_file() and not path.is_symlink() and line in path.read_text().splitlines()
    if path not in declarations:
        declarations[path] = set(path.read_text().splitlines()) if path.is_file() and not path.is_symlink() else set()
    return line in declarations[path]


def receipt(name):
    return STATE / (name + ".json")


def read_receipt(path, *, cask=False):
    """Only None means absent; an unreadable or invalid record reserves its slot."""
    try:
        info = path.lstat()
    except FileNotFoundError:
        return None
    except OSError:
        return {}
    if not stat.S_ISREG(info.st_mode) or info.st_size > 65536:
        return {}
    try:
        data = json.loads(path.read_text(encoding="utf-8"))
    except (OSError, ValueError, RecursionError):
        return {}
    proof = data.get("file") if isinstance(data, dict) else None
    if not (isinstance(proof, list) and len(proof) == 4 and isinstance(proof[0], str)
            and proof[0].startswith("/") and all(type(n) is int for n in proof[1:])):
        return {}
    if not cask:
        version = data.get("version")
        if not isinstance(version, str) or not version.strip():
            return {}
        if path.stem == "omp" and not all(isinstance(v, str) and re.fullmatch(r"[0-9]+\.[0-9]+\.[0-9]+", v)
                                          for v in (version, data.get("slot", version))):
            return {}
    return data


def fingerprint(path):
    info = path.stat()
    return [str(path.resolve()), info.st_ino, info.st_mtime_ns, info.st_size]


def install_target(name):
    if name == "omp":
        return LINK
    if name in PLUGINS:
        return BREW.parent.parent/"share"/name/(name+".zsh")
    return BREW.parent/BINARIES.get(name, name)


def _omp_version(path):
    # A self-update replaces the binary without changing the mise slot. Neither
    # the slot nor the old receipt proves its version. Never run an unsigned replacement.
    requirement = 'anchor apple generic and identifier "omp-darwin-arm64" and certificate leaf[subject.OU] = "VTLHGQC72S"'
    try:
        binary = Path(path).resolve(strict=True)
        before = fingerprint(binary)
        subprocess.run(["/usr/bin/codesign", "--verify", "--strict", "-R="+requirement, binary],
                       check=True, timeout=4, stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL,
                       stderr=subprocess.DEVNULL)
        if fingerprint(binary) != before:
            return ""
        with tempfile.TemporaryDirectory() as tmp:
            result = subprocess.run([binary, "--version"], cwd=tmp, env=dict(HOME=tmp, PATH="/usr/bin:/bin",
                                    DISABLE_TELEMETRY="1", DO_NOT_TRACK="1"), check=True, timeout=4,
                                    stdin=subprocess.DEVNULL, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL)
        match = re.fullmatch(rb"omp/([0-9]+\.[0-9]+\.[0-9]+)", result.stdout.strip())
        if match and fingerprint(Path(path)) == before:
            return match[1].decode("ascii")
    except (OSError, subprocess.SubprocessError):
        pass
    return ""


def inspect(root, name, declarations=None):
    if name in PLUGINS:
        plugin = BREW.parent.parent/"share"/name/(name+".zsh")
        path = str(plugin) if plugin.is_file() else None
    else:
        path = shutil.which(BINARIES.get(name, name))
    previous = None if name in REQUIRED else read_receipt(receipt(name))
    version = ""
    status = "설치 가능"
    if name in REQUIRED:
        binary = install_target(name)
        external = path if path != "/usr/bin/git" else None
        path = str(binary) if binary.is_file() else external
        if external and external != str(binary):
            status, path = "외부 관리", external
        elif not BREW.is_file():
            status = "Homebrew 필요"
        elif path or binary.is_symlink() or (CELLAR/name).exists():
            status = "외부 관리"
            if path and os.access(binary, os.X_OK) and CELLAR/name in binary.resolve().parents:
                parts = binary.resolve().relative_to(CELLAR/name).parts
                if len(parts)==3 and parts[1:]==("bin",name):
                    version, status = parts[0], "Homebrew 관리"
    elif previous == {}:
        status = "설치 확인 불가"
    elif previous is not None:
        version = previous["version"]
        if (path and fingerprint(Path(path)) == previous["file"] and
                (name != "omp" or (Path(path) == LINK and LINK.is_symlink()))):
            status = "MARU 관리"
        else:
            status = "설치 기록 확인 필요"
    elif path or (CELLAR / name).exists() or os.path.lexists(install_target(name)):
        status = "외부 관리"
    elif name == "omp" and not shutil.which("mise"):
        status = "mise 필요"
    elif name != "omp" and not BREW.is_file():
        status = "Homebrew 필요"
    if name == "omp" and status not in ("MARU 관리", "설치 확인 불가"):
        version = _omp_version(path) if path else ""
    listed = declared(root, name, declarations)
    if status == "설치 가능" and not listed:
        status = "선언 없음"
    return dict(id=name, status=status, version=version, path=path or "", target=str(install_target(name)),
                declared=listed)


def mise(*args):
    env = dict(os.environ, MISE_DATA_DIR=str(STATE / "mise"), MISE_CONFIG_DIR=str(STATE / "config"),
               MISE_NO_CONFIG="1", MISE_YES="1")
    return run("mise", *args, env=env)


def repair_omp():
    record=receipt("omp")
    require(record.is_file() and not record.is_symlink() and LINK.is_symlink() and
            shutil.which("omp")==str(LINK) and LINK.is_file(),"기존 MARU 실행 경로를 확인하세요.")
    previous=read_receipt(record)
    require(previous, "OMP 설치 기록을 확인하세요.")
    slot=previous.get("slot",previous["version"])
    require(re.fullmatch(r"[0-9]+[.][0-9]+[.][0-9]+",slot),"설치 버전을 확인하세요.")
    folder=STATE/"mise/installs/github-can1357-oh-my-pi"/slot
    path=LINK.resolve()
    require(str(path)==previous["file"][0] and path in (folder/"omp",folder/"bin/omp"),
            "다른 실행 파일로 연결돼 있어 기존 기록을 유지합니다.")
    before=fingerprint(LINK)
    release=json.loads(run("gh","api","--hostname","github.com","repos/can1357/oh-my-pi/releases/latest"))
    version=release["tag_name"].removeprefix("v")
    require(re.fullmatch(r"[0-9]+[.][0-9]+[.][0-9]+",version),"릴리즈 버전을 확인하세요.")
    digest=hashlib.sha256()
    with path.open("rb") as f:
        for block in iter(lambda:f.read(1048576),b""):
            digest.update(block)
    require(any(asset.get("name")=="omp-darwin-arm64" and asset.get("digest")=="sha256:"+digest.hexdigest()
                for asset in release["assets"]) and before==fingerprint(LINK),
            "최신 Apple Silicon 릴리즈와 파일이 다릅니다. 기존 기록을 유지했습니다.")
    with tempfile.NamedTemporaryFile(dir=STATE,delete=False,mode="w") as f:
        json.dump(dict(version=version,slot=slot,file=before),f)
    Path(f.name).replace(record)
    return version


def removal_check(name):
    if name == "clamav":
        require(not (HOME / "Library/LaunchAgents/local.maru.workbench.antivirus.plist").exists(),
                "백신 검사에서 정기 예약을 먼저 해제하세요.")
    if name == "mise":
        require(not any((STATE.parent/"runtimes").glob("*@*.json")), "관리 중인 런타임을 확인하세요.")
        require(not receipt("omp").exists(), "MARU로 설치한 OMP를 먼저 제거하세요.")
    users = run(BREW, "uses", "--installed", name,
                env=dict(os.environ, HOMEBREW_NO_AUTO_UPDATE="1"))
    require(not users, "다른 패키지가 사용 중입니다: " + users[:500])


def change(root, action, name):
    require(name not in REQUIRED or action in ("install","update"), "필수 도구는 제거할 수 없습니다.")
    current = inspect(root, name)
    if action=="repair":
        require(name=="omp" and current["status"]=="설치 기록 확인 필요" and current["declared"],"복구 대상이 아닙니다.")
        return repair_omp()
    require(current["status"] == ("설치 가능" if action == "install" else ("Homebrew 관리" if name in REQUIRED else "MARU 관리")),
            "현재 상태에서 변경할 수 없습니다. 목록을 새로고침하세요.")
    require(action == "remove" or current["declared"], "dotfiles 선언을 확인하세요.")
    if name == "omp":
        if action == "remove":
            previous = read_receipt(receipt(name))
            require(previous, "OMP 설치 기록을 확인하세요.")
            mise("uninstall", OMP + "@" + previous.get("slot",current["version"]))
            LINK.unlink()
        else:
            if action=="update":
                latest=mise("latest",OMP)
                require(tuple(map(int,latest.split(".")))>tuple(map(int,current["version"].split("."))),
                        "현재 버전이 mise에서 제공하는 버전과 같거나 더 최신입니다.")
            mise("install", OMP + "@latest")
            folder = Path(mise("where", OMP + "@latest")).resolve()
            require((STATE / "mise/installs").resolve() in folder.parents, "mise 설치 경로 오류")
            binary = next((p for p in (folder / "bin/omp", folder / "omp") if os.access(p, os.X_OK)), None)
            require(binary, "OMP 실행 파일을 찾지 못했습니다.")
            LINK.parent.mkdir(parents=True, exist_ok=True)
            if action == "install":
                LINK.symlink_to(binary)
            else:
                temp = LINK.with_name(".maru-omp-" + str(os.getpid()))
                temp.symlink_to(binary)
                temp.replace(LINK)
            version = folder.name
    else:
        env = dict(os.environ, HOMEBREW_NO_INSTALL_CLEANUP="1", HOMEBREW_NO_AUTOREMOVE="1")
        if action == "remove":
            removal_check(name)
        op = {"install": "install", "update": "upgrade", "remove": "uninstall"}[action]
        run(BREW, op, "--formula", name, env=env)
        if action != "remove":
            binary = install_target(name)
            expected = [binary] + ([BREW.parent/"freshclam"] if name=="clamav" else [])
            for file in expected:
                require(file.is_file() and (CELLAR/name) in file.resolve().parents and
                        (name in PLUGINS or os.access(file,os.X_OK)), "설치 경로 확인 필요 · "+str(file))
            version = binary.resolve().relative_to(CELLAR / name).parts[0]
    if name in REQUIRED:
        return version
    record = receipt(name)
    if action == "remove":
        record.unlink()
    else:
        tmp = record.with_suffix(".tmp")
        tmp.write_text(json.dumps(dict(version=version, file=fingerprint(binary))))
        tmp.replace(record)
    return current["version"] if action == "remove" else version


def packages(args):
    root = repo("chezmoi-dotfiles")
    if args == ["list"]:
        print(json.dumps([inspect(root, n) for n in TOOLS], ensure_ascii=False))
        return
    require(len(args) == 2 and args[0] in ("install", "update", "remove","repair") and args[1] in TOOLS,
            "maru packages list | install/update/remove <도구> | repair omp")
    action, name = args
    STATE.mkdir(parents=True, exist_ok=True)
    with package_change():
        version = logged_change(root, action, name)
        print(name, version, {"install":"설치", "update":"업데이트", "remove":"제거","repair":"기록 복구"}[action], "완료")


def logged_change(root, action, name, execute=change):
    with (STATE / "history.jsonl").open("a") as log:
        def event(result):
            print(json.dumps([int(time.time()), action, name, result]), file=log, flush=True)
        event("started")
        try:
            version = execute(root, action, name)
        except Exception:
            event("failed")
            raise
        event(version or "completed")
        return version


def list_tasks(root, include_closed):
    # Read branch-local metadata with the connected checkout's script only.
    tasks = {}
    records = run("git", "-C", root, "worktree", "list", "--porcelain", "-z")
    trees = [(root, None)]
    for record in records.split("\0\0"):
        fields = dict(line.split(" ", 1) for line in record.split("\0") if " " in line)
        if "worktree" not in fields or not fields.get("branch", "").startswith("refs/heads/"):
            continue
        path = Path(fields["worktree"])
        if path.resolve() != root.resolve() and (path / "tasks/_templates").is_dir():
            trees.append((path, fields["branch"][11:]))
    for tree, branch in trees:
        data = json.loads(run_in_repo(root, ["list", "--json", "--all"], tree))
        require(data["version"] == 1 and isinstance(data["tasks"], list), "작업 목록 버전을 확인하세요.")
        for item in data["tasks"]:
            if branch is None or item["id"][11:] == branch:
                tasks[item["id"]] = {k: item[k] for k in ("id", "type", "status", "updated")}
    rows = [r for r in tasks.values() if include_closed or r["status"] not in ("done", "dropped")]
    return {"version": 1, "tasks": rows}


def herdr_path():
    # Keep the executable's public name (often a symlink), not its versioned target.
    path = os.environ["PATH"]
    local = HOME/".local/bin/omp"
    if not local.is_file() or not os.access(local, os.X_OK):
        return path
    current = shutil.which("omp", path=path)
    if current == str(local):
        return path
    directory = str(local.parent)
    parts = [p for p in path.split(os.pathsep) if p != directory]
    # Preserve system tool priority, moving only ahead of an alternate OMP.
    index = next((i for i,p in enumerate(parts) if os.path.join(p,"omp")==current), len(parts))
    parts.insert(index, directory)
    return os.pathsep.join(parts)


def herdr_shell(invoke, root, wid, panes, path, created=None):
    # Attaching a client cannot change an existing PTY's environment. Mark only
    # shells we created; never type into a user's pane or replace its process.
    if not shutil.which("omp", path=path):
        return
    def marker(pane):
        return hashlib.sha256(os.fsencode(path + "\0" + pane["terminal_id"])).hexdigest()[:24]

    if created is None:
        for pane in panes:
            if (pane["workspace_id"] == wid and pane.get("cwd") == str(root)
                    and not pane.get("agent") and pane.get("tokens", {}).get("maru_shell") == marker(pane)
                    and not any(p is not pane and p["tab_id"] == pane["tab_id"] for p in panes)):
                invoke("tab", "focus", pane["tab_id"], raw=True)
                return
        created = invoke("tab", "create", "--workspace", wid, "--cwd", str(root),
                         "--env", "PATH="+path, "--focus")["root_pane"]
    invoke("pane", "report-metadata", created["pane_id"], "--source", "maru",
           "--token", "maru_shell="+marker(created), raw=True)


def focus_herdr(binary, root):
    for _ in range(30):
        try:
            spaces = json.loads(run(binary, "workspace", "list"))["result"]["workspaces"]
            break
        except ValueError:
            time.sleep(0.2)
    else:
        raise ValueError("Herdr 서버가 응답하지 않습니다. 터미널 창을 확인하세요.")
    def invoke(*args, raw=False):
        output = run(binary, *args)
        if not raw:
            return json.loads(output)["result"]

    path = herdr_path()
    for space in spaces:
        ident = space["workspace_id"]
        panes = invoke("pane", "list", "--workspace", ident)["panes"]
        if any(p.get("cwd") == str(root) for p in panes):
            run(binary, "workspace", "focus", ident)
            herdr_shell(invoke, root, ident, panes, path)
            return
    created = invoke("workspace", "create", "--cwd", root, "--label", root.name,
                     "--env", "PATH=" + path, "--focus")["root_pane"]
    herdr_shell(invoke, root, created["workspace_id"], [], path, created)


def open_tool(name, terminal, selector=None):
    require(name in ("herdr","omp") and terminal in ("ghostty","terminal"),"실행 옵션을 확인하세요.")
    binary = shutil.which(name)
    require(binary, "개발 도구에서 " + name + " 설치 상태를 확인하세요.")
    return launch_terminal(name, terminal, repo("agents-workbench"), binary, selector)


SESSION_TOOLS = ("omp", "claude", "codex", "copilot", "agy")


def herdr_keybinds():
    # Deliver the prefix immediately so Herdr still handles unbound keys and Esc.
    # Only the next shortcut uses physical keys, never regular Korean typing.
    return [r"--keybind=ctrl+KeyB=text:\x02",
            "--keybind=chain=activate_key_table_once:maru_herdr",
            "--keybind=maru_herdr/unconsumed:catch_all=deactivate_key_table",
            "--keybind=maru_herdr/Minus=text:-",
            *(f"--keybind=maru_herdr/Key{key.upper()}=text:{key}" for key in "vxhjkl")]


def launch_terminal(name, terminal, root, binary, selector=None, *, spaces=False, permission=None):
    require((name in SESSION_TOOLS or name in ("herdr", "hermes")) and terminal in ("ghostty", "terminal")
            and (not selector or name == "omp") and Path(binary).is_absolute(), "실행 옵션을 확인하세요.")
    folder = STATE.parent/"terminal"
    path = herdr_path() if name == "herdr" else os.environ["PATH"]
    command = ["/usr/bin/env", "-C", str(root), "PATH="+path, binary]
    if spaces:
        require(name=="herdr","Herdr 전용 실행 옵션입니다.")
        command.extend(["--session","maru-spaces"])
    elif selector:
        import relay
        require_collaboration(selector)
        folder.mkdir(mode=0o700,parents=True,exist_ok=True)
        config = folder/('omp-'+hashlib.sha256(selector.encode()).hexdigest()+'.yml')
        relay.store(config,relay.single_model(selector))
        command.extend(["--offline","--model",selector,"--config",str(config)])
    if name in SESSION_TOOLS:
        import session_permissions as permissions
        command.extend(permissions.arguments(name,permission or permissions.effective(root)))
        if name=='omp' and permission and permission!='read':
            command.extend(['--trusted-extension',str(BASE/'agent_activity.ts')])
        elif name=='claude' and permission:
            import agent_claude
            command.extend(['--settings',agent_claude.settings(root)])
    if terminal == "ghostty":
        ghostty = Path("/Applications/Ghostty.app")
        require((ghostty/"Contents/MacOS/ghostty").is_file(),"Ghostty가 필요합니다.")
        config = folder/"Maru.conf"
        flags = ["--config-file="+str(config)] if config.is_file() else []
        if name == "herdr":
            flags.extend(herdr_keybinds())
        run("/usr/bin/open","-na",ghostty,"--args",*flags,"--working-directory="+str(root),"-e",*command)
    else:
        folder.mkdir(parents=True,exist_ok=True)
        launch = shlex.join(command)
        source = folder/"Maru.plist"
        themed = source.is_file()
        target = folder/(("maru-spaces" if spaces else name)+(".terminal" if themed else ".command"))
        with tempfile.NamedTemporaryFile(dir=folder,delete=False) as temp:
            if themed:
                profile = plistlib.loads(source.read_bytes())
                # Run inside the login shell so quoted paths survive Terminal profile import.
                profile.update(name="MARU "+name,CommandString=launch,RunCommandAsShell=False)
                plistlib.dump(profile,temp)
            else:
                temp.write(("#!/bin/sh\nexec "+launch+"\n").encode())
                os.fchmod(temp.fileno(),0o700)
        os.replace(temp.name,target)
        run("/usr/bin/open","-a","/System/Applications/Utilities/Terminal.app",target)
    if name == "herdr" and not spaces:
        focus_herdr(binary,root)
    return ("Ghostty" if terminal=="ghostty" else "기본 터미널")+"에 "+name+" 실행을 요청했습니다."


def open_omp(selector=None):
    return open_tool("omp","ghostty",selector)


def workspace(args):
    if len(args) in (2,3) and args[0]=="open":
        print(open_tool(args[1],args[2] if len(args)==3 else "ghostty"))
        return
    root = repo("agents-workbench")
    if args in (["tasks"], ["tasks", "--all"]):
        print(json.dumps(list_tasks(root, "--all" in args), ensure_ascii=False))
    elif len(args) in (2, 3) and args[0] == "start":
        import re
        require(re.fullmatch("[a-z0-9][a-z0-9-]{0,62}", args[1]), "영문 소문자, 숫자, 하이픈으로 입력하세요.")
        require(args[1] != "main", "main은 사용할 수 없습니다.")
        flags = ["--agent", "omp"] if len(args) == 3 and args[2] == "--omp" else []
        require(len(args) == 2 or flags, "지원하지 않는 옵션입니다.")
        if flags:
            require(shutil.which("uv") and shutil.which("omp"), "개발 도구에서 uv와 OMP를 설치하세요.")
        print(run_in_repo(root, ["start", args[1], "--focus"] + flags))
    else:
        raise ValueError("maru tasks [--all] | open herdr/omp | start <name> [--omp]")


def run_in_repo(root, args, tree=None):
    result = subprocess.run([sys.executable, "-B", root / "scripts/task", *args], cwd=tree or root,
                            stdin=subprocess.DEVNULL, capture_output=True, text=True)
    require(result.returncode == 0, result.stderr.strip()[-900:] or "작업 명령 실패")
    return result.stdout.strip()


if __name__ == "__main__":
    try:
        if sys.argv[1:2] == ["packages"]:
            packages(sys.argv[2:])
        else:
            workspace(sys.argv[1:])
    except (OSError, ValueError, KeyError, TypeError) as error:
        sys.exit(str(error))
