import Foundation
import Testing
@testable import MaruWorkbench

struct RunCompletionReviewTests {
    private func run(status: String) -> ManagedRun {
        ManagedRun(id: "approved", terminal: "terminal", active: false, focusable: false, agents: [
            .init(assignment: "approved", role: "lead", model: "local", status: status,
                  stage: "closed_success", started: 1, updated: 2, steps: [], switches: [])
        ])
    }

    @Test func ownerCannotApproveDifferentTargetOrExpiredHandoff() throws {
        let target = HandoffTarget(id: "session-A", label: "Claude", ready: true)
        let card = HandoffCard(id: "run", revision: "v1", actor: "OMP", sha: "base", location: "영수증",
            check: "검사", confirmed: "대조", unknown: "외부", reason: "", issue: "", next: "인계",
            scope: "검토", reviewer: "사용자", recovery: "기준", owner: "", tab: "", cleanup: "수동",
            holding: false, generation: 2, children: 0, epoch: 1, until: 100, actions: ["transfer"],
            targets: [target], history: [])
        func plan(_ recipient: HandoffTarget?, revision: String = "v1", action: String = "transfer") -> HandoffPlan {
            HandoffPlan(id: "one", action: action, revision: revision, scope: "검토", expires: 80, until: 100, target: recipient)
        }
        let now = Date(timeIntervalSince1970: 79)
        #expect(plan(target).matches(card, at: now))
        #expect(!plan(target).matches(card, at: Date(timeIntervalSince1970: 80)))
        #expect(!plan(.init(id: "session-B", label: "Claude", ready: true)).matches(card, at: now))
        #expect(!plan(target, revision: "v2").matches(card, at: now))
        #expect(!plan(nil, action: "release").matches(card, at: now))
    }

    @Test func recheckLeadAndTaskBeforeRetiringOccurrences() throws {
        let task = SprintTask(project: "/work", title: "검토", status: "진행 중")
        let now = Date()
        let live = SprintBlock(taskID: task.id, start: now, end: now.addingTimeInterval(600),
                               reminder: now, status: "진행 중")
        let later = SprintBlock(taskID: task.id, start: now.addingTimeInterval(1200),
                                end: now.addingTimeInterval(1500), reminder: now)
        let link = SprintWorkspaceLink(taskID: task.id, project: task.project, kind: "run",
                                       key: "approved", revision: "approved", label: "OMP")
        var data = SprintData(tasks: [task], blocks: [live,later])
        try data.linkWorkspace(link)
        let report = run(status: "success")
        for status in ["refused", "failed", "unverified", "reported", "running"] {
            let rejected = run(status: status)
            let invalid = RunCompletionReview(run: rejected, task: task, link: link, blocks: data.blocks)
            #expect(throws: SprintIssue.self) { try invalid.approve(current: rejected, in: &data) }
        }
        let child = ManagedRun.Agent(assignment:"child",role:"scout",model:"local",status:"refused",
                                     stage:"closed_refused",started:1,updated:2,steps:[],switches:[])
        let partial = ManagedRun(id:report.id,terminal:report.terminal,active:false,focusable:false,agents:report.agents + [child])
        #expect(!partial.proposal)
        let review = RunCompletionReview(run: report, task: task, link: link, blocks: data.blocks)
        #expect(throws: SprintIssue.self) { try review.approve(current: nil, in: &data) }
        #expect(throws: SprintIssue.self) { try review.approve(current: run(status: "disconnected"), in: &data) }
        #expect(!run(status: "disconnected").proposal)
        var edited = data
        edited.tasks[0].criteria = "추가 확인"
        #expect(throws: SprintIssue.self) { try review.approve(current: report, in: &edited) }
        var detached = data
        detached.unlinkWorkspace(link.id)
        #expect(throws: SprintIssue.self) { try review.approve(current: report, in: &detached) }
        #expect(data.tasks[0].status == "진행 중")
        #expect(data.blocks == [live,later])
        try review.approve(current: report, in: &data)
        #expect(data.tasks[0].status == "완료")
        #expect(data.blocks.map(\.status) == ["완료", "취소"])
    }
}
