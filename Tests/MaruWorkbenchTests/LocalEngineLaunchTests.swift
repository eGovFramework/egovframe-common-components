import Foundation
import Testing
@testable import MaruWorkbench

struct LocalEngineLaunchTests {
    @Test func offlineSplashGuidanceDoesNotMaskOtherLaunchFailures() {
        let log = "cannot resolve private/repo: HF_HUB_OFFLINE is set; missing commit"
        let message = LocalLLMRuntime.splash.exitMessage(status: 1, log: log, download: false, catalog: true)
        #expect(message.contains("다운로드 후 실행") && !message.contains("private/repo"))
        let file = LocalLLMRuntime.splash.exitMessage(status: 1, log: log, download: false, catalog: false)
        #expect(file.contains("보조 가중치"))
        let other = LocalLLMRuntime.splash.exitMessage(status: 1, log: "port in use", download: false, catalog: true)
        #expect(other.contains("port in use"))
    }

    @Test func studioSeedsMissingPacksWithoutMovingOrReplacingFiles() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at: home) }
        let source = home.appendingPathComponent("bundle")
        let user = home.appendingPathComponent("user")
        let paths = ["extensions/backends/llama-1", "extensions/backends/vendor/_amphibian/python@2",
                     "extensions/frameworks/harmony-1", "bundled-models/vendor/model"]
        for path in paths {
            let pack = source.appendingPathComponent(path)
            try fm.createDirectory(at: pack, withIntermediateDirectories: true)
            try Data([42]).write(to: pack.appendingPathComponent("file"))
        }
        try StudioResources.seed(from: source, into: user)
        for path in paths {
            let local = user.appendingPathComponent((path.hasPrefix("bundled-") ? ".internal/" : "") + path + "/file")
            #expect(try Data(contentsOf: local) == Data([42]))
            try Data([17]).write(to: local)
            try StudioResources.seed(from: source, into: user)
            #expect(try Data(contentsOf: local) == Data([17]))
            #expect(try Data(contentsOf: source.appendingPathComponent(path + "/file")) == Data([42]))
        }
    }

    @Test func studioShellProtectionSurvivesExternalEditsAndRestoresTheProfile() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: home) }
        let file = home.appendingPathComponent(".zshenv")
        let original = "export ORIGINAL=한글"
        try Data(original.utf8).write(to: file)
        try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
        try StudioShellProtection.set(true, home: home)
        try StudioShellProtection.set(true, home: home)
        #expect(try StudioShellProtection.enabled(home: home))
        let shell = Process()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.environment = ["ZDOTDIR": home.path, "HOME": home.path]
        let output = Pipe()
        shell.standardOutput = output
        shell.arguments = ["-c", #"/bin/sh -c 'printf "%s:%s" "$ORIGINAL" "$SKIP_DEPS_UNBUNDLING"'"#]
        try shell.run()
        shell.waitUntilExit()
        #expect(shell.terminationStatus == 0)
        #expect(output.fileHandleForReading.readDataToEndOfFile() == Data("한글:1".utf8))
        let edited = try String(contentsOf: file, encoding: .utf8) + "\n# another setting\n"
        try Data(edited.utf8).write(to: file)
        try StudioShellProtection.set(false, home: home)
        #expect(try Data(contentsOf: file) == Data((original + "\n# another setting\n").utf8))
        #expect(try fm.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int == 0o600)
    }

    @Test func studioShellProtectionRejectsUserOverridesAndLinks() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try fm.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: home) }
        let file = home.appendingPathComponent(".zshenv")
        try StudioShellProtection.set(true, home: home)
        #expect(try StudioShellProtection.enabled(home: home))
        let custom = Data("export SKIP_DEPS_UNBUNDLING=custom\n".utf8)
        try custom.write(to: file)
        #expect(throws: SprintIssue.self) { try StudioShellProtection.set(false, home: home) }
        let other = home.appendingPathComponent("other")
        try fm.moveItem(at: file, to: other)
        try fm.createSymbolicLink(at: file, withDestinationURL: other)
        #expect(throws: SprintIssue.self) { try StudioShellProtection.set(true, home: home) }
        #expect(try Data(contentsOf: other) == custom)
    }

    @Test @MainActor func studioCLIRequiresCurrentProcessAndBothControlFiles() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: home) }
        let gate = try StudioLaunchGate(home: home)
        let root = home.appendingPathComponent(".lmstudio/.internal")
        let server = root.appendingPathComponent("http-server.json")
        try Data(#"{"pid":31,"port":41343}"#.utf8).write(to: server)
        #expect(!gate.ready(pid: 31))
        try Data("{}".utf8).write(to: root.appendingPathComponent("local-inference.json"))
        #expect(!gate.ready(pid: 32))
        #expect(gate.ready(pid: 31))
        try Data("{}".utf8).write(to: server)
        #expect(!gate.ready(pid: 31))
    }

    @Test func studioProfileUpgradePreservesUserFunctionAndArguments() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: home, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: home) }
        let file = home.appendingPathComponent(".zshenv")
        let original = "function lms() { print -r -- user:$#:$1; }\n"
        let previous = "\n# MARU WorkBench: LM Studio CLI\nexport SKIP_DEPS_UNBUNDLING=1\n# End MARU WorkBench: LM Studio CLI\n"
        try Data((original + previous).utf8).write(to: file)
        try StudioShellProtection.set(true, home: home)
        let shell = Process(), output = Pipe()
        shell.executableURL = URL(fileURLWithPath: "/bin/zsh")
        shell.environment = ["ZDOTDIR":home.path,"HOME":home.path]
        shell.arguments = ["-c", "lms 'a b'"]
        shell.standardOutput = output
        try shell.run()
        shell.waitUntilExit()
        #expect(output.fileHandleForReading.readDataToEndOfFile() == Data("user:1:a b\n".utf8))
        try StudioShellProtection.set(false, home: home)
        #expect(try Data(contentsOf: file) == Data(original.utf8))
    }

    @Test func unsignedStudioCannotSeedUserRuntimes() throws {
        let home = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        #expect(throws: SprintIssue.self) {
            try StudioResources.prepare(executable: home.appendingPathComponent("Fake.app/Contents/MacOS/LM Studio"), home: home)
        }
    }
    @Test func localFilesStayOfflineAndCannotEscapeTheLibrary() throws {
        let fm = FileManager.default
        let home = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString).resolvingSymlinksInPath()
        let root = home.appendingPathComponent("Library/Application Support/MARU WorkBench/model-library")
        try fm.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? fm.removeItem(at: home) }
        let file = root.appendingPathComponent("한글 --port 2000.gguf")
        let content = Data("GGUF".utf8) + Data(repeating: 0, count: 64)
        try content.write(to: file)
        let llama = try LocalLLMRuntime.llama.arguments(.file(file), home: home, download: false)
        #expect(llama.contains(file.path) && llama.contains("127.0.0.1") && !llama.contains("2000"))
        let index = try #require(llama.firstIndex(of: "--alias"))
        let alias = try #require(llama.dropFirst(index + 1).first)
        #expect(alias.wholeMatch(of: #/gguf-[0-9a-f]{20}/#) != nil)
        let other = root.appendingPathComponent("other.gguf")
        try content.write(to: other)
        let next = try LocalLLMRuntime.llama.arguments(.file(other), home: home, download: false)
        #expect(!next.contains(alias))
        let splash = try LocalLLMRuntime.splash.arguments(.file(file), home: home, download: false)
        #expect(splash.contains("--offline") && splash.contains(file.path) && splash.contains("127.0.0.1"))
        let outside = home.appendingPathComponent("outside.gguf")
        try content.write(to: outside)
        let link = root.appendingPathComponent("link.gguf")
        try fm.createSymbolicLink(at: link, withDestinationURL: outside)
        let projector = root.appendingPathComponent("MMProj.gguf")
        try content.write(to: projector)
        try Data(repeating: 88, count: 70).write(to: file)
        for item in [outside, link, projector, file] {
            #expect(throws: SprintIssue.self) { try LocalLLMRuntime.validateGGUF(item, home: home) }
        }
    }
}
