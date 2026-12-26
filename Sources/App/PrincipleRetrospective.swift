import Foundation

/// 실험 회고 한 건. 스프린트 자료(SprintStore)에는 쓰지 않고 이 별도 이력에만 추가한다.
/// 작업 상태와 실험 판정은 서로 다른 값으로 나란히 보존하며, 하나가 다른 하나를 바꾸지 않는다.
struct PrincipleRetrospectiveRecord: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case retrospective = "회고", amendment = "조정", withdrawal = "취소" }
    enum Next: String, Codable, CaseIterable, Sendable {
        case narrowScope = "적용 범위를 좁혀 다시 시험"
        case repeatSame = "같은 조건에서 반복 시험"
        case addControl = "대조군을 보강해 시험"
        case counterexample = "기존 반례 조건을 시험"
        case pause = "추가 시험 없이 보류"
    }

    var id = UUID()
    let contract: UUID
    let projectID: String
    let studyID: UUID
    let version: Int
    let experiment: UUID
    let kind: Kind
    /// 회고 당시 실험 판정(범위 내 검증·기각·판단 유보·중단)을 그대로 적는다.
    let outcome: String?
    /// 회고 당시 연결 작업 상태. 작업을 확인할 수 없으면 nil.
    let taskStatus: String?
    let predicted: String
    let observed: String
    let counterexamples: Int
    let next: Next?
    let note: String
    let target: UUID?
    let at: Date
}

extension PrincipleAdjustmentLog {
    mutating func append(_ record: PrincipleRetrospectiveRecord) throws {
        typealias Failure = PrincipleApplyError
        guard !retrospectives.contains(where: { $0.id == record.id || $0.contract == record.contract }) else {
            throw Failure.refused("이미 처리한 승인입니다. 같은 요청은 다시 실행하지 않습니다.")
        }
        let current = PrincipleRetrospective.effective(retrospectives.filter {
            $0.projectID == record.projectID && $0.studyID == record.studyID && $0.experiment == record.experiment
        })
        switch record.kind {
        case .retrospective:
            guard record.target == nil, current == nil, record.next != nil else {
                throw Failure.refused("회고는 실험마다 하나이며 다음 시험을 하나 골라야 합니다. 바꾸려면 조정하세요.")
            }
        case .amendment:
            guard let current, record.target == current.id, record.next != nil else {
                throw Failure.refused("현재 회고가 바뀌었습니다. 다시 확인하세요.")
            }
        case .withdrawal:
            guard let current, record.target == current.id, record.next == nil else {
                throw Failure.refused("취소할 회고가 바뀌었습니다. 다시 확인하세요.")
            }
        }
        retrospectives.append(record)
    }
}

enum PrincipleRetrospective {
    typealias Record = PrincipleRetrospectiveRecord

    struct Comparison: Equatable {
        let predicted: String
        let observed: String
        let difference: String?
        let outcome: PrincipleExperiment.Outcome
        let taskStatus: String?
        let counterexamples: Int
        /// 작업 상태와 실험 판정을 합치지 않고 나란히 적는 한 줄.
        let headline: String
    }

    enum Action: Equatable {
        case record(Record.Next), amend(Record.Next), withdraw
        var next: Record.Next? {
            switch self {
            case .record(let value), .amend(let value): return value
            case .withdraw: return nil
            }
        }
    }

    static func effective(_ records: [Record]) -> Record? {
        let withdrawn = Set(records.compactMap { $0.kind == .withdrawal ? $0.target : nil })
        return records.last { $0.kind != .withdrawal && !withdrawn.contains($0.id) }
    }

    static func comparison(_ experiment: PrincipleExperiment, study: PrincipleStudy, task: SprintTask?,
                           hidden: Set<UUID> = []) throws -> Comparison {
        guard let outcome = experiment.outcome else {
            throw PrincipleApplyError.refused("실험이 끝난 뒤에 회고할 수 있습니다.")
        }
        guard experiment.studyID == study.id, experiment.version == study.version, experiment.projectID == study.projectID else {
            throw PrincipleApplyError.refused("현재 판본의 실험이 아닙니다. 정정된 판본은 새로 검토하세요.")
        }
        if outcome == .stopped, experiment.recovered == nil {
            throw PrincipleApplyError.refused("중단한 실험은 복구 내역을 남긴 뒤 회고하세요.")
        }
        if let id = experiment.taskID, let task, task.id != id {
            throw PrincipleApplyError.refused("연결 작업이 실험과 다릅니다. 작업 연결을 확인하세요.")
        }
        let unit = study.problem.unit
        let effect = PrincipleDigest.blank(study.hypothesis.effect) ? "예상 효과 미기재" : study.hypothesis.effect
        let predicted = "\(effect) · 기준 \(experiment.plan.threshold) \(unit) \(experiment.plan.direction.rawValue)"
        var difference: String?
        let observed: String
        if outcome == .stopped {
            observed = "중단 · " + (experiment.stopReason ?? "사용자 중단")
        } else if let value = experiment.result?.value, !PrincipleDigest.blank(value) {
            observed = "\(value) \(unit)"
            if let seen = Double(value), let target = Double(experiment.plan.threshold), seen.isFinite, target.isFinite {
                difference = "기준 대비 " + String(format: "%+.4g", seen - target) + " \(unit)"
            }
        } else { observed = "미측정" }
        let counters = study.selected.filter { !hidden.contains($0.id) && ($0.outcome == .failure || $0.outcome == .neutral) }.count
        let status = task?.status
        let headline = status.map { "작업 상태 ‘\($0)’ · 실험 판정 ‘\(outcome.rawValue)’ — 작업 상태는 실험 판정을 바꾸지 않습니다." }
            ?? "연결 작업을 확인할 수 없습니다 · 실험 판정 ‘\(outcome.rawValue)’"
        return Comparison(predicted: predicted, observed: observed, difference: difference, outcome: outcome,
                          taskStatus: status, counterexamples: counters, headline: headline)
    }

