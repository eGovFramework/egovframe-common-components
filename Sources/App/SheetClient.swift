import Darwin
import Foundation

// In v1 a nullable field is still required. Synthesized Optional decoding would
// silently accept a missing field, and encoding would omit it instead of null.
@propertyWrapper struct SheetNullable<Value: Codable & Hashable & Sendable>: Codable, Hashable, Sendable {
    let wrappedValue: Value?

    init(wrappedValue: Value?) { self.wrappedValue = wrappedValue }
    init(from decoder: Decoder) throws { wrappedValue = try Optional<Value>(from: decoder) }
    func encode(to encoder: Encoder) throws { try wrappedValue.encode(to: encoder) }
}

struct SheetCandidate: Codable, Hashable, Sendable {
    let projectId, projectPath, moduleId, modulePath: String
    @SheetNullable var branch: String?
}

struct SheetCheck: Codable, Sendable {
    let key: String
    let required: Bool
    let state, source: String
    @SheetNullable var reasonCode: String?
}

struct SheetInventory: Codable, Sendable {
    let observedAt: String
    let complete: Bool
    let candidates: [SheetCandidate]
    let issues: [SheetCheck]
}

struct SheetPreparation: Codable, Sendable {
    let selectionId, projectId, moduleId: String
    @SheetNullable var targetRevision: String?
    let observedAt, readiness: String
    let checks: [SheetCheck]
    @SheetNullable var latestRunId: String?
}

struct SheetPlan: Codable, Sendable {
    struct Scope: Codable, Sendable {
        let modulePath: String
        let patterns: [String]
    }

    let selectionId, targetRevision, planId, adapter: String
    let scope: Scope
    let evidence, argv: [String]
    let cwd: String
    let effects: [String]
    let approvalTtlSeconds, timeoutSeconds: Int
}

struct SheetCounts: Codable, Hashable, Sendable {
    let passed, failed, skipped: Int
}

struct SheetRun: Codable, Hashable, Sendable {
    let runId, planId, projectId, moduleId, targetRevision, phase: String
    @SheetNullable var outcome: String?
    @SheetNullable var reasonCode: String?
    @SheetNullable var startedAt: String?
    @SheetNullable var finishedAt: String?
    let terminationConfirmed: Bool
    @SheetNullable var exitCode: Int?
    @SheetNullable var counts: SheetCounts?
    let scopeComplete: Bool
}

struct SheetClientError: LocalizedError {
    let code: String
    let runId: String?

    init(code: String, runId: String? = nil) {
        self.code = code
        self.runId = runId
    }

    fileprivate static let mismatch = SheetClientError(code: "CONTRACT_MISMATCH")
    fileprivate static let lost = SheetClientError(code: "SESSION_LOST")

    fileprivate var action: String? {
        switch code {
        case "BAD_REQUEST", "UNSUPPORTED_VERB", "UNSUPPORTED_VERSION", "CONTRACT_MISMATCH": return "repair"
        case "OUT_OF_SCOPE", "ACCESS_DENIED", "SELECTION_CHANGED": return "select"
        case "TARGET_CHANGED", "NOT_READY", "PLAN_INVALID", "APPROVAL_EXPIRED", "SESSION_LOST": return "inspect"
        case "RUN_BUSY", "PLAN_CONSUMED", "RUN_ID_CONFLICT": return "status"
        case "RUN_NOT_FOUND": return "active"
        case "STORE_BUSY", "STORE_UNAVAILABLE", "STORE_CORRUPT", "SCHEMA_INCOMPATIBLE", "COMMIT_UNCERTAIN": return "recover"
        default: return nil
        }
    }

