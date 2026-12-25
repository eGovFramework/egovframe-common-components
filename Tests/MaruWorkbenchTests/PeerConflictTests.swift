import Foundation
import Testing
@testable import MaruWorkbench

struct PeerConflictTests {
    private let model = SprintModelTarget(id: "maru-local/reviewer", label: "검토", location: "이 Mac", approval: "model-binding")

    private func conflict() -> PeerConflict {
        let task = PeerRecord(id: UUID(), kind: .task, scope: UUID(), fields: [
            "title": "출시 준비", "criteria": "설치 확인", "next": "서명", "status": "대기", "project": UUID().uuidString
        ])
        var received = task
        received.fields["title"] = "출시 전 설치 확인"
        return PeerConflict(peer: "private-peer", base: nil, local: task, remote: received, reason: "private-reason")
    }

    @Test func reviewOnlySendsSelectedScopeWithoutIdentifiers() throws {
        let item = conflict()
        let task = try #require(item.local)
        let block = PeerRecord(id: UUID(), kind: .block, scope: task.scope, fields: [
            "taskID": task.id.uuidString, "start": "1735689600.0", "end": "1735693200.0", "zone": "Asia/Seoul", "status": "예약"
        ])
        var other = task
        other.id = UUID(); other.scope = UUID(); other.fields["title"] = "다른 범위 작업"
        var unsafe = task
        unsafe.id = UUID(); unsafe.fields["next"] = "person@example.org"
        let note = PeerRecord(id: UUID(), kind: .note, scope: task.scope, fields: ["body": "다른 문서 본문"])
        let review = try PeerConflictReview(conflict: item, field: "title", related: [other, note, block, unsafe], target: model)
        #expect(review.included == 1)
        #expect(review.omitted == 1)
        #expect(review.prompt.contains("출시 전 설치 확인"))
        #expect(review.prompt.contains("2025-01-01T00:00:00Z"))
        #expect(review.prompt.components(separatedBy: "\"task\":\"작업 1\"").count == 4)
        let project = try #require(task.fields["project"])
        for hidden in [item.peer, item.reason, project, task.id.uuidString, task.scope.uuidString, block.id.uuidString,
                       "다른 범위 작업", "person@example.org", "다른 문서 본문", model.approval] {
            #expect(!review.prompt.contains(hidden))
        }
    }

    @Test func refusesSensitiveOrOversizeSnapshotsAndNonLocalTargets() {
        var item = conflict()
        for text in ["person@example.org", "-----BEGIN PRIVATE KEY", "/Users/" + "demo/secret", "https://example.org",
                     "접두어\u{202E}숨김", String(repeating: "안", count: 8300)] {
            item.base = item.local
            item.base?.fields["title"] = text
            #expect(throws: SprintIssue.self) { try PeerConflictReview(conflict: item, field: nil, related: [], target: model) }
        }
        item = conflict()
        let remote = SprintModelTarget(id: model.id, label: model.label, location: "원격 추론 서버", approval: model.approval)
        #expect(throws: SprintIssue.self) { try PeerConflictReview(conflict: item, field: nil, related: [], target: remote) }
        #expect(throws: SprintIssue.self) { try PeerConflictReview(conflict: item, field: "project", related: [], target: model) }
        item.remote?.kind = .device
        #expect(throws: SprintIssue.self) { try PeerConflictReview(conflict: item, field: nil, related: [], target: model) }
    }

    @Test func onlyOneValidatedNonExecutableSuggestion() throws {
        let review = try PeerConflictReview(conflict: conflict(), field: "title", related: [], target: model)
        let patch = #"{"id":1,"kind":"create","target":0,"before":"","after":"설치 후 출시","criteria":"설치 확인","citations":[],"reason":"순서","effect":"검증","risk":"지연","question":"언제?","dependencies":[]}"#
        let answer = "{\"changes\":[\(patch)]}"
        let accepted = try review.suggestion(answer)
        #expect(accepted.after == "설치 후 출시")
        let second = patch.replacingOccurrences(of: "\"id\":1", with: "\"id\":2")
        for invalid in ["{\"changes\":[\(patch),\(second)]}", answer.replacingOccurrences(of: "create", with: "plan"),
                        answer.replacingOccurrences(of: "검증", with: "person@example.org"), "본문 " + answer] {
            #expect(throws: SprintIssue.self) { try review.suggestion(invalid) }
        }
    }
}
