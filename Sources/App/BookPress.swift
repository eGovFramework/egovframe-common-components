import Foundation
import CryptoKit

struct BookIssue: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

struct BookSection: Codable, Equatable, Identifiable {
    var id = UUID()
    var key = "s" + UUID().uuidString.prefix(6)
    var title = "새 절", body = "", memo = "", origin = "직접 집필"
    var allowed = true
    var proposal = ""
}

struct BookChapter: Codable, Equatable, Identifiable {
    var id = UUID()
    var title = "새 장", stage = "집필 중"
    var sections = [BookSection()]
}

struct BookReference: Codable, Equatable, Identifiable {
    var id = UUID()
    var key = "r" + UUID().uuidString.prefix(6)
    var kind = "각주", text = "", source = "", value = ""
    var allowed = false
    var image = Data()
}

struct BookDraft: Codable, Equatable {
    var title = "", author = "", editor = "", reviewer = "", plan = ""
    var edition = "초판", language = "ko", summary = "", category = "", rights = ""
    var ebookID = "urn:uuid:" + UUID().uuidString, printID = "urn:uuid:" + UUID().uuidString
    var price = "", territory = "", publication = "", preview = "", changes = "", errata = ""
    var chapters = [BookChapter()], refs = [BookReference]()
    var fixed = false, direction = "여백", font = "AppleSDGothicNeo-Regular"
    var width = 148, height = 210, gutter = 22, bleed = 3, paper = 100, glue = 1
    var recto = true, binding = "무선", color = "RGB"
    var printLicense = false, embedLicense = false

    static var example: Self {
        var draft = Self(title: "빗방울의 여행", author: "마루", rights: "직접 쓴 예제 · 자유 이용")
        draft.chapters = [BookChapter(title: "구름", sections: [BookSection(key: "cloud", title: "하늘길", body: "구름이 산을 건너며 빗방울을 내려놓았다.[^rain]\n다음 여정은 [@sea]에서 만난다.", memo: "교정자만 볼 문장")]),
                          BookChapter(title: "바다", sections: [BookSection(key: "sea", title: "다시 만나다", body: "강을 따라 흐른 물은 넓은 바다로 돌아갔다.")])]
        draft.refs = [BookReference(key: "rain", text: "물방울이 모이면 비가 된다.", source: "저자 작성", allowed: true)]
        return draft
    }

    mutating func invalidateChapters(referencing keys: Set<String>) {
        let canonicalKeys = keys.map(\.precomposedStringWithCanonicalMapping)
        for index in chapters.indices where chapters[index].stage == "저자 승인" {
            let affected = chapters[index].sections.contains { section in
                let body = section.body.precomposedStringWithCanonicalMapping
                return canonicalKeys.contains { body.contains("[^\($0)]") || body.contains("[@\($0)]") }
            }
            if affected { chapters[index].stage = "검토 중" }
        }
    }

    fileprivate var publicationMetadata: [String: String] {
        ["title": title, "author": author, "description": summary, "category": category,
         "language": language, "rights": rights, "edition": edition, "price": price,
         "territory": territory, "release": publication, "preview": preview,
         "ebookID": ebookID, "printID": printID]
    }

    fileprivate var privateTerms: Set<String> {
        var memos = Set<String>()
        for chapter in chapters {
            for part in chapter.sections {
                let memo = part.memo.trimmingCharacters(in: .whitespacesAndNewlines)
                if !memo.isEmpty { memos.insert(memo.bookComparison) }
            }
        }
        return memos
    }

    fileprivate func checkPublication(_ memos: Set<String>) throws {
        guard refs.allSatisfy({ $0.allowed && $0.source.bookFilled }) else { throw BookIssue("각주와 그림 등 각 자료의 공개 출처와 재출판 권리를 확인하세요.") }
        func check(_ text: String) throws {
            let publicText = text.bookComparison
            if publicText.contains("비공개:") || publicText.contains("비공개：") ||
                publicText.localizedCaseInsensitiveContains("[private]") ||
                memos.contains(where: { publicText.contains($0) }) {
                throw BookIssue("비공개 메모가 공개 원고나 메타데이터에 포함됐습니다.")
            }
        }
        for text in publicationMetadata.values { try check(text) }
        for chapter in chapters {
            try check(chapter.title)
            for part in chapter.sections {
                guard part.allowed && part.origin.bookFilled else { throw BookIssue("절의 열람과 별도로 재출판 권리를 확인하세요.") }
                try check(part.title)
                try check(part.body)
            }
        }
        for ref in refs { try check(ref.text); try check(ref.source); try check(ref.value) }
    }