    var errorDescription: String? {
        switch code {
        case "RUNTIME_MISSING": return "Python 실행 도구를 찾지 못했습니다. Xcode 또는 명령줄 도구 설치를 확인하세요."
        case "OUT_OF_SCOPE": return "허용한 범위에서 확인할 수 없습니다. 연결이 아닌 실제 프로젝트 폴더를 선택하세요."
        case "ACCESS_DENIED": return "폴더를 읽을 수 없습니다. 접근 권한을 확인하고 다시 선택하세요."
        case "SELECTION_CHANGED": return "선택한 폴더가 바뀌었습니다. 실제 위치를 다시 선택하세요."
        case "TARGET_CHANGED": return "검토한 파일이나 도구가 바뀌었습니다. 준비부터 다시 확인하세요."
        case "NOT_READY", "PLAN_INVALID": return "사용할 수 있는 계획이 없습니다. 준비부터 다시 확인하세요."
        case "APPROVAL_EXPIRED": return "검토 시간이 지났습니다. 준비부터 다시 확인하세요."
        case "SESSION_LOST": return "작업표 연결이 끊겼습니다. 실행을 요청했다면 먼저 상태를 확인하세요."
        case "RUN_BUSY": return "아직 종료되지 않은 실행이 있습니다. 먼저 실행 상태를 확인하세요."
        case "PLAN_CONSUMED", "RUN_ID_CONFLICT": return "이미 접수한 실행이 있습니다. 기존 실행 상태를 확인하세요."
        case "RUN_NOT_FOUND": return "요청한 실행을 찾지 못했습니다. 진행 중인 실행을 다시 확인하세요."
        case "STORE_BUSY": return "실행 기록을 사용 중입니다. 잠시 뒤 상태를 다시 확인하세요."
        case "COMMIT_UNCERTAIN": return "실행 접수 여부를 확인하지 못했습니다. 다시 실행하지 말고 상태를 확인하세요."
        case "STORE_UNAVAILABLE", "STORE_CORRUPT", "SCHEMA_INCOMPATIBLE":
            return "실행 기록을 읽을 수 없습니다. 원본을 보존하고 복구한 뒤 상태를 다시 확인하세요."
        default: return "작업표 응답을 확인할 수 없습니다. 앱과 실행 도구가 같은 버전인지 확인하세요."
        }
    }
}

private enum SheetWire {
    static let limit = 1_048_576
    static let checks: Set<String> = ["identity", "scope", "declaration", "runtime", "tests"]

    static func id(_ text: String) -> Bool {
        guard let uuid = UUID(uuidString: text) else { return false }
        return uuid.uuid.6 >> 4 == 4 && uuid.uuid.8 >> 6 == 2 && uuid.uuidString.lowercased() == text
    }

    static func revision(_ text: String) -> Bool {
        text.utf8.count == 71 && text.hasPrefix("sha256:") && text.utf8.dropFirst(7).allSatisfy {
            (48...57).contains($0) || (97...102).contains($0)
        }
    }

    static func stamp(_ text: String) -> Bool {
        text.utf8.count == 24 && text.hasSuffix("Z") &&
            (try? Date.ISO8601FormatStyle(includingFractionalSeconds: true).parse(text)) != nil
    }

    static func safe(_ text: String) -> Bool {
        !text.isEmpty && text.rangeOfCharacter(from: .controlCharacters) == nil &&
            text.rangeOfCharacter(from: .newlines) == nil
    }

    static func relative(_ text: String) -> Bool {
        text == "." || (safe(text) && text.split(separator: "/", omittingEmptySubsequences: false)
            .allSatisfy { !$0.isEmpty && $0 != "." && $0 != ".." })
    }

    static func check(_ item: SheetCheck) -> Bool {
        guard checks.contains(item.key), relative(item.source) else { return false }
        if item.state == "met" { return item.reasonCode == nil }
        guard let reason = item.reasonCode, ["missing", "mismatch", "unknown"].contains(item.state) else { return false }
        return ["OUT_OF_SCOPE", "ACCESS_DENIED", "SCAN_INCOMPLETE", "INVALID_DECLARATION", "RUNTIME_MISSING",
                "RUNTIME_MISMATCH", "TEST_SCOPE_UNKNOWN", "UNSUPPORTED_SCOPE"].contains(reason)
    }

