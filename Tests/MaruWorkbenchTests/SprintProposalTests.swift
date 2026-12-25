import Foundation
import Testing
@testable import MaruWorkbench

struct SprintProposalTests {
    @Test func quickNoteEvidenceUsesTheFirstVisibleLineWithoutExposingRestrictedText() {
        var note = SprintNote(project: "", revisions: [SprintRevision(title: "", body: "QA61 빠른 메모\n두 번째 줄")])
        let preview = SprintProposalPreview(data: SprintData(notes: [note]), ids: [note.id], search: "두 번째", target: nil, omitted: [])
        #expect(preview.items.map { preview.labels[$0.noteID] } == ["QA61 빠른 메모"])
        let long = String(repeating: "한", count: 65)
        note.revisions.append(SprintRevision(title: "  ", body: " \n  \(long)\n다음 줄"))
        #expect(note.proposalLabel == String(long.prefix(60)))
        note.revisions.append(SprintRevision(title: "", body: "\(long) 비밀번호\n공개 문장"))
        #expect(note.proposalLabel == note.kind)
        note.revisions.append(SprintRevision(title: "직접 작성한 제목", body: "다른 본문"))
        #expect(note.proposalLabel == "직접 작성한 제목")
        note.accessible = false
        #expect(note.proposalLabel == "원본 확인 불가")
    }

    private let target = SprintModelTarget(id: "local", label: "모델", location: "이 Mac", approval: "local")
    private let plan = SprintNote(project: "", kind: "계획서", revisions: [SprintRevision(title: "계획", body: "첫 줄\r\n응답 확인\n마지막 줄")])
    private let memo = SprintNote(project: "", revisions: [SprintRevision(title: "메모", body: "지연 재현\n개인정보 · 비밀번호 입력\n알림 검토")])

    private func context(_ data: SprintData, task: SprintTask? = nil) -> SprintProposalContext {
        let preview = SprintProposalPreview(data: data, ids: Set(data.notes.map(\.id)), search: "", target: target, omitted: [])
        return SprintProposalContext(project: "", purpose: "작업으로 분해", target: target, excerpts: preview.items, task: task, sprintID: nil)
    }

    private let response = """
    {"changes":[
    {"id":1,"kind":"plan","target":2,"before":"응답 확인","after":"응답 속도 확인","criteria":"","citations":[4],"reason":"기록","effect":"개선","risk":"시간","question":"범위","dependencies":[]},
    {"id":2,"kind":"create","target":0,"before":"","after":"지연 분석","criteria":"재현 기록","citations":[2,4],"reason":"지연","effect":"복구","risk":"시간","question":"검증","dependencies":[1]},
    {"id":3,"kind":"create","target":0,"before":"","after":"가설 검증","criteria":"결과 보고","citations":[],"reason":"가설","effect":"개선","risk":"오류","question":"가능성","dependencies":[]}]}
    """

    @Test func sensitiveLinesInboxAndMixedProjectsStayPrivate() throws {
        let data = SprintData(notes: [memo])
        let draft = context(data)
        let prompt = try draft.prompt
        #expect(!prompt.contains("비밀번호"))
        #expect(!prompt.contains(memo.id.uuidString))
        #expect(prompt.contains("알림 검토"))
        let remote = SprintModelTarget(id: "remote", label: "서버", location: "원격 추론 서버", approval: "remote")
        let inbox = SprintProposalPreview(data: data, ids: [memo.id], search: "", target: remote, omitted: [])
        #expect(inbox.items.isEmpty)
        var other = plan
        other.project = "다른 프로젝트"
        #expect(context(SprintData(notes: [memo, other])).excerpts.isEmpty)
    }

    @Test func onlyOneCompleteFinalAnswerCanBecomeADraft() throws {
        let input = context(SprintData(notes: [plan, memo]))
        let expected = try SprintProposal.decode(response, context: input).changes
        let fenced = "```json\n\(response)\n```"
        let reasoning = "<think>예시: {\"changes\":[]}</think>"
        for output in [fenced, "```JSON\r\n\(response)\r\n```", "```\n\(response)\n```",
                       "\(reasoning)\n\(fenced)", "\(reasoning)\(response)"] {
            let draft = try SprintProposal.decode(output, context: input)
            #expect(draft.changes == expected)
        }
        for output in ["<think>\(response)</think>", "<think>\(fenced)", "\(response)</think>",
                       "\(reasoning)\(reasoning)\(response)", "설명\n\(fenced)", "\(fenced)\n끝",
                       "\(fenced)\n\(fenced)", "\(response)\(response)", "```js\n\(response)\n```",
                       "```json\n\(response)", fenced.replacingOccurrences(of: "[2,4]", with: "[90]"),
                       "<think>\(String(repeating: "한", count: 22000))</think>\(response)"] {
            #expect(throws: SprintIssue.self) { try SprintProposal.decode(output, context: input) }
        }
    }

    @Test func invalidModelOutputCannotBecomeDraft() throws {
        let input = context(SprintData(notes: [plan, memo]))
        let bad = [response.replacingOccurrences(of: "[2,4]", with: "[2,90]"),
                   response.replacingOccurrences(of: "응답 확인", with: "응답"),
                   response.replacingOccurrences(of: "[1]", with: "[2]"),
                   response.replacingOccurrences(of: "create", with: "schedule"),
                   response.replacingOccurrences(of: "\"id\":1", with: "\"id\":1,\"execute\":true"),
                   String(response.dropLast()), String(repeating: " ", count: 65537) + response]
        for output in bad {
            #expect(throws: SprintIssue.self) { try SprintProposal.decode(output, context: input) }
        }
    }

