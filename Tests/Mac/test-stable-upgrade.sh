#!/bin/bash
# Verify upgrade and rollback against a previous stable archive in an isolated home.
set -euo pipefail
old=${1:?previous stable zip required}
new=${2:?new stable zip required}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
ditto -x -k "$old" "$work/old"
ditto -x -k "$new" "$work/new"
mkdir "$work/home"
HOME=$(cd "$work/home" && pwd -P)
export HOME GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0
"$work"/old/*/install.command --offline
app="$HOME/Applications/MARU WorkBench.app"
cli="$HOME/.local/bin/maru"
cp "$cli" "$work/cli"
version() { /usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$1/Contents/Info.plist"; }
initial=$(version "$app")
expected=$(version "$work"/new/*/"MARU WorkBench.app")
test "$expected" -gt "$initial"
root="$HOME/작업 폴더"
settings="$HOME/.config/maru/projects.json"
mkdir "$root"
"$cli" studio root set "$root" >/dev/null
cp "$settings" "$work/projects.json"
check_install() {
    test "$(version "$app")" = "$1"
    cmp "$work/cli" "$cli"
    cmp "$work/projects.json" "$settings"
    codesign --verify --deep --strict "$app"
    "$cli" studio root | /usr/bin/python3 -I -c 'import json,sys; d=json.load(sys.stdin); assert d["custom"] and d["root"]==sys.argv[1]' "$root"
}
check_install "$initial"
# 설정 파일은 그대로 둔 채 폴더 접근 실패와 복구를 재현한다.
rmdir "$root"
if "$work"/new/*/install.command --upgrade >"$work/failure" 2>&1; then exit 1; fi
grep -q '프로젝트 폴더' "$work/failure"
mkdir "$root"
check_install "$initial"
"$work"/new/*/install.command --upgrade
check_install "$expected"
/usr/bin/python3 -I -B "$(dirname "$0")/../../scripts/check_recovery.py"
id=$("$cli" ops versions | /usr/bin/python3 -I -c 'import json,sys; print(json.load(sys.stdin)[0])')
token=$("$cli" ops rollback-plan "$id" | /usr/bin/python3 -I -c 'import json,sys; print(json.load(sys.stdin)["token"])')
"$cli" ops rollback "$id" "$token"
check_install "$initial"
echo "Stable upgrade, automatic recovery, CLI and project settings preservation and rollback PASS"
