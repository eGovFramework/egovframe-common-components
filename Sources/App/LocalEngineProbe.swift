import Darwin
import Foundation

struct LocalEngineSample: Sendable {
    var pids: Set<Int32> = []
    var bytes: UInt64 = 0
    var ready = false
    var occupied = false
    var preparing = false
}

enum LocalEngineProbe {
    nonisolated static func scan(owned: [LocalLLMRuntime: Int32], ports: [LocalLLMRuntime: Int]) -> [LocalLLMRuntime: LocalEngineSample] {
        // Never collect command lines in ps output. Only inspect arguments for ambiguous executables.
        let processes = output("/bin/ps", ["-axww", "-o", "pid=,ppid=,rss=,etime=,state=,comm="])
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
    // Keep only the command prefix and Splash bind options, never model names, keys or environment.
    private static func arguments(_ pid: Int32, buffer: inout [UInt8]) -> [String] {
        var mib = [CTL_KERN, KERN_PROCARGS2, pid]
        var size = buffer.count
        guard sysctl(&mib, 3, &buffer, &size, nil, 0) == 0, size > MemoryLayout<Int32>.size else { return [] }
        let count = buffer.withUnsafeBytes { $0.loadUnaligned(as: Int32.self) }
        guard count > 1 else { return [] }
        var bytes = buffer[MemoryLayout<Int32>.size..<size].drop(while: { $0 != 0 }).drop(while: { $0 == 0 })
        var result: [String] = []
        var options = false, value = false
        for index in 0..<count {
            guard let end = bytes.firstIndex(of: 0) else { break }
            let token = bytes[..<end]
            bytes = bytes[(end + 1)...]
            if index == 0 { continue }
            if options {
                if value || token.starts(with: "--port=".utf8) || token.starts(with: "--host=".utf8) {
                    result.append(String(decoding: token, as: UTF8.self))
                    value = false
                } else if token.elementsEqual("--port".utf8) || token.elementsEqual("-p".utf8) || token.elementsEqual("--host".utf8) {
                    result.append(String(decoding: token, as: UTF8.self))
                    value = true
                }
            } else {
                let argument = String(decoding: token, as: UTF8.self)
                result.append(argument)
                if argument == "serve" || argument == "server.server" { options = true }
                else if index >= 7 || (!argument.hasPrefix("-") && !argument.hasSuffix("/launcher.py")) { break }
            }
        }
        return result
    }

    private static func targetsSplashAPI(_ arguments: [String], port: Int) -> Bool {
        let hosts = ["127.0.0.1", "localhost", "0.0.0.0"]
        var target = LocalLLMRuntime.splash.port
        var args = arguments.makeIterator()
        while let arg = args.next() {
            if arg == "--port" || arg == "-p" { target = Int(args.next() ?? "") ?? 0 }
            if arg.hasPrefix("--port=") { target = Int(arg.dropFirst(7)) ?? 0 }
            if arg == "--host", !hosts.contains(args.next() ?? "") { return false }
            if arg.hasPrefix("--host="), !hosts.contains(String(arg.dropFirst(7))) { return false }
        }
        return target == port
    }

    private static func runtime(_ path: Substring, arguments: () -> [String],
                                splashServer: () -> Void, splashLaunch: ([String]) -> Void) -> LocalLLMRuntime? {
        let name = path.split(separator: "/").last
        switch name {
        case "ollama": return arguments().first == "serve" ? .ollama : nil
        case "llama-server": return .llama
        case "llmster": return .studio
        case "LM Studio": return path.hasSuffix("/LM Studio.app/Contents/MacOS/LM Studio") ? .studio : nil
        case "splash":
            if path.hasSuffix("/engine/splash") { return .splash }
            let args = arguments()
            guard args.first == "serve" else { return nil }
            splashLaunch(args)
            return .splash
        default:
            guard let name, name == "Python" || name.hasPrefix("python") else { return nil }
            let command = arguments()
            let args = command.drop(while: { ["-s", "-u", "-I", "-B", "-P"].contains($0) })
            if args.starts(with: ["-m", "server.server"]) {
                splashLaunch(command)
                if path.contains("/splash/") || path.contains("/splash-") { return .splash }
                splashServer()
                return nil
            }
            guard let script = args.first, script.hasSuffix("/install/launcher.py"),
                  script.contains("/splash/") || script.contains("/splash-"), args.dropFirst().first == "serve" else { return nil }
            splashLaunch(command)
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
        var launches = Set<Int32>()
        for line in processes.split(separator: "\n") {
            let fields = line.split(maxSplits: 5, whereSeparator: \.isWhitespace)
            guard fields.count == 6, let pid = Int32(fields[0]), pid > 0,
                  let parent = Int32(fields[1]), let kilobytes = UInt64(fields[2]) else { continue }
            rss[pid] = kilobytes * 1024
            children[parent, default: []].append(pid)
            // Use process age, not time since opening the page. A stuck server must time out.
            func recent() -> Bool {
                let age = fields[3].split(separator: ":")
                return fields[4].first.map { !"ZTX".contains($0) } == true &&
                    (age.count == 2 || (age.count == 3 && Int(age[0]) == 0)) &&
                    (Int(age[age.count - 2]) ?? 5) < 5
            }
            if owned[.splash] == pid, recent() { launches.insert(pid) }
            if let engine = runtime(fields[5], arguments: { arguments(pid) },
                                    splashServer: { serverCandidates.insert(pid) }, splashLaunch: { args in
                if let port = ports[.splash], recent(), targetsSplashAPI(args, port: port) { launches.insert(pid) }
            }) {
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
        if let sample = result[.splash], !sample.occupied, !sample.pids.isDisjoint(with: launches) {
            result[.splash]?.preparing = true
        }
        return result
    }
}