    // JSONDecoder accepts duplicate keys and integer-valued fractions. Check
    // lexical constraints before handing it the bounded, complete frame.
    static func validate(_ data: Data) throws {
        let invalid = SheetClientError.mismatch
        try data.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            guard let first = bytes.first(where: { $0 != 32 && $0 != 9 }), first == 123,
                  String(data: data, encoding: .utf8) != nil else { throw invalid }
            var stack = [Set<String>]()
            var i = 0
            while i < bytes.count {
                let byte = bytes[i]
                i += 1
                switch byte {
                case 123, 91: // { [
                    guard stack.count < 16 else { throw invalid }
                    stack.append([])
                case 125, 93: // } ]
                    guard let keys = stack.popLast() else { throw invalid }
                    if stack.isEmpty && keys.count != 5 { throw invalid }
                case 34:
                    let start = i
                    var escaped = false
                    while i < bytes.count && bytes[i] != 34 {
                        if bytes[i] == 92 { escaped = true; i += 1 }
                        i += 1
                    }
                    guard i < bytes.count else { throw invalid }
                    let end = i
                    i += 1
                    while i < bytes.count && (bytes[i] == 32 || bytes[i] == 9) { i += 1 }
                    if i < bytes.count && bytes[i] == 58 {
                        let key = escaped
                            ? try JSONDecoder().decode(String.self, from: data[(start - 1)...end])
                            : String(decoding: bytes[start..<end], as: UTF8.self)
                        guard !stack.isEmpty, stack[stack.count - 1].insert(key).inserted else { throw invalid }
                    }
                case 44:
                    while i < bytes.count && (bytes[i] == 32 || bytes[i] == 9) { i += 1 }
                    guard i < bytes.count, bytes[i] != 125, bytes[i] != 93 else { throw invalid }
                case 13, 46, 69: throw invalid // CR, decimal point, uppercase exponent
                case 101 where i >= 2 && (48...57).contains(bytes[i - 2]): throw invalid
                default: break
                }
            }
            guard stack.isEmpty else { throw invalid }
        }
    }
}

private extension SheetPreparation {
    var valid: Bool {
        guard SheetWire.id(selectionId), SheetWire.id(projectId), SheetWire.id(moduleId),
              latestRunId.map(SheetWire.id) != false, targetRevision.map(SheetWire.revision) != false,
              SheetWire.stamp(observedAt), checks.count == SheetWire.checks.count,
              Set(checks.map(\.key)) == SheetWire.checks, checks.allSatisfy(SheetWire.check) else { return false }
        if checks.contains(where: { $0.required && ($0.state == "missing" || $0.state == "mismatch") }) {
            return readiness == "blocked"
        }
        if targetRevision == nil || checks.contains(where: { $0.required && $0.state == "unknown" }) {
            return readiness == "error"
        }
        return readiness == "ready"
    }
}

private extension SheetRun {
    var valid: Bool {
        guard SheetWire.id(runId), SheetWire.id(planId), SheetWire.id(projectId), SheetWire.id(moduleId),
              SheetWire.revision(targetRevision), startedAt.map(SheetWire.stamp) != false,
              finishedAt.map(SheetWire.stamp) != false, (phase == "finished") == terminationConfirmed,
              (finishedAt != nil) == terminationConfirmed, exitCode.map({ (0...255).contains($0) }) != false,
              !scopeComplete || counts != nil else { return false }
        if let counts {
            let range = 0...Int(Int32.max)
            guard range.contains(counts.passed), range.contains(counts.failed), range.contains(counts.skipped),
                  range.contains(counts.passed + counts.failed + counts.skipped) else { return false }
        }
        if !terminationConfirmed {
            guard counts == nil, exitCode == nil else { return false }
            switch phase {
            case "reserved", "starting", "running":
                return outcome == nil && reasonCode == nil && (phase == "running") == (startedAt != nil)
            case "stopping": return outcome == nil && (reasonCode == "CANCEL_REQUESTED" || reasonCode == "DEADLINE_REACHED")
            case "unresolved": return outcome == "unknown" && (reasonCode == "START_UNCERTAIN" || reasonCode == "TERMINATION_UNCERTAIN")
            default: return false
            }
        }
        if outcome == nil {
            guard startedAt == nil, counts == nil, exitCode == nil, let reasonCode else { return false }
            return ["CANCELLED_BEFORE_START", "RESERVATION_REVOKED", "TARGET_CHANGED", "APPROVAL_EXPIRED",
                    "ACCESS_DENIED", "SPAWN_FAILED"].contains(reasonCode)
        }
        guard startedAt != nil || reasonCode == "EXIT_UNKNOWN" else { return false }
        if outcome == "stopped" { return reasonCode == "USER_STOPPED" }
        if outcome == "timedOut" { return reasonCode == "DEADLINE_STOPPED" }
        if let counts, counts.failed > 0 { return outcome == "failed" && reasonCode == "TEST_FAILED" }
        if exitCode == nil && outcome == "unknown" { return reasonCode == "EXIT_UNKNOWN" }
        if exitCode != 0 && exitCode != 5 { return outcome == "failed" && reasonCode == "NONZERO_EXIT" }
        guard let counts else { return outcome == "unknown" && (reasonCode == "FINAL_MISSING" || reasonCode == "EVIDENCE_CONFLICT") }
        if !scopeComplete { return outcome == "unknown" && reasonCode == "SCOPE_INCOMPLETE" }
        if counts.passed == 0 { return outcome == "unverified" && reasonCode == (counts.skipped > 0 ? "ALL_SKIPPED" : "NO_TESTS") }
        if exitCode == 5 { return outcome == "unknown" && reasonCode == "EVIDENCE_CONFLICT" }
        return outcome == "passed" && reasonCode == nil
    }
}

