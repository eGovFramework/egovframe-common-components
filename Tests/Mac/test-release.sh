#!/bin/bash
# Verify the packaged application in a disposable home, without GitHub or package installs.
set -euo pipefail
cd "$(dirname "$0")/../.."
ver=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)
base="MARU-WorkBench-$ver-arm64"
(cd build && shasum -a 256 "$base.zip" | cmp - "$base.zip.sha256")
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
ditto -x -k "build/$base.zip" "$tmp"
scripts/package.sh --verify-extracted "$tmp/$base"
cd "$tmp/$base"
mkdir "$tmp/home"
HOME=$(cd "$tmp/home" && pwd -P)
export HOME GIT_CONFIG_NOSYSTEM=1 GIT_TERMINAL_PROMPT=0
./install.command --offline
if ./install.command --offline >/dev/null; then exit 1; fi
app="$HOME/Applications/MARU WorkBench.app"
codesign --verify --deep --strict "$app"
test "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist")" = "$ver"
cli="$HOME/.local/bin/maru"
# A fresh Mac can skip linking repositories, but viewing setup must not
# initialize gh, create a package lock, write history, or connect to any host.
(
    export HOME="$tmp/empty"
    mkdir "$HOME"
    "$app/Contents/Resources/maru" essential status >/dev/null
    "$app/Contents/Resources/maru" ops plan personal | /usr/bin/python3 -I -c 'import json,sys; p=json.load(sys.stdin);assert p["bundled"] and p["rows"] and not p["repos"] and not p["changing"]'
    "$app/Contents/Resources/maru" ops versions >/dev/null
    "$app/Contents/Resources/maru" studio tokens status --tab servers >/dev/null
    test -z "$(find "$HOME" -mindepth 1 -print -quit)"
    echo 'Read-only setup and bundled installation list PASS'
)
"$cli" studio tokens status --tab repair | /usr/bin/python3 -I -c 'import sys,json; p=json.load(sys.stdin); assert not any(row["buttons"] for row in p["rows"])'
/usr/bin/python3 -I -B -c 'import sys; sys.path.insert(0,sys.argv[1]); import lab_runner; assert lab_runner.run("function solve(x){return x+1}",41)=={"value":42}' "$app/Contents/Resources"
"$cli" studio tokens status --tab lab | /usr/bin/python3 -I -c 'import sys,json;data=json.load(sys.stdin);assert not data["models"] and any("OMP" in row["title"] for row in data["rows"])'
for page in java database containers projects terminal access fleet agents delivery security knowledge control tokens; do
    "$cli" studio "$page" | /usr/bin/python3 -I -c 'import sys,json;assert json.load(sys.stdin)["rows"]'
done
for lang in java node python; do
    key="si-$lang"
    name="sample-$lang"
    token=$("$cli" studio projects plan "$key" --name "$name" | /usr/bin/python3 -I -c 'import json,sys;print(json.load(sys.stdin)["token"])')
    if "$cli" studio projects apply "$key" stale --name "$name" 2>/dev/null; then exit 1; fi
    "$cli" studio projects apply "$key" "$token" --name "$name"
    dest="$HOME/Developer/si/$name"
    test "$(git -C "$dest" symbolic-ref --short HEAD)" = main
    test -s "$dest/mise.toml"
    if "$cli" studio projects apply "$key" "$token" --name "$name" 2>/dev/null; then exit 1; fi
done
test -s "$HOME/Developer/si/sample-java/pom.xml"
test -s "$HOME/Developer/si/sample-python/pyproject.toml"
test -s "$HOME/Developer/si/sample-node/package.json"
echo 'Offline installation, policy fallback, project creation and overwrite protection PASS'
"$cli" studio inventory | /usr/bin/python3 -I -c 'import sys,json;items=json.load(sys.stdin)["projects"];assert len(items)==3 and all(x["branch"]=="main" for x in items)'
echo 'Inventory PASS'
for key in personal si public; do
    token=$("$cli" baseline "$key" | /usr/bin/python3 -I -c 'import sys,json;d=json.load(sys.stdin);assert d["source"]=="bundled";print(d["token"])')
    "$cli" baseline "$key" export "$token" | /usr/bin/python3 -I -c 'from pathlib import Path;import sys,json;f=Path(json.load(sys.stdin)["saved"]);assert f.is_file() and str(Path.home()) not in f.read_text()'
done
"$cli" baseline llm | /usr/bin/python3 -I -c 'import sys,json;d=json.load(sys.stdin);assert d["source"]=="bundled" and not d["probed"] and all(r["state"]=="unknown" for r in d["rows"]) and {r["required"] for r in d["rows"]}=={True,False}'
for group in monitor notify; do
    "$cli" configure status "$group" | /usr/bin/python3 -I -c 'import sys,json;d=json.load(sys.stdin);assert not d["ids"] and d["presets"] and d["tools"] and not d["links"]'
