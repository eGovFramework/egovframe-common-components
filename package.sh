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
if [[ -n "${MARU_NOTARY_PROFILE:-}" ]]; then
    [[ -n "${MARU_SIGN_IDENTITY:-}" ]] || { echo 'Developer ID 서명이 필요합니다.'; exit 1; }
    ditto -c -k --keepParent "$stage/$name/MARU WorkBench.app" "$stage/notary.zip"
    xcrun notarytool submit "$stage/notary.zip" --keychain-profile "$MARU_NOTARY_PROFILE" --wait
    xcrun stapler staple "$stage/$name/MARU WorkBench.app"
    xcrun stapler validate "$stage/$name/MARU WorkBench.app"
fi
if [[ "$version" == *-* ]]; then cp install-preview.command "$stage/$name/"; fi
cp install.command docs/install.md docs/studio.md docs/ax.md docs/server-recovery.md "$stage/$name/"
ditto -c -k --keepParent "$stage/$name" "build/$name.zip"
(cd build && shasum -a 256 "$name.zip" > "$name.zip.sha256")
