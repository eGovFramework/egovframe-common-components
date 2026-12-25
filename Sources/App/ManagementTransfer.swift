import Foundation
import Darwin

struct ManagementTransfer: Codable, Equatable {
    struct Tool: Codable, Equatable, Identifiable {
        let id: String
        let version: String?
    }

    struct Preference: Codable, Equatable, Identifiable {
        enum Key: String, Codable, CaseIterable {
            case extensions, dock
            var setting: MacSetting { self == .extensions ? .extensions : .dock }
        }
        enum Value: String, Codable {
            case systemDefault, on, off
            var label: String { MacValue.flag(self == .systemDefault ? nil : self == .on).label }
        }
        let id: Key
        let value: Value

        init?(id: Key, current: MacValue?) {
            guard case .flag(let flag)? = current else { return nil }
            self.id = id
            value = flag.map { $0 ? .on : .off } ?? .systemDefault
        }
    }

    let schema: Int
    let tools: [Tool]
    let settings: [Preference]

    private static let limit = 64 * 1024
    private static func validID(_ id: String) -> Bool {
        id.wholeMatch(of: #/[a-z0-9][a-z0-9_-]{0,62}/#) != nil
    }

    private static func version(_ value: String?) -> String? {
        guard let value, value.utf8.count <= 48,
              value.wholeMatch(of: #/v?[0-9]+([._+-][0-9]+)*([.-]?(alpha|beta|rc)[.]?[0-9]+)?/#) != nil else { return nil }
        return value
    }

    private static func installed(_ row: InstallPlan.Row) -> Bool {
        if let presence = row.presence { return presence == "installed" }
        return switch row.status {
        case "MARU 관리", "Homebrew 관리", "외부 관리": true
        default: false
        }
    }

    init(rows: [InstallPlan.Row], settings: [Preference]) {
        schema = 1
        tools = rows.compactMap { row in
            guard Self.installed(row), Self.validID(row.id) else { return nil }
            return Tool(id: row.id, version: Self.version(row.version))
        }
        self.settings = settings
    }

    enum Failure: Error { case invalid }

    func data() throws -> Data {
        guard schema == 1, tools.count <= 256, settings.count <= Preference.Key.allCases.count,
              !tools.isEmpty || !settings.isEmpty,
              Set(tools.map(\.id)).count == tools.count, Set(settings.map(\.id)).count == settings.count,
              tools.allSatisfy({ Self.validID($0.id) && Self.version($0.version) == $0.version }) else {
            throw Failure.invalid
        }
        let encoder = JSONEncoder()
        encoder.outputFormatting = .sortedKeys
        return try encoder.encode(self)
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= limit else { throw Failure.invalid }
        let manifest = try JSONDecoder().decode(Self.self, from: data)
        // Accept only the app's canonical encoding, including no extra or duplicate JSON keys.
        guard try manifest.data() == data else { throw Failure.invalid }
        return manifest
    }

    static func read(_ url: URL) throws -> Self {
        guard url.isFileURL else { throw Failure.invalid }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw Failure.invalid }
        let file = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? file.close() }
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & Darwin.S_IFMT == Darwin.S_IFREG,
              info.st_size > 0, info.st_size <= limit,
              let bytes = try file.read(upToCount: limit + 1), bytes.count == info.st_size else { throw Failure.invalid }
        return try decode(bytes)
    }

    struct Difference: Identifiable {
        enum State: String {
            case same = "같음", missing = "누락", changed = "버전 다름", unknown = "확인 불가"
            case outside = "현재 프로필에 없음", additional = "이 Mac에만 있음"
        }
        let id: String
        let source, current: String?
        let state: State
    }

    func compare(with rows: [InstallPlan.Row]) -> [Difference] {
        let local = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        var result = tools.map { tool -> Difference in
            guard let row = local[tool.id] else {
                return Difference(id: tool.id, source: tool.version, current: nil, state: .outside)
            }
            let current = Self.installed(row) ? Self.version(row.version) : nil
            let state: Difference.State
            if row.install && !Self.installed(row) { state = .missing }
            else if let source = tool.version, let current { state = source == current ? .same : .changed }
            else { state = .unknown }
            return Difference(id: row.id, source: tool.version, current: current, state: state)
        }
        let ids = Set(tools.map(\.id))
        for row in rows where Self.installed(row) && !ids.contains(row.id) && Self.validID(row.id) {
            result.append(Difference(id: row.id, source: nil, current: Self.version(row.version), state: .additional))
        }
        return result
    }
}
