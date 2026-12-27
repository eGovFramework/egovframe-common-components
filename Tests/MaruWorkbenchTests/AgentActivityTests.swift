import Foundation
import Testing
@testable import MaruWorkbench

struct AgentActivityTests {
    private func row(_ id: String, parent: String = "", run: String = "root", state: String = "done",
                     active: Bool = false, conflict: Bool = false) -> AgentActivity.Row {
        .init(id: id, parent: parent, run: run, role: parent.isEmpty ? "lead" : "worker", kind: "omp",
              model: "", state: state, stage: "", title: "", file: "", started: 10, updated: 70,
              active: active, conflict: conflict, focusable: false, input: nil, output: nil, cost: nil,
              terminal: nil, steps: [])
    }

    @Test func finishedParentsDoNotHideActiveGrandchildrenOrFailures() throws {
        let board = AgentActivityOutline([
            row("root"), row("parent", parent: "root"), row("sibling", parent: "root"),
            row("failed", parent: "root", state: "failed"),
            row("leaf", parent: "parent", state: "blocked", active: true),
            row("old", run: "old", state: "interrupted")
        ])
        let current = try #require(board.live.first)
        #expect(current.members.filter { !$0.completedLeaf }.map(\.id) == ["parent", "leaf", "failed"])
        #expect(current.members.map(\.depth) == [1, 2, 1, 1])
        #expect(current.liveChildren == 1 && current.completedLeaves == 1)
        #expect(board.active == 1 && board.blocked == 1)
        #expect(board.failed == 1 && board.interrupted == 1)
        #expect(board.history.map(\.id) == ["old"])
    }

    @Test func finishingRemovesActiveCountAndFreezesElapsedTime() {
        let lead = row("root", state: "waiting", active: true)
        let running = row("edit", parent: "root", state: "running", active: true, conflict: true)
        let finished = row("edit", parent: "root")
        let before = AgentActivityOutline([lead, running])
        let after = AgentActivityOutline([lead, finished])
        #expect(before.active == 2 && before.conflicts == 1)
        #expect(after.active == 1 && after.waiting == 1 && after.conflicts == 0)
        let end = Date(timeIntervalSince1970: finished.updated)
        #expect(finished.elapsed(at: end.addingTimeInterval(90)) == running.elapsed(at: end))
        #expect(finished.elapsed(at: end) != running.elapsed(at: end.addingTimeInterval(90)))
    }
}
