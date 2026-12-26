import CryptoKit
import Darwin
import Foundation
import PDFKit

struct KnowledgeIndexFile {
    let relative: String
    let format: String
    let identity: String
    let stamp: String
    let modified: Double
    let size: Int64
    let multipleLinks: Bool
    let metadata: Bool

    static func format(_ ext: String) -> String {
        let value = ext.lowercased()
        return value == "markdown" ? "md" : value
    }

    init(_ relative: String, info: Darwin.stat, metadata: Bool, snapshot: String = "") {
        self.relative = relative
        self.metadata = metadata
        let ext = Self.format((relative as NSString).pathExtension)
        format = !snapshot.isEmpty && ["jpg", "jpeg", "png", "webp", "tif", "tiff", "heic", "bmp"].contains(ext) ? "ocr" : ext
        size = info.st_size
        multipleLinks = info.st_nlink > 1
        let birth = info.st_birthtimespec, write = info.st_mtimespec, change = info.st_ctimespec
        // Device numbers can change across mounts. The registered folder
        // supplies the volume identity; birth time guards against inode reuse.
        stamp = "\(size):\(write.tv_sec):\(write.tv_nsec):\(change.tv_sec):\(change.tv_nsec)" + snapshot
        identity = info.st_ino == 0 ? "unstable:\(stamp):\(relative)" : "\(info.st_ino):\(birth.tv_sec):\(birth.tv_nsec)"
        modified = Double(write.tv_sec) + Double(write.tv_nsec) / 1_000_000_000
    }

    // The catalog outlives a cleared index. Use a source-scoped UUIDv8 so
    // rebuilding doesn't orphan annotations or merge independent copies.
    func documentID(in sourceID: UUID) -> UUID {
        var key = sourceID.uuidString + ":" + identity
        if multipleLinks { key += ":" + relative.precomposedStringWithCanonicalMapping }
        let digest = SHA256.hash(data: Data(key.utf8))
        var bytes = digest.withUnsafeBytes { $0.loadUnaligned(as: uuid_t.self) }
        bytes.6 = (bytes.6 & 0x0f) | 0x80
        bytes.8 = (bytes.8 & 0x3f) | 0x80
        return UUID(uuid: bytes)
    }

    func matches(_ other: KnowledgeIndexFile) -> Bool {
        identity == other.identity && stamp == other.stamp
    }

    func revision(_ data: Data?) -> String {
        let bytes = data ?? Data("\(identity):\(stamp)".utf8)
        let digest = SHA256.hash(data: bytes)
        let hex = Array("0123456789abcdef".utf8)
        return String(unsafeUninitializedCapacity: SHA256.Digest.byteCount * 2) { buffer in
            var index = 0
            for byte in digest {
                buffer[index] = hex[Int(byte >> 4)]
                buffer[index + 1] = hex[Int(byte & 15)]
                index += 2
            }
            return index
        }
    }
}

struct KnowledgeIndexExcerpt {
    let location: String
    let body: String

    static func extract(_ data: Data?, format: String, structured: Bool = false) throws -> [Self] {
        guard let data else { return [Self(location: "파일명", body: "")] }
        var excerpts: [Self] = []
        if format == "pdf" {
            guard let document = PDFDocument(data: data) else { throw KnowledgeIssue("손상된 PDF") }
            guard !document.isEncrypted && !document.isLocked else { throw KnowledgeIssue("암호화 PDF") }
            guard document.allowsCopying else { throw KnowledgeIssue("텍스트 복사 권한 없음") }
            guard document.pageCount > 0 else { throw KnowledgeIssue("빈 PDF") }
            guard document.pageCount <= 5000 else { throw KnowledgeIssue("PDF 5,000쪽 초과") }
            var remaining = 32 * 1024 * 1024
            for page in 0..<document.pageCount {
                try Task.checkCancellation()
                try autoreleasepool {
                    guard let item = document.page(at: page) else { throw KnowledgeIssue("손상된 PDF 페이지") }
                    guard let text = item.string else { return }
                    remaining -= text.utf8.count
                    guard remaining >= 0 else { throw KnowledgeIssue("PDF 추출 본문 32 MB 초과") }
                    if structured { try sections(text, page: page + 1, to: &excerpts) }
                    else { try append(text, page: page + 1, to: &excerpts) }
                }
            }
            guard !excerpts.isEmpty else { throw KnowledgeIssue("텍스트 없음 (스캔 PDF는 OCR 미지원)") }
        } else {
            guard !data.contains(0), let text = String(data: data, encoding: .utf8) else {
                throw KnowledgeIssue("UTF-8 텍스트 아님")
            }
            if structured { try sections(text, page: nil, to: &excerpts) }
            else { try append(text, page: nil, to: &excerpts) }
            guard !excerpts.isEmpty else { throw KnowledgeIssue("빈 문서") }
        }
        return excerpts
    }

