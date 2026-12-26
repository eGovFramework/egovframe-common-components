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

    @Test func independentParagraphChoicesSurviveReopeningAndIntentionalDeletion() throws {
        func evidence(_ version: String) -> AgencyEvidence {
            AgencyEvidence(base: "v1", target: version, rows: [
                .init(path: "README.md", kind: "사용자 매뉴얼", action: "변경", sections: ["시작", "종료"],
                      fingerprint: version, parts: [
                        .init(heading: "시작", fingerprint: version, procedures: ["\(version) 시작 화면 선택"], removed: false),
                        .init(heading: "종료", fingerprint: "same", procedures: ["종료 확인"], removed: false)
                      ])
            ], requestedBase: "v1", requestedTarget: version, scope: "")
        }
        var draft = AgencyDraft(recipient: "독자", title: "사용법", base: "v1", target: "v2", reviewer: "검토자")
        draft.refresh(evidence("v2"))
        let start = try #require(draft.sections.firstIndex { $0.text.contains("시작 화면") })
        let end = try #require(draft.sections.firstIndex { $0.text.contains("종료 확인") })
        draft.sections[start].text = "내가 쓴 시작 절차"
        draft.sections[start].reviewed = true
        draft.sections[end].text = ""
        draft.sections[end].reviewed = true
        draft.target = "v3"
        draft.refresh(evidence("v3"))
        draft = try JSONDecoder().decode(AgencyDraft.self, from: JSONEncoder().encode(draft))
        #expect(draft.sections[start].generated.contains("v2"))
        #expect(draft.sections[start].proposal?.contains("v3") == true)
        #expect(draft.body == "내가 쓴 시작 절차")
        #expect(draft.sections[end].reviewed)
        #expect(throws: AgencyError.self) { try draft.validate() }
        draft.sections[start].resolve(useProposal: false)
        draft.sections[start].reviewed = true
        draft.refresh(evidence("v3"))
        try draft.validate()
        #expect(draft.body == "내가 쓴 시작 절차")
        draft.target = "v4"
        draft.refresh(evidence("v4"))
        draft.sections[start].resolve(useProposal: true)
        #expect(draft.body.contains("v4 시작 화면"))
        #expect(!draft.body.contains("종료 확인"))
        #expect(!draft.sections[start].reviewed)
        draft.target = "v5"
        draft.refresh(evidence("v5"))
        #expect(draft.body.contains("v4 시작 화면"))
        #expect(draft.sections[start].proposal?.contains("v5") == true)
    }

    @Test func consecutiveRevisionsDoNotProposeRemovingUnchangedHeadings() throws {
        var draft = AgencyDraft()
        let path = "README.md"
        let legacy = AgencyEvidence.Change(path: path, kind: "사용자 매뉴얼", action: "변경", sections: ["시작"])
        draft.refresh(AgencyEvidence(base: "v0", target: "v1", rows: [legacy]))
        draft.sections[1].text = "사람이 쓴 절차"
        var row = legacy
        row.parts = [.init(heading: "시작", fingerprint: "one", procedures: ["로그인 확인"], removed: false)]
        draft.refresh(AgencyEvidence(base: "v0", target: "v2", rows: [row]))
        #expect(draft.body == "사람이 쓴 절차")
        #expect(draft.sections[1].proposal?.contains("로그인 확인") == true)
        draft.sections[1].resolve(useProposal: false)
        draft.sections[1].reviewed = true
        let next = AgencyEvidence(base: "v2", target: "v3", rows: [])
        draft.refresh(next)
        draft.refresh(next)
        #expect(draft.sections[1].reviewed)
        #expect(draft.sections[1].proposal == nil)
        row.parts = [.init(heading: "시작", fingerprint: "deleted", procedures: [], removed: true)]
        draft.refresh(AgencyEvidence(base: "v3", target: "v4", rows: [row]))
        #expect(draft.sections[1].proposal == "")
        #expect(draft.body == "사람이 쓴 절차")
    }

    @Test func confirmedMappingIsBoundToRecipientOriginalAndActualFields() throws {
        let original = AgencyFile(name: "공문.docx", hash: "first", size: 100)
        let keys = ["수신", "발신", "제목", "본문"]
        var form = AgencyForm(original: original, fields: keys, mapping: Dictionary(uniqueKeysWithValues: keys.map { ($0, $0) }),
                              source: "기관", rules: "지침", channel: "직접 제출",
                              slots: keys.map { .init(name: $0, location: "표", original: "빈칸") })
        var draft = AgencyDraft(kind: .letter, recipient: "기관 A", sender: "담당자", title: "제목", version: "1", form: form, reviewer: "검토자")
        draft.sections[0].text = "내용"
        draft.sections[0].reviewed = true
        #expect(throws: AgencyError.self) { try draft.validate() }
        form.confirmed = true
        draft.form = form
        try draft.validate()
        let archive = AgencyArchive(drafts: [draft])
        #expect(archive.reusableForm(for: "기관 A", matching: form)?.mapping == form.mapping)
        #expect(archive.reusableForm(for: "기관 B", matching: form) == nil)
        let revised = AgencyForm(original: .init(name: original.name, hash: "second", size: 100), fields: keys, slots: form.slots)
        #expect(archive.reusableForm(for: "기관 A", matching: revised) == nil)
        draft.form?.mapping["본문"] = "제목"
        #expect(draft.form?.confirmed == false)
        draft.form?.mapping["없는 영역"] = "본문"
        draft.form?.confirmed = true
        #expect(throws: AgencyError.self) { try draft.validate() }
    }

    @Test func editingAttachmentListKeepsHashesAndRequiresVersionRecheck() throws {
        let first = AgencyFile(name: "매뉴얼.pdf", hash: "manual", size: 50)
        let second = AgencyFile(name: "점검표.pdf", hash: "check", size: 40)
        var draft = AgencyDraft(recipient: "기관 A", version: "2", attachments: [first, second], attachmentVersion: "2")
        #expect(throws: AgencyError.self) { try draft.renameAttachment(first, to: "점검표.PDF") }
        #expect(throws: AgencyError.self) { try draft.renameAttachment(first, to: "매뉴얼.docx") }
        #expect(draft.attachments == [first, second])
        try draft.renameAttachment(first, to: "안내.pdf")
        #expect(draft.attachmentVersion.isEmpty)
        draft.attachmentVersion = "2"
        draft.moveAttachment(second, by: -1)
        #expect(draft.attachmentVersion.isEmpty)
        #expect(draft.fields["붙임"] == "1. 점검표.pdf 1부\n2. 안내.pdf 1부")
        #expect(draft.attachments.map(\.hash) == [second.hash, first.hash])
    }

    @Test func replacedReviewCopyBlocksFreezeEvenIfTheArchiveIsIntact() async throws {
        let root = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let store = AgencyStore(project: root, root: root)
        var draft = AgencyDraft(recipient: "독자", title: "시작", version: "1", reviewer: "검토자")
        draft.sections[0].text = "검토한 본문"
        draft.sections[0].reviewed = true
        let release = try await store.preview(draft)
        let folder = try store.export(release, into: root, review: true)
        try store.verifyReview(release, at: folder)
        let file = try #require(release.files.first)
        let url = folder.appendingPathComponent(file.name)
        try FileManager.default.removeItem(at: url)
        try Data(repeating: 65, count: file.size).write(to: url)
        #expect(throws: AgencyError.self) { try store.verifyReview(release, at: folder) }
        #expect(try String(decoding: store.bytes(file), as: UTF8.self).contains("검토한 본문"))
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
