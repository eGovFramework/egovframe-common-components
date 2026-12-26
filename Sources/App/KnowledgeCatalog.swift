import Foundation

struct KnowledgeMark: Codable, Equatable {
    let sourceID: UUID
    var favorite = false
    var tags = ""
    var collection = ""
    var memo = ""
    var project = ""
    var sprint: UUID?
    var tasks: Set<UUID> = []
    var references: [UUID: String] = [:]
    var isEmpty: Bool { self == KnowledgeMark(sourceID: sourceID) }
}

struct KnowledgeRecord: Codable, Equatable {
    var completed: Date
    var progress: KnowledgeProgress
}

struct KnowledgeCatalog: Codable, Equatable {
    var version = 1
    var enabled = true
    var sources: [KnowledgeSource] = []
    var marks: [UUID: KnowledgeMark] = [:]
    var records: [UUID: KnowledgeRecord] = [:]
    var retrievalFeedback: [UUID: [String: Bool]]?

    mutating func put(_ source: KnowledgeSource) throws {
        guard source.retrieval != .hybrid || source.usesHybrid else {
            throw KnowledgeIssue("혼합 검색에는 본문과 이 Mac 모델 이용 권한이 필요합니다.")
        }
        guard !source.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              (1...100).contains(source.limitMB), source.intervalMinutes >= 0 else {
            throw KnowledgeIssue("표시 이름과 문서 크기 제한을 확인하세요.")
        }
        if let duplicate = sources.first(where: { $0.id != source.id && KnowledgeVolume.overlaps($0.folder, source.folder) }) {
            throw KnowledgeIssue("‘\(duplicate.name)’에 이미 포함되거나 겹치는 폴더입니다. 기존 저장소를 사용하세요.")
        }
        if let i = sources.firstIndex(where: { $0.id == source.id }) { sources[i] = source }
        else { sources.append(source) }
    }

    mutating func forget(_ id: UUID) {
        sources.removeAll { $0.id == id }
        records[id] = nil
        retrievalFeedback?[id] = nil
        marks = marks.filter { $0.value.sourceID != id }
    }
}

/// Only user settings and annotations are durable. Indexes can be rebuilt without replacing this file.
struct KnowledgeCatalogFile {
    let directory: URL
    private var file: URL { directory.appendingPathComponent("catalog.json") }

    func read() throws -> KnowledgeCatalog {
        guard FileManager.default.fileExists(atPath: file.path) else { return KnowledgeCatalog() }
        let values = try file.resourceValues(forKeys: [.isSymbolicLinkKey, .isRegularFileKey])
        guard values.isRegularFile == true, values.isSymbolicLink != true else { throw KnowledgeIssue("카탈로그 파일을 확인하세요.") }
        let catalog = try JSONDecoder().decode(KnowledgeCatalog.self, from: Data(contentsOf: file))
        guard catalog.version == 1 else { throw KnowledgeIssue("다른 버전의 카탈로그입니다. 해당 버전에서 열어 주세요.") }
        return catalog
    }

    func write(_ next: KnowledgeCatalog, replacing old: KnowledgeCatalog) throws {
        let fm = FileManager.default
        try fm.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw KnowledgeIssue("카탈로그 경로에 접근할 수 없습니다.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0, try read() == old else {
            throw KnowledgeIssue("다른 창에서 저장소가 바뀌었습니다. 다시 불러오세요.")
        }
        try JSONEncoder().encode(next).write(to: file, options: .atomic)
    }
}

struct KnowledgeFilter: Equatable {
    var intent: RetrievalIntent = .find
    var modelScope: KnowledgePolicy?
    var query = ""
    var source: UUID?
    var format = ""
    var days = 0
    var project = ""
    var tag = ""
    var collection = ""
    var favorite = false
    var sprint: UUID?

    func selection(in catalog: KnowledgeCatalog, for source: KnowledgeSource) -> Set<UUID>? {
        let matchTag = tag.isEmpty || source.tags.localizedStandardContains(tag)
        if !favorite && collection.isEmpty && project.isEmpty && sprint == nil && matchTag { return nil }
        return Set(catalog.marks.compactMap { id, mark in
            guard mark.sourceID == source.id, !favorite || mark.favorite,
                  collection.isEmpty || mark.collection == collection,
                  project.isEmpty || mark.project == project, sprint == nil || mark.sprint == sprint,
                  matchTag || mark.tags.localizedStandardContains(tag) else { return nil }
            return id
        })
    }
}
