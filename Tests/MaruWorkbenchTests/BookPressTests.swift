import Foundation
import PDFKit
import Testing
@testable import MaruWorkbench

struct BookPressTests {
    private func draft() -> BookDraft {
        var book = BookDraft.example
        book.printLicense = true; book.embedLicense = true
        book.editor = "편집자"; book.reviewer = "검토자"; book.summary = "물 이야기"; book.category = "자연"
        book.price = "무료"; book.territory = "KR"; book.publication = "2027-01-01"; book.preview = "1장"; book.changes = "초판"
        for i in book.chapters.indices { book.chapters[i].stage = "저자 승인" }
        return book
    }

    @Test func privateNotesAndRights() throws {
        var book = draft()
        #expect(try book.validated().chapters[0].sections[0].memo.isEmpty)
        book.summary = book.chapters[0].sections[0].memo
        #expect(throws: BookIssue.self) { try book.validated() }
        book.summary = "공개 소개"
        book.chapters[0].sections[0].allowed = false
        #expect(throws: BookIssue.self) { try book.validated() }
        book.font = "Missing-Book-Test-Font"
        #expect(throws: BookIssue.self) { try BookPrinter(book) }
    }

    @Test func manuscriptAndMetadataCannotExposeMultilineNotes() throws {
        var book = draft()
        for lineBreak in ["\r\n", "\r", "\n", "\u{85}", "\u{2028}", "\u{2029}"] {
            book.chapters[0].sections[0].memo = " 교정\(lineBreak)메모 "
            book.chapters[1].sections[0].body = "교정\n메모".decomposedStringWithCanonicalMapping
            #expect(throws: BookIssue.self) { try book.validated() }
            book.chapters[1].sections[0].body = "공개 본문"
            book.preview = "일부 교정\r\n메모 포함".decomposedStringWithCanonicalMapping
            #expect(throws: BookIssue.self) { try book.validated() }
            book.preview = "1장"
            book.refs[0].source = "교정\r메모"
            #expect(throws: BookIssue.self) { try book.validated() }
            book.refs[0].source = "공개 출처"
        }
        book.printID = "비공개：합성자료".decomposedStringWithCanonicalMapping
        #expect(throws: BookIssue.self) { try book.validated() }
        book.printID = "공개 식별자"
        book.summary = "공개\r\n소개".decomposedStringWithCanonicalMapping
        book.chapters[1].sections[0].body = "교정".decomposedStringWithCanonicalMapping + "\u{2028}공개\u{2029}본문"
        let clean = try book.validated()
        #expect(clean.summary.utf8.elementsEqual(book.summary.utf8))
        #expect(clean.chapters[1].sections[0].body.utf8.elementsEqual(book.chapters[1].sections[0].body.utf8))
        #expect(clean.chapters[0].sections[0].memo.isEmpty)
    }

    @Test func equivalentReferenceKeysInvalidateTheSameChapter() {
        var book = draft()
        book.chapters[0].sections[0].body = "[^근거]".decomposedStringWithCanonicalMapping
        book.invalidateChapters(referencing: ["근거"])
        #expect(book.chapters[0].stage == "검토 중")
        #expect(book.chapters[1].stage == "저자 승인")
    }

    @Test func approvedPackageRechecksPrivateMetadataBeforeWriting() throws {
        let root = try BookProof.directory(FileManager.default.temporaryDirectory, "BookTest")
        defer { try? FileManager.default.removeItem(at: root) }
        var book = draft()
        book.chapters[0].sections[0].memo = "교정\n메모"
        let files = ["interior.pdf", "cover.pdf"]
        let bytes = Data("교정본".utf8)
        for file in files { try bytes.write(to: root.appendingPathComponent(file)) }
        let hashes = Dictionary(uniqueKeysWithValues: files.map { ($0, BookProof.hash(bytes)) })
        var review = BookReview(channel: "인쇄소", privateCheck: true, contract: true, reviewed: true, merged: true, proofRead: true, colorChecked: true)
        review.stage = "승인"
        review.printEvidence = "실물 확인"
        func reject(_ draft: BookDraft) throws {
            let proof = BookProof(book: draft, folder: root, hashes: hashes, pages: 8, spine: 1.4, checked: false, warning: false, report: "")
            try review.validate(proof)
            #expect(throws: BookIssue.self) { try review.package(proof, at: root) }
            #expect(try FileManager.default.contentsOfDirectory(atPath: root.path).sorted() == files.sorted())
        }
        for separator in ["\r\n", "\u{2028}", "\u{2029}"] {
            book.territory = "교정".decomposedStringWithCanonicalMapping + separator + "메모"
            try reject(book)
        }
        book.territory = "KR"
        book.chapters[0].sections[0].allowed = false
        try reject(book)
        book.chapters[0].sections[0].allowed = true
        book.refs[0].allowed = false
        try reject(book)
    }

