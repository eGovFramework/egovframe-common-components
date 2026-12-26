import AppKit
import CryptoKit
import Foundation

enum EngineSource: Equatable {
    case standard, file(URL), catalog(SplashModel)

    var isCatalog: Bool {
        if case .catalog = self { return true }
        return false
    }

    var title: String {
        switch self {
        case .standard: return ""
        case .file(let file): return file.lastPathComponent
        case .catalog(let model): return model.id
        }
    }
}

extension LocalLLMRuntime {
    var port: Int {
        switch self {
        case .ollama: return 11434
        case .studio: return 1234
        case .llama: return 8081
        case .splash: return 8000
        }
    }

    func executable(home: URL) throws -> URL {
        let fm = FileManager.default
        let binary: String
        switch self {
        case .ollama: binary = "ollama"
        case .llama: binary = "llama-server"
        case .splash: binary = "splash"
        case .studio: binary = "LM Studio"
        }
        var candidates: [URL] = []
        if self != .studio {
            candidates = ["/opt/homebrew/bin", "/usr/local/bin", home.path + "/.local/bin"].map {
                URL(fileURLWithPath: $0).appendingPathComponent(binary)
            }
        }
        if self == .studio || self == .ollama {
            for dir in ["/Applications", home.path + "/Applications"] {
                let contents = URL(fileURLWithPath: dir).appendingPathComponent(title + ".app/Contents")
                candidates.append(contents.appendingPathComponent(self == .studio ? "MacOS/LM Studio" : "Resources/ollama"))
            }
        }
        guard let url = candidates.first(where: { fm.isExecutableFile(atPath: $0.path) }) else {
            throw SprintIssue("\(title) 실행 파일이 없습니다. 앱 설치 경로를 확인하세요.")
        }
        return url
    }

    func exitMessage(status: Int32, log: String, download: Bool, catalog: Bool) -> String {
        if self == .splash, !download,
           ["hf_hub_offline", "not found in cache", "not in the cache", "not cached",
            "localentrynotfounderror"].contains(where: log.lowercased().contains) {
            let action = catalog ? "Splash 추천 모델에서 같은 모델을 선택하고 ‘다운로드 후 실행’을 누르세요."
                : "Splash 추천 모델에서 호환 모델과 보조 가중치를 받은 뒤 다시 연결하세요."
            return "오프라인 실행에 필요한 모델 캐시가 없습니다. \(action)"
        }
        let detail = log.split(whereSeparator: \.isNewline).last.map { String($0.prefix(220)) } ?? ""
        let safe = PeerMerge.sensitive(detail) ? "엔진 설정과 모델 호환성을 확인하세요." : detail
        return "\(title) 종료 (\(status)) · \(safe)"
    }

    func arguments(_ source: EngineSource, home: URL, download: Bool) throws -> [String] {
        let local = ["--host", "127.0.0.1", "--port", String(port)]
        switch (self, source) {
        case (.ollama, .standard): return ["serve"]
        case (.studio, .standard): return []
        case (.splash, .catalog(let model)):
            guard try SplashModel.load().contains(model) else { throw SprintIssue("Splash 목록을 다시 확인하세요.") }
            if download {
                try DevelopmentNetwork.check(home: home, operation: "Splash 모델 다운로드")
            }
            return ["serve", "--model", model.id] + local + (download ? [] : ["--offline"])
        case (.llama, .file(let file)), (.splash, .file(let file)):
            try Self.validateGGUF(file, home: home)
            if self == .llama {
                // Without --alias llama-server advertises the absolute path, which is not a valid OMP ID.
                let relative = String(file.path.dropFirst(home.path.count)).precomposedStringWithCanonicalMapping
                let key = SHA256.hash(data: Data(relative.utf8)).prefix(10).map { String(format: "%02x", $0) }.joined()
                return ["--model", file.path, "--alias", "gguf-" + key, "--metrics", "--ctx-size", "4096"] + local
            }
            return ["serve", "--model", "local/workbench", "--model-dir", file.path,
                    "--offline", "--language-only"] + local
        default: throw SprintIssue("실행할 모델을 선택하세요.")
        }
    }

    static func validateGGUF(_ file: URL, home: URL) throws {
        let root = home.appendingPathComponent("Library/Application Support/MARU WorkBench/model-library")
        var info = stat()
        guard file.isFileURL, file.pathExtension.lowercased() == "gguf",
              !file.lastPathComponent.lowercased().contains("mmproj"),
              file.standardizedFileURL.path == file.path, file.resolvingSymlinksInPath().path == file.path,
              file.path.hasPrefix(root.path + "/"), lstat(file.path, &info) == 0,
              info.st_mode & S_IFMT == S_IFREG, info.st_nlink == 1, info.st_size > 24 else {
            throw SprintIssue("보관함에서 모델 본체를 다시 선택하세요. 링크나 이미지 프로젝터는 실행할 수 없습니다.")
        }
        let handle = try FileHandle(forReadingFrom: file)
        defer { try? handle.close() }
        guard try handle.read(upToCount: 4) == Data("GGUF".utf8) else { throw SprintIssue("GGUF 헤더를 확인하세요.") }
    }
}

