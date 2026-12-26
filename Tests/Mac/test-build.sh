#!/bin/bash
# Exercise build.sh swap, recovery and locking, and the Makefile policy branches, with stub compilers.
set -euo pipefail
cd "$(dirname "$0")/../.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
repo="$work/작업 repo"
mkdir -p "$repo/Sources" "$repo/Resources" "$work/bin"
cp build.sh Makefile "$repo/"
cp -R Sources/CLI Sources/App Sources/Helpers "$repo/Sources/"
cp Resources/Info.plist Resources/AppIcon.icns Resources/FolderView.applescript Resources/local.maru.workbench.incidents.plist "$repo/Resources/"
cp -R Resources/Policies "$repo/Resources/"
cat > "$work/bin/swiftc" <<'STUB'
#!/bin/bash
[[ -z "${STUB_COMPILE_FAIL:-}" ]] || exit 1
if [[ -n "${STUB_WAIT:-}" ]]; then
    touch "$STUB_WAIT.started"
    until [[ -e "$STUB_WAIT" ]]; do sleep 0.05; done
fi
while [[ $# -gt 0 ]]; do
    if [[ "$1" == -o ]]; then echo "${STUB_LABEL:-app}" > "$2"; fi
    shift
done
STUB
cp "$work/bin/swiftc" "$work/bin/clang"
printf '#!/bin/bash\nexit 0\n' > "$work/bin/codesign"
cp "$work/bin/codesign" "$work/bin/swift"
# Fail or die exactly when the new app replaces the previous one.
cat > "$work/bin/mv" <<'STUB'
#!/bin/bash
if [[ "$1" == */stage.*/"MARU WorkBench.app" ]]; then
    case "${STUB_SWAP:-}" in
        fail) exit 1 ;;
        kill) exec 9>&-; kill -9 "$PPID"; exit 1 ;;
    esac
fi
exec /bin/mv "$@"
STUB
chmod +x "$work/bin"/*
export PATH="$work/bin:$PATH"
export HOME="$work/home"
unset MARU_SIGN_IDENTITY
mkdir -p "$HOME"
cd "$repo"
app="MARU WorkBench.app"
# The installed bundle is the named build, not nested, and no stage remains.
expect() {
    local found
    found=$(cat "$app/Contents/MacOS/MaruWorkbench")
    if [[ "$found" != "$1" || -e "$app/$app" || -n "$(find build -mindepth 1 ! -name .lock)" ]]; then
        echo "expected $1, found $found" >&2
        find build -mindepth 1 -maxdepth 2 >&2
        exit 1
    fi
}

STUB_LABEL=first ./build.sh
expect first
STUB_LABEL=second ./build.sh
expect second
signing="$HOME/Library/Application Support/MARU WorkBench/signing"
mkdir -p "$signing"
if ./build.sh 2>"$work/missing"; then exit 1; fi
grep -q '인증서' "$work/missing"
printf 'invalid' > "$signing/personal.cer"
if ./build.sh 2>"$work/invalid"; then exit 1; fi
grep -q '키체인' "$work/invalid"
expect second
rm "$signing/personal.cer"
rmdir "$signing"
echo 'Missing or unmatched personal certificate preserves the previous app PASS'
if STUB_COMPILE_FAIL=1 ./build.sh; then exit 1; fi
expect second
if STUB_LABEL=third STUB_SWAP=fail ./build.sh; then exit 1; fi
expect second
echo 'Failed compile and failed swap keep the previous app PASS'

if STUB_LABEL=third STUB_SWAP=kill ./build.sh 2>/dev/null; then exit 1; fi
[[ ! -e "$app" ]]
if STUB_COMPILE_FAIL=1 ./build.sh; then exit 1; fi
expect second
echo 'Killed swap is recovered by the next build PASS'

STUB_LABEL=slow STUB_WAIT="$work/go" ./build.sh &
slow=$!
until [[ -e "$work/go.started" ]]; do sleep 0.05; done
if STUB_LABEL=other ./build.sh 2> "$work/busy"; then exit 1; fi
grep -q '다른 빌드' "$work/busy"
touch "$work/go"
wait "$slow"
expect slow
echo 'Concurrent build is refused PASS'

connection() { printf '#!/bin/bash\n%s\n' "$1" > Sources/CLI/repositories; chmod +x Sources/CLI/repositories; }
connection "printf '연결 대기\n/nonexistent\n'"
STUB_LABEL=plain make build > "$work/log"
expect plain
for policy in Resources/Policies/*.json; do
    cmp "$policy" "$app/Contents/Resources/${policy##*/}"
done
connection "echo '저장된 경로에 폴더가 없습니다.' >&2; exit 1"
if STUB_LABEL=broken make build > "$work/log" 2>&1; then exit 1; fi
grep -q '저장된 경로에 폴더가 없습니다.' "$work/log"
connection "printf '연결됨\n%s\n## main\n' '$work/규격 dotfiles'"
if STUB_LABEL=broken make build > "$work/log" 2>&1; then exit 1; fi
grep -q '설치 규격이 없습니다' "$work/log"
expect plain
mkdir -p "$work/규격 dotfiles/docs"
for name in install-v1 runtimes-v1 studio-v1 standards-v1 environments-v3 operations-v1 delivery-v1; do
    echo '{}' > "$work/규격 dotfiles/docs/maru-$name.json"
done
STUB_LABEL=policy make build > "$work/log"
expect policy
[[ -s "$app/Contents/Resources/maru-install-v1.json" ]]
cmp Resources/FolderView.applescript "$app/Contents/Resources/FolderView.applescript"
echo 'Missing, broken and connected policy branches PASS'