done
printf '%s' '{"target":"home","ids":["grafana"]}' | "$cli" configure save monitor >/dev/null
"$cli" baseline public | /usr/bin/python3 -I -c 'import sys,json;rows={r["id"]:r for r in json.load(sys.stdin)["rows"]};assert rows["monitor"]["state"]=="unknown" and rows["notify"]["state"]=="unconfigured"'
"$cli" models status | /usr/bin/python3 -I -c 'import sys,json;d=json.load(sys.stdin);assert not d["links"] and not d["adapters"] and all(not m["backedUp"] for m in d["models"])'
"$cli" baseline si | /usr/bin/python3 -I -c 'import sys,json;d=json.load(sys.stdin);assert {r["id"] for r in d["rows"] if r["required"]}=={"jdk17","rte","spring-mvc","was"} and not any(r["id"]=="java" for r in d["rows"])'
printf '%s' '{"choices":{"was":"skip","database":"postgres","web-server":"auto","container":"auto"},"confirm":[]}' | "$cli" baseline si scope | /usr/bin/python3 -I -c 'import sys,json;d=json.load(sys.stdin);assert {r["id"] for r in d["rows"] if r.get("conditional") and r["required"]}=={"database"}'
echo 'Baseline export PASS'
test -s ax.md
echo 'Offline operations'
"$cli" control enroll fixture auditor > "$tmp/fixture-path"
test -s "$(cat "$tmp/fixture-path")"
"$cli" control revoke fixture
for k in public-egov si-spring; do
    token=$("$cli" studio delivery plan "$k" --name demo | /usr/bin/python3 -I -c 'import json,sys;print(json.load(sys.stdin)["token"])')
    echo demo | "$cli" studio delivery apply "$k" "$token" --stdin >/dev/null
done
grep -q egovframe-boot "$HOME/Developer/public/demo/pom.xml"
grep -q spring-boot "$HOME/Developer/si/demo/pom.xml"
for spec in "security report-7" "knowledge export"; do
    read -r screen action <<< "$spec"
    token=$("$cli" studio "$screen" plan "$action" --folder "$HOME/Developer/public/demo" | /usr/bin/python3 -I -c 'import json,sys;print(json.load(sys.stdin)["token"])')
    "$cli" studio "$screen" apply "$action" "$token" --folder "$HOME/Developer/public/demo" >/dev/null
done
test "$(find "$HOME/Library/Application Support/MARU WorkBench/handover" -name '*.md' | wc -l)" -eq 10
codesign --verify --deep --strict "$app"
echo 'Device registration, project templates, reports and handover PASS'
if [[ "$ver" != *-* ]]; then
    test ! -e install-preview.command
    if ./install.command --upgrade >/dev/null 2>&1; then exit 1; fi
    echo 'Stable package and reinstall guard PASS'
    token=$("$cli" ops retire-plan | /usr/bin/python3 -I -c 'import json,sys;print(json.load(sys.stdin)["token"])')
    cp "$cli" "$tmp/original-cli"
    printf '# user edit\n' >> "$cli"
    if "$cli" ops retire "$token" >/dev/null 2>&1; then exit 1; fi
    test -x "$app/Contents/MacOS/MaruWorkbench"
    cat "$tmp/original-cli" > "$cli"
    "$cli" ops retire "$token"
    test ! -e "$app" && test ! -e "$cli" || exit 1
    removed="$HOME/Library/Application Support/MARU WorkBench/removed"
    cmp "$tmp/original-cli" "$removed"/*/maru
    codesign --verify --deep --strict "$removed"/*/previous.bundle
    ./install.command --offline
    test -x "$cli"
    echo 'Reversible removal, edited CLI protection and reinstall PASS'
    exit 0
fi
./install-preview.command
test -x "$HOME/.local/bin/maru-preview"
"$HOME/.local/bin/maru-preview" studio fleet >/dev/null
if ./install-preview.command >/dev/null; then exit 1; fi
codesign --verify --deep --strict "$app"
echo 'Side-by-side preview PASS'
if ./install-preview.command --upgrade >/dev/null; then exit 1; fi
for command in "ops deploy" "ops rollback" "ops retire" "av enable" "av disable" "av weekly"; do
    read -r section verb <<< "$command"
    reason=$("$HOME/.local/bin/maru-preview" "$section" "$verb" 2>&1 || true)
    [[ "$reason" == *"정식 앱에서 관리하세요"* ]] || exit 1
done
echo "Preview safeguards PASS"
