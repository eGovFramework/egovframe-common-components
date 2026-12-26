import Foundation
import Testing
@testable import MaruWorkbench

struct PrincipleQueueTests {
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private var deadline: Date { now.addingTimeInterval(3600) }

    private func sample(_ outcome: PrincipleOutcome = .success) -> PrincipleCase {
        let hit = KnowledgeHit(sourceID: UUID(), documentID: UUID(), relative: "private-source", revision: "v1",
                               location: "private-location", text: "private-passage", offset: 0)
        var item = PrincipleCase(KnowledgeEvidence(hit: hit, sourceName: "private-name", policy: .local))
        item.conditions = "private-conditions"
        item.outcome = outcome
        return item
    }

    private func study(_ project: String = "one") -> PrincipleStudy {
        var study = PrincipleStudy(projectID: project)
        study.cases = [sample()]
        study.hypothesis.author = "private-author"
        study.hypothesis.reviewer = "private-reviewer"
        study.problem.goal = "private-goal"
        return study
    }

    @Test func manualUntilAuthorizedAndReviewerMustBeIndependent() {
        var study = study()
        var queue = PrincipleQueue()
        let beforeValidation = queue.authorize(study, expires: deadline, at: now)
        #expect(!beforeValidation)
        queue.observe(study, unavailable: [], reason: "", at: now)
        queue.record(study, taskID: UUID(), outcome: "기각", reason: "", at: now)
        #expect(queue.items.map(\.decision) == [.manual])
        let expired = queue.authorize(study, expires: now, at: now)
        let overBudget = queue.authorize(study, expires: deadline, limit: 0, at: now)
        #expect(!expired && !overBudget)
        for reviewer in ["  ", " PRIVATE-AUTHOR ", "Haru", "마루"] {
            study.hypothesis.reviewer = reviewer
            queue.observe(study, unavailable: [], reason: "", at: now)
            let allowed = queue.authorize(study, expires: deadline, at: now)
            #expect(!allowed)
        }
    }

    @Test func deduplicatesOnRestartAndCapsNewEventsWithoutSavingText() throws {
        var study = study()
        var queue = PrincipleQueue()
        queue.observe(study, unavailable: [], reason: "", at: now)
        let allowed = queue.authorize(study, expires: deadline, at: now)
        #expect(allowed)
        let task = UUID()
        queue.record(study, taskID: task, outcome: "시험 중", reason: "", at: now)
        study.version += 1
        study.cases.append(sample(.failure))
        queue.observe(study, unavailable: [], reason: "private-reason", at: now)
        #expect(queue.items.map(\.change) == [.counterexample])
        #expect(queue.items.first?.taskIDs == [task])
        queue.record(study, taskID: task, outcome: "기각", reason: "private-failure", at: now)
        let encoded = try JSONEncoder().encode(queue)
        #expect(!String(decoding: encoded, as: UTF8.self).contains("private-"))
        var reopened = try JSONDecoder().decode(PrincipleQueue.self, from: encoded)
        study.updated = deadline
        study.cases.reverse()
        reopened.observe(study, unavailable: [], reason: "reopen", at: now)
        reopened.record(study, taskID: task, outcome: "기각", reason: "different", at: now)
        #expect(reopened == queue)
        reopened.record(study, taskID: UUID(), outcome: "실패", reason: "", at: now)
        reopened.record(study, taskID: UUID(), outcome: "범위 내 검증", reason: "", at: now)
        #expect(reopened.items.map(\.decision) == [.proposed, .proposed, .manual, .manual])
        #expect(reopened.grant(for: study)?.used == 2)
    }

    @Test func revocationWithdrawsProposalsWithoutResurrectingPreviousVersions() throws {
        var study = study()
        let original = study
        var queue = PrincipleQueue()
        queue.observe(study, unavailable: [], reason: "", at: now)
        let allowed = queue.authorize(study, expires: deadline, at: now)
        #expect(allowed)
        study.version += 1
        study.cases.append(sample())
        queue.observe(study, unavailable: [], reason: "", at: now)
        let unavailable: Set<UUID> = [study.cases[0].id]
        queue.observe(study, unavailable: unavailable, reason: "withdrawn", at: now)
        #expect(queue.grant(for: study) == nil)
        let reauthorized = queue.authorize(study, expires: deadline, at: now)
        #expect(!reauthorized)
        var reopened = try JSONDecoder().decode(PrincipleQueue.self, from: JSONEncoder().encode(queue))
        reopened.observe(study, unavailable: unavailable, reason: "expired", at: now)
        reopened.observe(original, unavailable: [], reason: "", at: now)
        #expect(reopened == queue)
        reopened.observe(study, unavailable: [], reason: "", at: now)
        reopened.record(study, taskID: UUID(), outcome: "기각", reason: "", at: now)
        #expect(reopened.items.map(\.decision) == [.cancelled, .manual, .manual, .manual])
        #expect(reopened.items.map(\.change) == [.evidence, .blocked, .restored, .rejected])
    }

    @Test func pauseAndProjectCancellationDoNotReplayOrAffectAnotherProject() throws {
        let a = study(), b = study("two")
        var queue = PrincipleQueue()
        for study in [a, b] {
            queue.observe(study, unavailable: [], reason: "", at: now)
            let allowed = queue.authorize(study, expires: deadline, at: now)
            #expect(allowed)
        }
        queue.pause(a, paused: true, at: now)
        let task = UUID()
        queue.record(a, taskID: task, outcome: "기각", reason: "", at: now)
        queue.pause(a, paused: false, at: now)
        queue.record(a, taskID: task, outcome: "기각", reason: "", at: now)
        queue.record(b, taskID: UUID(), outcome: "기각", reason: "", at: now)
        queue.cancel(projectID: a.projectID)
        #expect(queue.grant(for: a) == nil)
        #expect(queue.items.map(\.decision) == [.manual, .proposed])
        let item = try #require(queue.items.last)
        queue.decide(item.id, projectID: a.projectID, decision: .held, at: now)
        #expect(queue.items.last?.decision == .proposed)
        queue.decide(item.id, projectID: b.projectID, decision: .held, at: now)
        queue.cancel(b)
        #expect(queue.items.last?.decision == .held)
        #expect(queue.items.last?.taskIDs == item.taskIDs)
    }

    @Test func changedScopePolicyReportOrDeadlineStopsProposals() {
        for scenario in ["scope", "policy", "reportUnavailable", "expiry"] {
            var study = study()
            var queue = PrincipleQueue()
            queue.observe(study, unavailable: [], reason: "", at: now)
            let allowed = queue.authorize(study, expires: deadline, at: now)
            #expect(allowed)
            if scenario == "scope" { study.problem.constraints = "updated" }
            if scenario == "policy" { study.cases[0].policy = .blocked }
            let date = scenario == "expiry" ? deadline : now
            queue.observe(study, unavailable: [], reason: scenario, at: date)
            queue.record(study, taskID: UUID(), outcome: "기각", reason: "", at: date)
            #expect(queue.grant(for: study) == nil)
            #expect(queue.items.last?.decision == .manual)
        }
    }
}