    @Test func partialApplyIsAtomicIdempotentAndPreservesStartedTask() throws {
        var data = SprintData(notes: [plan, memo])
        var draft = try SprintProposal.decode(response, context: context(data))
        draft.changes[2].status = .hold
        data.proposals.append(draft)
        let old = data
        let request = UUID()
        #expect(throws: SprintIssue.self) { try draft.apply([2], request: request, to: &data) }
        #expect(throws: SprintIssue.self) { try draft.apply([1, 2, 3], request: request, to: &data) }
        #expect(data == old)
        try draft.apply([1, 2], request: request, to: &data)
        try draft.apply([1, 2], request: request, to: &data)
        #expect(data.notes[0].latest.body == "첫 줄\r\n응답 속도 확인\n마지막 줄")
        #expect(data.tasks.map(\.title) == ["지연 분석"])
        #expect(data.tasks.first?.sourceIDs == [plan.id, memo.id])
        #expect(data.proposals[0].pending)
        data.tasks[0].status = "진행 중"
        let applied = data.proposals[0]
        try applied.undo(request, unlink: true, in: &data)
        #expect(data.tasks.first?.status == "진행 중")
        #expect(data.tasks.first?.sourceIDs == [])
        #expect(data.notes[0].latest.body == plan.latest.body)
        #expect(data.notes[0].latest.id != plan.latest.id)
        #expect(data.notes[0].revisions[1].body.contains("속도"))
    }

    @Test func dependentTaskRequiresExplicitComparisonAfterFirstApproval() throws {
        var data = SprintData(notes: [plan, memo])
        let initial = try SprintProposal.decode(response, context: context(data))
        data.proposals = [initial]
        try initial.apply([1], request: UUID(), to: &data)
        var remaining = data.proposals[0]
        #expect(throws: SprintIssue.self) { try remaining.apply([2], request: UUID(), to: &data) }
        remaining.review = try remaining.comparingCurrent(data)
        data.proposals[0] = remaining
        try remaining.apply([2], request: UUID(), to: &data)
        #expect(data.tasks.first?.title == "지연 분석")
        #expect(data.proposals[0].history.last?.review?.revisions[plan.id] == data.notes[0].latest.id)
    }

    @Test func staleCitationAccessAndChangedApprovalStopAllWrites() throws {
        var data = SprintData(notes: [plan, memo])
        let draft = try SprintProposal.decode(response, context: context(data))
        data.proposals = [draft]
        for index in 0..<4 {
            var changed = data
            switch index {
            case 0: changed.notes[1].accessible = false
            case 1: changed.notes[1].revisions.append(SprintRevision(title: "수정", body: "지연 재현"))
            case 2: changed.notes[0].revisions[0].body = "변조"
            default: changed.proposals[0].changes[1].patch.after = "다른 작업"
            }
            let before = changed
            #expect(throws: SprintIssue.self) { try draft.apply([1, 2], request: UUID(), to: &changed) }
            #expect(changed == before)
        }
    }

    @Test func criteriaAndLinkShareOneExistingTaskAndUndoPreservesProgress() throws {
        let task = SprintTask(project: "", title: "응답", criteria: "처리")
        var data = SprintData(tasks: [task], notes: [memo])
        let answer = """
        {"changes":[
        {"id":1,"kind":"criteria","target":-1,"before":"처리","after":"지연 확인","criteria":"","citations":[1],"reason":"기록","effect":"개선","risk":"시간","question":"범위","dependencies":[]},
        {"id":2,"kind":"link","target":-1,"before":"응답","after":"응답","criteria":"","citations":[1],"reason":"지연","effect":"복구","risk":"시간","question":"검증","dependencies":[1]}]}
        """
        let draft = try SprintProposal.decode(answer, context: context(data, task: task))
        data.proposals = [draft]
        let id = UUID()
        try draft.apply([1, 2], request: id, to: &data)
        #expect(data.tasks.map(\.id) == [task.id])
        #expect(data.tasks.first?.criteria == "지연 확인")
        #expect(data.tasks.first?.sourceIDs == [memo.id])
        data.tasks[0].status = "진행 중"
        let approved = data.proposals[0]
        try approved.undo(id, unlink: false, in: &data)
        #expect(data.tasks.first?.criteria == "처리")
        #expect(data.tasks.first?.status == "진행 중")
        #expect(data.tasks.first?.sourceIDs == [memo.id])
    }

    @Test func changedConnectionPolicyInvalidatesEvenLocalApproval() throws {
        var note = memo
        var connection = SprintConnection(host: "example.invalid", account: "a", workspace: "team", project: "")
        connection.allowModel = true
        note.externalID = connection.externalID("object")
        var data = SprintData(notes: [plan, note], connections: [connection])
        let draft = try SprintProposal.decode(response, context: context(data))
        data.proposals = [draft]
        data.connections[0].allowModel = false
        #expect(throws: SprintIssue.self) { try draft.apply([1, 2], request: UUID(), to: &data) }
        #expect(data.tasks.isEmpty)
        #expect(data.notes.first == plan)
    }
}
