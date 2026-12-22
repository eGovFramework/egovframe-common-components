#!/bin/bash
# 설치된 앱의 소스 업데이트(ops.py deploy)가 저장소 루트의 이 파일을 실행하고
# 루트에 생긴 "MARU WorkBench.app"을 설치한다. 파일과 출력 위치를 옮기지 않는다.
set -eu
cd "$(dirname "$0")"
output="$PWD/MARU WorkBench.app"
# 임시 폴더에서 서명 확인까지 마친 뒤 교체한다. 실패하면 이전 빌드가 그대로 남는다.
mkdir -p build
stage=$(mktemp -d "$PWD/build/stage.XXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/MARU WorkBench.app"
c="$app/Contents"
mkdir -p "$c"/{Resources,Helpers,MacOS}
cp Resources/Info.plist "$c/"
# Sources/CLI의 구조가 번들의 Contents/Resources 구조가 된다.
cp -R Sources/CLI/. "$c/Resources/"
find "$c/Resources" \( -name __pycache__ -o -name .DS_Store \) -prune -exec rm -rf {} +
cp Resources/AppIcon.icns "$c/Resources/MaruMoon.icns"
for size in 180 192 512; do
    icon="icon-$size.png"
    if [[ $size == 180 ]]; then icon=apple-touch-icon.png; fi
    sips -s format png -z "$size" "$size" Resources/AppIcon.icns --out "$c/Resources/$icon" >/dev/null
done
if [[ -n "${MARU_POLICY_DIR:-}" ]]; then
    for policy in install-v1 runtimes-v1 studio-v1 standards-v1 environments-v3 operations-v1 delivery-v1; do
        cp "$MARU_POLICY_DIR/maru-$policy.json" "$c/Resources/"
    done
fi
swift_build() {
    swiftc -Osize -parse-as-library -target arm64-apple-macosx14.0 -module-cache-path "${TMPDIR:-/tmp}/maru-cache" "$@"
}
clang -Os -target arm64-apple-macosx14.0 -framework JavaScriptCore Sources/Helpers/LabRunner.c -o "$c/Helpers/MaruLabRunner"
swift_build -D MARU_KEY_HELPER Sources/App/ModelKey.swift -o "$c/Helpers/MaruKeyStore"
swift_build Sources/Helpers/DocPDF.swift -o "$c/Helpers/MaruDocPDF"
swift_build Sources/Helpers/NextTask.swift -o "$c/Helpers/MaruNextTask"
for helper in MaruLabRunner MaruKeyStore MaruDocPDF MaruNextTask; do
    codesign --force --options runtime --sign "${MARU_SIGN_IDENTITY:--}" "$c/Helpers/$helper"
done
swift_build Sources/App/*.swift -o "$c/MacOS/MaruWorkbench"
if [[ -n "${MARU_SIGN_IDENTITY:-}" ]]; then
    codesign --force --options runtime --timestamp --sign "$MARU_SIGN_IDENTITY" "$app"
else
    codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"
rm -rf "$output"
mv "$app" "$output"