@MainActor final class LocalEngines: ObservableObject {
    static let shared = LocalEngines()
    typealias Engine = LocalLLMRuntime
    private let ports = Dictionary(uniqueKeysWithValues: Engine.allCases.map { ($0, $0.port) })
    private var children = [Engine:Process]()
    private var restarting = Set<Engine>()
    private var terminating = false
    @Published private(set) var removing: Engine?
    @Published private(set) var stopping = Set<Engine>()
    @Published private(set) var delayedStudio: Int32?
    private var studioDeadline: Task<Void, Never>?
    @Published private var studioGate: StudioLaunchGate?
    var waitingForStudioCLI: Bool { studioGate != nil }
    @Published private(set) var starting = Set<Engine>() {
        didSet {
            guard starting.isEmpty != oldValue.isEmpty else { return }
            if starting.isEmpty { EnergyBudget.shared.endInteraction() }
            else { EnergyBudget.shared.beginInteraction() }
        }
    }
    @Published private(set) var samples = [Engine:LocalEngineSample]()
    @Published private(set) var selected = [Engine:EngineSource]()
    @Published private(set) var messages = [Engine:String]()
    @Published private(set) var running = Set<Engine>()
    @Published private(set) var downloading = false

    var splashPreparing: Bool {
        guard !stopping.contains(.splash), let sample = samples[.splash], !sample.occupied else { return false }
        return starting.contains(.splash) || sample.preparing
    }

