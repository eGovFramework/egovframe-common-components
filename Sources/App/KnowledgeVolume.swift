import CryptoKit
import Darwin
import Foundation
import os

struct KnowledgeFolder: Codable, Equatable, Sendable {
    var path: String
    var network: Bool
    fileprivate let bookmark: Data?
    fileprivate let share: Data?
    fileprivate let subpath: String?
    fileprivate let volume: String
    fileprivate let inode: ino_t
    fileprivate let ancestors: [ino_t]
}

// A path alone cannot distinguish an approved folder from its replacement between operations.
struct KnowledgeRoot: Sendable {
    let url: URL
    var path: String { url.path }
    fileprivate let device: dev_t
    fileprivate let inode: ino_t
    fileprivate let birth: timespec
}

enum KnowledgeVolume {
    private static let unavailable = KnowledgeIssue("저장소 연결과 읽기 권한을 확인한 뒤 다시 시도하세요.")
    private static let changed = KnowledgeIssue("저장소 식별 정보가 달라졌습니다. 폴더를 다시 선택해 승인하세요.")
    private static let unsafe = KnowledgeIssue("허용된 폴더 안의 일반 문서만 읽을 수 있습니다.")
    private static let session = UUID().uuidString
    private static let flags = O_RDONLY | O_CLOEXEC | O_NONBLOCK | O_NOFOLLOW_ANY

    static func overlaps(_ lhs: KnowledgeFolder, _ rhs: KnowledgeFolder) -> Bool {
        guard lhs.share == rhs.share else { return false }
        if lhs.share != nil, let a = lhs.subpath, let b = rhs.subpath,
           a == b || a.hasPrefix(b + "/") || b.hasPrefix(a + "/") { return true }
        return lhs.volume == rhs.volume && (lhs.inode == rhs.inode || lhs.ancestors.contains(rhs.inode)
                                           || rhs.ancestors.contains(lhs.inode))
    }

    static func register(_ url: URL) async throws -> KnowledgeFolder {
        try await bounded { check in
            guard url.isFileURL, url.user == nil, url.password == nil, url.host?.isEmpty != false || url.host == "localhost",
                  url.query == nil, url.fragment == nil else {
                throw KnowledgeIssue("Finder에서 서버에 연결한 뒤 마운트된 폴더를 선택하세요.")
            }
            let root = try inspect(url)
            try check()
            // Never serialize network bookmarks: they can contain a remount URL with credentials.
            let bookmark = root.share == nil ? try root.url.bookmarkData() : nil
            var ancestors = [ino_t]()
            var parent = root.url.deletingLastPathComponent()
            while parent.path != "/" {
                try check()
                var info = stat()
                guard lstat(parent.path, &info) == 0 else { throw unavailable }
                if info.st_dev != root.info.st_dev { break }
                ancestors.append(info.st_ino)
                parent.deleteLastPathComponent()
            }
            return KnowledgeFolder(path: root.url.path, network: root.share != nil, bookmark: bookmark,
                                   share: root.share, subpath: root.subpath, volume: root.volume,
                                   inode: root.info.st_ino, ancestors: ancestors)
        }
    }

