#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
# build.sh는 Sources/CLI 전체를 번들에 넣는다. 추적하지 않는 파일의 배포를 막는다.
extra=$(git ls-files --others -x __pycache__ -x .DS_Store -- Sources Resources)
[[ -z "$extra" ]] || { printf '추적하지 않는 파일을 정리하세요:\n%s\n' "$extra" >&2; exit 1; }
policy=$(Sources/CLI/repositories show chezmoi-dotfiles | sed -n '2p')
[[ -f "$policy/docs/maru-install-v1.json" && ! -L "$policy/docs/maru-install-v1.json" ]] || { echo 'dotfiles 설치 규격이 필요합니다.'; exit 1; }
MARU_POLICY_DIR="$policy/docs" ./build.sh
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)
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
if [[ "$version" == *-* ]]; then cp scripts/install-preview.command "$stage/$name/"; fi
cp scripts/install.command docs/install.md docs/studio.md docs/ax.md docs/server-recovery.md "$stage/$name/"
ditto -c -k --keepParent "$stage/$name" "build/$name.zip"
(cd build && shasum -a 256 "$name.zip" > "$name.zip.sha256")
