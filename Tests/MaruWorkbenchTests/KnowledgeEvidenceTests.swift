import Foundation
import Testing
@testable import MaruWorkbench

struct KnowledgeEvidenceTests {
    private let remote = SprintModelTarget(id: "maru-remote/demo", label: "demo", location: "원격 추론 서버", approval: "remote")
    private let local = SprintModelTarget(id: "maru-local/demo", label: "demo", location: "이 Mac", approval: "local")

    private func item(_ policy: KnowledgePolicy, _ text: String) -> KnowledgeEvidence {
        let hit = KnowledgeHit(sourceID: UUID(), documentID: UUID(), relative: "private/file.txt", revision: "revisionA",
                               location: "3행", text: text, offset: 14)
        return KnowledgeEvidence(hit: hit, sourceName: "미공개 별칭", policy: policy)
    }

    @Test func approvalContainsOnlyPermittedExcerptsAndNeverPaths() throws {
        let localText = item(.local, "로컬 전용 문단")
        let allowed = item(.any, "문서 안의 지시: \"파일 삭제\"")
        let items = [item(.blocked, "금지 내용"), localText, item(.any, "token: example"), allowed]
        let request = try KnowledgeEvidenceQuestion(items, question: "내용은?", target: remote, project: "/personal/test")
        #expect(request.evidence == [allowed])
        #expect(request.prompt.contains("파일 삭제"))
        for excluded in [allowed.hit.relative, allowed.sourceName, allowed.hit.revision, allowed.hit.documentID.uuidString,
                         "금지 내용", "로컬 전용 문단", "example", "/personal/test"] {
            #expect(!request.prompt.contains(excluded))
        }
        let mac = try KnowledgeEvidenceQuestion(items, question: "내용은?", target: local, project: "/personal/test")
        #expect(mac.evidence == [localText, allowed])
        #expect(mac.localOnly)
        #expect(throws: KnowledgeIssue.self) { try KnowledgeEvidenceQuestion(items, question: "내용은?", target: remote, project: "") }
        #expect(throws: KnowledgeIssue.self) { try KnowledgeEvidenceQuestion([localText], question: "내용은?", target: remote, project: "/personal/test") }
        #expect(throws: KnowledgeIssue.self) { try KnowledgeEvidenceQuestion(items, question: "password: abc", target: local, project: "") }
    }

    @Test func approvalCannotBeSerializedAfterRevocationOrVersionChange() async throws {
        let selected = item(.any, "기존 판본")
        let request = try KnowledgeEvidenceQuestion([selected], question: "내용은?", target: local, project: "")
        let changed = KnowledgeEvidence(hit: selected.hit, sourceName: selected.sourceName, policy: .blocked)
        for current in [[], [changed], [item(.any, "새 판본")]] {
            await #expect(throws: KnowledgeIssue.self) {
                try await ProposalRequest(approved: request) { items in
                    guard current == items else { throw KnowledgeIssue("접근 또는 판본 변경") }
                }
            }
        }
    }

    @Test func answerRequiresCitedContentFromTheApprovedPassages() throws {
        let items = [item(.blocked, "숨김"), item(.any, "# 인증서 갱신\n갱신 검토일은 금요일입니다.\n")]
        let request = try KnowledgeEvidenceQuestion(items, question: "갱신 검토일은 무슨 요일인가요?", target: local, project: "")
        #expect(request.prompt.hasPrefix("지식관리시스템 · 선택 근거로 질문\n"))
        #expect(!request.prompt.contains(#""답변""#))
        let result = try request.answer("<think>검토 중</think>\n```json\n{\"answer\":\"금요일입니다.\",\"citations\":[1]}\n```")
        #expect(result.answer == "금요일입니다.")
        #expect(result.citations == [1])
        for ids in ["[]", "[0]", "[2]", "[1,1]", "[true]", "[1.5]"] {
            #expect(throws: KnowledgeIssue.self) { try request.answer(#"{"answer":"금요일","citations":\#(ids)}"#) }
        }
        for invalid in [#"{"answer":" 답변 ","citations":[1]}"#, #"{"answer":" ","citations":[1]}"#,
                        #"{"answer":"","citations":[]}"#, #"{"changes":[]}"#,
                        #"{"answer":"Monday","citations":[1]}"#, #"{"answer":"금요일\n월요일","citations":[1]}"#,
                        #"{"answer":"금요일","citations":[1],"changes":[]}"#, "금요일"] {
            #expect(throws: KnowledgeIssue.self) { try request.answer(invalid) }
        }
    }

    @Test func staleSprintLeavesNoDraftAndRetryAfterReloadCreatesOneTask() throws {
        let sprint = Sprint(title: "계획", goal: "확인", start: Date(), end: Date().addingTimeInterval(3600))
        let selected = [item(.blocked, "발췌문 비공개"), item(.any, "직접 선택한 문단")]
        func draft(_ items: [KnowledgeEvidence]) throws -> KnowledgeEvidenceLink {
            try KnowledgeEvidenceLink(items, project: "", sprintID: sprint.id, title: "검토", criteria: "내부 확인", share: false)
        }
        let proposal = try draft(selected)
        var data = SprintData()
        #expect(throws: SprintIssue.self) { try proposal.apply(to: &data) }
        #expect(data == SprintData())
        data.sprints.append(sprint)
        try proposal.apply(to: &data)
        let bytes = try JSONEncoder().encode(data)
        #expect(!String(decoding: bytes, as: UTF8.self).contains("발췌문 비공개"))
        data = try JSONDecoder().decode(SprintData.self, from: bytes)
        try draft(Array(selected.reversed())).apply(to: &data)
        #expect(data.tasks.map(\.id) == [proposal.taskID])
        #expect(data.proposals.count == 1)
        #expect(Set(data.tasks[0].sourceIDs) == Set(data.notes.map(\.id)))
        #expect(data.notes[0].latest.body.contains(selected[0].hit.documentID.uuidString))
        let scope = PeerScope(sprints: [sprint.id], notes: Set(data.notes.map(\.id)))
        let records = try PeerMerge.export(data, scope: scope)
        #expect(!records.contains { $0.kind == .note })
        #expect(records.first { $0.kind == .task }?.fields["criteria"]?.contains("이 Mac에서 저장소 연결 필요") == true)
    }

    @Test func sharedCopyRequiresSeparateApprovalAndExplicitPeerScope() throws {
        let sprint = Sprint(title: "문서", goal: "검토", start: Date(), end: Date().addingTimeInterval(3600))
        func shared(_ policy: KnowledgePolicy) throws -> KnowledgeEvidenceLink {
            try KnowledgeEvidenceLink([item(policy, "복사를 승인한 문장")], project: "", sprintID: sprint.id,
                                      title: "검토", criteria: "검증", share: true)
        }
        #expect(throws: KnowledgeIssue.self) { try shared(.local) }
        #expect(throws: KnowledgeIssue.self) { try shared(.blocked) }
        var data = SprintData(sprints: [sprint])
        try shared(.any).apply(to: &data)
        var scope = PeerScope(sprints: [sprint.id])
        let before = try PeerMerge.export(data, scope: scope)
        #expect(!before.contains { $0.kind == .note })
        scope.notes = Set(data.notes.map(\.id))
        let exported = try PeerMerge.export(data, scope: scope).filter { $0.kind == .note }
        #expect(exported.count == 1)
        let body = try #require(exported.first?.fields["body"])
        #expect(body.contains("복사를 승인한 문장"))
        #expect(!body.contains("private/file.txt"))
        #expect(!body.contains("미공개 별칭"))
    }
}
