import SwiftUI

@MainActor final class PrincipleWorkspace: ObservableObject {
    @Published private(set) var archive = PrincipleArchive()
    @Published var study = PrincipleStudy(projectID: "local") {
        didSet {
            guard study.id == oldValue.id, study.version == oldValue.version,
                  oldValue.cases.count > 0, oldValue.cases.map(\.id) != study.cases.map(\.id) else { return }
            let remaining = Set(study.cases.map(\.id))
            let lost = (validation?.unavailable ?? []).union(entry?.invalid ?? [])
            if oldValue.cases.contains(where: { lost.contains($0.id) && !remaining.contains($0.id) }) {
                study.hypothesis = PrincipleHypothesis()
                issue = "만료된 근거로 만든 후보를 비웠습니다. 남은 사례로 다시 검토하세요."
            }
        }
    }
    @Published var issue = ""
    @Published var readError = ""
    @Published private(set) var validation: PrincipleValidation?
    @Published private(set) var checking = false
    private let file: PrincipleArchiveFile
    private var generation = UUID()
    private var original = PrincipleStudy(projectID: "local")
    init(file: PrincipleArchiveFile = .init()) { self.file = file; original = study; reload() }
    var entry: PrincipleArchive.Entry? { archive.history.last { $0.study.id == study.id && $0.study.version == study.version } }
    var historical: Bool { archive.head(study.id).map { $0.study.version != study.version } ?? false }
    var dirty: Bool { study != original }
    var enabled: Bool { archive.projects.contains(study.projectID) }
    var unavailable: Set<UUID> {
        let blocked = validation?.unavailable ?? Set(study.cases.map(\.id))
        return blocked.union(entry?.invalid ?? [])
    }
    var assessment: PrincipleAssessment {
        let report = entry?.expired == true || historical ? nil : validation?.report
        return PrincipleEngine.assess(study, report: report, unavailable: unavailable, at: validation?.checked ?? study.updated)
    }
    func reload() {
        do { archive = try file.read(); readError = "" }
        catch { readError = error.localizedDescription }
    }
    func update(_ change: (inout PrincipleArchive) throws -> Void) {
        do {
            var next = archive
            try change(&next)
            guard next != archive else { return }
            try file.save(next, replacing: archive)
            archive = next
        } catch { issue = error.localizedDescription }
    }
    func load(_ value: PrincipleStudy) {
        generation = UUID(); checking = false; validation = nil; issue = ""
        study = value; original = value
    }
    func new(_ scope: String, report: ExpertReport?) {
        load(PrincipleStudy(projectID: scope))
        if let report, report.target.projectID.isEmpty || report.target.projectID == scope { attach(report) }
        original = study
    }
    func attach(_ report: ExpertReport?) {
        validation = nil
        study.problem.reportID = report?.id
        study.problem.target = report?.target.project ?? ""
        study.problem.revision = report?.target.fingerprint ?? ""
        study.problem.environment = report?.target.environment ?? ""
        if let report { study.problem.domain = report.target.domain }
    }
    // Reconcile committed sprint receipts after an interrupted save to the separate review archive.
    func reconcile(_ data: SprintData) {
        guard let experiments = data.principleExperiments else { return }
        update { next in
            for experiment in experiments where next.projects.contains(experiment.projectID) {
                guard let task = experiment.taskID, let saved = next.history.last(where: {
                    $0.study.id == experiment.studyID && $0.study.version == experiment.version &&
                        $0.study.projectID == experiment.projectID
                }) else { continue }
                next.queue.record(saved.study, taskID: task, outcome: experiment.outcome?.rawValue ?? "시험 중",
                                  reason: experiment.summary, at: experiment.ended ?? experiment.approved)
            }
        }
    }
    func refresh(_ expert: ExpertSession, _ library: KnowledgeStore, all: Bool = false) async {
        let token = UUID(); generation = token; validation = nil
        checking = true
        defer { if generation == token { checking = false } }
        guard enabled else { return }
        do {
            expert.reload()
            guard expert.readError.isEmpty else { throw KnowledgeIssue(expert.readError) }
            let current = study, rules = expert.archive
            let value = try await PrincipleValidation.inspect(current, library: library, archive: rules)
            guard token == generation, current.cases.map(\.reference) == study.cases.map(\.reference),
                  current.problem.reportID == study.problem.reportID, rules == expert.archive else { return }
            validation = value
            var checks = [(current, value)]
            if all {
                for item in archive.heads where item.study != current && archive.projects.contains(item.study.projectID) {
                    let result = try await PrincipleValidation.inspect(item.study, library: library, archive: rules)
                    guard token == generation, rules == expert.archive else { return }
                    checks.append((item.study, result))
                }
            }
            update { data in
                for (snapshot, result) in checks {
                    data.invalidate(snapshot, unavailable: result.unavailable,
                                    reportInvalid: snapshot.problem.reportID != nil && result.report == nil, at: result.checked)
                }
            }
        } catch { if !Task.isCancelled && generation == token { issue = error.localizedDescription } }
    }
    func save(_ expert: ExpertSession, _ library: KnowledgeStore) async {
        let snapshot = study
        issue = ""
        await refresh(expert, library)
        guard snapshot == study, let validation, enabled, !historical, !Task.isCancelled else { return }
        guard unavailable.isDisjoint(with: snapshot.cases.map(\.id)) else {
            issue = "접근할 수 없거나 만료된 근거를 교체하거나 삭제하세요."; return
        }
        guard !snapshot.problem.goal.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { issue = "목표를 먼저 입력하세요."; return }
        var next = snapshot
        next.version = (archive.head(snapshot.id)?.study.version ?? 0) + 1
        next.updated = validation.checked
        let assessment = PrincipleEngine.assess(next, report: validation.report, unavailable: [], at: next.updated)
        update { try $0.append(next, assessment: assessment) }
        if archive.head(next.id)?.study == next { load(next); self.validation = validation; issue = "검토 판본 \(next.version) 저장됨" }
    }
    func authorize(_ expected: PrincipleStudy, project: String, expert: ExpertSession, library: KnowledgeStore,
                   allowed: () -> Bool) async throws {
        let changed = KnowledgeIssue("현재 판본·분야 공개 조건·진단과 권한을 다시 확인한 뒤 승인하세요.")
        func matches() throws -> Bool {
            guard enabled, expected == study, expected.projectID == (project.isEmpty ? "local" : ExpertTarget.digest(project)),
                  let saved = archive.head(expected.id), saved.study == expected, !saved.expired, saved.invalid.isEmpty,
                  saved.assessment.decision == .trial, allowed() else { return false }
            return try file.read() == archive
        }
        guard try matches() else { throw changed }
        expert.reload()
        let rules = expert.archive
        let live = try await PrincipleValidation.inspect(expected, library: library, archive: rules)
        guard let report = live.report, live.unavailable.isEmpty else { throw changed }
        if !report.target.projectID.isEmpty {
            guard !project.isEmpty, try await ExpertProbe.head(URL(fileURLWithPath: project)).lowercased() == report.target.commit else { throw changed }
        } else if [.model, .release].contains(report.target.domain) {
            try await expert.validate(report, library: library)
        }
        try Task.checkCancellation()
        expert.reload()
        guard expert.readError.isEmpty, expert.archive == rules, try matches(),
              PrincipleEngine.assess(expected, report: report, unavailable: [], at: Date()) == entry?.assessment else { throw changed }
    }
}