    static func contract(experiment: PrincipleExperiment, study: PrincipleStudy, taskStatus: String?, effective: Record?,
                         action: Action, id: UUID = UUID(), now: Date, lifetime: TimeInterval = 600,
                         expires: Date? = nil) -> PrincipleContract {
        let name: String
        let revision: String
        switch action {
        case .record(let next), .amend(let next):
            name = (effective == nil ? "retro.record." : "retro.amend.") + next.rawValue
            revision = PrincipleDigest.of([experiment.id.uuidString, experiment.outcome?.rawValue ?? "-",
                                           String(experiment.ended?.timeIntervalSince1970 ?? 0), taskStatus ?? "-",
                                           String(study.version)])
        case .withdraw:
            name = "retro.withdraw"
            revision = effective?.id.uuidString ?? "-"
        }
        return PrincipleContract(id: id, action: name, target: experiment.id.uuidString, revision: revision,
                                 diff: PrincipleDigest.of([name, effective?.id.uuidString ?? "-", effective?.next?.rawValue ?? "-"]),
                                 scope: PrincipleDigest.of([study.projectID, study.id.uuidString]),
                                 expires: expires ?? now.addingTimeInterval(lifetime))
    }

    /// 쓰기 직전에 실험·작업·권한을 다시 조회한다. 만들기·조정은 근거 접근이 하나라도 불확실하면 쓰지 않는다.
    /// 취소는 접근 회수나 실험 정정 중에도 막지 않는다.
    @MainActor static func apply(_ contract: PrincipleContract, action: Action, note: String, experiment id: UUID,
                                 current: () -> PrincipleStudy,
                                 lookup: () -> (experiment: PrincipleExperiment?, task: SprintTask?),
                                 file: PrincipleAdjustmentFile, recheck: () async throws -> Set<UUID>,
                                 clock: () -> Date = Date.init) async throws {
        guard clock() < contract.expires else { throw PrincipleApplyError.expired }
        var hidden = Set<UUID>()
        if action != .withdraw { hidden = try await recheck() }
        try Task.checkCancellation()
        let study = current()
        let found = lookup()
        guard let experiment = found.experiment, experiment.id == id else { throw PrincipleApplyError.changed("실험") }
        let now = clock()
        var comparison: Comparison?
        if action != .withdraw {
            guard hidden.isDisjoint(with: study.selected.map(\.id)) else {
                throw PrincipleApplyError.refused("접근할 수 없는 근거가 있어 회고를 기록하지 않았습니다. 권한을 확인하세요.")
            }
            comparison = try Self.comparison(experiment, study: study, task: found.task, hidden: hidden)
            if action.next == .counterexample, comparison?.counterexamples == 0 {
                throw PrincipleApplyError.refused("시험할 기존 반례가 없습니다. 다른 다음 시험을 고르세요.")
            }
        }
        try file.update { log in
            let existing = Self.effective(log.retrospectives.filter {
                $0.projectID == study.projectID && $0.studyID == study.id && $0.experiment == id
            })
            let fresh = Self.contract(experiment: experiment, study: study, taskStatus: found.task?.status, effective: existing,
                                      action: action, id: contract.id, now: now, expires: contract.expires)
            try contract.verify(against: fresh, at: now)
            var target: UUID?
            if action == .withdraw || existing != nil {
                guard let existing else { throw PrincipleApplyError.changed("현재 회고") }
                target = existing.id
            }
            let kind: Record.Kind = action == .withdraw ? .withdrawal : (target == nil ? .retrospective : .amendment)
            try log.append(Record(contract: contract.id, projectID: study.projectID, studyID: study.id, version: study.version,
                                  experiment: id, kind: kind, outcome: comparison?.outcome.rawValue,
                                  taskStatus: comparison?.taskStatus, predicted: comparison?.predicted ?? "",
                                  observed: comparison?.observed ?? "", counterexamples: comparison?.counterexamples ?? 0,
                                  next: action.next, note: note.trimmingCharacters(in: .whitespacesAndNewlines),
                                  target: target, at: now))
        }
    }
}
