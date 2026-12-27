import Darwin
import Foundation

private enum ProbeError: Int32, Error {
    case arguments = 64, budget = 65, observation = 74, deferred = 75, permissions = 77, latched = 78
}

// This is a host heartbeat, not a claim that a workload, backup or scheduled job succeeded.
private struct Report: Encodable {
    let version = 1
    let scope = "heartbeat"
    let workload = "unknown"
    let observed: Int
    let freeBytes: Int64
    let uptime: Int
    let load: Double
    let pressure: String
    let boot: UUID
    let status: String

    static func sample(at now: Int) throws -> Report {
        var disk = statfs(), load = 0.0
        var buffer = [CChar](repeating: 0, count: 64)
        var size = buffer.count
        guard now > 0, statfs("/", &disk) == 0, disk.f_bsize > 0,
              let blocks = Int64(exactly: disk.f_bavail), blocks >= 0,
              blocks <= Int64.max / Int64(disk.f_bsize),
              getloadavg(&load, 1) == 1, load.isFinite, load >= 0,
              sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0,
              size == 37, buffer[36] == 0, let boot = UUID(uuidString: String(cString: buffer))
        else { throw ProbeError.observation }
        let free = blocks * Int64(disk.f_bsize)
        var level: Int32 = 0
        size = MemoryLayout.size(ofValue: level)
        if sysctlbyname("kern.memorystatus_vm_pressure_level", &level, &size, nil, 0) != 0 || size != 4 {
            level = 0
        }
        let pressure: String
        switch level {
        case 1: pressure = "normal"
        case 2: pressure = "warning"
        case 3, 4: pressure = "critical"
        default: pressure = "unknown"
        }
        let warning = pressure != "normal" || free < 1 << 30 || load >= Double(ProcessInfo.processInfo.activeProcessorCount)
        return Report(observed: now, freeBytes: free, uptime: Int(clock_gettime_nsec_np(CLOCK_MONOTONIC) / 1_000_000_000),
                      load: load, pressure: pressure, boot: boot, status: warning ? "warning" : "ok")
    }
}

// Each launch reserves its attempt durably *before* touching the sampler. A crash therefore
// consumes the same budget as an ordinary error. Only a published report clears the reservation.
private struct Budget: Codable {
    let version: Int
    let generation: UUID
    let attempts: [Int]
    private static let waits = [30, 120, 300, 600]

    static func reserve(previous: Data?, generation: UUID, now: Int) throws -> Budget {
        guard now > 0 else { throw ProbeError.observation }
        var recent: [Int] = []
        if let previous {
            guard let old = try? JSONDecoder().decode(Budget.self, from: previous), old.version == 1,
                  (1...waits.count).contains(old.attempts.count), let last = old.attempts.last,
                  old.attempts.allSatisfy({ $0 > 0 }), zip(old.attempts, old.attempts.dropFirst()).allSatisfy(<)
            else { throw ProbeError.budget }
            let latched = old.attempts.count == waits.count
            if latched && generation == old.generation { throw ProbeError.latched }
            guard now - last >= waits[old.attempts.count - 1] else { throw ProbeError.deferred }
            if !latched { recent = old.attempts.filter { now - $0 < 600 } }
        }
        recent.append(now)
        return Budget(version: 1, generation: generation, attempts: recent)
    }
}

private struct Owner {
    let uid: uid_t
    let gid: gid_t
    static let current = Owner(uid: getuid(), gid: getgid())

    func owns(_ file: stat) -> Bool { file.st_uid == uid && file.st_gid == gid }

    func requireServiceAccount() throws {
        guard (200...499).contains(uid), (200...499).contains(gid),
              let account = getpwnam("_marunode")?.pointee, account.pw_uid == uid, account.pw_gid == gid,
              String(cString: account.pw_dir) == "/var/empty",
              ["/usr/bin/false", "/sbin/nologin"].contains(String(cString: account.pw_shell)),
              getgrnam("_marunode")?.pointee.gr_gid == gid else { throw ProbeError.permissions }
        let count = getgroups(0, nil)
        guard count >= 0 else { throw ProbeError.permissions }
        var groups = [gid_t](repeating: 0, count: Int(count))
        guard getgroups(count, &groups) == count, groups.allSatisfy({ $0 == gid || $0 == 12 || $0 == 61 })
        else { throw ProbeError.permissions }
    }
}

private struct Store {
    let administrator: Owner
    private let directoryFlags = O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC | O_DIRECTORY

    // POSIX mode alone does not exclude an inherited ACL granting another writer access.
    private func protected(_ fd: Int32) -> Bool {
        guard let acl = acl_get_fd(fd) else { return errno == ENOENT }
        defer { acl_free(UnsafeMutableRawPointer(acl)) }
        var entry: acl_entry_t?
        var cursor = ACL_FIRST_ENTRY
        while acl_get_entry(acl, Int32(cursor.rawValue), &entry) == 0 {
            var tag = ACL_UNDEFINED_TAG
            guard acl_get_tag_type(entry, &tag) == 0, tag == ACL_EXTENDED_DENY else { return false }
            cursor = ACL_NEXT_ENTRY
        }
        return true
    }

