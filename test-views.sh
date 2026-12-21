#!/bin/bash
# Compile the app's actual Swift routes and decoder with a test entry point.
set -euo pipefail
cd "$(dirname "$0")"
cli=${1:-"$PWD/MARU WorkBench.app/Contents/Resources/maru"}
temp=$(mktemp -d)
trap 'rm -rf "$temp"' EXIT
sed '/^@main struct Maru:App/,$d' Maru.swift > "$temp/Board.swift"
cp Studio.swift "$temp/Studio.swift"
cat >> "$temp/Studio.swift" <<'SWIFT'

@main struct ScreenTests {
    static func main() throws {
        let routes = ["fleet","agents","delivery","security","knowledge","control"]
        precondition(pages.count==icons.count && pages.count==27)
        for (index,key) in routes.enumerated() {
            let route = StudioPage.at(20+index)!
            precondition(route.key == key && route.title == pages[20+index] && route.icon == icons[20+index])
            let dir = URL(fileURLWithPath:CommandLine.arguments[1])
            let buffer = try Data(contentsOf:dir.appendingPathComponent(key+".json"))
            let reply = try JSONDecoder().decode(StudioResult.self,from:buffer)
            let rows = reply.rows!
            precondition(!rows.isEmpty)
            let ids = rows.flatMap{$0.buttons.map{$0.id}}
            precondition(Set(ids).count==ids.count)
            print(route.title,rows.count,"rows",ids.count,"actions")
        }
    }
}
SWIFT
for key in fleet agents delivery security knowledge control; do
    "$cli" studio "$key" status > "$temp/$key.json"
done
swiftc -parse-as-library -target arm64-apple-macosx14.0 -module-cache-path "${TMPDIR:-/tmp}/maru-cache" "$temp/Board.swift" "$temp/Studio.swift" Repos.swift Workspace.swift Antivirus.swift Network.swift Office.swift Operations.swift Runtime.swift Portfolio.swift Baseline.swift AXHub.swift -o "$temp/routes"
"$temp/routes" "$temp"
