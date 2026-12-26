import Foundation

enum PublishChecklist {
    private static let tokens: Set<String> = ["TODO", "TBD", "FIXME", "작성 필요"]
    private static func trim(_ s: String) -> String { s.trimmingCharacters(in: .whitespaces) }

    private static func stripMarker(_ s: String) -> String {
        let c = Substring(s)
        if let f = c.first, "-*+".contains(f), c.dropFirst().first == " " { return trim(String(c.dropFirst())) }
        let d = c.prefix(while: { $0.isASCII && $0.isNumber })
        let rest = c.dropFirst(d.count)
        if !d.isEmpty, d.count <= 9, let p = rest.first, ".)".contains(p), rest.dropFirst().first == " " {
            return trim(String(rest.dropFirst()))
        }
        return s
    }

    private static func core(_ s: String) -> String {
        let punct = CharacterSet(charactersIn: ":.").union(.whitespaces)
        var t = s.trimmingCharacters(in: punct)
        for d in ["**", "__"] where t.count >= 4 && t.hasPrefix(d) && t.hasSuffix(d) {
            t = String(t.dropFirst(2).dropLast(2))
            break
        }
        return t.trimmingCharacters(in: punct)
    }

    static func unresolved(in text: String) -> [Int] {
        var out: [Int] = []
        var pending: Int? = nil
        var fence: (ch: Character, len: Int)? = nil
        for (i, raw) in text.split(omittingEmptySubsequences: false, whereSeparator: \.isNewline).enumerated() {
            let n = i + 1
            let t = trim(String(raw))
            if let f = fence {
                let run = t.prefix(while: { $0 == f.ch }).count
                if run >= f.len && trim(String(t.dropFirst(run))).isEmpty { fence = nil }
                continue
            }
            if t.isEmpty { continue }
            let hashes = t.prefix(while: { $0 == "#" }).count
            if (1...6).contains(hashes), t.dropFirst(hashes).first == " ", !trim(String(t.dropFirst(hashes))).isEmpty {
                if let p = pending { out.append(p) }
                pending = n
                continue
            }
            pending = nil
            if let c = t.first, c == "`" || c == "~" {
                let run = t.prefix(while: { $0 == c }).count
                if run >= 3 { fence = (c, run); continue }
            }
            let body = stripMarker(t)
            if t == "_No response_" || body == "[ ]" || tokens.contains(core(body).uppercased()) {
                out.append(n)
            }
        }
        if let p = pending { out.append(p) }
        return out
    }
}