    private init() {
        NotificationCenter.default.addObserver(self, selector: #selector(shutdown), name: NSApplication.willTerminateNotification, object: nil)
    }

    @objc private func shutdown() {
        terminating = true
        restarting.removeAll()
        for (engine, child) in children where child.isRunning { requestStop(engine, child) }
    }

    func monitor() async {
        while !Task.isCancelled {
            let owned = children.mapValues(\.processIdentifier), ports = self.ports
            let result = await Task.detached(priority: .utility) { LocalEngineProbe.scan(owned: owned, ports: ports) }.value
            if !Task.isCancelled, owned == children.mapValues(\.processIdentifier) {
                samples = result
                if result[.splash]?.ready == true { downloading = false }
            }
            do { try await Task.sleep(for: .seconds(3)) } catch { return }
        }
    }

    func available(_ engine: Engine) -> Bool {
        guard removing != engine, !running.contains(engine), !starting.contains(engine),
              let sample = samples[engine] else { return false }
        return sample.pids.isEmpty && (engine == .studio || !sample.occupied)
    }

    func canRemove(_ engine: Engine) -> Bool {
        available(engine) && samples[engine]?.occupied == false && !stopping.contains(engine)
    }

    func uninstall(_ engine: Engine, installation: Engine.Installation) async throws {
        guard removing == nil, canRemove(engine) else {
            throw SprintIssue("\(engine.title) 삭제 불가 · 실행 중인 엔진을 중지하고 포트 \(engine.port) 사용 여부를 확인하세요.")
        }
        removing = engine
        defer { removing = nil }
        try await Task.detached { try engine.uninstall(installation) }.value
        selected[engine] = nil
        messages[engine] = nil
    }

    private func beginStudioLaunch() -> Bool {
        do {
            if studioGate == nil {
                studioGate = try StudioLaunchGate(home: FileManager.default.homeDirectoryForCurrentUser)
            }
            studioGate?.cancelObservation()
            return true
        } catch {
            messages[.studio] = error.localizedDescription
            return false
        }
    }

    private func observeStudioLaunch(_ pid: Int32) {
        studioGate?.observe(pid: pid) { [weak self] ready in
            self?.studioGate = nil
            if !ready { self?.messages[.studio] = "LM Studio CLI 준비 상태를 확인하지 못했습니다. 실행 상태를 확인하세요." }
        }
    }

    func start(_ engine: Engine, source: EngineSource, download: Bool = false) {
        guard !terminating, removing != engine, children[engine] == nil, !starting.contains(engine) else { return }
        if engine == .studio, !beginStudioLaunch() { return }
        starting.insert(engine)
        messages[engine] = nil
        let ports = self.ports
        Task {
            do {
                let (url, args) = try await Task.detached(priority: .userInitiated) {
                    let home = FileManager.default.homeDirectoryForCurrentUser
                    if let reason = engine.requirement { throw SprintIssue(reason) }
                    let url = try engine.executable(home: home)
                    let args = try engine.arguments(source, home: home, download: download)
                    let sample = LocalEngineProbe.scan(owned: [:], ports: ports)[engine]
                    guard let sample, sample.pids.isEmpty, engine == .studio || !sample.occupied else {
                        throw SprintIssue("이미 실행 중이거나 포트가 사용 중입니다. 외부 프로세스는 변경하지 않습니다.")
                    }
                    if engine == .studio {
                        try StudioResources.prepare(executable: url, home: home)
                    }
                    return (url, args)
                }.value
                guard !terminating else { starting.remove(engine); return }
                // Electron helpers can inherit stdout and keep a pipe open after the app exits.
                let child = Process(), pipe = engine == .studio ? nil : Pipe()
                child.executableURL = url
                child.arguments = args
                child.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
                child.standardInput = FileHandle.nullDevice
                child.standardOutput = pipe?.fileHandleForWriting ?? FileHandle.nullDevice
                child.standardError = child.standardOutput
                var environment = ProcessInfo.processInfo.environment
                if engine == .studio {
                    // The default first-run migration moves files out of the signed bundle.
                    environment[StudioResources.skipUnbundling] = "1"
                } else if engine == .ollama {
                    environment["OLLAMA_HOST"] = "127.0.0.1:\(engine.port)"
                    environment["OLLAMA_NO_CLOUD"] = "1"
                    environment.removeValue(forKey: "OLLAMA_ORIGINS")
                }
                child.environment = environment
                try child.run()
                try? pipe?.fileHandleForWriting.close()
                children[engine] = child
                running.insert(engine)
                starting.remove(engine)
                selected[engine] = source
                if engine == .studio { observeStudioLaunch(child.processIdentifier) }
                if engine == .splash {
                    downloading = download
                    samples[engine] = LocalEngineSample(preparing: true)
                }
                let log = await Task.detached(priority: .utility) {
                    var tail = Data()
                    while let pipe {
                        let bytes = pipe.fileHandleForReading.availableData
                        if bytes.isEmpty { break }
                        tail.append(bytes.suffix(2048))
                        if tail.count > 2048 { tail.removeFirst(tail.count - 2048) }
                    }
                    child.waitUntilExit()
                    return String(decoding: tail, as: UTF8.self)
                }.value
                if engine == .studio {
                    studioDeadline?.cancel()
                    studioDeadline = nil
                    delayedStudio = nil
                    if !restarting.contains(engine) { studioGate = nil }
                }
                children[engine] = nil
                // The previous sample belongs to the stopped child, not an external server.
                samples[engine] = nil
                running.remove(engine)
                if engine == .splash { downloading = false }
                if stopping.remove(engine) == nil && child.terminationStatus != 0 {
                    messages[engine] = engine.exitMessage(status: child.terminationStatus, log: log,
                                                          download: download, catalog: source.isCatalog)
                }
                if restarting.remove(engine) != nil { start(engine, source: source) }
            } catch {
                if engine == .studio { studioGate = nil }
                starting.remove(engine)
                messages[engine] = error.localizedDescription
            }
        }
    }

    private func requestStop(_ engine: Engine, _ child: Process) {
        if engine == .studio, let app = NSRunningApplication(processIdentifier: child.processIdentifier), app.terminate() {
            return
        }
        child.terminate()
    }

    func stop(_ engine: Engine, restart: Bool = false) {
        guard let child = children[engine], child.isRunning, stopping.insert(engine).inserted else { return }
        if restart {
            if engine == .studio, !beginStudioLaunch() {
                stopping.remove(engine)
                return
            }
            restarting.insert(engine)
        }
        requestStop(engine, child)
        guard engine == .studio else { return }
        studioDeadline = Task { [weak self, weak child] in
            do { try await Task.sleep(for: .seconds(8)) } catch { return }
            guard let self, let child, self.children[.studio] === child, child.isRunning else { return }
            self.delayedStudio = child.processIdentifier
        }
    }

    func finishStudioStop(pid: Int32, force: Bool) {
        guard delayedStudio == pid, let child = children[.studio], child.processIdentifier == pid,
              child.isRunning, stopping.contains(.studio) else { return }
        if force && kill(pid, SIGKILL) == 0 { return }
        delayedStudio = nil
        stopping.remove(.studio)
        restarting.remove(.studio)
        studioGate = nil
        if force { messages[.studio] = "LM Studio 종료에 실패했습니다. 앱 창을 확인하세요." }
    }
}
