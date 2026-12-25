import Foundation

enum LocalLLMRuntime: String, CaseIterable, Identifiable, Sendable {
    case ollama, studio, llama, splash
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ollama: "Ollama"
        case .studio: "LM Studio"
        case .llama: "llama.cpp"
        case .splash: "Splash"
        }
    }

    private var package: String {
        switch self {
        case .ollama: "ollama"
        case .studio: "lm-studio"
        case .llama: "llama.cpp"
        case .splash: "splash"
        }
    }
    var steps: [[String]] { packageSteps(removing: false) }

    func packageSteps(removing: Bool) -> [[String]] {
        let target = self == .splash ? "incoai/tap/" + package : package
        let command = [removing ? "uninstall" : "install", self == .studio ? "--cask" : "--formula", target]
        guard self == .splash else { return [command] }
        return [["trust", "--formula", target], command]
    }
    var command: String { steps.map { "brew " + $0.joined(separator: " ") }.joined(separator: "\n") }

    var requirement: String? {
        guard self == .splash else { return nil }
        var size = 0
        let key = "machdep.cpu.brand_string"
        guard sysctlbyname(key, nil, &size, nil, 0) == 0, size > 0 else { return "Mac 칩을 확인할 수 없습니다." }
        var chip = [CChar](repeating: 0, count: size)
        guard sysctlbyname(key, &chip, &size, nil, 0) == 0 else { return "Mac 칩을 확인할 수 없습니다." }
        return Self.splashSupported(chip: String(cString: chip), os: ProcessInfo.processInfo.operatingSystemVersion)
            ? nil : "Apple M3 이상 · macOS 26.4 이상 필요"
    }

    static func splashSupported(chip: String, os: OperatingSystemVersion) -> Bool {
        guard chip.hasPrefix("Apple M"), let generation = Int(chip.dropFirst(7).prefix(while: \.isNumber)) else { return false }
        return generation >= 3 && (os.majorVersion, os.minorVersion) >= (26, 4)
    }

    private static let prefixes = ["/opt/homebrew/bin", "/usr/local/bin"]
    private static var brew: String? {
        prefixes.lazy.map { $0 + "/brew" }.first { FileManager.default.isExecutableFile(atPath: $0) }
    }
    static var hasBrew: Bool { brew != nil }

    var installed: Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser.path
        return detected(applications: ["/Applications", home + "/Applications"], bins: Self.prefixes + [home + "/.local/bin"])
    }

    func detected(applications: [String], bins: [String]) -> Bool {
        let fm = FileManager.default
        if (self == .ollama || self == .studio) && applications.contains(where: { fm.fileExists(atPath: $0 + "/" + title + ".app") }) { return true }
        let binary = switch self {
        case .ollama: "ollama"
        case .studio: "lms"
        case .llama: "llama-server"
        case .splash: "splash"
        }
        return bins.contains { bin in
            let path = bin + "/" + binary
            var directory: ObjCBool = false
            return fm.fileExists(atPath: path, isDirectory: &directory) && !directory.boolValue && fm.isExecutableFile(atPath: path)
        }
    }

    struct Installation: Equatable, Sendable {
        let version: String
        let executable: URL
        let receiptID: UInt64
    }

    // Match the executable WorkBench actually launches, not just a package with the same name.
    var managedInstallation: Installation? {
        guard let brew = Self.brew,
              let url = try? executable(home: FileManager.default.homeDirectoryForCurrentUser) else { return nil }
        return installation(prefix: URL(fileURLWithPath: brew).deletingLastPathComponent().deletingLastPathComponent(),
                            executable: url)
    }

    func installation(prefix: URL, executable: URL) -> Installation? {
        struct Receipt: Decodable {
            struct Source: Decodable { let tap: String; let version: String? }
            let source: Source
        }
        let fm = FileManager.default
        let name = package
        let root = prefix.appendingPathComponent(self == .studio ? "Caskroom/\(name)" : "opt/\(name)")
        let receipt = root.appendingPathComponent(self == .studio ? ".metadata/INSTALL_RECEIPT.json" : "INSTALL_RECEIPT.json")
        guard let attrs = try? fm.attributesOfItem(atPath: receipt.path),
              let id = attrs[.systemFileNumber] as? UInt64,
              let data = try? Data(contentsOf: receipt),
              let source = try? JSONDecoder().decode(Receipt.self, from: data).source,
              fm.isExecutableFile(atPath: executable.path) else { return nil }
        let resolved = executable.resolvingSymlinksInPath()
        let version: String
        if self == .studio {
            guard source.tap == "homebrew/cask", let v = source.version,
                  !v.isEmpty, !v.contains("/"), v != ".", v != ".." else { return nil }
            let link = root.appendingPathComponent("\(v)/LM Studio.app")
            guard (try? fm.destinationOfSymbolicLink(atPath: link.path)) != nil,
                  link.appendingPathComponent("Contents/MacOS/LM Studio").resolvingSymlinksInPath() == resolved,
                  Bundle(url: link.resolvingSymlinksInPath())?.bundleIdentifier == "ai.elementlabs.lmstudio" else { return nil }
            version = v
        } else {
            let keg = root.resolvingSymlinksInPath()
            guard source.tap == (self == .splash ? "incoai/tap" : "homebrew/core"),
                  keg.deletingLastPathComponent().path == prefix.appendingPathComponent("Cellar/\(name)").path,
                  resolved.path.hasPrefix(keg.path + "/") else { return nil }
            version = keg.lastPathComponent
        }
        return Installation(version: version, executable: resolved, receiptID: id)
    }

    func install() throws {
        guard !installed else { return }
        if let requirement { throw SprintIssue(requirement) }
        try DevelopmentNetwork.check(home: FileManager.default.homeDirectoryForCurrentUser, operation: "로컬 LLM 설치")
        try changePackage(removing: nil)
        guard installed else { throw SprintIssue("설치 후 기본 경로에서 \(title)을 찾지 못했습니다.") }
        if self == .studio {
            let home = FileManager.default.homeDirectoryForCurrentUser
            try StudioResources.prepare(executable: executable(home: home), home: home)
        }
    }

    func uninstall(_ expected: Installation) throws {
        try changePackage(removing: expected)
        guard managedInstallation == nil else { throw SprintIssue("\(title) 삭제 후에도 Homebrew 설치본이 남아 있습니다.") }
    }

    private func changePackage(removing expected: Installation?) throws {
        guard let brew = Self.brew else { throw SprintIssue("먼저 Homebrew를 설치하세요.") }
        var environment = ProcessInfo.processInfo.environment
        environment["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        environment["HOMEBREW_NO_INSTALL_CLEANUP"] = "1"
        environment["HOMEBREW_NO_AUTOREMOVE"] = "1"
        // Scope third-party formula trust to this operation, never the user's Homebrew configuration.
        let fm = FileManager.default
        let config = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        if self == .splash {
            try fm.createDirectory(at: config, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
            environment["XDG_CONFIG_HOME"] = config.path
            environment.removeValue(forKey: "HOMEBREW_NO_REQUIRE_TAP_TRUST")
        }
        defer { if self == .splash { try? fm.removeItem(at: config) } }
        for step in packageSteps(removing: expected != nil) {
            if let expected, step.first == "uninstall" {
                let sample = LocalEngineProbe.scan(owned: [:], ports: [self: port])[self]
                guard sample?.pids.isEmpty == true, sample?.occupied == false else {
                    throw SprintIssue("\(title) 실행 상태와 포트 \(port)를 확인하고 완전히 중지한 뒤 삭제하세요.")
                }
                guard managedInstallation == expected else {
                    throw SprintIssue("설치본이 변경되었습니다. 새로고침한 뒤 삭제 대상을 다시 확인하세요.")
                }
            }
            try run(brew, arguments: step, environment: environment)
        }
    }

    private func run(_ brew: String, arguments: [String], environment: [String:String]) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: brew)
        process.arguments = arguments
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = FileHandle.nullDevice
        process.environment = environment
        let output = Pipe()
        process.standardOutput = output
        process.standardError = output
        try process.run()
        var tail = Data()
        while let chunk = try output.fileHandleForReading.read(upToCount: 8192), !chunk.isEmpty {
            tail.append(chunk)
            if tail.count > 2048 { tail.removeFirst(tail.count - 2048) }
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw SprintIssue("\(title) Homebrew 작업 실패 · \(String(decoding: tail, as: UTF8.self))")
        }
    }
}