    private func checkDirectory(_ fd: Int32, owner: Owner? = nil) throws {
        var info = stat()
        guard fd >= 0, fstat(fd, &info) == 0, info.st_mode & 0o022 == 0, protected(fd)
        else { throw ProbeError.permissions }
        if let owner {
            guard owner.owns(info), info.st_mode & 0o7777 == 0o755 else { throw ProbeError.permissions }
        } else if info.st_uid != administrator.uid { throw ProbeError.permissions }
    }

    private func readFile(_ name: String, at directory: Int32, owner: Owner, mode: mode_t) throws -> Data? {
        let fd = openat(directory, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        if fd < 0 && errno == ENOENT { return nil }
        guard fd >= 0 else { throw ProbeError.permissions }
        defer { close(fd) }
        var info = stat()
        guard fstat(fd, &info) == 0, owner.owns(info), info.st_nlink == 1,
              info.st_mode == S_IFREG | mode, protected(fd) else { throw ProbeError.permissions }
        guard info.st_size > 0, info.st_size <= 1024 else { throw ProbeError.budget }
        var data = Data(count: Int(info.st_size))
        let length = data.withUnsafeMutableBytes { read(fd, $0.baseAddress, $0.count) }
        guard length == info.st_size else { throw ProbeError.observation }
        return data
    }

    private func exists(_ name: String, at directory: Int32, mode: mode_t? = nil) throws -> Bool {
        var info = stat()
        if fstatat(directory, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
            if errno == ENOENT { return false }
            throw ProbeError.permissions
        }
        guard Owner.current.owns(info), info.st_nlink == 1, info.st_mode & S_IFMT == S_IFREG,
              mode == nil || info.st_mode & 0o7777 == mode else { throw ProbeError.permissions }
        return true
    }

    private func publish<T: Encodable>(_ value: T, named name: String, at directory: Int32, mode: mode_t) throws {
        let bytes = try JSONEncoder().encode(value)
        // Under the directory lock only a crashed earlier launch can have left a staged file.
        let staged = ".probe.pending"
        if try exists(staged, at: directory), unlinkat(directory, staged, 0) != 0 { throw ProbeError.observation }
        let fd = openat(directory, staged, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ProbeError.observation }
        defer { close(fd) }
        var renamed = false
        defer { if !renamed { unlinkat(directory, staged, 0) } }
        guard protected(fd), bytes.withUnsafeBytes({ write(fd, $0.baseAddress, $0.count) }) == bytes.count,
              fchmod(fd, mode) == 0, fsync(fd) == 0 else { throw ProbeError.observation }
        #if NODE_PROBE_TEST
        if name == "report.json" && CommandLine.arguments.last == "interrupt" { _exit(73) }
        #endif
        _ = try exists(name, at: directory, mode: mode)
        guard renameat(directory, staged, directory, name) == 0 else { throw ProbeError.observation }
        renamed = true
        guard fsync(directory) == 0 else { throw ProbeError.observation }
    }

    func run(root: String, now: Int) throws {
        var parent = open(root, directoryFlags)
        defer { if parent >= 0 { close(parent) } }
        try checkDirectory(parent)
        for name in ["Library", "Application Support", "MARU WorkBench Node"] {
            let child = openat(parent, name, directoryFlags)
            close(parent)
            parent = child
            try checkDirectory(parent, owner: name == "MARU WorkBench Node" ? administrator : nil)
        }
        let state = openat(parent, "state", directoryFlags)
        guard state >= 0 else { throw ProbeError.permissions }
        defer { close(state) }
        try checkDirectory(state, owner: .current)
        guard flock(state, LOCK_EX | LOCK_NB) == 0 else { throw ProbeError.deferred }
        guard let token = try readFile("recovery", at: parent, owner: administrator, mode: 0o644),
              token.count == 37, token.last == 10,
              let generation = UUID(uuidString: String(decoding: token.dropLast(), as: UTF8.self))
        else { throw ProbeError.permissions }
        let previous = try readFile("budget.json", at: state, owner: .current, mode: 0o600)
        let reservation = try Budget.reserve(previous: previous, generation: generation, now: now)
        try publish(reservation, named: "budget.json", at: state, mode: 0o600)
        #if NODE_PROBE_TEST
        if CommandLine.arguments.last == "crash" { _exit(73) }
        #endif
        try publish(Report.sample(at: now), named: "report.json", at: state, mode: 0o644)
        guard unlinkat(state, "budget.json", 0) == 0, fsync(state) == 0 else { throw ProbeError.observation }
    }
}

@main struct NodeProbe {
    static func main() {
        do {
            guard getuid() != 0, getuid() == geteuid(), getgid() == getegid() else { throw ProbeError.permissions }
            let arguments = CommandLine.arguments.dropFirst()
            if arguments.elementsEqual(["--sample"]) {
                let bytes = try JSONEncoder().encode(Report.sample(at: time(nil)))
                try FileHandle.standardOutput.write(contentsOf: bytes)
                return
            }
            #if NODE_PROBE_TEST
            guard arguments.count == 4, arguments[1] == "--fixture", let now = Int(arguments[3]), now > 0
            else { throw ProbeError.arguments }
            try Store(administrator: .current).run(root: arguments[2], now: now)
            #else
            guard arguments.isEmpty else { throw ProbeError.arguments }
            try Owner.current.requireServiceAccount()
            try Store(administrator: Owner(uid: 0, gid: 0)).run(root: "/", now: time(nil))
            #endif
        } catch let error as ProbeError {
            exit(error.rawValue)
        } catch {
            exit(ProbeError.observation.rawValue)
        }
    }
}
