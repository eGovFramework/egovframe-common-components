#!/bin/bash
# Fresh installation or explicit, reversible stable upgrade.
set -euo pipefail
cd "$(dirname "$0")"
export PATH="/opt/homebrew/bin:/usr/bin:/bin:/usr/sbin:/sbin"
umask 077
app="$HOME/Applications/MARU WorkBench.app"
cli="$HOME/.local/bin/maru"
[[ "$(uname -m)" == arm64 ]] || { echo 'Apple Silicon이 필요합니다.'; exit 1; }
xcode-select -p >/dev/null || { echo 'xcode-select --install 후 다시 실행하세요.'; exit 1; }
if [[ "${1:-}" == --upgrade ]]; then
    /usr/bin/python3 -I - "$app" "$cli" <<'UPGRADE'
import datetime, os, pathlib, plistlib, re, runpy, subprocess, sys, tempfile

signing = runpy.run_path("signing.py")
verify_release = signing["verify_release"]

app, cli = map(pathlib.Path,sys.argv[1:])
source = pathlib.Path.cwd()/app.name

def check(ok,message):
    if not ok:
        raise SystemExit(message)

def inspect(bundle, *, installed=False):
    try:
        verify_release(bundle, installed=installed)
    except (ValueError, OSError) as error:
        raise SystemExit(str(error))
    info = plistlib.loads((bundle/"Contents/Info.plist").read_bytes())
    check(info["CFBundleIdentifier"]=="local.maru.workbench" and
          info["CFBundleExecutable"]=="MaruWorkbench" and
          re.fullmatch(r"[0-9]+(?:[.][0-9]+){1,2}",info["CFBundleShortVersionString"]),
          "정식 빌드만 지원합니다.")
    return int(info["CFBundleVersion"])

def idle():
    exe = str(app/"Contents/MacOS/MaruWorkbench")
    processes = subprocess.check_output(["/bin/ps","-axww","-o","comm="],text=True)
    check(exe not in processes.splitlines(),"MARU WorkBench를 먼저 종료하세요.")

idle()
old = inspect(app, installed=True)
new = inspect(source)
check(new>old,"더 높은 빌드만 설치할 수 있습니다.")
check(cli.is_file() and not cli.is_symlink() and os.access(cli,os.X_OK),"기존 CLI를 확인하세요.")
root = pathlib.Path.home()/"Library/Application Support/MARU WorkBench/backups"
root.mkdir(parents=True,exist_ok=True)
with tempfile.TemporaryDirectory(dir=app.parent) as temp, signing["node_access"](root.parent,replacing=True):
    stage = pathlib.Path(temp)/app.name
    subprocess.run(["/usr/bin/ditto",source,stage],check=True)
    check(inspect(stage)==new,"교체본 확인 실패")
    backup = root/datetime.datetime.now().strftime("%Y%m%d-%H%M%S-%f")
    idle()
    backup.mkdir()
    previous = backup/"previous.bundle"
    app.rename(previous)
    try:
        stage.rename(app)
        check(inspect(app)==new,"설치본 확인 실패")
        subprocess.run([app/"Contents/Resources/maru","studio","root"],check=True,stdout=subprocess.DEVNULL)
    except BaseException:
        if app.exists():
            app.rename(backup/"failed.bundle")
        previous.rename(app)
        raise
    print("정식판 업데이트 완료 · 기존 앱 보관",previous)
UPGRADE
    exit 0
fi
[[ ! -e "$app" && ! -L "$app" && ! -e "$cli" && ! -L "$cli" ]] || { echo '기존 앱 또는 CLI가 있습니다. 기존 앱의 설치 및 운영을 이용하세요.'; exit 1; }
codesign --verify --strict "MARU WorkBench.app"
mkdir -p "$HOME/Applications" "$HOME/.local/bin"
stage=$(mktemp -d "$HOME/Applications/.maru.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
ditto "MARU WorkBench.app" "$stage/MARU WorkBench.app"
codesign --verify --strict "$stage/MARU WorkBench.app"
cat > "$stage/maru" <<'WRAPPER'
#!/bin/bash
exec "$HOME/Applications/MARU WorkBench.app/Contents/Resources/maru" "$@"
WRAPPER
chmod 700 "$stage/maru"
mv "$stage/MARU WorkBench.app" "$app"
mv "$stage/maru" "$cli" || { mv "$app" "$stage/MARU WorkBench.app"; exit 1; }
echo "설치 완료 · $app"
echo "명령어 경로 · $cli"
if [[ "${1:-}" == --offline ]]; then exit 0; fi
if [[ ! -x /opt/homebrew/bin/brew ]]; then
  echo '패키지 설치에는 Homebrew가 필요합니다. https://brew.sh/ko/'
else
  read -r -p 'GitHub CLI로 저장소 준비를 진행할까요? [y/N] ' answer || answer=n
  if [[ "$answer" == y ]]; then
    if ! command -v gh >/dev/null; then
      read -r -p 'Homebrew로 gh를 설치할까요? [y/N] ' answer || answer=n
      if [[ "$answer" == y ]]; then brew install gh; fi
    fi
    if command -v gh >/dev/null; then
      gh auth status --hostname github.com >/dev/null 2>&1 || gh auth login --hostname github.com --web --skip-ssh-key
      for repo in chezmoi-dotfiles agents-workbench maru-workbench; do
        if dir=$("$cli" repos path "$repo" 2>/dev/null); then echo "기존 경로 유지 · $dir"; continue; fi
        plan=$("$cli" essential review "$repo" clone) || continue
        /usr/bin/python3 -I -c 'import json,sys; print(json.load(sys.stdin)["summary"])' <<< "$plan"
        read -r -p '이 경로에 복제할까요? [y/N] ' answer || answer=n
        if [[ "$answer" == y ]]; then
          token=$(/usr/bin/python3 -I -c 'import json,sys; print(json.load(sys.stdin)["token"])' <<< "$plan")
          "$cli" essential apply "$repo" clone "$token"
        fi
      done
    fi
  fi
fi
open "$app"
