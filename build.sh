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
# The public DER certificate pins this Mac's Keychain identity across clean checkouts.
signing="$HOME/Library/Application Support/MARU WorkBench/signing"
identity="${MARU_SIGN_IDENTITY:-}"
if [[ -n "$identity" ]]; then
    app_sign=(--options runtime --timestamp --sign "$identity")
elif [[ -e "$signing" || -L "$signing" ]]; then
    cert="$signing/personal.cer"
    if [[ ! -d "$signing" || -L "$signing" || ! -O "$signing" || ! -s "$cert" || ! -f "$cert" || -L "$cert" || ! -O "$cert" ]]; then
        echo '개인 코드 서명 인증서가 없거나 잘못되었습니다. 임시 서명으로 전환하지 않습니다.' >&2
        exit 1
    fi
    # codesign selects certificates by their SHA-1 fingerprint, not by display name.
    identity=$(/usr/bin/shasum -a 1 < "$cert" | /usr/bin/awk '{print toupper($1)}')
    if [[ ! "$identity" =~ ^[0-9A-F]{40}$ ]] || ! /usr/bin/security find-identity -v -p codesigning | /usr/bin/grep -Fq " $identity "; then
        echo '개인 코드 서명 키 또는 신뢰 설정을 로그인 키체인에서 확인하세요. 빌드를 중단합니다.' >&2
        exit 1
    fi
    requirement="identifier \"local.maru.workbench\" and certificate leaf = H\"$identity\""
    app_sign=(--options runtime --timestamp=none --sign "$identity" -r="designated => $requirement")
else
    identity=-
    app_sign=(--sign -)
fi
stage=$(mktemp -d "$PWD/build/stage.XXXXXX")
app="$stage/MARU WorkBench.app"
c="$app/Contents"
mkdir -p "$c"/{Resources,Helpers,MacOS,Library/LaunchAgents}
cp Resources/Info.plist "$c/"
cp Resources/local.maru.workbench.incidents.plist "$c/Library/LaunchAgents/"
# Sources/CLI의 구조가 번들의 Contents/Resources 구조가 된다.
cp -R Sources/CLI/. "$c/Resources/"
cp Resources/FolderView.applescript "$c/Resources/"
find "$c/Resources" \( -name __pycache__ -o -name .DS_Store \) -prune -exec rm -rf {} +
cp Resources/AppIcon.icns "$c/Resources/MaruMoon.icns"
swift scripts/icon.swift --mobile "$c/Resources"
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
swift_build Sources/Helpers/NodeProbe.swift -o "$c/Helpers/MaruNodeProbe"
codesign --force --identifier local.maru.workbench.node --options runtime --sign "$identity" "$c/Helpers/MaruNodeProbe"
for helper in MaruLabRunner MaruKeyStore MaruDocPDF MaruNextTask; do
    codesign --force --options runtime --sign "$identity" "$c/Helpers/$helper"
done
swift_build Sources/App/*.swift -o "$c/MacOS/MaruWorkbench"
codesign --force "${app_sign[@]}" --entitlements Resources/Workbench.entitlements "$app"
codesign --verify --deep --strict "$app"
if [[ -n "${requirement:-}" ]]; then
    codesign --verify -R="$requirement" "$app"
fi
if [[ -e "$output" ]]; then mv "$output" "$stage/previous.app"; fi
mv "$app" "$output"
