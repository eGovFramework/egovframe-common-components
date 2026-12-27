import Foundation

// Only display data lives here. Execution, confirmation and credential checks bypass it.
final class WorkbenchCache: @unchecked Sendable {
    static let shared = WorkbenchCache()
    private struct Key: Hashable {
        let command: String
        let args: [String]
    }
    private struct Entry {
        let data: Data
        let expires: TimeInterval
    }
    private final class Flight {
        let completed = DispatchGroup()
        var result: Result<Data,Error>!
        init() { completed.enter() }
    }
    private let lock = NSLock()
    private var entries: [Key: Entry] = [:]
    private var pending: [Key: Flight] = [:]
    private var bytes = 0, hits = 0, misses = 0, joined = 0
    // 무효화 세대. 화면은 요청 전에 epoch를 기억했다가 응답 뒤 isCurrent로 확인해 늦은 응답을 버린다.
    private var generation = 0, invalidations = 0, discarded = 0
    private let capacity = 12 * 1024 * 1024
    private let clock: @Sendable () -> TimeInterval
    init(clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) { self.clock = clock }

    var stats: (entries:Int, bytes:Int, hits:Int, misses:Int, joined:Int) {
        lock.withLock { (entries.count, bytes, hits, misses, joined) }
    }

    /// 전체 무효화 횟수와, 무효화 뒤에 도착해 저장하지 않고 버린 응답 수.
    var diagnostics: (invalidations:Int, discarded:Int) {
        lock.withLock { (invalidations, discarded) }
    }

    /// 변경·권한 회수·프로젝트 전환으로 표시 자료가 무효화될 때마다 증가한다.
    var epoch: Int { lock.withLock { generation } }

    /// token을 받은 뒤 전체 또는 해당 명령의 무효화가 없었으면 true.
    func isCurrent(_ token: Int) -> Bool { lock.withLock { generation == token } }

    func invalidate() {
        lock.withLock {
            entries.removeAll()
            pending.removeAll()
            bytes = 0
            generation += 1
            invalidations += 1
        }
        PortfolioStackCache.shared.clear()
    }

    /// 한 명령의 표시 자료만 버린다. 접근 회수처럼 범위가 분명한 경우에 쓰며 다른 명령의 캐시는 유지한다.
    func invalidate(command: String) {
        lock.withLock {
            for key in entries.keys.filter({ $0.command == command }) {
                bytes -= entries.removeValue(forKey: key)?.data.count ?? 0
            }
            for key in pending.keys.filter({ $0.command == command }) { pending[key] = nil }
            generation += 1
            invalidations += 1
        }
        if command == "studio" { PortfolioStackCache.shared.clear() }
    }

    func invalidateInventory() {
        let key = Key(command:"studio", args:["inventory"])
        lock.withLock {
            bytes -= entries.removeValue(forKey:key)?.data.count ?? 0
            pending[key] = nil
        }
    }

    private func lifetime(_ cmd: String, _ args: [String]) -> TimeInterval? {
        let profiles = ["personal", "si", "public"]
        switch cmd {
        case "studio":
            if args == ["inventory"] { return 15 }
            if args == ["fleet","status","--catalog"] { return 300 }
            if args == ["tokens","status","--tab","solve"] || args == ["tokens","status","--tab","lab"] { return 300 }
        case "baseline":
            if args == ["llm","probe"] { return 30 }
            if args == ["si","jars"] || (profiles.contains(args.first ?? "") && args.count == 1) { return 300 }
        case "package-catalog":
            if args.count == 2 && args[0] == "list" && profiles.contains(args[1]) { return 300 }
        case "runtime":
            if args == ["diagnostics"] || (args.first == "status" && args.count <= 2) { return 60 }
        case "ssh": if args == ["list"] { return 60 }
        case "service-center":
            if args == ["public","backup"] { return 15 }
            if args.count == 2 && profiles.contains(args[0]) && ["services","database","containers"].contains(args[1]) { return 15 }
        case "ops":
            if args.count == 2 && args[0] == "plan" && profiles.contains(args[1]) { return 15 }
        default: break
        }
        return nil
    }