enum LocalOllama {
    static let catalog = ["qwen3:0.6b", "llama3.2:1b", "gemma3:4b"]

    static func models() throws -> [String] {
        struct Tags: Decodable {
            struct Model: Decodable { let name: String }
            let models: [Model]
        }
        var data = Data()
        try request(.tags) { chunk in
            guard data.count + chunk.count <= 4 * 1024 * 1024 else { throw SprintIssue("Ollama 모델 목록이 너무 큽니다.") }
            data.append(chunk)
        }
        return try JSONDecoder().decode(Tags.self, from: data).models.map(\.name)
    }

    static func pull(_ name: String, progress: @escaping @Sendable (String) -> Void) throws -> [String] {
        try DevelopmentNetwork.check(home: FileManager.default.homeDirectoryForCurrentUser, operation: "모델 다운로드")
        var stream = PullStream()
        try request(.pull(name)) { try stream.consume($0, progress: progress) }
        try stream.finish(progress: progress)
        let installed = try models()
        guard installed.contains(name) else { throw SprintIssue("다운로드 후 Ollama 목록에서 모델을 찾지 못했습니다.") }
        return installed
    }

    enum Request {
        case tags, pull(String)

        func arguments() throws -> [String] {
            // -q must be first: ignore curlrc, including proxy and redirect settings.
            let base = "http://127.0.0.1:11434/api/"
            let common = ["-q", "--noproxy", "*", "--silent", "--fail", "--no-buffer", "--connect-timeout", "3"]
            switch self {
            case .tags:
                return common + ["--max-time", "5", base + "tags"]
            case .pull(let name):
                guard LocalOllama.catalog.contains(name) else { throw SprintIssue("목록에 있는 Ollama 모델만 다운로드할 수 있습니다.") }
                let body = try JSONEncoder().encode(["model": name])
                return common + ["--max-time", "7200", "--header", "Content-Type: application/json",
                                 "--data-binary", String(decoding: body, as: UTF8.self), base + "pull"]
            }
        }
    }

