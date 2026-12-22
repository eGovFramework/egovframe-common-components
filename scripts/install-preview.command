#!/bin/bash
# Local development only. Keep the existing release and CLI in place.
set -euo pipefail
cd "$(dirname "$0")"
umask 077
app="$HOME/Applications/MARU WorkBench Preview.app"
cli="$HOME/.local/bin/maru-preview"
# Drain the complete process list. An early grep exit can produce SIGPIPE under pipefail.
check_idle() {
    local result
    result=$(/bin/ps -axww -o command= | /usr/bin/awk -v exe="$app/Contents/MacOS/MaruWorkbench" '
        $0 == exe || index($0,exe " ") == 1 { seen=1 }
        END { print seen ? "busy" : "idle" }
    ') || { echo "실행 상태를 확인할 수 없습니다."; exit 1; }
    [[ "$result" == idle ]] || { echo "미리보기를 종료하세요."; exit 1; }
}
upgrade=false
if [[ "${1:-}" == --upgrade ]]; then
    [[ -d "$app" && ! -L "$app" && -f "$cli" && ! -L "$cli" ]] || { echo "기존 앱과 CLI를 확인하세요."; exit 1; }
    codesign --verify --deep --strict "$app"
    [[ "$(/usr/libexec/PlistBuddy -c 'Print :CFBundleIdentifier' "$app/Contents/Info.plist")" == local.maru.workbench.preview ]] || exit 1
    check_idle
    upgrade=true
elif [[ -e "$app" || -L "$app" || -e "$cli" || -L "$cli" ]]; then
    echo "기존 개발판을 보호합니다. 업데이트는 --upgrade를 사용하세요."; exit 1
fi
src="MARU WorkBench.app"
codesign --verify --deep --strict "$src"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$src/Contents/Info.plist")
[[ "$version" == *-dev.* || "$version" == *-beta.* || "$version" == *-rc.* ]] || { echo '개발판 전용입니다.'; exit 1; }
mkdir -p "$HOME/Applications" "$HOME/.local/bin"
tmp=$(mktemp -d "$HOME/Applications/.preview.XXXXXXXX")
trap 'rm -rf "$tmp"' EXIT
ditto "$src" "$tmp/Preview.app"
plist="$tmp/Preview.app/Contents/Info.plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleIdentifier local.maru.workbench.preview' "$plist"
/usr/libexec/PlistBuddy -c 'Set :CFBundleName MARU WorkBench Preview' "$plist"
codesign --force --sign - "$tmp/Preview.app"
codesign --verify --deep --strict "$tmp/Preview.app"
cat > "$tmp/maru-preview" <<'WRAPPER'
#!/bin/bash
exec "$HOME/Applications/MARU WorkBench Preview.app/Contents/Resources/maru" "$@"
WRAPPER
chmod 700 "$tmp/maru-preview"
if $upgrade; then
    cmp -s "$tmp/maru-preview" "$cli" || { echo "사용자 CLI를 유지합니다."; exit 1; }
    old=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$app/Contents/Info.plist")
    new=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleVersion' "$plist")
    [[ "$new" -gt "$old" ]] || { echo "현재 빌드 이상입니다."; exit 1; }
    dir="$HOME/Library/Application Support/MARU WorkBench/preview-backups"
    mkdir -p "$dir"
    backup=$(mktemp -d "$dir/backup.XXXXXXXX")
    check_idle
    mv "$app" "$backup/previous.bundle"
    if ! mv "$tmp/Preview.app" "$app" || ! codesign --verify --deep --strict "$app"; then
        if [[ -e "$app" ]]; then mv "$app" "$backup/failed.bundle"; fi
        mv "$backup/previous.bundle" "$app"
        exit 1
    fi
    echo "기존 버전 보관 · $backup"
else
    mv "$tmp/Preview.app" "$app"
    mv "$tmp/maru-preview" "$cli" || { mv "$app" "$tmp/Preview.app"; exit 1; }
fi
echo "$app · $version"
