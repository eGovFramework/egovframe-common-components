#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
policy=$(./repositories show chezmoi-dotfiles | sed -n '2p')
[[ -f "$policy/docs/maru-install-v1.json" && ! -L "$policy/docs/maru-install-v1.json" ]] || { echo 'dotfiles 설치 규격이 필요합니다.'; exit 1; }
MARU_POLICY_DIR="$policy/docs" ./build.sh
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Info.plist)
name="MARU-WorkBench-$version-arm64"
stage=$(mktemp -d)
trap 'rm -rf "$stage"' EXIT
mkdir -p "build" "$stage/$name"
ditto "MARU WorkBench.app" "$stage/$name/MARU WorkBench.app"
cp install.command docs/install.md docs/studio.md "$stage/$name/"
ditto -c -k --keepParent "$stage/$name" "build/$name.zip"
(cd build && shasum -a 256 "$name.zip" > "$name.zip.sha256")
