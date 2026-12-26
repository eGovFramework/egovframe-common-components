import Foundation
import Testing
@testable import MaruWorkbench

struct AgencyDocumentTests {
    @Test func conflictingEditSurvivesRegenerationAndRemoval() throws {
        var draft = AgencyDraft()
        func evidence(_ name: String) -> AgencyEvidence {
            AgencyEvidence(base: "v1", target: "v2", rows: [
                .init(path: "README.md", kind: "사용자 매뉴얼", action: "변경", sections: [name]),
                .init(path: "deploy.md", kind: "운용지침", action: "변경", sections: ["설치"])
            ])
        }
        draft.refresh(evidence("시작"))
        #expect(!draft.body.contains("설치"))
        let index = try #require(draft.sections.firstIndex { $0.id == "README.md" })
        draft.sections[index].text = "사용자가 수정한 안내"
        draft.sections[index].reviewed = true
        draft.refresh(evidence("시작"))
        #expect(draft.sections[index].reviewed)
        draft.refresh(evidence("빠른 시작"))
        #expect(!draft.sections[index].reviewed)
        #expect(draft.sections[index].proposal?.contains("빠른 시작") == true)
        #expect(draft.body == "사용자가 수정한 안내")
        draft.sections[index].resolve(useProposal: false)
        draft.refresh(AgencyEvidence(base: "v2", target: "v3", rows: []))
        #expect(draft.sections[index].proposal == "")
        #expect(draft.body == "사용자가 수정한 안내")
    }

    @Test func releaseIsSeparateFromReceiptAndResubmission() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AgencyStore(project: root, root: root)
        var draft = AgencyDraft(recipient: "기관 A", title: "공개 안내", version: "v2", reviewer: "검토자", comment: "비공개 의견")
        draft.sections[0].text = "처음 사용하기"
        draft.sections[0].reviewed = true
        let evidence = try store.keep(Data("approved".utf8), name: "결과.txt")
        draft.attachments = [evidence]
        draft.attachmentVersion = "v1"
        #expect(throws: AgencyError.self) { try draft.validate() }
        draft.attachmentVersion = "v2"
        var release = try await store.preview(draft)
        let folder = try store.export(release, into: root, review: false)
        let text = try String(contentsOf: folder.appending(path: "사용자 매뉴얼.md"), encoding: .utf8)
        #expect(text.contains("시험: 미실행"))
        #expect(!text.contains("비공개 의견"))
        #expect(Set(try FileManager.default.contentsOfDirectory(atPath: folder.path)) == ["사용자 매뉴얼.md", "결과.txt"])
        #expect(release.stage == .frozen)
        #expect(throws: AgencyError.self) { try release.record(.received, note: "번호") }
        try release.record(.sent, note: "공식 채널 확인")
        #expect(throws: AgencyError.self) { try release.record(.sent, note: "중복") }
        try release.record(.received, note: "접수 1")
        try release.record(.rejected, note: "서식 수정", deadline: Date())
        var next = release.revision()
        next.title = "수정본"
        #expect(release.draft.title == "공개 안내")
        #expect(next.previous == release.id)
        #expect(next.reason == "서식 수정")
        #expect(release.history.map(\.stage) == [.sent, .received, .rejected])
    }

    @Test func corruptedBlobsAndConcurrentSaveBlockPublication() throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AgencyStore(project: root, root: root)
        var archive = try store.load(), stale = archive
        archive.drafts.append(AgencyDraft(recipient: "기관 B"))
        try store.save(&archive)
        #expect(throws: AgencyError.self) { try store.save(&stale) }
        #expect(try store.load() == archive)
        let file = try store.keep(Data("v1".utf8), name: "검수표.txt")
        let url = store.directory.appending(path: file.hash)
        try FileManager.default.removeItem(at: url)
        try Data("v2".utf8).write(to: url)
        #expect(throws: AgencyError.self) { try store.bytes(file) }
        #expect(throws: AgencyError.self) { try store.keep(Data([1]), name: "../경로.txt") }
        #expect(throws: AgencyError.self) { try AgencyDraft().checkFiles([file, file]) }
    }
}