private struct SheetReply<Payload: Decodable>: Decodable {
    let v: Int
    let requestId, verb: String
    let ok: Bool
    let data: Payload?
    let error: [String: String]?
}

private struct SheetReceipt: Decodable, Sendable {
    let run: SheetRun
}

private struct SheetStatus: Decodable, Sendable {
    @SheetNullable var run: SheetRun?
}

// Foundation may shorten /private/var to /var. The CLI opens each component
// without following links, and signs the spelling of the physical path.
private func physicalSheetPath(_ path: String) throws -> String {
    guard let result = realpath(path, nil) else { throw SheetClientError(code: "ACCESS_DENIED") }
    defer { free(result) }
    return String(cString: result)
}

// A channel belongs to exactly one CLI. Never relaunch on a broken pipe: an
// execute may already have committed, and a new session cannot own this plan.
private final class SheetChannel {
    let process = Process()
    private let input = Pipe()
    private let output = Pipe()
    let adapterArguments: [String]

    private static func python() throws -> URL {
        for base in ["/Library/Developer/CommandLineTools", "/Applications/Xcode.app/Contents/Developer"] {
            let url = URL(fileURLWithPath: base + "/usr/bin/python3").resolvingSymlinksInPath()
            if url.path.hasPrefix(base + "/"), FileManager.default.isExecutableFile(atPath: url.path) { return url }
        }
        throw SheetClientError(code: "RUNTIME_MISSING")
    }

    init(scriptURL: URL?, home: URL) throws {
        let python = try Self.python()
        guard let scriptURL, scriptURL.isFileURL, home.isFileURL else { throw SheetClientError.mismatch }
        let base = try physicalSheetPath(scriptURL.deletingLastPathComponent().path)
        let script = try physicalSheetPath(scriptURL.path)
        guard script == base + "/sheet.py", FileManager.default.isReadableFile(atPath: script) else {
            throw SheetClientError.mismatch
        }
        adapterArguments = [python.path, "-I", "-S", "-B", "-X", "pycache_prefix=/dev/null",
                            base + "/sheet_unittest.py"]
        process.executableURL = python
        process.arguments = ["-I", "-S", "-B", script, "--ipc", "1"]
        process.environment = ["HOME": try physicalSheetPath(home.path), "PATH": "/usr/bin:/bin:/usr/sbin:/sbin", "LC_ALL": "C"]
        process.currentDirectoryURL = URL(fileURLWithPath: "/")
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        let fd = input.fileHandleForWriting.fileDescriptor
        guard fcntl(fd, F_SETNOSIGPIPE, 1) == 0, fcntl(fd, F_SETFL, O_NONBLOCK) == 0 else { throw SheetClientError.lost }
        do { try process.run() } catch { throw SheetClientError.lost }
    }

    func terminate() {
        if process.isRunning { process.terminate() }
    }