    private func changesState(_ cmd:String, _ args:[String]) -> Bool {
        switch cmd {
        case "studio": return args.dropFirst().first == "apply" || (args.first == "root" && args.count > 1)
        case "deliverables": return ["init","save","adr","level","write"].contains(args.dropFirst().first ?? "")
        case "baseline": return args.contains("scope") || args.contains("export") || args.contains("apply")
        case "ops": return !["busy","versions","preview","rollback-plan","deploy-plan","backup-plan","plan"].contains(args.first ?? "")
        case "runtime","package-catalog","service-center","ssh","project-trees":
            return args.contains("apply") || ["open","check","terminal"].contains(args.first ?? "")
        case "network": return args.first == "profile"
        case "git-accounts": return !["list","author","check"].contains(args.first ?? "")
        case "git-clone": return args.first == "clone"
        case "essential": return args.first != "status"
        case "project-tasks": return args.first == "save" || args.first == "recover"
        case "project-check": return args.first == "run"
        case "ai" where args.first == "environments" || args.first == "inspect": return false
        case "models","configure","ai","av","github": return !["list","status","plan","read"].contains(args.first ?? "")
        case "start","open","packages","repos","doc-export": return true
        default: return false
        }
    }

    // Callers must hold the lock. Expired entries only waste the capacity of live ones.
    private func sweepExpired(_ now: TimeInterval) {
        for key in entries.keys.filter({ (entries[$0]?.expires ?? 0) <= now }) {
            bytes -= entries.removeValue(forKey: key)?.data.count ?? 0
        }
    }

    func read(_ command: String, _ args: [String], eligible: Bool = true, load: () throws -> Data) throws -> Data {
        guard eligible, let ttl = lifetime(command,args) else {
            guard changesState(command,args) else { return try load() }
            invalidate()
            defer { invalidate() }
            return try load()
        }
        let key = Key(command:command,args:args)
        lock.lock()
        if let cached = entries[key], cached.expires > clock() {
            hits += 1
            lock.unlock()
            return cached.data
        }
        if let flight = pending[key] {
            joined += 1
            lock.unlock()
            flight.completed.wait()
            return try flight.result.get()
        }
        let flight = Flight()
        pending[key] = flight
        bytes -= entries.removeValue(forKey:key)?.data.count ?? 0
        misses += 1
        lock.unlock()

        let result = Result { try load() }
        var cacheable: Data?
        if case .success(let data) = result, !data.isEmpty, data.count <= capacity / 2 {
            if command == "ops" || (command == "baseline" && args.first == "llm") {
                struct Flags: Decodable { let changing, probed: Bool? }
                if let flags = try? JSONDecoder().decode(Flags.self,from:data),
                   command == "ops" ? flags.changing == false : flags.probed == true { cacheable = data }
            } else if command == "studio" && args == ["fleet","status","--catalog"] {
                struct Catalog: Decodable { let message: String? }
                if let catalog = try? JSONDecoder().decode(Catalog.self, from: data),
                   catalog.message?.isEmpty != false { cacheable = data }
            } else { cacheable = data }
        }
        lock.withLock {
            // A refresh may have invalidated the entry while its process was running.
            if pending[key] === flight {
                pending[key] = nil
                if let data = cacheable {
                    let now = clock()
                    sweepExpired(now)
                    while entries.count >= 64 || bytes + data.count > capacity {
                        guard let victim = entries.min(by: { $0.value.expires < $1.value.expires }) else { break }
                        bytes -= victim.value.data.count
                        entries[victim.key] = nil
                    }
                    entries[key] = Entry(data:data, expires:clock()+ttl)
                    bytes += data.count
                }
            } else if case .success = result {
                discarded += 1
            }
            flight.result = result
        }
        flight.completed.leave()
        return try result.get()
    }
}

func purgePerformanceCaches() async throws {
    WorkbenchCache.shared.invalidate()
    try await Task.detached(priority:.utility) {
        for command in ["project-tasks", "relay"] { _ = try query(command,["purge-cache"]) }
    }.value
}
