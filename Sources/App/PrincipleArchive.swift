import Foundation

struct PrincipleArchive: Codable, Equatable {
    struct Entry: Codable, Equatable {
        let study: PrincipleStudy
        let assessment: PrincipleAssessment
        var invalid = Set<UUID>()
        var expired = false
    }
    var schema = 1
    var projects = Set<String>()
    var history = [Entry]()
    var queue = PrincipleQueue()

    func head(_ id: UUID) -> Entry? { history.last { $0.study.id == id } }
    var heads: [Entry] {
        var seen = Set<UUID>()
        return history.reversed().filter { seen.insert($0.study.id).inserted }
    }
    mutating func enable(_ projectID: String, _ enabled: Bool) {
        if enabled { projects.insert(projectID) }
        else {
            projects.remove(projectID)
            queue.cancel(projectID: projectID)
            for i in history.indices where history[i].study.projectID == projectID { history[i].expired = true }
        }
    }
    mutating func append(_ study: PrincipleStudy, assessment: PrincipleAssessment) throws {
        let old = head(study.id)?.study
        guard projects.contains(study.projectID), study.version == (old?.version ?? 0) + 1,
              old == nil || old?.projectID == study.projectID,
              Set(study.cases.map(\.id)).count == study.cases.count,
              Set(study.cases.map(\.reference)).count == study.cases.count else {
            throw KnowledgeIssue("검토 범위·판본 또는 중복 근거를 확인하세요.")
        }
        history.append(Entry(study: study, assessment: assessment))
        queue.observe(study, unavailable: [], reason: "saved", at: study.updated)
    }
    mutating func invalidate(_ study: PrincipleStudy, unavailable: Set<UUID>, reportInvalid: Bool, at: Date) {
        guard projects.contains(study.projectID), let index = history.lastIndex(where: { $0.study.id == study.id }),
              history[index].study == study else { return }
        let added = unavailable.subtracting(history[index].invalid)
        guard !added.isEmpty || (reportInvalid && !history[index].expired) else { return }
        history[index].invalid.formUnion(added)
        history[index].expired = history[index].expired || reportInvalid
        queue.observe(study, unavailable: history[index].invalid, reason: reportInvalid ? "reportUnavailable" : "sourceChanged", at: at)
    }
}

struct PrincipleArchiveFile {
    var directory = KnowledgePaths.root.deletingLastPathComponent().appendingPathComponent("principles", isDirectory: true)
    private var file: URL { directory.appendingPathComponent("reviews.json") }
    func read() throws -> PrincipleArchive {
        guard FileManager.default.fileExists(atPath: file.path) else { return PrincipleArchive() }
        let info = try file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard info.isRegularFile == true, info.isSymbolicLink != true else { throw KnowledgeIssue("검토 기록 파일을 확인하세요.") }
        let archive = try JSONDecoder().decode(PrincipleArchive.self, from: Data(contentsOf: file))
        var versions = [UUID: Int]()
        guard archive.schema == 1, archive.history.allSatisfy({ item in
            let study = item.study
            versions[study.id, default: 0] += 1
            return study.version == versions[study.id] && Set(study.cases.map(\.id)).count == study.cases.count
        }) else { throw KnowledgeIssue("지원하지 않는 검토 기록입니다. 원본을 보존하고 호환되는 버전으로 여세요.") }
        return archive
    }
    func save(_ next: PrincipleArchive, replacing old: PrincipleArchive) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let fd = open(directory.path, O_DIRECTORY | O_CLOEXEC | O_NOFOLLOW | O_RDONLY)
        guard fd >= 0 else { throw KnowledgeIssue("검토 폴더에 접근할 수 없습니다.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0, try read() == old else {
            throw KnowledgeIssue("다른 창에서 검토 기록을 바꿨습니다. 닫고 다시 열어 주세요.")
        }
        try JSONEncoder().encode(next).write(to: file, options: .atomic)
    }
}

struct PrincipleValidation {
    var unavailable = Set<UUID>()
    var report: ExpertReport?
    var checked = Date()

    @MainActor static func inspect(_ study: PrincipleStudy, library: KnowledgeStore, archive: ExpertArchive) async throws -> Self {
        let sources = try library.evidenceSources()
        var invalid = Set<UUID>()
        for item in study.cases {
            try Task.checkCancellation()
            let ref = item.reference
            guard archive.correction(ref) == nil, library.connected[ref.sourceID] != nil,
                  let evidence = try? await ref.resolve(in: library), evidence.policy == item.policy else {
                invalid.insert(item.id); continue
            }
        }
        let report = archive.reports.first { $0.id == study.problem.reportID }
        var valid: ExpertReport?
        if let report, !archive.expired(report), archive.current(report.target.domain) == report.rules,
           archive.reports.last(where: { $0.target == report.target })?.id == report.id {
            let facts = report.findings.flatMap(\.facts)
            if facts.compactMap(\.reference).allSatisfy({ library.connected[$0.sourceID] != nil }),
               await ExpertReference.revalidated(facts, in: library) == facts,
               ExpertEngine.preview(report: report, rules: report.rules, at: Date()).findings == report.findings { valid = report }
        }
        try Task.checkCancellation()
        guard try library.evidenceSources() == sources else { throw KnowledgeIssue("검사 중 접근 권한이 바뀌었습니다. 다시 확인하세요.") }
        return Self(unavailable: invalid, report: valid, checked: Date())
    }
}