    func exchange(_ request: Data) throws -> Data {
        let deadline = ContinuousClock.now.advanced(by: .seconds(30))
        func ready(_ fd: Int32, _ events: Int16) throws {
            var descriptor = pollfd(fd: fd, events: events, revents: 0)
            while ContinuousClock.now < deadline {
                let result = poll(&descriptor, 1, 500)
                if result > 0 { return }
                if result < 0 && errno != EINTR { break }
            }
            throw SheetClientError.lost
        }
        let writer = input.fileHandleForWriting.fileDescriptor
        try request.withUnsafeBytes { (bytes: UnsafeRawBufferPointer) in
            var offset = 0
            while offset < bytes.count {
                try ready(writer, Int16(POLLOUT))
                let n = Darwin.write(writer, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                if n < 0 && (errno == EINTR || errno == EAGAIN) { continue }
                guard n > 0 else { throw SheetClientError.lost }
                offset += n
            }
        }
        let reader = output.fileHandleForReading.fileDescriptor
        var response = Data()
        return try withUnsafeTemporaryAllocation(of: UInt8.self, capacity: 8192) { buffer in
            while true {
                try ready(reader, Int16(POLLIN))
                let n = Darwin.read(reader, buffer.baseAddress!, min(buffer.count, SheetWire.limit + 1 - response.count))
                if n < 0 && errno == EINTR { continue }
                guard n > 0 else { throw SheetClientError.lost }
                if let end = buffer[..<n].firstIndex(of: 10) {
                    guard end == n - 1 else { throw SheetClientError.mismatch }
                    response.append(buffer.baseAddress!, count: end)
                    return response
                }
                guard response.count + n <= SheetWire.limit else { throw SheetClientError.mismatch }
                response.append(buffer.baseAddress!, count: n)
            }
        }
    }
}

final class SheetClient: @unchecked Sendable {
    private let scriptURL: URL?
    private let home: URL
    // The queue serializes complete requests and owns the current inspection.
    // The lock only publishes the process so close() never waits for pipe I/O.
    private let io = DispatchQueue(label: "maru.sheet.ipc", qos: .userInitiated)
    private let lock = NSLock()
    private var closed = false
    private var channel: SheetChannel?
    private var target: (report: SheetPreparation, cwd: String, module: String)?

    init() {
        scriptURL = Bundle.main.resourceURL?.appendingPathComponent("sheet.py")
        home = ProcessInfo.processInfo.environment["HOME"].map { URL(fileURLWithPath: $0) }
            ?? FileManager.default.homeDirectoryForCurrentUser
    }

    init(scriptURL: URL, home: URL) {
        self.scriptURL = scriptURL
        self.home = home
    }

    deinit { close() }

    func close() { disconnect(waitForExit: false) }

    private func disconnect(waitForExit: Bool) {
        let current = lock.withLock {
            closed = true
            defer { channel = nil }
            return channel
        }
        current?.terminate()
        // On a lost approval response, finish the old request handler before
        // the model reconciles the ledger. This wait is only on the I/O queue.
        if waitForExit { current?.process.waitUntilExit() }
    }

    private func connection() throws -> SheetChannel {
        if let existing = try lock.withLock({
            guard !closed else { throw SheetClientError.lost }
            return channel
        }) { return existing }
        let new = try SheetChannel(scriptURL: scriptURL, home: home)
        try lock.withLock {
            guard !closed else { new.terminate(); throw SheetClientError.lost }
            channel = new
        }
        return new
    }

