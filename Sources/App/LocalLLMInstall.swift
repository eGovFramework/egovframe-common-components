import Foundation

enum LocalLLMRuntime: String, CaseIterable, Identifiable, Sendable {
    case ollama, studio, llama
    var id: String { rawValue }
    var title: String {
        switch self {
        case .ollama: "Ollama"
        case .studio: "LM Studio"
        case .llama: "llama.cpp"
        }
    }

    private var arguments: [String] {
        switch self {
        case .ollama: ["install", "--formula", "ollama"]
        case .studio: ["install", "--cask", "lm-studio"]
        case .llama: ["install", "--formula", "llama.cpp"]
        }
    }
    var command: String { "brew " + arguments.joined(separator: " ") }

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
        if self != .llama && applications.contains(where: { fm.fileExists(atPath: $0 + "/" + title + ".app") }) { return true }
        let binary = switch self {
        case .ollama: "ollama"
        case .studio: "lms"
        case .llama: "llama-server"
        }
        return bins.contains { fm.isExecutableFile(atPath: $0 + "/" + binary) }
    }

    func install() throws {
        guard !installed else { return }
        try DevelopmentNetwork.check(home: FileManager.default.homeDirectoryForCurrentUser, operation: "로컬 LLM 설치")
        guard let brew = Self.brew else { throw SprintIssue("먼저 Homebrew를 설치하세요.") }
        let process = Process()
        process.executableURL = URL(fileURLWithPath: brew)
        process.arguments = arguments
        process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        process.standardInput = FileHandle.nullDevice
        var environment = ProcessInfo.processInfo.environment
        environment["HOMEBREW_NO_AUTO_UPDATE"] = "1"
        environment["HOMEBREW_NO_INSTALL_CLEANUP"] = "1"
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
            throw SprintIssue("\(title) 설치 실패 · \(String(decoding: tail, as: UTF8.self))")
        }
        guard installed else { throw SprintIssue("설치 후 기본 경로에서 \(title)을 찾지 못했습니다.") }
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
