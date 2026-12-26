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
    fileprivate let birth: String?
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
    struct PermissionDenied: Error {}

    private static let expired = KnowledgeIssue("이 SMB 공유의 승인은 연결이 유지되는 동안만 유효합니다. 폴더를 다시 선택해 승인하세요.")
    private static let unavailable = KnowledgeIssue("저장소 연결과 읽기 권한을 확인한 뒤 다시 시도하세요.")
    private static let changed = KnowledgeIssue("저장소 식별 정보가 달라졌습니다. 폴더를 다시 선택해 승인하세요.")
    private static let unsafe = KnowledgeIssue("허용된 폴더 안의 일반 문서만 읽을 수 있습니다.")
    private static let unreadable = KnowledgeIssue("원본 파일 또는 상위 폴더의 읽기 권한이 없습니다.")
    private static let localSession = UUID().uuidString
    private static let bootSession: UUID? = {
        var buffer = [CChar](repeating: 0, count: 64)
        var size = buffer.count
        guard sysctlbyname("kern.bootsessionuuid", &buffer, &size, nil, 0) == 0,
              size > 0, size <= buffer.count, buffer[size - 1] == 0 else { return nil }
        return UUID(uuidString: String(cString: buffer))
    }()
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
                                   inode: root.info.st_ino, birth: root.birth, ancestors: ancestors)
        }
    }

    static func resolve(_ folder: KnowledgeFolder) async throws -> KnowledgeRoot {
        let resolved = try await bounded { check in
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
            guard root.share == folder.share, root.subpath == folder.subpath else { throw changed }
            if folder.network, root.volume != folder.volume,
               root.birth != nil || folder.volume.contains(":") { throw expired }
            guard root.volume == folder.volume, root.info.st_ino == folder.inode,
                  root.birth == folder.birth else { throw changed }
            return KnowledgeRoot(url: root.url, device: root.info.st_dev, inode: root.info.st_ino, birth: root.info.st_birthtimespec)
        }
        try await VolumeDeskAccess.check(resolved.path == folder.path ? [resolved.path] : [folder.path, resolved.path])
        return resolved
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

    // Darwin assigns an fsid to the live SMB mount. Scope it to this boot and mount point;
    // only the credential-free share digest, never f_mntfromname, participates in the ID.
    static func smbMountID(boot: UUID, fsid: fsid_t, share: Data, mountPath: String) -> String {
        var hash = SHA256()
        hash.update(data: share)
        hash.update(data: Data(mountPath.utf8))
        return "smb:\(boot.uuidString):\(fsid.val.0):\(fsid.val.1):\(Data(hash.finalize()).base64EncodedString())"
    }

    private static func inspect(_ url: URL) throws -> (url: URL, info: stat, volume: String, birth: String?, share: Data?, subpath: String?) {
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
        var birth: String?
        if let uuid = values.volumeUUIDString, !uuid.isEmpty, values.volumeSupportsPersistentIDs == true {
            volume = uuid
        } else if let share {
            guard let bootSession else { throw unavailable }
            volume = smbMountID(boot: bootSession, fsid: mount.f_fsid, share: share, mountPath: mountPath)
            birth = "\(info.st_birthtimespec.tv_sec):\(info.st_birthtimespec.tv_nsec)"
        } else {
            volume = "\(localSession):\(mount.f_fsid.val.0):\(mount.f_fsid.val.1)"
        }
        return (directory, info, volume, birth, share, subpath)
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

    private static func denied(_ code: Int32) -> Bool {
        code == EACCES || code == EPERM
    }

    private static func listingError(_ code: Int32, relative: String) -> any Error {
        if !relative.isEmpty, denied(code) { return PermissionDenied() }
        return unavailable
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
                guard next >= 0 else { throw listingError(errno, relative: relative) }
                close(fd)
                fd = next
                url.appendPathComponent(name, isDirectory: true)
                guard fstat(fd, &info) == 0 else { throw listingError(errno, relative: relative) }
                guard info.st_dev == root.device, info.st_flags & UInt32(UF_HIDDEN) == 0,
                      try !hidden(url) else { throw unsafe }
            }
            return fd
        } catch {
            close(fd)
            throw error
        }
    }

    private static func hidden(_ url: URL) throws -> Bool {
        do {
            let values = try url.resourceValues(forKeys: [.isHiddenKey, .isPackageKey])
            return values.isHidden == true || values.isPackage == true
        } catch {
            let failure = error as NSError
            let cause = failure.userInfo[NSUnderlyingErrorKey] as? NSError ?? failure
            if cause.domain == NSPOSIXErrorDomain {
                guard cause.code == Int(EACCES) || cause.code == Int(EPERM) else { throw unavailable }
                throw PermissionDenied()
            }
            if failure.domain == NSCocoaErrorDomain && failure.code == NSFileReadNoPermissionError {
                throw PermissionDenied()
            }
            // Foundation can discard the underlying SMB error. Confirm denial without following links.
            let fd = open(url.path, flags | O_DIRECTORY)
            if fd >= 0 {
                defer { close(fd) }
                if faccessat(fd, ".", X_OK, 0) != 0, denied(errno) { throw PermissionDenied() }
            } else if denied(errno) {
                throw PermissionDenied()
            }
            throw unavailable
        }
    }

    // Callers that cannot preserve denied entries must not receive a partial directory.
    static func list(_ root: KnowledgeRoot, relative: String = "") async throws -> [(name: String, directory: Bool)] {
        let result = try await listing(root, relative: relative)
        guard result.denied.isEmpty else { throw PermissionDenied() }
        return result.entries
    }

    static func listing(_ root: KnowledgeRoot, relative: String = "") async throws
        -> (entries: [(name: String, directory: Bool)], denied: [String]) {
        try await bounded(reportDenial: true) { check in
            let fd = try directory(root, relative: relative, check: check)
            guard let stream = fdopendir(fd) else {
                let failure = listingError(errno, relative: relative)
                close(fd)
                throw failure
            }
            defer { closedir(stream) }
            var before = stat()
            guard fstat(fd, &before) == 0 else { throw listingError(errno, relative: relative) }
            var entries = [(name: String, directory: Bool)]()
            var inaccessible = [String]()
            let parent = root.url.appendingPathComponent(relative, isDirectory: true)
            while true {
                try check()
                errno = 0
                guard let entry = readdir(stream) else {
                    guard errno == 0 else { throw listingError(errno, relative: relative) }
                    // Never publish a partial walk as a successful, possibly empty directory.
                    let current = try directory(root, relative: relative, check: check)
                    defer { close(current) }
                    var after = stat()
                    guard fstat(current, &after) == 0 else { throw listingError(errno, relative: relative) }
                    guard before.st_ino == after.st_ino,
                          before.st_mtimespec.tv_sec == after.st_mtimespec.tv_sec,
                          before.st_mtimespec.tv_nsec == after.st_mtimespec.tv_nsec else { throw unavailable }
                    return (entries, inaccessible)
                }
                let name = string(&entry.pointee.d_name)
                if excluded(name, rules: []) { continue }
                var info = stat()
                guard fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
                    guard denied(errno) else { throw unavailable }
                    guard faccessat(fd, ".", X_OK, 0) == 0 else { throw listingError(errno, relative: relative) }
                    inaccessible.append(name)
                    continue
                }
                let kind = info.st_mode & Darwin.S_IFMT
                guard info.st_dev == root.device, info.st_flags & UInt32(UF_HIDDEN) == 0,
                      kind == Darwin.S_IFDIR || kind == Darwin.S_IFREG else { continue }
                let isDirectory = kind == Darwin.S_IFDIR
                do {
                    if isDirectory, try hidden(parent.appendingPathComponent(name, isDirectory: true)) { continue }
                } catch is PermissionDenied {
                    inaccessible.append(name)
                    continue
                }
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
        let dir: Int32
        do { dir = try directory(root, relative: parent, check: check) }
        catch is PermissionDenied { throw unreadable }
        defer { close(dir) }
        try check()
        var before = stat(), info = stat()
        guard fstatat(dir, name, &before, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw denied(errno) ? unreadable : unavailable
        }
        guard before.st_mode & Darwin.S_IFMT == Darwin.S_IFREG, before.st_dev == root.device else { throw unsafe }
        let fd = openat(dir, name, flags)
        guard fd >= 0 else { throw denied(errno) ? unreadable : unavailable }
        defer { close(fd) }
        guard fstat(fd, &info) == 0, info.st_mode & Darwin.S_IFMT == Darwin.S_IFREG, info.st_dev == root.device,
              info.st_ino == before.st_ino, info.st_flags & UInt32(UF_HIDDEN) == 0 else { throw unsafe }
        return try body(fd, info)
    }

    static func statFile(_ root: KnowledgeRoot, relative: String) async throws -> Darwin.stat {
        try await bounded { check in try withFile(root, relative: relative, check: check) { _, info in info } }
    }

    // A read-only SQLite client can leave an empty WAL open. Probe by
    // descriptor, not a directory listing that may already be stale over SMB.
    static func checkLegacyJournals(_ root: KnowledgeRoot) async throws {
        try await bounded { check in
            let fd = try directory(root, relative: "index", check: check)
            defer { close(fd) }
            for name in ["ks.db-wal", "ks.db-journal"] {
                try check()
                var info = stat()
                if fstatat(fd, name, &info, AT_SYMLINK_NOFOLLOW) != 0 {
                    if errno == ENOENT { continue }
                    throw unavailable
                }
                guard info.st_mode & Darwin.S_IFMT == Darwin.S_IFREG, info.st_dev == root.device,
                      info.st_size == 0 else {
                    throw KnowledgeIssue("기존 DB의 쓰기 작업을 마치고 체크포인트가 완료된 뒤 다시 시도하세요.")
                }
            }
        }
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
    private static func bounded<T: Sendable>(reportDenial: Bool = false,
                                             _ work: @escaping @Sendable (() throws -> Void) throws -> T) async throws -> T {
        try Task.checkCancellation()
        let stopped = OSAllocatedUnfairLock(initialState: false)
        let (stream, continuation) = AsyncThrowingStream<T, Error>.makeStream()
        let timeout = DispatchSource.makeTimerSource(queue: .global(qos: .userInitiated))
        timeout.setEventHandler {
            continuation.finish(throwing: KnowledgeIssue("저장소 응답 시간이 초과되었습니다. 연결을 확인하세요.", timedOut: true))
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
            } catch let error as PermissionDenied where reportDenial {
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
