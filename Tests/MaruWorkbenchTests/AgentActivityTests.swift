import Foundation
import Testing
@testable import MaruWorkbench

struct AgentActivityTests {
    private func row(_ id: String, parent: String = "", run: String = "root", state: String = "done",
                     active: Bool = false, conflict: Bool = false) -> AgentActivity.Row {
        .init(id: id, parent: parent, run: run, role: parent.isEmpty ? "lead" : "worker", kind: "omp",
              model: "", state: state, stage: "", title: "", file: "", started: 10, updated: 70,
              active: active, conflict: conflict, focusable: false, input: nil, output: nil, cost: nil,
              usageScope: nil, terminal: nil, steps: [])
    }

    private func claudeRow(_ fields: String) throws -> AgentActivity.Row {
        let json = """
        {"id":"child","parent":"root","run":"root","role":"scout","kind":"claude","model":"",
         "file":"","started":10,"updated":70,"conflict":false,"focusable":false,"steps":[],\(fields)}
        """
        return try JSONDecoder().decode(AgentActivity.Row.self, from: Data(json.utf8))
    }

    @Test func failedTurnStillAwaitsInputAndKeepsItsOriginalChildNumber() throws {
        for stage in ["위임 거절", "승인 거부", "위임 실패", "작업 실패", "오류"] {
            let child = try claudeRow("""
                "state":"waiting","stage":"\(stage)","active":true,"title":"조사 1 · Price"
                """)
            #expect(child.name(number: 3) == "조사 1 · Price")
            #expect(child.status.0.contains("실패") && child.status.0.contains("대기"))
            let outline = AgentActivityOutline([row("root"), child])
            #expect(outline.waiting == 1 && outline.failed == 0)
        }
        #expect(!row("ready", state: "waiting", active: true).status.0.contains("실패"))
        #expect(row("closed").status.0 == "종료")
    }

    @Test func usageSeparatesRequestContextAndSessionAndPreservesUnknownValues() throws {
        func usage(_ fields: String) throws -> String {
            try claudeRow("""
                "state":"done","stage":"종료","active":false,"title":"조사 1",\(fields)
                """).usage
        }
        let context = try usage(#""usageScope":"context","output":0,"cost":0.0000001"#)
        #expect(context.contains("최근 컨텍스트") && context.contains("세션 추정 비용(하위 포함)"))
        #expect(context.contains("입력 미상") && context.contains("출력 0 토큰") && context.contains("미만"))
        let request = try usage(#""usageScope":"request","input":3"#)
        #expect(request.contains("최근 모델 요청") && request.contains("추정 비용 미상"))
        let session = try usage(#""usageScope":"session","cost":0"#)
        #expect(session.contains("세션 합계(하위 포함)") && !session.contains("추정 비용 미상"))
        let agent = try usage(#""input":0,"output":0"#)
        #expect(agent.contains("에이전트 합계") && agent.contains("입력 0 토큰"))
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

    @Test func liveUnknownPanesCountSeparatelyFromWorkAndHistory() {
        let board = AgentActivityOutline([
            row("one", run: "one", state: "unknown", active: true),
            row("two", run: "two", state: "unknown", active: true),
            row("old", run: "old", state: "unknown")
        ])
        #expect(board.live.map(\.id) == ["one", "two"])
        #expect(board.history.map(\.id) == ["old"])
        #expect(board.active == 2 && board.unknown == 2)
        #expect(board.running == 0 && board.waiting == 0 && board.blocked == 0)
    }

    private func workspace(_ agents: [SpaceList.Agent], label: String = "검토", managed: Bool = true) -> SpaceList.Space {
        .init(id: "space-id", session: "개발", workspace: "ws_42", label: label, project: "project-id",
              reason: "경로", manual: "", ticket: "space-ticket", paths: ["/private/project"], registered: [],
              managed: managed, agents: agents)
    }

    @Test func observedAgentsKeepReportedStatesWithoutGainingFocus() throws {
        let unknown = SpaceList.Agent(id: "term_1", name: "term_1", kind: "omp", state: "unknown", model: nil, ticket: "")
        let blocked = SpaceList.Agent(id: "term_2", name: "검토", kind: "codex", state: "blocked", model: nil, ticket: nil)
        let space = workspace([unknown, blocked])
        #expect(unknown.workspaceStatus.contains("Herdr") && unknown.workspaceStatus.contains("정보 없음"))
        #expect(blocked.workspaceStatus == "확인 필요")
        #expect(unknown.focusTicket(in: space) == nil && blocked.focusTicket(in: space) == nil)
        let guide = try #require(space.observationGuide)
        #expect(guide.contains("Herdr에서 직접") && guide.contains("전용 세션") && guide.contains("프로세스"))
        #expect(space.observationTitle == "세션 개발 · 공간 검토")
        for label in ["ws_42", "/private/project"] {
            #expect(workspace([unknown], label: label).observationTitle == "세션 개발")
        }
    }

    @Test func unknownStatusDoesNotPreventVerifiedFocusButStaleSpaceDoes() {
        let managed = SpaceList.Agent(id: "term_1", name: "maru-internal", kind: "omp", state: "unknown",
                                      model: nil, ticket: "verified")
        var space = workspace([managed])
        #expect(managed.workspaceStatus.contains("정보 없음"))
        #expect(managed.focusTicket(in: space) == "verified")
        #expect(space.observationGuide == nil)
        space.stale = Date(timeIntervalSince1970: 10)
        #expect(managed.focusTicket(in: space) == nil)
        #expect(managed.focusTicket(in: workspace([managed], managed: false)) == nil)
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
