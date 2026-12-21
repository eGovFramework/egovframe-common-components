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
    @MainActor private static func wait(_ model:StudioModel) async throws {
        for _ in 0..<500 {
            if !model.busy { return }
            try await Task.sleep(nanoseconds:20_000_000)
        }
        throw NSError(domain:"MARUTest",code:1)
    }
    @MainActor static func main() async throws {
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
        let model = StudioModel()
        let home = ProcessInfo.processInfo.environment["MARU_TEST_HOME"]!
        let project = home+"/Developer/si/sample"
        for key in routes {
            model.select(key)
            try await wait(model)
            precondition(!model.rows.isEmpty, key+" "+model.message)
        }
        model.select("delivery")
        try await wait(model)
        model.name = "sample"
        model.plan("si-spring")
        try await wait(model)
        precondition(model.confirming && model.preview.contains(project), model.message)
        precondition(!FileManager.default.fileExists(atPath:project))
        model.confirming = false
        model.apply()
        try await wait(model)
        precondition(FileManager.default.fileExists(atPath:project+"/pom.xml"),model.message)
        model.select("knowledge",project)
        try await wait(model)
        model.name = "Java"
        model.plan("find")
        try await wait(model)
        precondition(model.confirming,model.message)
        model.confirming = false
        model.apply()
        try await wait(model)
        precondition(model.message.contains("README.md"),model.message)
        model.select("agents",project)
        model.select("security",project)
        try await wait(model)
        precondition(model.rows.contains{$0.title=="보고서"},model.message)
        print("6 Swift models, approval, stdin, creation, retrieval and rapid switching PASS")
    }
}
SWIFT
for key in fleet agents delivery security knowledge control; do
    "$cli" studio "$key" status > "$temp/$key.json"
done
swiftc -parse-as-library -target arm64-apple-macosx14.0 -module-cache-path "${TMPDIR:-/tmp}/maru-cache" "$temp/Board.swift" "$temp/Studio.swift" Repos.swift Workspace.swift Antivirus.swift Network.swift Office.swift Operations.swift Runtime.swift Portfolio.swift Baseline.swift AXHub.swift -o "$temp/routes"
mkdir "$temp/home"
export MARU_TEST_HOME="$(cd "$temp/home" && pwd -P)"
export MARU_TEST_CLI="$cli"
cat > "$temp/maru" <<'LAUNCH'
#!/bin/bash
export HOME="$MARU_TEST_HOME"
exec "$MARU_TEST_CLI" "$@"
LAUNCH
chmod 700 "$temp/maru"
"$temp/routes" "$temp"
