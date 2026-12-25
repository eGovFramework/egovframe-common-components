import Darwin
import Foundation

struct LocalEngineSample: Sendable {
    var pids: Set<Int32> = []
    var bytes: UInt64 = 0
    var ready = false
    var occupied = false
}

enum LocalEngineProbe {
    nonisolated static func scan(owned: [LocalLLMRuntime: Int32], ports: [LocalLLMRuntime: Int]) -> [LocalLLMRuntime: LocalEngineSample] {
        // Never collect command lines in ps output. Only inspect arguments for ambiguous executables.
        let processes = output("/bin/ps", ["-axww", "-o", "pid=,ppid=,rss=,comm="])
        guard !processes.isEmpty else { return [:] }
        let numbers = Set(ports.values.filter { (1...65535).contains($0) }).map(String.init).joined(separator: ",")
        let listeners = numbers.isEmpty ? "" : output("/usr/sbin/lsof", ["-nP", "-a", "-iTCP:\(numbers)", "-sTCP:LISTEN", "-Fpn"])
        var buffer = [UInt8]()
        return samples(owned: owned, ports: ports, processes: processes, listeners: listeners) { pid in
            if buffer.isEmpty { buffer = [UInt8](repeating: 0, count: Int(ARG_MAX)) }
            return arguments(pid, buffer: &buffer)
        }
    }

    private static func output(_ path: String, _ arguments: [String]) -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: path)
        process.arguments = arguments
        process.environment = ["LC_ALL": "C"]
        process.standardInput = FileHandle.nullDevice
        process.standardError = FileHandle.nullDevice
        let pipe = Pipe()
        process.standardOutput = pipe
        do { try process.run() } catch { return "" }
        let data = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        return String(decoding: data, as: UTF8.self)
    }

    // KERN_PROCARGS2: argc, executable path, NUL padding, argv, then environment.
    // Skip argv[0] and stop at the subcommand; neither credentials nor the environment belong in a sample.
    private static func arguments(_ pid: Int32, buffer: inout [UInt8]) -> [String] {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = buffer.count
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        let count = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard count > 1 else { return [] }
        var bytes = buffer[MemoryLayout<Int32>.size..<size].drop(while: { $0 != 0 }).drop(while: { $0 == 0 })
        var result: [String] = []
        for index in 0..<min(count, 8) {
            guard let end = bytes.firstIndex(of: 0) else { break }
            if index > 0 {
                let argument = String(decoding: bytes[..<end], as: UTF8.self)
                result.append(argument)
                if !argument.hasPrefix("-") && !argument.hasSuffix("/launcher.py") { break }
            }
            bytes = bytes[(end + 1)...]
        }
        return result
    }

    private static func runtime(_ path: Substring, arguments: () -> [String],
                                splashServer: () -> Void) -> LocalLLMRuntime? {
        let name = path.split(separator: "/").last
        switch name {
        case "ollama": return arguments().first == "serve" ? .ollama : nil
        case "llama-server": return .llama
        case "llmster": return .studio
        case "LM Studio": return path.hasSuffix("/LM Studio.app/Contents/MacOS/LM Studio") ? .studio : nil
        case "splash": return path.hasSuffix("/engine/splash") || arguments().first == "serve" ? .splash : nil
        default:
            guard let name, name == "Python" || name.hasPrefix("python") else { return nil }
            let args = arguments().drop(while: { ["-s", "-u", "-I", "-B", "-P"].contains($0) })
            if args.starts(with: ["-m", "server.server"]) {
                splashServer()
                return nil
            }
            guard let script = args.first, script.hasSuffix("/install/launcher.py"),
                  script.contains("/splash/") || script.contains("/splash-"), args.dropFirst().first == "serve" else { return nil }
            return .splash
        }
    }

    static func samples(owned: [LocalLLMRuntime: Int32], ports: [LocalLLMRuntime: Int], processes: String,
                        listeners: String, arguments: (Int32) -> [String]) -> [LocalLLMRuntime: LocalEngineSample] {
        var rss = [Int32: UInt64]()
        var children = [Int32: [Int32]]()
        var roots = [LocalLLMRuntime: [Int32]]()
        var serverCandidates = Set<Int32>()
        var engineParents = Set<Int32>()
        for line in processes.split(separator: "\n") {
            let fields = line.split(maxSplits: 3, whereSeparator: \.isWhitespace)
            guard fields.count == 4, let pid = Int32(fields[0]), pid > 0,
                  let parent = Int32(fields[1]), let kilobytes = UInt64(fields[2]) else { continue }
            rss[pid] = kilobytes * 1024
            children[parent, default: []].append(pid)
            if let engine = runtime(fields[3], arguments: { arguments(pid) },
                                    splashServer: { serverCandidates.insert(pid) }) {
                roots[engine, default: []].append(pid)
                if engine == .splash { engineParents.insert(parent) }
            }
        }
        // Splash execs Python as the API listener. The module name alone isn't
        // unique, so only include a server that actually owns a Splash engine.
        for pid in serverCandidates where engineParents.contains(pid) {
            roots[.splash, default: []].append(pid)
        }
        var result = [LocalLLMRuntime: LocalEngineSample]()
        // Ollama and LM Studio can launch a private llama-server worker. Attribute
        // that whole subtree to its host rather than blocking a standalone server.
        for engine in [LocalLLMRuntime.ollama, .studio, .splash, .llama] {
            var sample = LocalEngineSample()
            var pending = roots.removeValue(forKey: engine) ?? []
            if engine == .llama {
                pending.removeAll { pid in result.values.contains { $0.pids.contains(pid) } }
            }
            if let pid = owned[engine], rss[pid] != nil { pending.append(pid) }
            while let pid = pending.popLast() {
                guard sample.pids.insert(pid).inserted else { continue }
                sample.bytes += rss[pid, default: 0]
                if let descendants = children[pid] { pending.append(contentsOf: descendants) }
            }
            result[engine] = sample
        }

        // lsof -Fpn emits one p record followed by n records for that PID's listening sockets.
        var owner: Int32?
        for line in listeners.split(separator: "\n") {
            if line.first == "p" { owner = Int32(line.dropFirst()); continue }
            guard line.first == "n", let colon = line.lastIndex(of: ":"),
                  let port = Int(line[line.index(after: colon)...]) else { continue }
            let host = line[..<colon].dropFirst()
            let local = host == "127.0.0.1" || host == "[::1]" || host == "*" || host == "0.0.0.0" || host == "[::]"
            for (engine, number) in ports where number == port {
                result[engine]?.occupied = true
                if local, let owner, result[engine]?.pids.contains(owner) == true { result[engine]?.ready = true }
            }
        }
        return result
    }
}
