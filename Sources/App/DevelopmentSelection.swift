import Foundation

struct DevelopmentItem: Decodable, Identifiable {
    let id, label, category, kind, state, status, source, note, version, target: String
    let conflict, required: Bool
    let route, token, release, license: String?
    let dependencies: [String]?
    let requirements: String?
    let downloadBytes: Int64?
    struct Approval: Decodable { let id, status: String }
    let approval: Approval?

    var name: String { id == label ? label : "\(label) · \(id)" }
    var method: String {
        if id.hasPrefix("font-") { return "글꼴 · Cask" }
        return ["mas": "App Store", "formula": "Formula", "cask": "Cask"][kind] ?? kind
    }
    var sourceLabel: String { ["brew":"Homebrew", "external":"외부", "system":"macOS"][source] ?? source }
    var summary: String { [method, version, sourceLabel, status].filter { !$0.isEmpty }.joined(separator: " · ") }
    var limited: Bool { state == "unknown" || status == "선언 없음" || status == "Homebrew 필요" }
    var storeURL: URL? { kind == "mas" ? URL(string: "https://apps.apple.com/app/id" + id) : nil }
}

struct DevelopmentInventory: Decodable {
    let rows: [DevelopmentItem]

    func brewfile(_ choices: SetupChoices) -> (String, [String]) {
        var skipped: [String] = []
        var lines = rows.compactMap { row -> String? in
            guard choices.wants(row.id) else { return nil }
            switch row.kind {
            case "mas": return "mas \"\(row.label)\", id: \(row.id)"
            case "formula": return "brew \"\(row.id)\""
            case "cask": return "cask \"\(row.id)\""
            default: skipped.append("\(row.id) · Brewfile에서 지원하지 않는 설치 방식"); return nil
            }
        }
        let known = Set(rows.map(\.id))
        skipped += choices.selected.filter { !known.contains($0) }.map { "\($0) · 현재 정책에 없음" }
        lines.append("")
        return (lines.joined(separator: "\n"), skipped)
    }

    enum ImportError: LocalizedError {
        case syntax(Int), environment, empty
        var errorDescription: String? {
            switch self {
            case .syntax(let line): return "Brewfile \(line)행 거부 · 옵션 없는 brew, cask, mas 선언만 허용합니다. 코드·tap·신뢰 설정은 실행하거나 가져오지 않습니다."
            case .environment: return "개발환경 구성만 가져올 수 있습니다. 다른 환경은 ‘이 Mac 시작하기’에서 선택하세요."
            case .empty: return "가져올 수 있는 선언이 없습니다. 기존 선택을 유지합니다."
            }
        }
    }

    struct Transfer {
        let choices: SetupChoices
        let notes: [String]
    }

    func compare(_ value: SetupChoices, previous: SetupChoices, notices: [String] = []) throws -> Transfer {
        guard value.profile == "personal" else { throw ImportError.environment }
        let known = Set(rows.map(\.id))
        var choices = value
        choices.selected.removeAll { !known.contains($0) }
        choices.excluded.removeAll { !known.contains($0) }
        var notes = notices
        notes += (value.selected + value.excluded).filter { !known.contains($0) }.map { "\($0) · 이 Mac의 정책에 없어 제외" }
        for row in rows {
            if choices.wants(row.id) {
                let change = previous.wants(row.id) ? "유지" : "추가"
                notes.append("\(change) · \(row.name) · \(row.summary)")
            } else if choices.excluded.contains(row.id) || previous.wants(row.id) {
                notes.append("\(row.name) · \(choices.excluded.contains(row.id) ? "명시적 제외" : "선택 해제") · 삭제하지 않음")
            }
        }
        return Transfer(choices: choices, notes: notes)
    }

    func parse(_ text: String, previous: SetupChoices) throws -> Transfer {
        let known = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0) })
        var notices: [String] = []
        var choices = SetupChoices()
        choices.role = previous.role
        choices.ai = previous.ai
        choices.excluded = ["git", "mise"]
        var declarations = 0
        for (index, raw) in text.components(separatedBy: "\n").enumerated() {
            let line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if line.isEmpty || line.hasPrefix("#") { continue }
            let id, kind: String
            var name: String?
            if let match = line.wholeMatch(of: #/(brew|cask)[ \t]+(["'])([a-z0-9][a-z0-9_+@.-]{0,100})\2[ \t]*(?:#.*)?/#) {
                kind = match.1 == "brew" ? "formula" : "cask"
                id = String(match.3)
            } else if let match = line.wholeMatch(of: #/mas[ \t]+(["'])([\p{L}0-9 .+-]{1,100})\1[ \t]*,[ \t]*id:[ \t]*([1-9][0-9]{0,15})[ \t]*(?:#.*)?/#) {
                kind = "mas"
                name = String(match.2)
                id = String(match.3)
            } else { throw ImportError.syntax(index + 1) }
            declarations += 1
            guard let row = known[id], row.kind == kind, name == nil || row.label == name else {
                notices.append("\(index + 1)행 · \(id) · 미지원 ID 또는 설치 방식·이름 불일치")
                continue
            }
            if choices.selected.contains(id) { notices.append("\(index + 1)행 · \(id) · 중복 제외") }
            else { choices.choose(id, enabled: true) }
        }
        if declarations > 0 && choices.selected.isEmpty {
            return Transfer(choices: previous, notes: notices + [ImportError.empty.localizedDescription])
        }
        return try compare(choices, previous: previous, notices: notices)
    }
}
