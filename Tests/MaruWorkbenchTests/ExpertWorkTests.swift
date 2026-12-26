import Foundation
import Testing
@testable import MaruWorkbench

@MainActor struct ExpertWorkTests {
    private func report() -> ExpertReport {
        let target = ExpertTarget(domain: .release, project: "개인", projectID: "", commit: "abc", build: "1", environment: "QA")
        let rules = [ExpertRule(id: "sign", title: "서명 확인", expected: "정상", action: "서명 다시 확인"),
                     ExpertRule(id: "test", title: "검사 확인", expected: "완료", action: "다시 검사")]
        let findings = rules.map { rule in
            ExpertFinding(rule: rule, state: .fail, reason: "공유 금지", facts: [
                ExpertFact(target: target, ruleID: rule.id, state: .fail, observed: "비공개 원문", date: Date())
            ])
        }
        return ExpertReport(id: UUID(), target: target, rules: ExpertRules(domain: .release, rules: rules),
                            date: Date(), verdict: .blocked, findings: findings, previous: nil)
    }

    @Test func selectedActionIsDurableAndRetryCannotDuplicateIt() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SprintStore(directory: directory), diagnosis = report()
        let sprint = Sprint(title: "출시", goal: "검증", start: Date(), end: Date().addingTimeInterval(3600))
        try #require(store.update { $0.sprints.append(sprint) })
        var draft = try ExpertWorkDraft(report: diagnosis, ruleID: "sign", project: "", store: store)
        draft.sprintID = sprint.id
        try await draft.accept(in: store) {}
        let second = SprintStore(directory: directory)
        let retry = try ExpertWorkDraft(report: diagnosis, ruleID: "sign", project: "", store: second)
        await #expect(throws: SprintIssue.self) { try await retry.accept(in: second) {} }
        let saved = second.data
        let task = try #require(saved.tasks.first)
        #expect(saved.tasks.count == 1)
        #expect(saved.expertTaskID(reportID: diagnosis.id, ruleID: "sign") == task.id)
        #expect(saved.expertTaskID(reportID: diagnosis.id, ruleID: "test") == nil)
        #expect(task.sprintID == sprint.id)
        #expect(task.title == "서명 확인" && task.next == "서명 다시 확인")
        let payload = String(decoding: try JSONEncoder().encode(saved), as: UTF8.self)
        #expect(!payload.contains("공유 금지") && !payload.contains("비공개 원문"))
    }

    @Test func linkingPreservesExistingTaskAndAllowsIndependentActions() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SprintStore(directory: directory), diagnosis = report()
        let task = SprintTask(project: "", title: "기존", criteria: "조건", next: "진행", status: "완료", externalID: "ref:42")
        try #require(store.update { $0.tasks.append(task) })
        for finding in diagnosis.findings {
            var plan = try ExpertWorkDraft(report: diagnosis, ruleID: finding.id, project: "", store: store)
            plan.existingID = task.id
            try await plan.accept(in: store) {}
        }
        let saved = SprintStore(directory: directory).data
        #expect(saved.tasks == [task])
        for finding in diagnosis.findings {
            #expect(saved.expertTaskID(reportID: diagnosis.id, ruleID: finding.id) == task.id)
        }
    }

    @Test func validationFailureAndSameWindowEditAbortApproval() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SprintStore(directory: directory)
        let draft = try ExpertWorkDraft(report: report(), ruleID: "sign", project: "", store: store)
        await #expect(throws: SprintIssue.self) {
            try await draft.accept(in: store) { throw SprintIssue("근거 변경") }
        }
        #expect(store.revision == draft.revision)
        let other = SprintTask(project: "", title: "다른 작업")
        await #expect(throws: SprintIssue.self) {
            try await draft.accept(in: store) { store.update { $0.tasks.append(other) } }
        }
        let saved = SprintStore(directory: directory).data
        #expect(saved.tasks == [other])
        #expect(saved.expertLinks == nil)
    }

    @Test func otherWindowEditIsNotOverwrittenOrLinked() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: directory) }
        let store = SprintStore(directory: directory)
        let task = SprintTask(project: "", title: "원래 작업")
        try #require(store.update { $0.tasks.append(task) })
        let other = SprintStore(directory: directory)
        var draft = try ExpertWorkDraft(report: report(), ruleID: "sign", project: "", store: store)
        draft.existingID = task.id
        await #expect(throws: SprintIssue.self) {
            try await draft.accept(in: store) { other.update { $0.tasks[0].title = "다른 창의 변경" } }
        }
        #expect(store.data.tasks.first?.title == "다른 창의 변경")
        #expect(store.data.expertLinks == nil)
        #expect(store.revision != draft.revision)
    }
}
