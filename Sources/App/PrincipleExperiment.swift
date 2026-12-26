import Foundation

private func filled(_ fields: String...) -> Bool {
    fields.allSatisfy { !$0.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
}

struct PrincipleExperiment: Codable, Identifiable, Equatable {
    enum Direction: String, Codable, CaseIterable { case minimum = "이상", maximum = "이하" }
    enum Check: String, Codable, CaseIterable { case unknown = "미확인", pass = "충족", fail = "미충족" }
    enum Outcome: String, Codable {
        case verified = "범위 내 검증", rejected = "기각", undecided = "판단 유보", stopped = "중단"
    }
    struct Plan: Codable, Equatable {
        var scope = "", control = "", method = "", threshold = "", stop = "", rollback = ""
        var direction: Direction = .minimum
        var deadline = Date().addingTimeInterval(86400)
        var existingID: UUID?

        func validate(at now: Date) throws {
            guard filled(scope, control, method, stop, rollback), Double(threshold)?.isFinite == true else {
                throw SprintIssue("승인 범위·대조군·측정법·중단 조건·복구 절차와 수치 기준을 입력하세요.")
            }
            guard deadline > now else { throw SprintIssue("승인 기한이 지났습니다. 새 판본에서 다시 검토하세요.") }
        }
    }
    struct Result: Codable, Equatable {
        var value = "", sideEffects = "", recovery = "", reason = ""
        var comparable: Check = .unknown, safeguards: Check = .unknown

        func evaluate(_ plan: Plan) throws -> Outcome {
            guard filled(sideEffects, recovery, reason) else { throw SprintIssue("부작용·복구 내역과 판정 근거를 입력하세요.") }
            if safeguards == .fail { return .rejected }
            guard comparable == .pass, safeguards == .pass, filled(value) else { return .undecided }
            guard let observed = Double(value), observed.isFinite, let target = Double(plan.threshold) else {
                throw SprintIssue("측정값은 숫자로 입력하세요. 측정하지 못한 경우 비워 두세요.")
            }
            let passed = plan.direction == .minimum ? observed >= target : observed <= target
            return passed ? .verified : .rejected
        }
    }

    // The immutable study owns the evidence, baseline, unit and target. Never copy them into a task.
    let id: UUID
    let studyID: UUID, version: Int, projectID: String, hypothesisID: String, ruleVersion: Int
    let plan: Plan, approved: Date, existingUpdated: Date?
    var taskID: UUID?, started: Date?
    var outcome: Outcome?, result: Result?, ended: Date?
    var stopReason: String?, recovery: String?, recovered: Date?

    var summary: String {
        switch outcome {
        case nil: return "사전 기준 고정 · 수동 시험"
        case .verified: return "동일 조건에서 기준 충족 · 승인한 범위에 한정"
        case .rejected: return result?.safeguards == .fail ? "필수 검사·제약 위반 또는 중단 조건 발생" : "사전 수치 기준 미달"
        case .undecided: return "비교 조건 불일치 또는 측정·검사 근거 부족"
        case .stopped: return "시험 중단 · 복구 내역 확인 필요"
        }
    }
}

@MainActor struct PrincipleExperimentFlow {
    typealias Experiment = PrincipleExperiment
    enum Action {
        case approve(Experiment.Plan), start(Experiment), finish(Experiment, Experiment.Result)
        case stop(Experiment, String), recover(Experiment, String)
    }
    let study: PrincipleStudy
    let assessment: PrincipleAssessment
    let store: SprintStore
    let project: String

    var matchesProject: Bool {
        project.isEmpty ? study.projectID == "local" : project.hasPrefix("/") && study.projectID == ExpertTarget.digest(project)
    }
    private var hypothesisID: String {
        let h = study.hypothesis
        let key = [h.condition, h.action, h.effect].map { $0.lowercased().filter { !$0.isWhitespace } }
        return ExpertTarget.digest(key.joined(separator: "\u{1F}"))
    }
    var current: Experiment? {
        store.data.principleExperiments?.first { $0.studyID == study.id && $0.version == study.version && $0.projectID == study.projectID }
    }
    var title: String { "원리 실험 · \(study.id.uuidString.prefix(8))" }
    func overlap(in data: SprintData) -> SprintTask? {
        let previous = data.principleExperiments?.last { $0.studyID == study.id && $0.taskID != nil }
        return data.tasks.first { task in
            task.project == project && (task.id == previous?.taskID || task.title == title ||
                task.title.localizedCaseInsensitiveCompare(study.hypothesis.action) == .orderedSame)
        }
    }
    private func destination(_ plan: Experiment.Plan, in data: SprintData) throws -> SprintTask? {
        if let existingID = plan.existingID {
            guard let task = data.tasks.first(where: { $0.id == existingID && $0.project == project }) else {
                throw SprintIssue("기존 작업의 프로젝트와 삭제 여부를 확인하세요.")
            }
            return task
        }
        guard overlap(in: data) == nil else { throw SprintIssue("겹치는 작업이 있습니다. 기존 작업을 연결하세요.") }
        return nil
    }

    private func approve(_ plan: Experiment.Plan, at now: Date, in data: inout SprintData) throws {
        try plan.validate(at: now)
        let key = hypothesisID
        let existing = try destination(plan, in: data)
        for old in data.principleExperiments ?? [] where old.projectID == study.projectID {
            guard old.studyID != study.id || old.version < study.version else {
                throw SprintIssue("이미 승인된 판본입니다. 종료된 실험은 새 판본에서 검토하세요.")
            }
            let sameTask = existing.map { $0.id == old.taskID || $0.id == old.plan.existingID } ?? false
            if old.outcome == nil && (old.studyID == study.id || old.hypothesisID == key || sameTask) {
                throw SprintIssue("같은 가설 또는 작업의 실험이 있습니다. 기존 실험을 먼저 종료하세요.")
            }
        }
        let item = Experiment(id: UUID(), studyID: study.id, version: study.version, projectID: study.projectID,
                              hypothesisID: key, ruleVersion: assessment.ruleVersion, plan: plan, approved: now,
                              existingUpdated: existing?.updated)
        if data.principleExperiments == nil { data.principleExperiments = [] }
        data.principleExperiments?.append(item)
    }

    private func checkActive(_ item: Experiment, at now: Date) throws {
        try item.plan.validate(at: now)
        guard item.outcome == nil, item.ruleVersion == assessment.ruleVersion, item.hypothesisID == hypothesisID,
              now >= (item.started ?? item.approved) else { throw SprintIssue("실험 상태·승인 시각·규칙·가설을 다시 확인하세요.") }
    }

    private func start(_ item: inout Experiment, at now: Date, in data: inout SprintData) throws {
        try checkActive(item, at: now)
        guard item.taskID == nil else { throw SprintIssue("이미 시험 중입니다.") }
        let existing = try destination(item.plan, in: data)
        guard existing?.updated == item.existingUpdated else { throw SprintIssue("승인 후 작업이 변경됐습니다. 중단 후 다시 검토하세요.") }
        if let existing { item.taskID = existing.id }
        else {
            let task = SprintTask(project: project, title: title)
            try SprintSchedule.saveTask(task, replacing: nil, in: &data)
            item.taskID = task.id
        }
        item.started = now
    }

    func apply(_ action: Action, authorize: @MainActor () async throws -> Void,
               recorded: (UUID, String, String) -> Void, clock: () -> Date = Date.init) async throws {
        let revision = store.revision
        switch action {
        case .stop, .recover: break // Revocation, invalidation and expiry must never prevent containment.
        default:
            guard matchesProject, assessment.decision == .trial else { throw SprintIssue("현재 대상에서 실험을 승인할 수 없습니다.") }
            try await authorize()
            try Task.checkCancellation()
        }
        guard revision == store.revision else { throw SprintIssue("검토 중 스프린트가 변경됐습니다. 다시 확인하세요.") }
        let now = clock()
        var receipt: Experiment?
        let saved = store.update { data in
            func save(_ item: Experiment, change: (inout Experiment, inout SprintData) throws -> Void) throws {
                guard item.studyID == study.id, item.version == study.version, item.projectID == study.projectID,
                      let index = data.principleExperiments?.firstIndex(of: item) else {
                    throw SprintIssue("실험 판본 또는 상태가 변경됐습니다. 다시 확인하세요.")
                }
                var changed = item
                try change(&changed, &data)
                data.principleExperiments?[index] = changed
                if changed.recovered == nil { receipt = changed }
            }
            switch action {
            case .approve(let plan):
                try approve(plan, at: now, in: &data)
            case .start(let item):
                try save(item) { try start(&$0, at: now, in: &$1) }
            case .finish(let item, let result):
                try save(item) { changed, data in
                    try checkActive(item, at: now)
                    guard data.tasks.contains(where: { $0.id == item.taskID && $0.project == project }) else {
                        throw SprintIssue("연결 작업의 삭제 또는 프로젝트 변경을 확인하세요.")
                    }
                    changed.outcome = try result.evaluate(item.plan)
                    changed.result = result
                    changed.ended = now
                }
            case .stop(let item, let reason):
                try save(item) { changed, _ in
                    guard item.outcome == nil else { throw SprintIssue("이미 종료된 실험입니다.") }
                    changed.outcome = .stopped
                    changed.stopReason = filled(reason) ? reason : "사용자 중단"
                    changed.ended = now
                }
            case .recover(let item, let text):
                try save(item) { changed, _ in
                    guard item.outcome == .stopped, item.recovered == nil, filled(text) else { throw SprintIssue("복구 결과를 확인하세요.") }
                    changed.recovery = text
                    changed.recovered = now
                }
            }
        }
        guard saved else {
            let issue = SprintIssue(store.error)
            store.reload()
            throw issue
        }
        if let receipt, let taskID = receipt.taskID { recorded(taskID, receipt.outcome?.rawValue ?? "시험 중", receipt.summary) }
    }
}