    private static func request(_ request: Request, receive: (Data) throws -> Void) throws {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
        process.arguments = try request.arguments()
        process.environment = [:]
        process.standardInput = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        try process.run()
        do {
            while let chunk = try pipe.fileHandleForReading.read(upToCount: 8192), !chunk.isEmpty { try receive(chunk) }
        } catch {
            if process.isRunning { process.terminate() }
            process.waitUntilExit()
            throw error
        }
        process.waitUntilExit()
        guard process.terminationStatus == 0 else {
            throw SprintIssue("로컬 Ollama 요청 실패 · 127.0.0.1:11434에서 Ollama가 실행 중인지 확인하세요. (curl \(process.terminationStatus))")
        }
    }

    struct PullStream {
        private struct Event: Decodable {
            let status, error: String?
            let completed, total: Int64?
        }
        private var pending = Data()
        private var last = ""
        private var success = false

        mutating func consume(_ chunk: Data, progress: (String) -> Void) throws {
            pending.append(chunk)
            while let end = pending.firstIndex(of: 10) {
                let line = pending[..<end]
                guard line.count <= 65536 else { throw SprintIssue("Ollama 응답이 너무 큽니다.") }
                if !line.isEmpty {
                    let event = try JSONDecoder().decode(Event.self, from: line)
                    if let error = event.error { throw SprintIssue(String(decoding: error.utf8.prefix(1024), as: UTF8.self)) }
                    guard let status = event.status, !success else { throw SprintIssue("Ollama 다운로드 응답을 확인하세요.") }
                    success = status == "success"
                    var text = String(decoding: status.utf8.prefix(160), as: UTF8.self)
                    if let done = event.completed, let total = event.total, total > 0, (0...total).contains(done) {
                        text += " · \(Int(Double(done) / Double(total) * 100))%"
                    }
                    if !success && text != last { last = text; progress(text) }
                }
                pending.removeSubrange(...end)
            }
            guard pending.count <= 65536 else { throw SprintIssue("Ollama 응답이 너무 큽니다.") }
        }

        mutating func finish(progress: (String) -> Void) throws {
            if !pending.isEmpty { try consume(Data([10]), progress: progress) }
            guard success else { throw SprintIssue("Ollama 다운로드가 완료되지 않았습니다.") }
        }
    }
}
