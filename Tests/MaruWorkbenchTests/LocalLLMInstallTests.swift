import Foundation
import Testing
@testable import MaruWorkbench

struct LocalLLMInstallTests {
    @Test func onlyPublicCatalogModelsCanReachTheLocalAPI() throws {
        for name in ["", "qwen3", "qwen3:0.6b\n", "--help", "qwen3:0.6b;id", "registry.example/model:latest", "../model", "gemma3:4b\0"] {
            #expect(throws: SprintIssue.self) { try LocalOllama.Request.pull(name).arguments() }
        }
        for name in ["qwen3:0.6b", "llama3.2:1b", "gemma3:4b"] {
            let args = try LocalOllama.Request.pull(name).arguments()
            #expect(args.first == "-q")
            #expect(!args.contains("--location") && !args.contains("-L"))
            #expect(args.last == "http://127.0.0.1:11434/api/pull")
            let body = try #require(args.dropLast().last)
            let fields = try JSONDecoder().decode([String: String].self, from: Data(body.utf8))
            #expect(fields == ["model": name])
        }
        let tags = try LocalOllama.Request.tags.arguments()
        #expect(tags.last == "http://127.0.0.1:11434/api/tags")
    }

    @Test func fragmentedDownloadRequiresTerminalSuccess() throws {
        var stream = LocalOllama.PullStream()
        var updates = [String]()
        let event = "{\"status\":\"받는 중\",\"completed\":1,\"total\":4}\n"
        for byte in (event + event + "{\"status\":\"success\"}").utf8 {
            try stream.consume(Data([byte])) { updates.append($0) }
        }
        try stream.finish { updates.append($0) }
        #expect(updates == ["받는 중 · 25%"])
        var interrupted = LocalOllama.PullStream()
        try interrupted.consume(Data(event.utf8)) { _ in }
        #expect(throws: SprintIssue.self) { try interrupted.finish { _ in } }
    }

    @Test func downloadRejectsServerErrorsAndOversizedEvents() throws {
        var stream = LocalOllama.PullStream()
        let response = "{\"status\":\"pulling\"}\n{\"error\":\"disk full\"}\n{\"status\":\"success\"}\n"
        let error = #expect(throws: SprintIssue.self) { try stream.consume(Data(response.utf8)) { _ in } }
        #expect(error?.localizedDescription == "disk full")
        var oversized = LocalOllama.PullStream()
        #expect(throws: SprintIssue.self) { try oversized.consume(Data(repeating: 65, count: 65537)) { _ in } }
    }