    private func request<Value: Decodable & Sendable>(
        _ verb: String, _ input: [String: String], validate: @escaping @Sendable (Value, SheetChannel) -> Bool
    ) async throws -> Value {
        try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                io.async { [self] in
                    do {
                        let channel = try connection()
                        let id = UUID().uuidString.lowercased()
                        let fields: [String: Any] = verb == "status" && input.isEmpty ? ["active": true] : input
                        var body = try JSONSerialization.data(withJSONObject: ["v": 1, "requestId": id, "verb": verb, "input": fields])
                        guard body.count <= SheetWire.limit else { throw SheetClientError(code: "BAD_REQUEST") }
                        body.append(10)
                        let frame = try channel.exchange(body)
                        try SheetWire.validate(frame)
                        let reply = try JSONDecoder().decode(SheetReply<Value>.self, from: frame)
                        guard reply.v == 1, reply.requestId == id, reply.verb == verb else { throw SheetClientError.mismatch }
                        if !reply.ok {
                            guard let error = reply.error, let code = error["code"], let action = error["action"],
                                  error.keys.allSatisfy({ ["code", "action", "runId", "field"].contains($0) }),
                                  error["field"].map({ fields[$0] != nil }) != false,
                                  error["runId"].map({ action == "status" && SheetWire.id($0) }) != false else {
                                throw SheetClientError.mismatch
                            }
                            let failure = SheetClientError(code: code, runId: error["runId"])
                            guard failure.action == action else { throw SheetClientError.mismatch }
                            throw failure
                        }
                        guard let value = reply.data, validate(value, channel) else { throw SheetClientError.mismatch }
                        guard !lock.withLock({ closed }) else { throw SheetClientError.lost }
                        continuation.resume(returning: value)
                    } catch {
                        let failure = error as? SheetClientError ?? .mismatch
                        if failure.action == "repair" || failure.code == "SESSION_LOST" {
                            disconnect(waitForExit: verb == "execute")
                        }
                        continuation.resume(throwing: failure)
                    }
                }
            }
        } onCancel: { self.close() }
    }

    func inventory(root: String) async throws -> SheetInventory {
        let root = root.hasPrefix("/var/") || root.hasPrefix("/tmp/") ? "/private" + root : root
        return try await request("inspect", ["mode": "inventory", "root": root]) { report, _ in
            self.target = nil
            guard SheetWire.stamp(report.observedAt), report.complete == report.issues.isEmpty,
                  report.issues.allSatisfy(SheetWire.check) else { return false }
            var seen = Set<String>()
            let prefix = root == "/" ? root : root + "/"
            return report.candidates.allSatisfy { item in
                SheetWire.id(item.projectId) && SheetWire.id(item.moduleId) && seen.insert(item.moduleId).inserted &&
                (item.projectPath == root || item.projectPath.hasPrefix(prefix)) &&
                (item.projectPath == "/" || (item.projectPath.hasPrefix("/") && SheetWire.relative(String(item.projectPath.dropFirst())))) &&
                SheetWire.relative(item.modulePath) && item.branch.map(SheetWire.safe) != false
            }
        }
    }

    func prepare(projectPath: String, modulePath: String, selectionId: String) async throws -> SheetPreparation {
        let input = ["mode": "prepare", "projectPath": projectPath, "modulePath": modulePath, "selectionId": selectionId]
        return try await request("inspect", input) { report, _ in
            guard report.selectionId == selectionId, report.valid else { return false }
            let cwd = modulePath == "." ? projectPath : (projectPath == "/" ? "/" : projectPath + "/") + modulePath
            self.target = (report, cwd, modulePath)
            return true
        }
    }

    func plan(selectionId: String, targetRevision: String) async throws -> SheetPlan {
        try await request("plan", ["selectionId": selectionId, "targetRevision": targetRevision]) { plan, channel in
            guard let target = self.target, target.report.readiness == "ready",
                  target.report.selectionId == selectionId, target.report.targetRevision == targetRevision else { return false }
            return plan.selectionId == selectionId && plan.targetRevision == targetRevision && SheetWire.id(plan.planId) &&
                plan.adapter == "python.unittest/1" && plan.cwd == target.cwd && plan.scope.modulePath == target.module &&
                plan.scope.patterns == ["test*.py", "*_test.py"] && plan.argv == channel.adapterArguments &&
                plan.evidence == target.report.checks.map(\.key) && plan.effects == ["runsProjectCode", "mayWriteFiles", "mayUseNetwork"] &&
                plan.approvalTtlSeconds == 300 && plan.timeoutSeconds == 300
        }
    }

    func execute(plan: SheetPlan, runId: String) async throws -> SheetRun {
        let input = ["selectionId": plan.selectionId, "targetRevision": plan.targetRevision, "planId": plan.planId,
                     "runId": runId, "confirmation": "runOnce"]
        let receipt: SheetReceipt = try await request("execute", input) { receipt, _ in
            let run = receipt.run
            guard let report = self.target?.report else { return false }
            return run.valid && run.runId == runId && run.planId == plan.planId && run.targetRevision == plan.targetRevision &&
                run.projectId == report.projectId && run.moduleId == report.moduleId
        }
        return receipt.run
    }

    func status(runId: String?) async throws -> SheetRun? {
        let receipt: SheetStatus = try await request("status", runId.map { ["runId": $0] } ?? [:]) { receipt, _ in
            guard let run = receipt.run else { return runId == nil }
            return run.valid && (runId.map { run.runId == $0 } ?? !run.terminationConfirmed)
        }
        return receipt.run
    }

    func cancel(runId: String) async throws -> SheetRun {
        let receipt: SheetReceipt = try await request("cancel", ["runId": runId]) { receipt, _ in
            receipt.run.valid && receipt.run.runId == runId
        }
        return receipt.run
    }
}