    static func resolve(_ folder: KnowledgeFolder) async throws -> KnowledgeRoot {
        try await bounded { check in
            let url: URL
            if folder.network {
                guard let share = folder.share, let subpath = folder.subpath, !excluded(subpath, rules: []) else { throw changed }
                var mounts: UnsafeMutablePointer<statfs>?
                let count = getmntinfo_r_np(&mounts, MNT_NOWAIT)
                guard count > 0, let mounts else { throw unavailable }
                defer { free(mounts) }
                let candidates = UnsafeBufferPointer(start: mounts, count: Int(count)).compactMap { entry -> URL? in
                    var mount = entry
                    guard shareID(&mount) == share else { return nil }
                    return URL(fileURLWithPath: string(&mount.f_mntonname), isDirectory: true)
                        .appendingPathComponent(subpath, isDirectory: true)
                }
                guard let match = candidates.first(where: { $0.path == folder.path }) ?? (candidates.count == 1 ? candidates.first : nil)
                else { throw unavailable }
                url = match
            } else {
                guard let bookmark = folder.bookmark else { throw changed }
                var stale = false
                let resolved = try URL(resolvingBookmarkData: bookmark, options: [.withoutMounting, .withoutUI],
                                       relativeTo: nil, bookmarkDataIsStale: &stale)
                // A path-based bookmark may prefer the replacement at the former name.
                // Resolve the approved inode on this volume; inspect() still checks the volume UUID.
                let candidate = try inspect(resolved)
                guard candidate.volume == folder.volume else { throw changed }
                if candidate.info.st_ino == folder.inode {
                    url = resolved
                } else {
                    let fd = open("/.vol/\(candidate.info.st_dev)/\(folder.inode)", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
                    guard fd >= 0 else { throw changed }
                    defer { close(fd) }
                    var path = [CChar](repeating: 0, count: Int(MAXPATHLEN))
                    guard fcntl(fd, F_GETPATH, &path) == 0 else { throw changed }
                    url = URL(fileURLWithPath: String(cString: path), isDirectory: true)
                }
            }
            try check()
            let root = try inspect(url)
            guard root.volume == folder.volume, root.info.st_ino == folder.inode,
                  root.share == folder.share, root.subpath == folder.subpath else { throw changed }
            return KnowledgeRoot(url: root.url, device: root.info.st_dev, inode: root.info.st_ino, birth: root.info.st_birthtimespec)
        }
    }

    private static func string<T>(_ tuple: inout T) -> String {
        withUnsafeBytes(of: &tuple) { String(decoding: $0.prefix { $0 != 0 }, as: UTF8.self) }
    }

    private static func shareID(_ mount: inout statfs) -> Data? {
        guard string(&mount.f_fstypename) == "smbfs",
              let components = URLComponents(string: "smb:" + string(&mount.f_mntfromname)),
              let host = components.host, !host.isEmpty, components.path.count > 1 else { return nil }
        let id = "\(host.lowercased()):\(components.port ?? 445)\(components.path)"
        return Data(SHA256.hash(data: Data(id.utf8)))
    }

    private static func inspect(_ url: URL) throws -> (url: URL, info: stat, volume: String, share: Data?, subpath: String?) {
        // macOS exposes these system directories through aliases. Do not resolve user symlinks.
        var path = url.path
        if path.hasPrefix("/var/") || path.hasPrefix("/tmp/") { path = "/private" + path }
        guard path.hasPrefix("/"), !excluded(String(path.dropFirst()), rules: []) else { throw unsafe }
        let directory = URL(fileURLWithPath: path, isDirectory: true)
        let fd = open(path, flags | O_DIRECTORY)
        guard fd >= 0 else { throw unavailable }
        defer { close(fd) }
        var mount = statfs(), info = stat(), parent = stat()
        guard fstatfs(fd, &mount) == 0, fstat(fd, &info) == 0, info.st_ino != 0,
              fstatat(fd, "..", &parent, 0) == 0, access(path, R_OK | X_OK) == 0 else { throw unavailable }
        let mountPath = string(&mount.f_mntonname)
        guard path != mountPath, parent.st_dev == info.st_dev, parent.st_ino != info.st_ino else {
            throw KnowledgeIssue("드라이브 전체가 아닌 하위 폴더를 선택하세요.")
        }
        let values = try directory.resourceValues(forKeys: [.volumeUUIDStringKey, .volumeSupportsPersistentIDsKey,
                                                            .isHiddenKey, .isPackageKey])
        guard values.isHidden != true, values.isPackage != true else { throw unsafe }
        var share: Data?, subpath: String?
        if mount.f_flags & UInt32(MNT_LOCAL) == 0 {
            guard let id = shareID(&mount), path.hasPrefix(mountPath + "/") else {
                throw KnowledgeIssue("Finder에 마운트된 SMB 공유만 지원합니다.")
            }
            share = id
            subpath = String(path.dropFirst(mountPath.count + 1))
        }
        let volume: String
        if let uuid = values.volumeUUIDString, !uuid.isEmpty, values.volumeSupportsPersistentIDs == true {
            volume = uuid
        } else {
            // A transient identifier must never authorize another mount or another launch.
            volume = "\(session):\(mount.f_fsid.val.0):\(mount.f_fsid.val.1)"
        }
        return (directory, info, volume, share, subpath)
    }

    private static let restricted: Set<String> = ["pem", "der", "crt", "cer", "p7b", "p7c", "p12", "pfx", "key",
        "ppk", "jks", "keystore", "keychain", "keychain-db", "mobileprovision", "app", "bundle", "framework",
        "pkg", "rtfd", "pages", "numbers", "photoslibrary", "xcodeproj", "xcworkspace"]

    static func excluded(_ relative: String, rules: [String]) -> Bool {
        guard !relative.isEmpty, !relative.utf8.contains(0) else { return true }
        let path = relative.lowercased()
        let parts = path.split(separator: "/", omittingEmptySubsequences: false)
        for part in parts {
            // A combining mark can make a slash part of a larger Swift Character.
            // openat still treats the underlying byte as a separator.
            if part.isEmpty || part.utf8.contains(47) || part.utf8.first == 46 || part.hasPrefix("id_rsa") || part.hasPrefix("id_dsa")
                || part.hasPrefix("id_ecdsa") || part.hasPrefix("id_ed25519") { return true }
            if let dot = part.lastIndex(of: "."), restricted.contains(String(part[part.index(after: dot)...])) { return true }
        }
        return rules.contains { rule in
            let name = rule.trimmingCharacters(in: .whitespacesAndNewlines).trimmingCharacters(in: CharacterSet(charactersIn: "/")).lowercased()
            if name.isEmpty { return false }
            if name.contains("/") { return path == name || path.hasPrefix(name + "/") }
            return parts.contains(Substring(name))
        }
    }

    private static func directory(_ root: KnowledgeRoot, relative: String, check: () throws -> Void) throws -> Int32 {
        var fd = open(root.path, flags | O_DIRECTORY)
        guard fd >= 0 else { throw unavailable }
        do {
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_dev == root.device, info.st_ino == root.inode,
                  info.st_birthtimespec.tv_sec == root.birth.tv_sec, info.st_birthtimespec.tv_nsec == root.birth.tv_nsec,
                  info.st_flags & UInt32(UF_HIDDEN) == 0 else { throw changed }
            if relative.isEmpty { return fd }
            guard !excluded(relative, rules: []) else { throw unsafe }
            var url = root.url
            for component in relative.split(separator: "/") {
                try check()
                let name = String(component)
                let next = openat(fd, name, flags | O_DIRECTORY)
                guard next >= 0 else { throw unavailable }
                close(fd)
                fd = next
                url.appendPathComponent(name, isDirectory: true)
                guard fstat(fd, &info) == 0, info.st_dev == root.device, info.st_flags & UInt32(UF_HIDDEN) == 0,
                      try !hidden(url) else { throw unsafe }
            }
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    private static func hidden(_ url: URL) throws -> Bool {
        let values = try url.resourceValues(forKeys: [.isHiddenKey, .isPackageKey])
        return values.isHidden == true || values.isPackage == true
    }

    static func list(_ root: KnowledgeRoot, relative: String = "") async throws -> [(name: String, directory: Bool)] {
        try await bounded { check in
            let fd = try directory(root, relative: relative, check: check)
            guard let stream = fdopendir(fd) else { close(fd); throw unavailable }
            defer { closedir(stream) }
            var before = stat()
            guard fstat(fd, &before) == 0 else { throw unavailable }
            var entries = [(name: String, directory: Bool)]()
            let parent = root.url.appendingPathComponent(relative, isDirectory: true)
            while true {
                try check()
                errno = 0
                guard let entry = readdir(stream) else {
                    guard errno == 0 else { throw unavailable }
                    // Never publish a partial walk as a successful, possibly empty directory.
                    let current = try directory(root, relative: relative, check: check)
                    defer { close(current) }
                    var after = stat()
                    guard fstat(current, &after) == 0, before.st_ino == after.st_ino,
                          before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
                          before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else { throw unavailable }
                    return entries
                }
                let name = string(&entry.pointee.d_name)
                if excluded(name, rules: []) { continue }
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else { throw unavailable }
                let kind = info.st_mode & Darwin.S_IFMT
                guard info.st_dev == root.device, info.st_flags & UInt32(UF_HIDDEN) == 0,
                      kind == Darwin.S_IFDIR || kind == Darwin.S_IFREG else { continue }
                let isDirectory = kind == Darwin.S_IFDIR
                if isDirectory, try hidden(parent.appendingPathComponent(name, isDirectory: true)) { continue }
                entries.append((name, isDirectory))
            }
        }
    }

    private static func withFile<T>(_ root: KnowledgeRoot, relative: String, check: () throws -> Void,
                                    body: (Int32, stat) throws -> T) throws -> T {
        guard !excluded(relative, rules: []) else { throw unsafe }
        let slash = relative.lastIndex(of: "/")
        let parent = slash.map { String(relative[..<$0]) } ?? ""
        let name = slash.map { String(relative[relative.index(after: $0)...]) } ?? relative
        let dir = try directory(root, relative: parent, check: check)
        defer { close(dir) }
        try check()
        var before = stat(), info = stat()
        guard fstatat(dir, name, &before, AT_SYMLINK_NOFOLLOW) == 0,
              before.st_mode & Darwin.S_IFMT == Darwin.S_IFREG, before.st_dev == root.device else { throw unsafe }
        let fd = openat(dir, name, flags)
        guard fd >= 0 else { throw unavailable }
        defer { close(fd) }
        guard fstat(fd, &info) == 0, info.st_mode & Darwin.S_IFMT == Darwin.S_IFREG, info.st_dev == root.device,
              info.st_ino == before.st_ino, info.st_flags & UInt32(UF_HIDDEN) == 0 else { throw unsafe }
        return try body(fd, info)
    }

    static func statFile(_ root: KnowledgeRoot, relative: String) async throws -> Darwin.stat {
        try await bounded { check in try withFile(root, relative: relative, check: check) { _, info in info } }
    }

    static func verify(_ root: KnowledgeRoot, relative: String) async throws {
        _ = try await statFile(root, relative: relative)
    }

    static func read(_ root: KnowledgeRoot, relative: String, limit: Int) async throws -> Data {
        try await bounded { check in
            try withFile(root, relative: relative, check: check) { fd, info in
                guard info.st_size >= 0, info.st_size <= limit else { throw KnowledgeIssue("문서 크기 한도를 초과했습니다.") }
                try check()
                var data = Data(count: Int(info.st_size))
                try data.withUnsafeMutableBytes { (buffer: UnsafeMutableRawBufferPointer) in
                    var offset = 0
                    while offset < buffer.count {
                        try check()
                        let count = Darwin.read(fd, buffer.baseAddress!.advanced(by: offset), min(256 * 1024, buffer.count - offset))
                        guard count > 0 else { throw unavailable }
                        offset += count
                    }
                }
                try check()
                let after = try withFile(root, relative: relative, check: check) { _, current in current }
                guard after.st_ino == info.st_ino, after.st_size == info.st_size,
                      after.st_ctimespec.tv_sec == info.st_ctimespec.tv_sec, after.st_ctimespec.tv_nsec == info.st_ctimespec.tv_nsec,
                      after.st_mtimespec.tv_sec == info.st_mtimespec.tv_sec, after.st_mtimespec.tv_nsec == info.st_mtimespec.tv_nsec
                else { throw KnowledgeIssue("읽는 중 문서가 변경되었습니다. 다시 갱신하세요.") }
                return data
            }
        }
    }

    // A blocked SMB syscall cannot be interrupted by Swift task cancellation. Never wait for it
    // on the cooperative executor; discard its result and stop at the next descriptor operation.
    private static func bounded<T: Sendable>(_ work: @escaping @Sendable (() throws -> Void) throws -> T) async throws -> T {
        try Task.checkCancellation()
        let stopped = OSAllocatedUnfairLock(initialState: false)
        let (stream, continuation) = AsyncThrowingStream<T, Error>.makeStream()
        let timeout = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timeout.setEventHandler {
            continuation.finish(throwing: KnowledgeIssue("저장소 응답 시간이 초과되었습니다. 연결을 확인하세요."))
        }
        timeout.schedule(deadline: .now() + 15)
        timeout.activate()
        defer {
            stopped.withLock { $0 = true }
            timeout.cancel()
        }
        DispatchQueue.global(qos: .utility).async {
            do {
                func check() throws { if stopped.withLock({ $0 }) { throw CancellationError() } }
                try check()
                continuation.yield(try work(check))
                continuation.finish()
            } catch let error as KnowledgeIssue {
                continuation.finish(throwing: error)
            } catch {
                continuation.finish(throwing: unavailable)
            }
        }
        var iterator = stream.makeAsyncIterator()
        guard let value = try await iterator.next() else { throw CancellationError() }
        try Task.checkCancellation()
        return value
    }
}