    func validated() throws -> Self {
        try validated(privateTerms: privateTerms)
    }

    fileprivate func validated(privateTerms: Set<String>) throws -> Self {
        guard [title, author, edition, rights, ebookID, printID].allSatisfy(\.bookFilled), ebookID != printID else {
            throw BookIssue("제목·저자·판본·판권과 서로 다른 형식별 식별자를 입력하세요.")
        }
        guard printLicense && embedLicense else { throw BookIssue("서체의 인쇄와 임베딩 허가를 각각 확인하세요.") }
        guard (110...240).contains(width), (170...330).contains(height), (12...35).contains(gutter), (0...10).contains(bleed), (40...250).contains(paper), (0...5).contains(glue) else { throw BookIssue("판형과 제본 규격이 범위를 벗어났습니다.") }
        try checkPublication(privateTerms)
        var copy = self
        copy.plan = ""; copy.changes = ""; copy.errata = ""
        for i in chapters.indices {
            for j in chapters[i].sections.indices {
                copy.chapters[i].sections[j].memo = ""
                copy.chapters[i].sections[j].proposal = ""
                copy.chapters[i].sections[j].origin = ""
            }
        }
        return copy
    }
}

extension String {
    var bookFilled: Bool { !trimmingCharacters(in: .whitespacesAndNewlines).isEmpty }
    fileprivate var bookComparison: String {
        let text = precomposedStringWithCanonicalMapping
        // ICU's \R plus the record separators recognized by Python's splitlines().
        return text.replacingOccurrences(of: #"\R|[\x1c-\x1e]"#, with: "\n", options: .regularExpression)
    }
}

struct BookEvent: Codable, Identifiable {
    var id = UUID(), date = Date()
    let channel, stage, evidence, edition, digest, changes, errata, rights: String

    static func externalSteps(_ stage: String) -> [String] {
        switch stage {
        case "제출 준비": return ["제출"]
        case "제출": return ["심사", "반려"]
        case "심사": return ["배포", "반려"]
        case "배포": return ["판매 중지"]
        default: return []
        }
    }
    func followUp(_ target: String, evidence: String) throws -> Self {
        guard Self.externalSteps(stage).contains(target), evidence.bookFilled else {
            throw BookIssue("실제 영수증·서점 확인 또는 반려 사유를 입력하고 단계 순서를 확인하세요.")
        }
        return Self(channel: channel, stage: target, evidence: evidence, edition: edition, digest: digest, changes: changes, errata: errata, rights: rights)
    }
}

struct BookProject: Codable {
    var draft = BookDraft(), history = [BookEvent]()
}

struct BookBlock: Decodable { let kind, text, key: String }
struct BookLayout: Decodable {
    let blocks: [BookBlock], passed: Bool, warning: Bool, report: String, digest: String
}

struct BookProof {
    let book: BookDraft, folder: URL, hashes: [String: String], pages: Int, spine: Double
    let checked: Bool, warning: Bool, report: String
    static func hash(_ bytes: Data) -> String { SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined() }

    static func build(_ book: BookDraft, at parent: URL) throws -> Self {
        // Comparison terms travel only over stdin to the local compiler, never in the public draft.
        struct Input: Encodable { let book: BookDraft, cover: Data, privateTerms: Set<String> }
        let terms = book.privateTerms
        let clean = try book.validated(privateTerms: terms)
        let press = try BookPrinter(clean)
        let cover = try press.coverImage()
        let input = try JSONEncoder().encode(Input(book: clean, cover: cover, privateTerms: terms))
        let folder = try directory(parent, "비공개 교정쇄")
        var complete = false
        defer { if !complete { try? FileManager.default.removeItem(at: folder) } }
        let data = try queryData("book-press", [folder.path], input: String(decoding: input, as: UTF8.self))
        let layout = try JSONDecoder().decode(BookLayout.self, from: data)
        let pages = try press.interior(layout.blocks, at: folder.appendingPathComponent("interior.pdf"))
        let spine = try press.cover(pages, at: folder.appendingPathComponent("cover.pdf"))
        try cover.write(to: folder.appendingPathComponent("cover.png"))
        var hashes = ["book.epub": layout.digest]
        for name in ["interior.pdf", "cover.pdf", "cover.png"] {
            hashes[name] = hash(try Data(contentsOf: folder.appendingPathComponent(name), options: .mappedIfSafe))
        }
        try manifest(hashes, at: folder)
        complete = true
        return Self(book: book, folder: folder, hashes: hashes, pages: pages, spine: spine, checked: layout.passed, warning: layout.warning, report: layout.report)
    }

