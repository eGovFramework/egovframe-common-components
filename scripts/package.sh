#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")/.."
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)
files=(scripts/install.command scripts/node-service.command Sources/CLI/signing.py docs/install.md docs/studio.md docs/ax.md docs/server-recovery.md docs/node-service.md)
if [[ "$version" == *-* ]]; then files+=(scripts/install-preview.command); fi

# 실제 ZIP에서 꺼낸 파일을 배포 전과 오프라인 설치 테스트에서 같은 기준으로 검사한다.
verify_package() {
    local folder="$1" app="$1/MARU WorkBench.app" helper size icon
    local resources="$app/Contents/Resources"
    test -x "$folder/install.command"
    test -x "$folder/node-service.command"
    if [[ "$version" == *-* ]]; then test -x "$folder/install-preview.command"; fi
    test -x "$app/Contents/MacOS/MaruWorkbench"
    test -x "$resources/maru"
    if [[ "$version" == *-* ]]; then
        codesign --verify --deep --strict "$app"
        for helper in MaruLabRunner MaruKeyStore MaruDocPDF MaruNextTask MaruNodeProbe; do
            test -x "$app/Contents/Helpers/$helper"
            codesign --verify --strict "$app/Contents/Helpers/$helper"
        done
    else
        /usr/bin/python3 -I Sources/CLI/signing.py --verify "$app"
    fi
    for size in 180 192 512; do
        icon="icon-$size.png"
        if [[ $size == 180 ]]; then icon=apple-touch-icon.png; fi
        sips -g format -g pixelWidth -g pixelHeight "$resources/$icon" |
            awk -v size="$size" '
                $1=="format:" {png=($2=="png")}
                $1=="pixelWidth:" {width=$2}
                $1=="pixelHeight:" {height=$2}
                END {exit !(png && width==size && height==size)}
            ' || { echo "PNG 아이콘 확인 필요: $icon (${size}×${size})" >&2; exit 1; }
    done
    /usr/bin/python3 -I - "$folder" "${files[@]}" <<'VERIFY'
from pathlib import Path
import plistlib
import sys

folder = Path(sys.argv[1])
contents = folder / "MARU WorkBench.app/Contents"
info = plistlib.loads((contents / "Info.plist").read_bytes())
if info != plistlib.loads(Path("Resources/Info.plist").read_bytes()) or info["CFBundleIconFile"] != "MaruMoon.icns":
    sys.exit("배포 앱의 Info.plist를 확인하세요.")

files = [Path(name) for name in sys.argv[2:]]
if {p.name for p in folder.iterdir()} != {p.name for p in files} | {contents.parent.name}:
    sys.exit("배포 폴더의 파일 목록을 확인하세요.")
for source in files:
    if (folder / source.name).read_bytes() != source.read_bytes():
        sys.exit(f"배포 파일 불일치: {source}")

cli = Path("Sources/CLI")
sources = {p.relative_to(cli): p for p in cli.rglob("*")
           if "__pycache__" not in p.parts and p.name != ".DS_Store" and p.is_file()}
sources.update({Path(p.name): p for p in Path("Resources/Policies").glob("*.json")})
sources[Path("MaruMoon.icns")] = Path("Resources/AppIcon.icns")
sources[Path("FolderView.applescript")] = Path("Resources/FolderView.applescript")
resources = contents / "Resources"
expected = set(sources) | {Path("apple-touch-icon.png"), Path("icon-192.png"), Path("icon-512.png")}
actual = {p.relative_to(resources) for p in resources.rglob("*") if not p.is_dir()}
if actual != expected:
    sys.exit(f"배포 리소스 목록 불일치: {sorted(map(str, actual ^ expected))}")
for name, source in sources.items():
    if (resources / name).read_bytes() != source.read_bytes():
        sys.exit(f"배포 리소스 불일치: {name}")
VERIFY
}

if [[ "${1:-}" == --verify-extracted ]]; then
    verify_package "${2:?배포 폴더가 필요합니다.}"
    exit 0
fi
if [[ "$version" != *-* ]]; then
    [[ -z "${MARU_NOTARY_PROFILE:-}" ]] || { echo '정식 개인 서명 배포에서는 MARU_NOTARY_PROFILE을 해제하세요.' >&2; exit 1; }
    /usr/bin/python3 -I Sources/CLI/signing.py --preflight
fi
mkdir -p build
exec 8>build/.package.lock
/usr/bin/python3 -I -c 'import fcntl; fcntl.flock(8, fcntl.LOCK_EX | fcntl.LOCK_NB)' 2>/dev/null || { echo '다른 배포 작업이 진행 중입니다.' >&2; exit 1; }

# build.sh는 Sources/CLI 전체를 번들에 넣는다. 추적하지 않는 파일의 배포를 막는다.
extra=$(git ls-files --others -x __pycache__ -x .DS_Store -- Sources Resources)
[[ -z "$extra" ]] || { printf '추적하지 않는 파일을 정리하세요:\n%s\n' "$extra" >&2; exit 1; }
# Release inputs must be reproducible even without a personal dotfiles checkout.
MARU_POLICY_DIR="$PWD/Resources/Policies" ./build.sh
name="MARU-WorkBench-$version-arm64"
stage=$(mktemp -d "$PWD/build/package.XXXXXX")
trap 'rm -rf "$stage"' EXIT
mkdir "$stage/$name"
ditto "MARU WorkBench.app" "$stage/$name/MARU WorkBench.app"
if [[ -n "${MARU_NOTARY_PROFILE:-}" ]]; then
    [[ -n "${MARU_SIGN_IDENTITY:-}" ]] || { echo 'Developer ID 서명이 필요합니다.'; exit 1; }
    ditto -c -k --keepParent "$stage/$name/MARU WorkBench.app" "$stage/notary.zip"
    xcrun notarytool submit "$stage/notary.zip" --keychain-profile "$MARU_NOTARY_PROFILE" --wait
    xcrun stapler staple "$stage/$name/MARU WorkBench.app"
    xcrun stapler validate "$stage/$name/MARU WorkBench.app"
fi
cp "${files[@]}" "$stage/$name/"
# 기존 ZIP에 덧쓰지 않는다. 압축 해제와 해시 생성까지 성공한 뒤 같은 볼륨에서 교체한다.
ditto -c -k --keepParent "$stage/$name" "$stage/$name.zip"
ditto -x -k "$stage/$name.zip" "$stage/unpacked"
verify_package "$stage/unpacked/$name"
(cd "$stage" && shasum -a 256 "$name.zip" > "$name.zip.sha256")
archive="build/$name.zip"
for target in "$archive" "$archive.sha256"; do
    [[ ! -L "$target" && ( ! -e "$target" || -f "$target" ) ]] || { echo "배포 경로 확인 필요: $target" >&2; exit 1; }
done
if [[ -f "$archive" ]]; then ln "$archive" "$stage/previous.zip"; fi
mv -f "$stage/$name.zip" "$archive"
if ! mv -f "$stage/$name.zip.sha256" "$archive.sha256"; then
    if [[ -f "$stage/previous.zip" ]]; then
        mv -f "$stage/previous.zip" "$archive"
    else
        rm -f "$archive"
    fi
    exit 1
fi