    @Test func changedReferenceOnlyInvalidatesApprovedChaptersUsingIt() {
        var book = draft()
        book.invalidateChapters(referencing: ["rain"])
        #expect(book.chapters[0].stage == "검토 중")
        #expect(book.chapters[1].stage == "저자 승인")
    }

    @Test func rejectionRequiresFreshReaderAndRightsReview() {
        var review = BookReview(channel: "Apple Books", privateCheck: true, contract: true, apple: true, reader: true)
        review.appleEvidence = "Apple Books 검토"
        review.record("반려")
        #expect(!review.apple && !review.reader && !review.privateCheck && !review.contract)
        #expect(review.appleEvidence.isEmpty)
        #expect(!review.next.contains("제출"))
    }

    @Test func koreanPrintBoxesAndSpine() throws {
        let root = try BookProof.directory(FileManager.default.temporaryDirectory, "BookTest")
        defer { try? FileManager.default.removeItem(at: root) }
        let book = draft(), inside = root.appendingPathComponent("pages.pdf"), cover = root.appendingPathComponent("cover.pdf")
        let printer = try BookPrinter(book)
        let pages = try printer.interior([BookBlock(kind: "chapter", text: "한글 교정쇄", key: ""), BookBlock(kind: "body", text: String(repeating: "파도와 물결 ", count: 350), key: "")], at: inside)
        let spine = try printer.cover(pages, at: cover)
        let doc = try #require(PDFDocument(url: inside))
        #expect(doc.pageCount == pages && pages.isMultiple(of: 2))
        #expect(doc.page(at: 2)?.string?.contains("한글 교정쇄") == true)
        let body = try #require(doc.string).filter { "파도와물결".contains($0) }
        #expect(body == String(repeating: "파도와물결", count: 350))
        let page = try #require(PDFDocument(url: cover)?.page(at: 0))
        let trim = page.bounds(for: .trimBox).width * 25.4 / 72
        #expect(abs(trim - Double(2 * book.width) - spine) < 0.01)
        #expect(abs(page.bounds(for: .bleedBox).width * 25.4 / 72 - trim - Double(2 * book.bleed)) < 0.01)
    }

    @Test func distributionNeedsCheckEvidenceAndFreshFiles() throws {
        let root = try BookProof.directory(FileManager.default.temporaryDirectory, "BookTest")
        defer { try? FileManager.default.removeItem(at: root) }
        let original = Data("교정본".utf8)
        let proof = BookProof(book: draft(), folder: root, hashes: ["book.epub": BookProof.hash(original)], pages: 8, spine: 1.4, checked: true, warning: true, report: "경고")
        var review = BookReview(channel: "Apple Books", privateCheck: true, contract: true, reviewed: true, merged: true, apple: true, reader: true, accessibility: true)
        #expect(throws: BookIssue.self) { try review.validate(proof) }
        review.warningReason = "경고 항목을 별도 확인함"
        review.appleEvidence = "Apple Books · 한글 확대 확인"
        #expect(throws: BookIssue.self) { try review.validate(proof) }
        review.readerEvidence = "독립 리더 · 목차와 각주 왕복 확인"
        #expect(throws: BookIssue.self) { try review.package(proof, at: root) }
        review.stage = "승인"
        try Data("교체된 파일".utf8).write(to: root.appendingPathComponent("book.epub"))
        #expect(throws: BookIssue.self) { try review.package(proof, at: root) }
        review.stage = "제출"; review.evidence = "접수증"
        #expect(throws: BookIssue.self) { try review.advancing(to: "배포", proof: proof) }
        review.stage = "심사"; review.evidence = ""
        #expect(throws: BookIssue.self) { try review.advancing(to: "배포", proof: proof) }
        review.evidence = "실제 서점 확인 2027-01-02"
        let published = try review.advancing(to: "배포", proof: proof)
        #expect(published.edition == proof.book.edition)
        #expect(published.evidence.contains(review.appleEvidence))
        #expect(published.evidence.contains(review.readerEvidence))
        let restored = try JSONDecoder().decode(BookEvent.self, from: JSONEncoder().encode(published))
        #expect(throws: BookIssue.self) { try restored.followUp("판매 중지", evidence: " ") }
        #expect(try restored.followUp("판매 중지", evidence: "서점 확인").digest == published.digest)
    }
}
