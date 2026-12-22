#!/bin/bash
# Verify upgrade and rollback against a previous stable archive in an isolated home.
set -euo pipefail
cd "$(dirname "$0")/../.."
old=${1:?previous stable zip required}
new=${2:?new stable zip required}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
ditto -x -k "$old" "$work/old"
ditto -x -k "$new" "$work/new"
mkdir "$work/home"
export HOME=$(cd "$work/home" && pwd -P)
"$work"/old/*/install.command --offline
app="$HOME/Applications/MARU WorkBench.app"
cli="$HOME/.local/bin/maru"
cp "$cli" "$work/cli"
version() { /usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist"; }
initial=$(version)
mkdir -p "$HOME/.config/maru"
echo '{"version":1,"root":"/nonexistent/maru-test"}' > "$HOME/.config/maru/projects.json"
if "$work"/new/*/install.command --upgrade >"$work/failure" 2>&1; then exit 1; fi
grep -q '프로젝트 폴더' "$work/failure"
test "$(version)" = "$initial"
mv "$HOME/.config/maru/projects.json" "$work/bad-setting"
"$work"/new/*/install.command --upgrade
test "$(version)" != "$initial"
cmp "$work/cli" "$cli"
id=$("$cli" ops versions | /usr/bin/python3 -I -c 'import json,sys; print(json.load(sys.stdin)[0])')
token=$("$cli" ops rollback-plan "$id" | /usr/bin/python3 -I -c 'import json,sys; print(json.load(sys.stdin)["token"])')
"$cli" ops rollback "$id" "$token"
test "$(version)" = "$initial"
codesign --verify --deep --strict "$app"
echo "Stable upgrade, automatic recovery, CLI preservation and rollback PASS"
