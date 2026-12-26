import Foundation

struct BookmarkIssue: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct BookmarkEntry: Codable, Equatable, Identifiable {
    var id = UUID()
    var parent: UUID?
    var order: Int
    var title: String
    var address: String?
    var origin: String?
    var tags = ""
    var note = ""
    var project = ""
    var folder: Bool { address == nil }

    static func webURL(_ text: String) -> URL? {
        guard !text.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              text.rangeOfCharacter(from: .whitespacesAndNewlines) == nil, !text.contains("\\"),
              let u = URL(string: text),
              ["https", "http"].contains(u.scheme?.lowercased()), u.host?.isEmpty == false,
              u.user == nil, u.password == nil else { return nil }
        return u
    }

    var sensitive: Bool {
        guard let address else { return false }
        guard let url = Self.webURL(address), let host = url.host?.lowercased() else { return true }
        return url.query != nil || url.fragment != nil || !host.contains(".") || host.contains(":") ||
            host.last?.isNumber == true || [".internal", ".local", ".lan", ".corp", ".home"].contains(where: host.hasSuffix) ||
            address.range(of: #"(?i)token|secret|auth|session|signature|password|@|%40|[a-z0-9_-]{28,}"#, options: .regularExpression) != nil
    }
}

// One profile record is one explicitly granted subtree, never a browser database.
struct BookmarkProfile: Codable, Equatable, Identifiable {
    var id = UUID()
    var browser: String
    var name: String
    var scope: String
    var work = false
    var writable = false
    var once = false
    var captured = Date()
    var entries: [BookmarkEntry]
    var source: BookmarkSnapshot?
    // Keep deleted origin identities so a stale browser export cannot turn a
    // previously acknowledged deletion into an unrelated new bookmark.
    var originIDs: [String: UUID] = [:]
    var label: String { "\(browser) · \(name) / \(scope)" }

    func validate() throws {
        let folders = Set(entries.lazy.filter(\.folder).map(\.id))
        guard Set(entries.map(\.id)).count == entries.count,
              entries.allSatisfy({ item in
                  (item.parent.map(folders.contains) ?? true) && item.order >= 0 &&
                  (item.address.map { BookmarkEntry.webURL($0) != nil } ?? true)
              }), ordered().count == entries.count else {
            throw BookmarkIssue("폴더 순환·누락 또는 잘못된 주소가 있습니다. 상위 폴더와 하위 항목을 함께 선택하세요.")
        }
    }

    func ordered(under parent: UUID? = nil) -> [BookmarkEntry] {
        let groups = Dictionary(grouping: entries, by: \.parent)
        var result: [BookmarkEntry] = []
        func visit(_ key: UUID?, _ depth: Int) {
            guard depth <= 100, let children = groups[key] else { return }
            for child in children.sorted(by: { $0.order < $1.order }) {
                result.append(child)
                if child.folder { visit(child.id, depth + 1) }
            }
        }
        visit(parent, 0)
        return result
    }

    func paths() -> [UUID: String] {
        var paths: [UUID: String] = [:]
        for entry in ordered() {
            paths[entry.id] = (entry.parent.flatMap { paths[$0] }.map { $0 + " / " } ?? "") + entry.title
        }
        return paths
    }

    func scoped(to folder: UUID?) -> BookmarkProfile {
        guard let folder else { return self }
        var result = self
        result.scope = paths()[folder] ?? scope
        result.entries = ordered(under: folder).map { item in
            var item = item
            if item.parent == folder { item.parent = nil }
            return item
        }
        result.source = nil
        return result
    }

    mutating func restore(_ saved: BookmarkProfile, item: UUID?) throws {
        guard id == saved.id else { throw BookmarkIssue("같은 프로필의 백업만 복원할 수 있습니다.") }
        var selected = saved.entries
        if let item {
            guard let entry = saved.entries.first(where: { $0.id == item }) else { throw BookmarkIssue("백업 항목이 없습니다.") }
            selected = [entry] + saved.ordered(under: item)
            let byID = Dictionary(uniqueKeysWithValues: saved.entries.map { ($0.id, $0) })
            let current = Set(entries.map(\.id))
            var parent = entry.parent
            while let id = parent, !current.contains(id), let folder = byID[id] {
                selected.append(folder)
                parent = folder.parent
            }
        }
        let ids = Set(selected.map(\.id))
        entries = selected + entries.filter { !ids.contains($0.id) }
        try validate()
    }
}

struct BookmarkLibrary: Codable, Equatable {
    var revision = UUID()
    var profiles: [BookmarkProfile] = []
    var links: [BookmarkLink] = []

    mutating func put(_ profile: BookmarkProfile) throws {
        try profile.validate()
        if let snapshot = profile.source, profiles.contains(where: {
            $0.id != profile.id && $0.source?.profile == snapshot.profile && $0.source?.root == snapshot.root
        }) { throw BookmarkIssue("이미 연결한 확장 폴더입니다. 기존 프로필에서 다시 읽으세요.") }
        var stored = profile
        if stored.source != nil {
            for item in stored.entries {
                if let key = item.origin { stored.originIDs[key] = item.id }
            }
        }
        if let i = profiles.firstIndex(where: { $0.id == stored.id }) { profiles[i] = stored }
        else { profiles.append(stored) }
    }
}

struct BookmarkDisk {
    var directory = URL.applicationSupportDirectory.appending(path: "MARU WorkBench/Bookmarks")
    private var current: URL { directory.appending(path: "library.json") }

    func load(_ backup: URL? = nil) throws -> BookmarkLibrary {
        let url = backup ?? current
        if backup == nil && !FileManager.default.fileExists(atPath: url.path) { return BookmarkLibrary() }
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw BookmarkIssue("보관 파일을 확인하세요.") }
        let library = try JSONDecoder().decode(BookmarkLibrary.self, from: Data(contentsOf: url))
        for profile in library.profiles { try profile.validate() }
        return library
    }

    func backups() throws -> [URL] {
        try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil)
            .filter { $0.lastPathComponent.hasPrefix("backup-") && $0.pathExtension == "json" }
            .sorted { $0.lastPathComponent > $1.lastPathComponent }
    }

    func save(_ next: BookmarkLibrary, replacing old: BookmarkLibrary) throws -> BookmarkLibrary {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw BookmarkIssue("보관 폴더에 접근할 수 없습니다.") }
        defer { close(fd) }
        guard fchmod(fd, 0o700) == 0, flock(fd, LOCK_EX | LOCK_NB) == 0 else { throw BookmarkIssue("보관 폴더를 잠글 수 없습니다.") }
        guard Set(next.profiles.map(\.id)).count == next.profiles.count else { throw BookmarkIssue("중복된 프로필입니다.") }
        if fm.fileExists(atPath: current.path) {
            guard try load().revision == old.revision else { throw BookmarkIssue("다른 창에서 변경했습니다. 다시 읽으세요.") }
            let backup = directory.appending(path: "backup-\(Date().timeIntervalSince1970)-\(old.revision).json")
            try fm.copyItem(at: current, to: backup)
        } else if !old.profiles.isEmpty { throw BookmarkIssue("보관 파일이 사라졌습니다. 다시 읽으세요.") }
        var library = next
        library.revision = UUID()
        for profile in library.profiles { try profile.validate() }
        try JSONEncoder().encode(library).write(to: current, options: .atomic)
        return library
    }
}