    func verified(_ name: String) throws -> Data {
        let url = folder.appendingPathComponent(name)
        let properties = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey])
        guard properties.isRegularFile == true, properties.isSymbolicLink != true, let digest = hashes[name] else {
            throw BookIssue("검수한 일반 파일만 열 수 있습니다. 교정쇄를 다시 제작하세요.")
        }
        let bytes = try Data(contentsOf: url)
        guard digest == Self.hash(bytes) else { throw BookIssue("검수 후 파일이 바뀌었습니다. 다시 제작하세요.") }
        return bytes
    }

    func rechecked(archive: URL?) throws -> Self {
        struct Result: Decodable { let passed, warning: Bool, report, digest: String }
        guard let digest = hashes["book.epub"] else { throw BookIssue("EPUB 검사 판본을 찾을 수 없습니다.") }
        let request = ["path": folder.appendingPathComponent("book.epub").path, "digest": digest,
                       "archive": archive?.path ?? ""]
        let input = String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
        let data = try queryData("book-press", ["--recheck"], input: input)
        let result = try JSONDecoder().decode(Result.self, from: data)
        guard result.digest == digest else { throw BookIssue("검사한 EPUB 판본이 다릅니다.") }
        return Self(book: book, folder: folder, hashes: hashes, pages: pages, spine: spine,
                    checked: result.passed, warning: result.warning, report: result.report)
    }

    static func directory(_ parent: URL, _ label: String) throws -> URL {
        let folder = parent.appendingPathComponent(label + "-" + UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        return folder
    }
    static func manifest(_ hashes: [String:String], at folder: URL) throws {
        try hashes.keys.sorted().map { hashes[$0]! + "  " + $0 + "\n" }.joined().write(to: folder.appendingPathComponent("SHA256SUMS.txt"), atomically: true, encoding: .utf8)
    }
}

struct BookReview {
    static let channels = ["직접 배포", "Apple Books", "Google Play Books", "국내 유통사", "인쇄소"]
    var channel = channels[0], profile = "", warningReason = "", evidence = "", pdfX = ""
    var privateCheck = false, contract = false, reviewed = false, merged = false, apple = false, reader = false, accessibility = false, fixedAllowed = false
    var proofRead = false, colorChecked = false, requiresX = false, isbnRequired = false
    var stage = "교정 중"
    var appleEvidence = "", readerEvidence = "", printEvidence = ""
    var printOnly: Bool { channel == "인쇄소" }
    var includesPrint: Bool { printOnly || channel == "직접 배포" }
    private var files: [String] {
        (printOnly ? [] : ["book.epub", "cover.png"]) + (includesPrint ? ["interior.pdf", "cover.pdf"] : [])
    }
    var next: [String] {
        switch stage {
        case "교정 중", "반려", "판매 중지": return ["검증 통과"]
        case "검증 통과": return ["승인"]
        default: return BookEvent.externalSteps(stage)
        }
    }
    mutating func record(_ target: String) {
        if target == "반려" || target == "판매 중지" {
            self = BookReview(channel: channel)
        }
        stage = target
        evidence = ""
    }

