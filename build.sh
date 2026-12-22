#!/bin/bash
# 설치된 앱의 소스 업데이트(ops.py deploy)가 저장소 루트의 이 파일을 실행하고
# 루트에 생긴 "MARU WorkBench.app"을 설치한다. 파일과 출력 위치를 옮기지 않는다.
set -eu
cd "$(dirname "$0")"
output="$PWD/MARU WorkBench.app"
mkdir -p build
# 잠금은 열린 파일 9번에 걸려 있어 이 스크립트가 강제 종료되어도 함께 풀린다.
exec 9>build/.lock
/usr/bin/python3 -I -c 'import fcntl; fcntl.flock(9, fcntl.LOCK_EX | fcntl.LOCK_NB)' 2>/dev/null || { echo '다른 빌드가 진행 중입니다. 끝난 뒤 다시 실행하세요.' >&2; exit 1; }
# 임시 폴더에서 서명 확인까지 마친 뒤 교체한다. 교체 중 실패하면 이전 앱을 되돌리고,
# 강제 종료로 되돌리지 못했으면 다음 빌드가 시작할 때 되돌린다.
restore() {
    local previous
    for previous in "$PWD"/build/stage.*/previous.app; do
        if [[ -d "$previous" && ! -e "$output" ]]; then mv "$previous" "$output"; fi
    done
    rm -rf "$PWD"/build/stage.*
}
trap restore EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
restore
stage=$(mktemp -d "$PWD/build/stage.XXXXXX")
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
        file="$MARU_POLICY_DIR/maru-$policy.json"
        [[ -f "$file" && ! -L "$file" ]] || { echo "설치 규격 확인 필요: maru-$policy.json" >&2; exit 1; }
        cp "$file" "$c/Resources/"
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
codesign --verify --deep --strict "$app"
if [[ -e "$output" ]]; then mv "$output" "$stage/previous.app"; fi
mv "$app" "$output"
