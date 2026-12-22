#!/bin/bash
# Run local regression checks against a new preview and a previous archive.
set -euo pipefail
old=${1:?Provide the previous preview zip}
[[ "$old" = /* ]] || old="$PWD/$old"
cd "$(dirname "$0")/.."
version=$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' Resources/Info.plist)
new="build/MARU-WorkBench-$version-arm64.zip"
[[ -f "$old" && ( "$version" == *-beta.* || "$version" == *-rc.* ) && ! "$old" -ef "$new" ]] || exit 2
make test-cli PYTHON=/usr/bin/python3
scripts/package.sh
app="MARU WorkBench.app"
codesign --verify --deep --strict "$app"
size=$(du -sk "$app" | awk '{print $1}')
echo "App disk usage $size KiB"
test "$size" -lt 51200
bash Tests/Mac/test-repos.sh
bash Tests/Mac/test-views.sh
bash Tests/Mac/test-release.sh
bash Tests/Mac/test-upgrade.sh "$old" "$new"
git diff --check
echo "Preview regression checks PASS"
