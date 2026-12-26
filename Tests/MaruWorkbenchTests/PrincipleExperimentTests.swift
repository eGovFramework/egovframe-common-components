import Foundation
import Testing
@testable import MaruWorkbench

@MainActor struct PrincipleExperimentTests {
    typealias Experiment = PrincipleExperiment
    typealias Flow = PrincipleExperimentFlow
    private let now = Date(timeIntervalSinceReferenceDate: 810_000_000)
    private let study = PrincipleStudy(projectID: "local", hypothesis: .init(condition: "같은 장비", action: "동시 작업 수 변경", effect: "처리량 개선"))
    private var plan: Experiment.Plan {
        .init(scope: "시험 사본만", control: "4개", method: "검토 통과 건수", threshold: "8", stop: "한도 초과", rollback: "사본 폐기", deadline: now.addingTimeInterval(60))
    }
    private func flow(_ store: SprintStore, _ decision: PrincipleDecision = .trial, version: Int = 1, project: String = "") -> Flow {
        var copy = study
        copy.version = version
        return Flow(study: copy, assessment: .init(decision: decision, reasons: [], independent: 2, ruleVersion: 1), store: store, project: project)
    }
    private func apply(_ action: Flow.Action, to flow: Flow, at: Date? = nil,
                       authorize: @MainActor () async throws -> Void = {}) async throws {
        try await flow.apply(action, authorize: authorize, recorded: { _,_,_ in }, clock: { at ?? now })
    }

    @Test func competingWindowsAndRestartsCannotDuplicateOrReviveATrial() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = flow(SprintStore(directory: directory)), other = flow(SprintStore(directory: directory))
        try await apply(.approve(plan), to: first)
        await #expect(throws: SprintIssue.self) { try await apply(.approve(plan), to: other) }
        let approved = try #require(first.current)
        #expect(first.store.data.tasks.isEmpty)
        #expect(other.current == approved)
        await #expect(throws: SprintIssue.self) { try await apply(.approve(plan), to: flow(first.store, version: 2)) }
        try await apply(.start(approved), to: first)
        await #expect(throws: SprintIssue.self) { try await apply(.start(approved), to: other) }
        let reopened = flow(SprintStore(directory: directory))
        let running = try #require(reopened.current)
        let task = try #require(reopened.store.data.tasks.first)
        #expect(reopened.store.data.tasks.count == 1 && running.taskID == task.id)
        let taskPayload = String(decoding: try JSONEncoder().encode(task), as: UTF8.self)
        #expect(!taskPayload.contains(plan.scope))
        try #require(reopened.store.update { $0.tasks.removeAll() })
        await #expect(throws: SprintIssue.self) { try await apply(.start(running), to: reopened) }
        await #expect(throws: SprintIssue.self) { try await apply(.approve(plan), to: reopened) }
        #expect(reopened.store.data.tasks.isEmpty)
    }

    @Test func expiryRevocationAndProjectMismatchBlockStartButNotContainment() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SprintStore(directory: directory), valid = flow(store)
        await #expect(throws: SprintIssue.self) { try await apply(.approve(plan), to: flow(store, project: "/unrelated")) }
        await #expect(throws: SprintIssue.self) { try await apply(.approve(plan), to: valid) { throw SprintIssue("철회") } }
        try await apply(.approve(plan), to: valid)
        let approval = try #require(valid.current)
        await #expect(throws: SprintIssue.self) { try await apply(.start(approval), to: valid) { throw SprintIssue("철회") } }
        await #expect(throws: SprintIssue.self) { try await apply(.start(approval), to: valid, at: plan.deadline) }
        #expect(store.data.tasks.isEmpty)
        let invalid = flow(store, .hold)
        try await apply(.stop(approval, "권한 회수"), to: invalid, at: plan.deadline) { throw SprintIssue("철회") }
        let stopped = try #require(invalid.current)
        try await apply(.recover(stopped, "변경 없음"), to: invalid) { throw SprintIssue("철회") }
        let receipt = flow(SprintStore(directory: directory)).current
        #expect(receipt?.outcome == .stopped && receipt?.recovery == "변경 없음")
        await #expect(throws: SprintIssue.self) { try await apply(.start(approval), to: valid) }
    }

    @Test func completionIsNotSuccessAndFailedSafeguardsReachReviewOnlyAfterCommit() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SprintStore(directory: directory), valid = flow(store)
        let task = SprintTask(project: "", title: study.hypothesis.action, status: "완료")
        try #require(store.update { $0.tasks.append(task) })
        await #expect(throws: SprintIssue.self) { try await apply(.approve(plan), to: valid) }
        var link = plan
        link.existingID = task.id
        try await apply(.approve(link), to: valid)
        let approval = try #require(valid.current)
        try await apply(.start(approval), to: valid)
        let running = try #require(valid.current)
        #expect(running.outcome == nil)
        let observation = Experiment.Result(value: "12", sideEffects: "초과", recovery: "폐기", reason: "비공개 측정", comparable: .pass, safeguards: .fail)
        let verdict = Flow.Action.finish(running, observation)
        await #expect(throws: SprintIssue.self) { try await apply(verdict, to: valid) { throw SprintIssue("원문 정정") } }
        var calls = 0
        try await valid.apply(verdict, authorize: {}, recorded: { id, outcome, reason in
            calls += 1
            #expect(id == task.id && outcome == "기각")
            #expect(!reason.contains(observation.reason))
            #expect(flow(SprintStore(directory: directory)).current?.result == observation)
        }, clock: { now })
        #expect(calls == 1 && store.data.tasks == [task])
        await #expect(throws: SprintIssue.self) { try await apply(verdict, to: valid) }
    }

    @Test func comparisonAndMeasurementAreRequiredEvenWhenTargetIsMet() throws {
        var result = Experiment.Result(value: "8", sideEffects: "없음", recovery: "폐기", reason: "시험", comparable: .fail, safeguards: .pass)
        #expect(try result.evaluate(plan) == .undecided)
        result.comparable = .pass
        #expect(try result.evaluate(plan) == .verified)
        result.value = "7.9"
        #expect(try result.evaluate(plan) == .rejected)
        result.value = ""
        #expect(try result.evaluate(plan) == .undecided)
        result.value = "inf"
        #expect(throws: SprintIssue.self) { try result.evaluate(plan) }
    }
}
