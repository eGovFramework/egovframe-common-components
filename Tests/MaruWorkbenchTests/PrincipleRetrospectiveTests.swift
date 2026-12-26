import Foundation
import Testing
@testable import MaruWorkbench

@MainActor struct PrincipleRetrospectiveTests {
    private typealias Retro = PrincipleRetrospective
    private typealias Experiment = PrincipleExperiment
    private let now = Date(timeIntervalSinceReferenceDate: 810_000_000)

    private func counterexample(_ outcome: PrincipleOutcome = .failure) -> PrincipleCase {
        let hit = KnowledgeHit(sourceID: UUID(), documentID: UUID(), relative: "trial.md", revision: "r", location: "3행",
                               text: "비교 관측", offset: 0)
        var item = PrincipleCase(KnowledgeEvidence(hit: hit, sourceName: "관측", policy: .local))
        item.basis = .observation
        item.outcome = outcome
        return item
    }

    private func study(version: Int = 1, counters: Int = 1) -> PrincipleStudy {
        var study = PrincipleStudy(projectID: "local", hypothesis: .init(condition: "같은 장비", action: "동시 작업 수 변경", effect: "처리량 개선"))
        study.version = version
        study.problem.unit = "건"
        study.cases = (0..<counters).map { _ in counterexample() }
        return study
    }

    private func experiment(_ study: PrincipleStudy, outcome: Experiment.Outcome? = .rejected, task: UUID? = nil,
                            recovered: Date? = nil, value: String = "7") -> Experiment {
        let plan = Experiment.Plan(scope: "시험 사본만", control: "4개", method: "검토 통과 건수", threshold: "8", stop: "한도 초과",
                                   rollback: "사본 폐기", deadline: now.addingTimeInterval(3600))
        var item = Experiment(id: UUID(), studyID: study.id, version: study.version, projectID: study.projectID,
                              hypothesisID: "h", ruleVersion: 1, plan: plan, approved: now, existingUpdated: nil)
        item.taskID = task
        item.outcome = outcome
        item.ended = outcome == nil ? nil : now
        item.recovered = recovered
        item.stopReason = outcome == .stopped ? "한도 초과" : nil
        item.result = Experiment.Result(value: value, sideEffects: "없음", recovery: "폐기", reason: "측정",
                                        comparable: .pass, safeguards: .pass)
        return item
    }

    private func scratch() -> (PrincipleAdjustmentFile, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return (PrincipleAdjustmentFile(directory: directory), directory)
    }

    private func submit(_ action: Retro.Action, study: PrincipleStudy, experiment: Experiment, task: SprintTask?,
                        file: PrincipleAdjustmentFile, note: String = "예측보다 낮았음", hidden: Set<UUID> = [],
                        contract: PrincipleContract? = nil, at date: Date? = nil,
                        recheck: (() async throws -> Set<UUID>)? = nil) async throws {
        let moment = date ?? now
        let existing = Retro.effective(try file.read().retrospectives.filter { $0.experiment == experiment.id })
        let ticket = contract ?? Retro.contract(experiment: experiment, study: study, taskStatus: task?.status,
                                                effective: existing, action: action, now: moment)
        let check: () async throws -> Set<UUID> = recheck ?? { hidden }
        try await Retro.apply(ticket, action: action, note: note, experiment: experiment.id, current: { study },
                              lookup: { (experiment, task) }, file: file, recheck: check, clock: { moment })
    }

    // MARK: 완료와 실패의 동시 보존

