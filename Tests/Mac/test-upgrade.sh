#!/bin/bash
# Exercise a real previous app, a modified CLI and the side-by-side update.
set -euo pipefail
cd "$(dirname "$0")/../.."
old=${1:?Pass a previous preview ZIP}
new=${2:?Pass a newer preview ZIP}
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
ditto -x -k "$old" "$work/old"
ditto -x -k "$new" "$work/new"
mkdir "$work/home"
export HOME=$(cd "$work/home" && pwd -P)
"$work"/old/*/install-preview.command
cli="$HOME/.local/bin/maru-preview"
app="$HOME/Applications/MARU WorkBench Preview.app"
# Simulate a live app with an argument, without opening a GUI.
( exec -a "$app/Contents/MacOS/MaruWorkbench" /bin/sleep 30 ) &
stub=$!
trap 'kill "$stub" 2>/dev/null || true; rm -rf "$work"' EXIT
if "$work"/new/*/install-preview.command --upgrade > "$work/result"; then exit 1; fi
grep -F '미리보기를 종료하세요.' "$work/result"
kill "$stub"
wait "$stub" 2>/dev/null || true
trap 'rm -rf "$work"' EXIT
echo "Running preview guard PASS"
cp "$cli" "$work/cli"
echo '# local edit' >> "$cli"
if "$work"/new/*/install-preview.command --upgrade; then exit 1; fi
grep -q 'local edit' "$cli"
cp "$work/cli" "$cli"
"$work"/new/*/install-preview.command --upgrade
cmp "$work/cli" "$cli"
codesign --verify --deep --strict "$app"
codesign --verify --deep --strict "$HOME/Library/Application Support/MARU WorkBench/preview-backups"/backup.*/previous.bundle
test ! -e "$HOME/Applications/MARU WorkBench.app"
"$cli" studio control status >/dev/null
echo "Upgrade and backup validation PASS"