    // Section labels are location metadata, not invented text inside quotes.
    // Keep table captions, units and footnotes together, and never break fences.
    private static func sections(_ text: String, page: Int?, to excerpts: inout [Self]) throws {
        let normalized = text.precomposedStringWithCanonicalMapping
        guard !normalized.utf8.contains(0) else { throw KnowledgeIssue("잘못된 텍스트") }
        var heading = "", block = "", fence = ""
        var first = 1, lineNumber = 0
        var table = false
        func flush() throws {
            guard !block.isEmpty else { return }
            defer { block = ""; table = false }
            if table || !fence.isEmpty {
                guard block.utf8.count <= 256 * 1024 else { throw KnowledgeIssue("표·코드 블록 256 KiB 초과") }
                guard excerpts.count < 100_000 else { throw KnowledgeIssue("문서 발췌 구간 10만 개 초과") }
                let prefix = page.map { "\($0)쪽 · " } ?? ""
                excerpts.append(Self(location: prefix + heading + "\(first)행 · " + (table ? "표" : "코드"), body: block))
            } else {
                try append(block, page: page, to: &excerpts, first: first, heading: heading)
            }
        }
        var start = normalized.startIndex
        while start < normalized.endIndex {
            try Task.checkCancellation()
            let end = normalized[start...].firstIndex(where: \.isNewline).map { normalized.index(after: $0) } ?? normalized.endIndex
            let line = normalized[start..<end]
            let trimmed = line.trimmingCharacters(in: .whitespacesAndNewlines)
            lineNumber += 1
            if !fence.isEmpty {
                block += line
                if trimmed.hasPrefix(fence) { try flush(); fence = "" }
            } else {
                let code = trimmed.hasPrefix("```") || trimmed.hasPrefix("~~~")
                let title = trimmed.hasPrefix("#") && trimmed.drop(while: { $0 == "#" }).first == " "
                let row = trimmed.contains("|") || trimmed.contains("\t")
                let footnote = trimmed.hasPrefix("[^") || trimmed.hasPrefix("※") || trimmed.hasPrefix("*") || trimmed.hasPrefix("단위")
                if code || title || (trimmed.isEmpty && !table) || (table && !row && !footnote && !trimmed.isEmpty) {
                    try flush()
                }
                if title { heading = String(trimmed.prefix(80)) + " · " }
                if code { fence = String(trimmed.prefix(3)) }
                if !trimmed.isEmpty || table {
                    if block.isEmpty { first = lineNumber }
                    table = table || (!code && row)
                    block += line
                }
            }
            start = end
        }
        try flush()
    }

    // Prefer complete lines. Only long single lines get overlapping windows,
    // so an identifier split at the boundary can still be found and quoted.
    private static func append(_ text: String, page: Int?, to excerpts: inout [Self], first: Int = 1, heading: String = "") throws {
        let normalized = text.precomposedStringWithCanonicalMapping
        guard !normalized.utf8.contains(0) else { throw KnowledgeIssue("잘못된 텍스트") }
        var start = normalized.startIndex
        var firstLine = first
        while start != normalized.endIndex {
            try Task.checkCancellation()
            let window = normalized.index(start, offsetBy: 600, limitedBy: normalized.endIndex) ?? normalized.endIndex
            var end = window, next = window
            if window < normalized.endIndex {
                if let newline = normalized[start..<window].lastIndex(where: \.isNewline) {
                    end = normalized.index(after: newline)
                    next = end
                } else {
                    next = normalized.index(window, offsetBy: -64)
                }
            }
            let slice = normalized[start..<end]
            let breaks = slice.reduce(0) { $0 + ($1.isNewline ? 1 : 0) }
            let lastLine = firstLine + breaks - (slice.last?.isNewline == true ? 1 : 0)
            if slice.contains(where: { !$0.isWhitespace }) {
                guard excerpts.count < 100_000 else { throw KnowledgeIssue("문서 발췌 구간 10만 개 초과") }
                let lines = firstLine == lastLine ? "\(firstLine)행" : "\(firstLine)–\(lastLine)행"
                let location = page.map { "\($0)쪽" + (heading.isEmpty && first == 1 ? "" : " · " + heading + lines) } ?? heading + lines
                excerpts.append(Self(location: location, body: String(slice)))
            }
            firstLine += breaks
            start = next
        }
    }
}