    @Test func completedTaskAndRejectedExperimentAreStoredSideBySideAndSprintDataIsUntouched() async throws {
        let (file, directory) = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let sprints = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: sprints) }
        let store = SprintStore(directory: sprints)
        let task = SprintTask(project: "", title: "동시 작업 수 변경", status: "완료")
        try #require(store.update { $0.tasks.append(task) })
        let subject = study()
        let ended = experiment(subject, task: task.id)
        let view = try Retro.comparison(ended, study: subject, task: task)
        #expect(view.outcome == .rejected && view.taskStatus == "완료" && view.counterexamples == 1)
        #expect(view.headline.contains("‘완료’") && view.headline.contains("‘기각’"))
        #expect(view.predicted.contains("처리량 개선") && view.predicted.contains("8 건 이상"))
        #expect(view.observed == "7 건" && view.difference == "기준 대비 -1 건")
        try await submit(.record(.counterexample), study: subject, experiment: ended, task: task, file: file)
        let saved = try #require(try file.read().retrospectives.first)
        #expect(saved.outcome == "기각" && saved.taskStatus == "완료" && saved.kind == .retrospective && saved.counterexamples == 1)
        #expect(saved.next == .counterexample && saved.outcome != Experiment.Outcome.verified.rawValue)
        #expect(store.data.tasks == [task])
        #expect(store.data.principleExperiments == nil || store.data.principleExperiments?.isEmpty == true)
    }

    @Test func exactlyOneNextTestAndOneRetrospectivePerExperimentWithAppendOnlyAmendments() async throws {
        let (file, directory) = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let subject = study()
        let ended = experiment(subject)
        try await submit(.record(.narrowScope), study: subject, experiment: ended, task: nil, file: file, note: "처음")
        let first = try file.read().retrospectives
        // 다시 기록하면 새로 만들지 않고 조정으로 추가되며 이전 회고는 그대로 남는다.
        try await submit(.record(.addControl), study: subject, experiment: ended, task: nil, file: file, note: "바꿈")
        let amended = try file.read().retrospectives
        #expect(amended.count == 2 && amended[0] == first[0] && amended[1].kind == .amendment && amended[1].target == first[0].id)
        #expect(Retro.effective(amended)?.next == .addControl)
        try await submit(.withdraw, study: subject, experiment: ended, task: nil, file: file, note: "")
        let cancelled = try file.read().retrospectives
        #expect(cancelled.count == 3 && Retro.effective(cancelled)?.id == first[0].id && Retro.effective(cancelled)?.next == .narrowScope)
        // 로그 수준에서도 다음 시험 없는 회고, 두 번째 신규 회고, 대상 없는 조정은 거부한다.
        var log = try file.read()
        func record(_ kind: PrincipleRetrospectiveRecord.Kind, next: PrincipleRetrospectiveRecord.Next?, target: UUID?) -> PrincipleRetrospectiveRecord {
            PrincipleRetrospectiveRecord(contract: UUID(), projectID: subject.projectID, studyID: subject.id, version: 1,
                                         experiment: ended.id, kind: kind, outcome: "기각", taskStatus: nil, predicted: "", observed: "",
                                         counterexamples: 0, next: next, note: "", target: target, at: now)
        }
        #expect(throws: PrincipleApplyError.self) { try log.append(record(.retrospective, next: nil, target: nil)) }
        #expect(throws: PrincipleApplyError.self) { try log.append(record(.retrospective, next: .pause, target: nil)) }
        #expect(throws: PrincipleApplyError.self) { try log.append(record(.amendment, next: .pause, target: UUID())) }
        #expect(log.retrospectives.count == 3)
    }

    // MARK: 경계

    @Test func onlyFinishedCurrentVersionExperimentsWithRecoveredStopsMayBeReviewed() async throws {
        let (file, directory) = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let subject = study()
        let running = experiment(subject, outcome: nil)
        let stoppedWithoutRecovery = experiment(subject, outcome: .stopped)
        let stoppedRecovered = experiment(subject, outcome: .stopped, recovered: now)
        var corrected = subject
        corrected.version = 2
        for (candidate, current) in [(running, subject), (stoppedWithoutRecovery, subject), (experiment(subject), corrected)] {
            await #expect(throws: PrincipleApplyError.self) {
                try await submit(.record(.pause), study: current, experiment: candidate, task: nil, file: file)
            }
        }
        let rejected = try file.read()
        #expect(rejected.retrospectives.isEmpty)
        let stopped = try Retro.comparison(stoppedRecovered, study: subject, task: nil)
        #expect(stopped.observed.hasPrefix("중단") && stopped.headline.contains("연결 작업을 확인할 수 없습니다"))
        // 연결 작업이 지워졌어도 실험 판정은 그대로 남기고 작업 상태는 비운다.
        let orphan = experiment(subject, task: UUID())
        try await submit(.record(.repeatSame), study: subject, experiment: orphan, task: nil, file: file)
        let saved = try file.read().retrospectives
        #expect(saved.count == 1 && saved[0].taskStatus == nil && saved[0].outcome == "기각")
        // 다른 작업이 연결된 것으로 보이는 경우는 거부한다.
        let wrong = SprintTask(project: "", title: "다른 작업", status: "진행")
        await #expect(throws: PrincipleApplyError.self) {
            try await submit(.record(.pause), study: subject, experiment: experiment(subject, task: UUID()), task: wrong, file: file)
        }
    }

    @Test func counterexampleTestNeedsAnExistingCounterexample() async throws {
        let (file, directory) = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let without = study(counters: 0)
        await #expect(throws: PrincipleApplyError.self) {
            try await submit(.record(.counterexample), study: without, experiment: experiment(without), task: nil, file: file)
        }
        let nothing = try file.read()
        #expect(nothing.retrospectives.isEmpty)
        let with = study(counters: 2)
        try await submit(.record(.counterexample), study: with, experiment: experiment(with), task: nil, file: file)
        let written = try file.read()
        #expect(written.retrospectives.first?.counterexamples == 2)
    }

    // MARK: 권한 회수와 계약

    @Test func revocationBlocksWritingButNeverBlocksCancellationAndHidesCounts() async throws {
        let (file, directory) = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let subject = study()
        let ended = experiment(subject)
        await #expect(throws: PrincipleApplyError.self) {
            try await submit(.record(.pause), study: subject, experiment: ended, task: nil, file: file, hidden: [subject.cases[0].id])
        }
        await #expect(throws: PrincipleApplyError.self) {
            try await submit(.record(.pause), study: subject, experiment: ended, task: nil, file: file,
                             recheck: { throw PrincipleApplyError.refused("권한 재확인 실패") })
        }
        let none = try file.read()
        #expect(none.retrospectives.isEmpty)
        let hiddenView = try Retro.comparison(ended, study: subject, task: nil, hidden: [subject.cases[0].id])
        #expect(hiddenView.counterexamples == 0)
        try await submit(.record(.pause), study: subject, experiment: ended, task: nil, file: file)
        try await submit(.withdraw, study: subject, experiment: ended, task: nil, file: file, note: "",
                         recheck: { throw PrincipleApplyError.refused("호출되면 안 됨") })
        let log = try file.read()
        #expect(Retro.effective(log.retrospectives) == nil && log.retrospectives.count == 2)
    }

    @Test func approvalIsBoundToTheExperimentTaskStatusAndExpiry() async throws {
        let (file, directory) = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let subject = study()
        let open = SprintTask(project: "", title: "동시 작업 수 변경", status: "진행")
        var done = open
        done.status = "완료"
        let ended = experiment(subject, task: open.id)
        let ticket = Retro.contract(experiment: ended, study: subject, taskStatus: open.status, effective: nil,
                                    action: .record(.pause), now: now)
        // 검토 뒤 작업 상태가 달라지면 차이가 달라져 쓰지 않는다.
        await #expect(throws: PrincipleApplyError.self) {
            try await submit(.record(.pause), study: subject, experiment: ended, task: done, file: file, contract: ticket)
        }
        // 다른 다음 시험으로는 같은 승인을 쓸 수 없다.
        await #expect(throws: PrincipleApplyError.self) {
            try await submit(.record(.repeatSame), study: subject, experiment: ended, task: open, file: file, contract: ticket)
        }
        await #expect(throws: PrincipleApplyError.self) {
            try await submit(.record(.pause), study: subject, experiment: ended, task: open, file: file, contract: ticket,
                             at: now.addingTimeInterval(601))
        }
        let rejected = try file.read()
        #expect(rejected.retrospectives.isEmpty)
        try await submit(.record(.pause), study: subject, experiment: ended, task: open, file: file, contract: ticket)
        // 같은 승인 재실행은 막힌다(결과 불명 뒤의 재시도 포함).
        await #expect(throws: PrincipleApplyError.self) {
            try await submit(.record(.pause), study: subject, experiment: ended, task: open, file: file, contract: ticket)
        }
        let saved = try file.read()
        #expect(saved.retrospectives.count == 1 && saved.retrospectives[0].taskStatus == "진행")
    }
}