    func validate(_ proof: BookProof) throws {
        let b = proof.book
        guard privateCheck && contract && reviewed && merged, Set([b.author,b.editor,b.reviewer].map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }).count == 3,
              [b.editor,b.reviewer,b.summary,b.category,b.price,b.territory,b.publication,b.preview,b.changes].allSatisfy(\.bookFilled),
              b.chapters.allSatisfy({ $0.stage == "저자 승인" }) else { throw BookIssue("역할 분리·장별 저자 승인·메타데이터·변경 요약과 채널별 검수를 완료하세요.") }
        if channel == "국내 유통사" && !profile.bookFilled { throw BookIssue("계약 유통사와 확인한 최신 규격을 입력하세요.") }
        let identifiers = (printOnly ? [] : [b.ebookID]) + (includesPrint ? [b.printID] : [])
        for identifier in identifiers where isbnRequired {
            let code = identifier.replacingOccurrences(of: "-", with: "")
            let digits = code.compactMap(\.wholeNumberValue)
            guard code.count == 13, digits.count == 13, code.hasPrefix("978") || code.hasPrefix("979"),
                  digits.enumerated().reduce(0, { $0 + $1.element * ($1.offset.isMultiple(of: 2) ? 1 : 3) }).isMultiple(of: 10) else { throw BookIssue("해당 형식의 ISBN-13을 확인하세요.") }
        }
        if includesPrint {
            guard proofRead && printEvidence.bookFilled && colorChecked && (!requiresX || pdfX.bookFilled) else { throw BookIssue("실물 교정쇄 근거, 인쇄소 색상 조건과 필요한 PDF/X 실측 보고서를 확인하세요.") }
        }
        if !printOnly {
            guard proof.checked, !proof.warning || warningReason.bookFilled, apple && reader && accessibility,
                  appleEvidence.bookFilled, readerEvidence.bookFilled,
                  appleEvidence.trimmingCharacters(in: .whitespacesAndNewlines) != readerEvidence.trimmingCharacters(in: .whitespacesAndNewlines),
                  !b.fixed || fixedAllowed else { throw BookIssue("EPUBCheck 통과·경고 검토와 양쪽 리더별 검수 근거·접근성·고정형 지원 확인이 필요합니다.") }
        }
    }
    func advancing(to target: String, proof: BookProof) throws -> BookEvent {
        guard next.contains(target) else { throw BookIssue("현재 단계에서 허용되지 않습니다.") }
        try validate(proof)
        if ["검증 통과", "승인"].contains(target) {
            for name in files { _ = try proof.verified(name) }
        } else if !evidence.bookFilled {
            throw BookIssue("실제 영수증·서점 확인 또는 반려 사유를 입력하세요.")
        }
        return event(target, proof: proof)
    }
    func event(_ target: String, proof: BookProof) -> BookEvent {
        let b = proof.book
        let sources = b.chapters.flatMap { $0.sections.map(\.origin) } + b.refs.map(\.source)
        var notes = [profile, "저자 \(b.author) · 편집 \(b.editor) · 검토 \(b.reviewer)"]
        if !printOnly {
            notes += [proof.report, warningReason, "Apple Books: " + appleEvidence, "독립 리더: " + readerEvidence]
        }
        if includesPrint {
            notes += ["실물 교정: " + printEvidence, "\(proof.pages)쪽 · \(b.binding) · \(b.font) · \(b.color)", requiresX ? pdfX : ""]
        }
        notes.append(evidence)
        let digest = files.compactMap { name in proof.hashes[name].map { name + ":" + $0 } }.joined(separator: "\n")
        return BookEvent(channel: channel, stage: target, evidence: notes.filter(\.bookFilled).joined(separator: "\n"), edition: b.edition, digest: digest, changes: b.changes, errata: b.errata, rights: ([b.rights]+sources).joined(separator: " · "))
    }
    func package(_ proof: BookProof, at parent: URL) throws -> URL {
        guard stage == "승인" else { throw BookIssue("제출 묶음에 대한 별도 승인이 필요합니다.") }
        try validate(proof)
        let b = proof.book
        try b.checkPublication(b.privateTerms)
        let folder = try BookProof.directory(parent, channel)
        var complete = false
        defer { if !complete { try? FileManager.default.removeItem(at: folder) } }
        var sums = [String:String]()
        for name in files {
            let bytes = try proof.verified(name)
            try bytes.write(to: folder.appendingPathComponent(name), options: .withoutOverwriting)
            sums[name] = proof.hashes[name]
        }
        var metadata = b.publicationMetadata
        if printOnly { metadata.removeValue(forKey: "ebookID") }
        if !includesPrint { metadata.removeValue(forKey: "printID") }
        let guide: String
        switch channel {
        case "Apple Books": guide = "https://itunespartner.apple.com/books/support/18-submit-your-book · 표지와 샘플, 분류를 확인하세요."
        case "Google Play Books": guide = "https://play.google.com/books/publish/ · 도서 카탈로그의 콘텐츠, 미리보기와 판매 지역을 확인하세요."
        case "국내 유통사": guide = "계약 유통사 포털에서 최신 제출 규격과 ISBN을 다시 확인하세요."
        case "인쇄소": guide = "\(proof.pages)쪽 · \(b.width)×\(b.height) mm · 도련 \(b.bleed) mm · \(b.binding) · 책등 \(proof.spine) mm · \(b.color) · 발주 별도 승인"
        default: guide = "전달 전 SHA256SUMS.txt로 파일 무결성과 미리보기 범위를 확인하세요."
        }
        let checklist = "\(channel) · 비공개 제출 준비용 (제출·판매 아님)\n\(guide)\n계정·계약·세금·정산·콘텐츠 표시·가격·공개일을 확인하고, 최종 승인 후 직접 제출하세요. 접수증과 판매 확인은 따로 보관하세요."
        for (name, bytes) in [("metadata.json", try JSONSerialization.data(withJSONObject: metadata, options: [.prettyPrinted,.sortedKeys])), ("checklist.txt", Data(checklist.utf8))] {
            try bytes.write(to: folder.appendingPathComponent(name)); sums[name] = BookProof.hash(bytes)
        }
        try BookProof.manifest(sums, at: folder)
        complete = true
        return folder
    }
}
