#!/bin/bash
# Local development only. Keep the existing release and CLI in place.
set -euo pipefail
cd "$(dirname "$0")"
umask 077
app="$HOME/Applications/MARU WorkBench Preview.app"
cli="$HOME/.local/bin/maru-preview"
[[ ! -e "$app" && ! -L "$app" && ! -e "$cli" && ! -L "$cli" ]] || { echo "기존 개발판을 보호합니다."; exit 1; }
src="MARU WorkBench.app"
codesign --verify --deep --strict "$src"
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$src/Contents/Info.plist")
[[ "$version" == *-dev.* ]] || { echo '개발판 전용입니다.'; exit 1; }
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
mv "$tmp/Preview.app" "$app"
mv "$tmp/maru-preview" "$cli" || { mv "$app" "$tmp/Preview.app"; exit 1; }
echo "$app · $version"
