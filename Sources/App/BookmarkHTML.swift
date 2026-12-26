import Foundation

enum BookmarkHTML {
    struct Import {
        var entries: [BookmarkEntry] = []
        var skipped = 0
    }

    static func read(_ url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard url.isFileURL, values.isRegularFile == true, values.isSymbolicLink != true,
              let bytes = values.fileSize, bytes <= 32 * 1024 * 1024 else {
            throw BookmarkIssue("32MB 이하의 북마크 파일만 선택하세요.")
        }
        return try Data(contentsOf: url)
    }

    // Netscape exports omit DT/P end tags. Tokenize only the bookmark vocabulary;
    // never hand untrusted markup to a renderer or an external entity resolver.
    static func parse(_ data: Data) throws -> Import {
        guard let html = String(data: data, encoding: .utf8) else { throw BookmarkIssue("UTF-8 북마크 HTML을 선택하세요.") }
        let token = try NSRegularExpression(pattern: #"(?is)<!--.*?-->|<(script|style)\b[^>]*>.*?</\1\s*>|<(/?)(dl|h3|a|hr)\b((?:[^>\"']|\"[^\"]*\"|'[^']*')*)>|<[^>]*>|([^<]+)"#)
        let href = try NSRegularExpression(pattern: #"(?i)(?:^|\s)href\s*=\s*(?:\"([^\"]*)\"|'([^']*)'|([^\s>]+))"#)
        let entity = try NSRegularExpression(pattern: #"&(#(?:[xX][a-fA-F0-9]+|[0-9]+)|amp|quot|apos|lt|gt|nbsp);"#)
        func decode(_ text: String) -> String {
            let input = text as NSString
            var output = "", start = 0
            for match in entity.matches(in: text, range: NSRange(location: 0, length: input.length)) {
                let key = input.substring(with: match.range(at: 1))
                output += input.substring(with: NSRange(location: start, length: match.range.location - start))
                if let value = ["amp": "&", "quot": "\"", "apos": "'", "lt": "<", "gt": ">", "nbsp": "\u{a0}"][key] { output += value }
                else {
                    let hex = key.lowercased().hasPrefix("#x")
                    if let code = UInt32(key.dropFirst(hex ? 2 : 1), radix: hex ? 16 : 10), let scalar = UnicodeScalar(code) {
                        output.unicodeScalars.append(scalar)
                    } else { output += input.substring(with: match.range) }
                }
                start = NSMaxRange(match.range)
            }
            return output + input.substring(from: start)
        }
        let input = html as NSString
        var stack: [UUID?] = [], pending: UUID?, counts: [UUID?: Int] = [:]
        var active = "", title = "", address: String?, result = Import()
        let invalid = BookmarkIssue("폴더 계층이 불완전하거나 북마크가 없는 HTML입니다.")
        for match in token.matches(in: html, range: NSRange(location: 0, length: input.length)) {
            func field(_ index: Int) -> String {
                let range = match.range(at: index)
                return range.location == NSNotFound ? "" : input.substring(with: range)
            }
            let tag = field(3).lowercased(), closing = field(2) == "/"
            if tag.isEmpty {
                if !active.isEmpty { title += field(5) }
            } else if tag == "dl" {
                guard active.isEmpty else { throw invalid }
                if closing {
                    guard !stack.isEmpty else { throw invalid }
                    stack.removeLast()
                } else {
                    guard stack.count <= 100 else { throw invalid }
                    stack.append(pending ?? stack.last.flatMap { $0 })
                }
                pending = nil
            } else if tag == "hr" { result.skipped += 1 }
            else if !stack.isEmpty {
                if !closing {
                    guard active.isEmpty else { throw invalid }
                    active = tag; title = ""; address = nil; pending = nil
                    let attributes = field(4) as NSString
                    if tag == "a", let m = href.firstMatch(in: attributes as String, range: NSRange(location: 0, length: attributes.length)),
                       let index = (1...3).first(where: { m.range(at: $0).location != NSNotFound }) {
                        address = decode(attributes.substring(with: m.range(at: index)))
                    }
                } else {
                    guard active == tag else { throw invalid }
                    active = ""
                    if tag == "a", address.flatMap(BookmarkEntry.webURL) == nil { result.skipped += 1; continue }
                    let parent = stack.last ?? nil
                    let entry = BookmarkEntry(parent: parent, order: counts[parent, default: 0], title: decode(title), address: address)
                    counts[parent, default: 0] += 1
                    result.entries.append(entry)
                    if entry.folder { pending = entry.id }
                }
            }
        }
        guard stack.isEmpty, active.isEmpty, !result.entries.isEmpty else { throw invalid }
        return result
    }

    static func export(_ profile: BookmarkProfile) throws -> Data {
        try profile.validate()
        func escape(_ value: String) -> String {
            value.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<", with: "&lt;")
                .replacingOccurrences(of: ">", with: "&gt;").replacingOccurrences(of: "\"", with: "&quot;")
        }
        var text = "<!DOCTYPE NETSCAPE-Bookmark-file-1>\n<META HTTP-EQUIV=\"Content-Type\" CONTENT=\"text/html; charset=UTF-8\">\n<TITLE>Bookmarks</TITLE>\n<H1>Bookmarks</H1>\n"
        let children = Dictionary(grouping: profile.entries, by: \.parent)
        func append(_ id: UUID?) {
            text += "<DL><p>\n"
            for entry in (children[id] ?? []).sorted(by: { $0.order < $1.order }) {
                if let address = entry.address {
                    text += "<DT><A HREF=\"\(escape(address))\">\(escape(entry.title))</A>\n"
                } else {
                    text += "<DT><H3>\(escape(entry.title))</H3>\n"
                    append(entry.id)
                }
            }
            text += "</DL><p>\n"
        }
        append(nil)
        return Data(text.utf8)
    }
}
