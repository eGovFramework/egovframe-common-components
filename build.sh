#!/bin/bash
set -eu
cd "$(dirname "$0")"
app="$PWD/MARU WorkBench.app"
c="$app/Contents"
mkdir -p "$c"/{Resources,MacOS}
cp Info.plist "$c/"
cp ./{security-report,network-check} "$c/Resources/"
cp AppIcon.icns maru repositories github-check github-login.command readiness workbench.py antivirus.py network.py office.py "$c/Resources/"
swiftc -parse-as-library -target arm64-apple-macosx14.0 -module-cache-path "${TMPDIR:-/tmp}/maru-cache" Maru.swift Repos.swift Workspace.swift Antivirus.swift Network.swift Office.swift -o "$c/MacOS/MaruWorkbench"
codesign --force --sign - "$app"
codesign --verify --strict "$app"