    @Test func appBundlesAndExecutableServersCountButPlainFilesDoNot() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root.appendingPathComponent("LM Studio.app"), withIntermediateDirectories: true)
        let server = root.appendingPathComponent("llama-server")
        try Data().write(to: server)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: server.path)
        func installed(_ runtime: LocalLLMRuntime) -> Bool { runtime.detected(applications: [root.path], bins: [root.path]) }
        #expect(installed(.studio))
        #expect(!installed(.ollama))
        #expect(!installed(.llama))
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: server.path)
        #expect(installed(.llama))
    }

    @Test func splashRequiresSupportedHardwareAndOnlyTrustsItsOwnFormula() {
        let minimum = OperatingSystemVersion(majorVersion: 26, minorVersion: 4, patchVersion: 0)
        #expect(LocalLLMRuntime.splashSupported(chip: "Apple M3 Max", os: minimum))
        #expect(LocalLLMRuntime.splashSupported(chip: "Apple M10", os: minimum))
        #expect(!LocalLLMRuntime.splashSupported(chip: "Apple M2 Ultra", os: minimum))
        #expect(!LocalLLMRuntime.splashSupported(chip: "Intel Core i9", os: minimum))
        #expect(!LocalLLMRuntime.splashSupported(chip: "Apple M5 Pro", os: .init(majorVersion: 26, minorVersion: 3, patchVersion: 9)))
        #expect(LocalLLMRuntime.splash.steps == [["trust", "--formula", "incoai/tap/splash"], ["install", "--formula", "incoai/tap/splash"]])
    }

    @Test func removalRequiresMatchingReceiptAndActiveExecutable() throws {
        let fm = FileManager.default
        let prefix = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        defer { try? fm.removeItem(at: prefix) }
        let keg = prefix.appendingPathComponent("Cellar/splash/1.9.1")
        let opt = prefix.appendingPathComponent("opt/splash")
        try fm.createDirectory(at: keg, withIntermediateDirectories: true)
        try fm.createDirectory(at: opt.deletingLastPathComponent(), withIntermediateDirectories: true)
        try fm.createSymbolicLink(at: opt, withDestinationURL: keg)
        let binary = keg.appendingPathComponent("splash")
        try Data().write(to: binary)
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: binary.path)
        let receipt = keg.appendingPathComponent("INSTALL_RECEIPT.json")
        func candidate(_ url: URL) -> LocalLLMRuntime.Installation? {
            LocalLLMRuntime.splash.installation(prefix: prefix, executable: url)
        }
        #expect(candidate(binary) == nil)
        try Data(#"{"source":{"tap":"other/tap"}}"#.utf8).write(to: receipt)
        #expect(candidate(binary) == nil)
        let valid = Data(#"{"source":{"tap":"incoai/tap"}}"#.utf8)
        try valid.write(to: receipt)
        let selected = try #require(candidate(binary))
        #expect(selected.version == "1.9.1")
        let external = prefix.appendingPathComponent("splash")
        try fm.copyItem(at: binary, to: external)
        #expect(candidate(external) == nil)
        try valid.write(to: receipt, options: .atomic)
        #expect(candidate(binary) != selected)
    }

    @Test func removalTargetsOnlyTheSelectedPackageWithoutZapOrForce() {
        let targets: [LocalLLMRuntime:[String]] = [
            .ollama:["uninstall","--formula","ollama"], .studio:["uninstall","--cask","lm-studio"],
            .llama:["uninstall","--formula","llama.cpp"], .splash:["uninstall","--formula","incoai/tap/splash"]
        ]
        for (runtime, expected) in targets {
            let steps = runtime.packageSteps(removing: true)
            #expect(steps.last == expected)
            #expect(steps.dropLast().allSatisfy { $0 == ["trust","--formula","incoai/tap/splash"] })
        }
    }

    @Test func unrelatedAppAndDirectoryAreNotTheSplashCLI() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: root) }
        try fm.createDirectory(at: root.appendingPathComponent("Splash.app"), withIntermediateDirectories: true)
        let path = root.appendingPathComponent("splash")
        try fm.createDirectory(at: path, withIntermediateDirectories: false)
        func detected() -> Bool { LocalLLMRuntime.splash.detected(applications: [root.path], bins: [root.path]) }
        #expect(!detected())
        try fm.removeItem(at: path)
        try fm.createSymbolicLink(at: path, withDestinationURL: URL(fileURLWithPath: "/usr/bin/true"))
        #expect(detected())
    }

    @Test func externalDownloadsRequireDevelopmentAndHonorFleetOfflineMode() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        let profile = home.appendingPathComponent("Library/Application Support/MARU WorkBench/network/profile")
        let fleet = home.appendingPathComponent(".config/maru/fleet.json")
        for file in [profile, fleet] { try fm.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true) }
        func check() throws { try DevelopmentNetwork.check(home: home, operation: "모델 다운로드") }
        for value in ["public", "si", "unknown", ""] {
            try value.write(to: profile, atomically: true, encoding: .utf8)
            #expect(throws: SprintIssue.self) { try check() }
        }
        try "personal\n".write(to: profile, atomically: true, encoding: .utf8)
        try #"{"offline":true}"#.write(to: fleet, atomically: true, encoding: .utf8)
        #expect(throws: SprintIssue.self) { try check() }
        try #"{"offline":false}"#.write(to: fleet, atomically: true, encoding: .utf8)
        try check()
        try fm.removeItem(at: fleet)
        try fm.createSymbolicLink(at: fleet, withDestinationURL: profile)
        #expect(throws: SprintIssue.self) { try check() }
    }
}
