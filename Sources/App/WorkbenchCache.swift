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
    private let capacity = 12 * 1024 * 1024
    private let clock: @Sendable () -> TimeInterval
    init(clock: @escaping @Sendable () -> TimeInterval = { ProcessInfo.processInfo.systemUptime }) { self.clock = clock }

    var stats: (entries:Int, bytes:Int, hits:Int, misses:Int, joined:Int) {
        lock.withLock { (entries.count, bytes, hits, misses, joined) }
    }

    func invalidate() {
        lock.withLock {
            entries.removeAll()
            pending.removeAll()
            bytes = 0
        }
        PortfolioStackCache.shared.clear()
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
        case "baseline": return args.contains("scope") || args.contains("export")
        case "ops": return !["busy","versions","preview","rollback-plan","deploy-plan","backup-plan","plan"].contains(args.first ?? "")
        case "runtime","package-catalog","service-center","ssh","project-trees":
            return args.contains("apply") || ["open","check","terminal"].contains(args.first ?? "")
        case "network": return args.first == "profile"
        case "git-accounts": return !["list","author","check"].contains(args.first ?? "")
        case "git-clone": return args.first == "clone"
        case "essential": return args.first != "status"
        case "project-tasks": return args.first == "save"
        case "project-check": return args.first == "run"
        case "ai" where args.first == "environments" || args.first == "inspect": return false
        case "models","configure","ai","av","github": return !["list","status","plan","read"].contains(args.first ?? "")
        case "start","open","packages","repos","doc-export": return true
        default: return false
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
                    while entries.count >= 64 || bytes + data.count > capacity {
                        guard let victim = entries.min(by: { $0.value.expires < $1.value.expires }) else { break }
                        bytes -= victim.value.data.count
                        entries[victim.key] = nil
                    }
                    entries[key] = Entry(data:data, expires:clock()+ttl)
                    bytes += data.count
                }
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
