import Foundation
import NaturalLanguage

enum RetrievalIntent: String, CaseIterable {
    case find = "찾기", question = "질문", compare = "판본 비교", combine = "여러 문서 종합"
}

struct RetrievalReview {
    let text: String
    let effective: String?
    let withdrawn: Bool
    let corrected: Bool
    let grade: String
    let quantities: [String]
    /// Calendar-valid effective dates, normalized to yyyy-MM-dd, distinct, in order of appearance.
    let effectiveDates: [String]
    /// Effective dates as written that do not exist on the calendar (e.g. 2026-02-30).
    let invalidEffective: [String]
    /// Unit-normalized keys used only for comparison ("60분" and "1시간" share one key).
    let quantityKeys: Set<String>

    private static let dateCore = #"(?:\d{4}\s*[-./]\s*\d{1,2}\s*[-./]\s*\d{1,2}(?!\d)|\d{4}\s*년\s*\d{1,2}\s*월\s*\d{1,2}\s*일)"#

    init(_ item: KnowledgeEvidence) {
        let body = item.hit.text
        text = body
        let dateList = #"(?:시행일|적용일|발효일|effective date)\s*[:：]?\s*"# + Self.dateCore + #"(?:\s*(?:,|、|및|또는|/)\s*"# + Self.dateCore + ")*"
        var valid: [(raw: String, key: String)] = [], invalid: [String] = []
        for span in Self.matches(dateList, body) {
            for raw in Self.matches(Self.dateCore, span) {
                let parts = Self.matches(#"\d+"#, raw).compactMap { Int($0) }
                if parts.count == 3, let key = Self.calendarKey(parts[0], parts[1], parts[2]) {
                    valid.append((raw, key))
                } else if !invalid.contains(raw) {
                    invalid.append(raw)
                }
            }
        }
        var seen = Set<String>()
        effectiveDates = valid.map { $0.key }.filter { seen.insert($0).inserted }
        invalidEffective = invalid
        effective = valid.first?.raw
        withdrawn = ["철회", "폐기됨", "효력 상실", "withdrawn", "revoked"].contains(where: body.localizedCaseInsensitiveContains)
        corrected = ["정정", "수정 공지", "erratum", "superseded"].contains(where: body.localizedCaseInsensitiveContains)
        grade = item.hit.revision.contains(":") && ["docx", "pptx", "hwpx", "png", "jpg"].contains((item.hit.relative as NSString).pathExtension.lowercased())
            ? "기존 추출문 · 인식 대조 필요" : "등록 원본 · 공신력 미확인"
        // Dates carry year/month/day numbers that look like "2026년" or "1일"; they are not quantities.
        let stripped = Self.removingDates(body)
        var keys = Set<String>(), shown: [String] = []
        for token in Self.matches(#"(?<![\d.])\d+(?:\.\d+)?\s*(?:시간|분|일|주|개월|년|회|개|GB|MB|ms|%)|매일|매주|매월"#, stripped) {
            let key = Self.canonicalQuantity(token)
            if keys.insert(key).inserted { shown.append(token) }
        }
        quantities = shown
        quantityKeys = keys
    }

    private static func calendarKey(_ year: Int, _ month: Int, _ day: Int) -> String? {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: "UTC") ?? calendar.timeZone
        guard year > 0, DateComponents(calendar: calendar, year: year, month: month, day: day).isValidDate else { return nil }
        return String(format: "%04d-%02d-%02d", year, month, day)
    }

    private static func removingDates(_ text: String) -> String {
        let pattern = #"(?<!\d)(?:\d{4}\s*[-./]\s*\d{1,2}\s*[-./]\s*\d{1,2}|\d{4}\s*년\s*\d{1,2}\s*월(?:\s*\d{1,2}\s*일)?|\d{1,2}\s*월\s*\d{1,2}\s*일|(?:19|20)\d{2}\s*년(?!\s*(?:간|동안|마다|이내|이상)))(?!\d)"#
        guard let regex = try? NSRegularExpression(pattern: pattern) else { return text }
        return regex.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
    }

    /// Exact equivalences only: 분/시간/일/주 share minutes, 개월/년 share months. Anything else keeps its own unit.
    private static let unitFactors: [String: (String, Decimal)] = [
        "분": ("t", 1), "시간": ("t", 60), "일": ("t", 1440), "주": ("t", 10080), "개월": ("m", 1), "년": ("m", 12)
    ]
    private static func canonicalQuantity(_ token: String) -> String {
        let compact = token.filter { !$0.isWhitespace }
        let number = String(compact.prefix { $0.isNumber || $0 == "." })
        let unit = String(compact.dropFirst(number.count))
        guard let value = Decimal(string: number, locale: Locale(identifier: "en_US_POSIX")), !unit.isEmpty else { return compact }
        if let (kind, factor) = unitFactors[unit] { return "\(kind):\(value * factor)" }
        return "\(unit.lowercased()):\(value)"
    }

    private static func products(_ text: String) -> [String] {
        matches(#"(?:제품|product)\s*[:：]\s*([^\n,;·|]+?)(?=\s*(?:설치|영향|대상|affected|installed|버전|판본|version)|[\n,;·|]|\z)"#, text, group: 1)
            .map { $0.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased() }
            .filter { !$0.isEmpty }
    }

    private static func matches(_ pattern: String, _ text: String, group: Int = 0) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { result in
            Range(result.range(at: group), in: text).map { String(text[$0]) }
        }
    }

    var summary: String {
        let date: String
        if !invalidEffective.isEmpty {
            date = "시행일 " + invalidEffective.joined(separator: ", ") + " (달력에 없는 날짜)"
        } else if effectiveDates.count > 1 {
            date = "시행일 상충 " + effectiveDates.joined(separator: " / ")
        } else {
            date = "시행일 " + (effective ?? "미확인")
        }
        return [grade, date, withdrawn ? "철회 의심" : "", corrected ? "정정 확인 필요" : "",
         quantities.prefix(8).joined(separator: " · ")].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static func decision(_ items: [KnowledgeEvidence], question: String) -> String? {
        let reviews = items.map(Self.init)
        if reviews.contains(where: \.withdrawn) { return "보류 · 철회·효력 상실 표시가 있습니다. 유효한 공지를 선택하세요." }
        if reviews.contains(where: \.corrected) { return "보류 · 정정 공지와 적용 판본을 먼저 대조하세요." }
        let invalidDates = reviews.flatMap(\.invalidEffective)
        if !invalidDates.isEmpty { return "보류 · 시행일 \(invalidDates.joined(separator: ", "))은(는) 실제 달력에 없는 날짜입니다. 원문을 확인하세요." }
        if let own = reviews.first(where: { $0.effectiveDates.count > 1 }) {
            return "보류 · 한 문서에 서로 다른 시행일(\(own.effectiveDates.joined(separator: ", ")))이 있습니다. 적용 대상을 대조하세요."
        }
        let asksDate = ["시행", "적용", "발효", "날짜", "언제"].contains(where: { question.contains($0) }) || question.localizedCaseInsensitiveContains("effective")
        let allDates = Set(reviews.flatMap(\.effectiveDates))
        if asksDate, allDates.count > 1 { return "보류 · 문서마다 시행일이 다릅니다(\(allDates.sorted().joined(separator: ", "))). 적용 판본을 선택하세요." }
        if question.contains("패치") || question.localizedCaseInsensitiveContains("patch") {
            let named = Set(reviews.flatMap { products($0.text) })
            if named.count > 1 { return "보류 · 서로 다른 제품(\(named.sorted().joined(separator: ", ")))의 설치 기록과 영향 범위는 비교할 수 없습니다." }
            let versions = Set(reviews.flatMap { matches(#"(?:설치(?:된)?\s*(?:판본|버전)|installed version)\s*[:：]?\s*v?(\d+(?:\.\d+){1,3})(?![\w.\-])"#, $0.text, group: 1) })
            let bounds = Set(reviews.flatMap { matches(#"(?:영향|대상|affected)\s*[:：]?\s*v?\d+(?:\.\d+){1,3}\s*(?:이상|<=)\s*~?\s*v?\d+(?:\.\d+){1,3}\s*(?:미만|이하)"#, $0.text) })
            guard versions.count == 1, let version = versions.first, bounds.count == 1, let bound = bounds.first,
                  let installed = versionParts(version) else { return "보류 · 설치 판본 기록과 같은 제품의 영향 범위(예: 영향 1.0 이상 2.0 미만)를 추가하세요." }
            let range = matches(#"\d+(?:\.\d+){1,3}"#, bound).compactMap(versionParts)
            guard range.count == 2, range[0].lexicographicallyPrecedes(range[1]) else { return "보류 · 판본 범위를 확인하세요." }
            let inside = !installed.lexicographicallyPrecedes(range[0]) && (installed.lexicographicallyPrecedes(range[1]) || (bound.hasSuffix("이하") && installed == range[1]))
            return "설치 \(version) · \(bound) · 숫자 범위 \(inside ? "안" : "밖") · 제품·빌드 일치와 적용 여부는 별도 확인"
        }
        let values = Set(reviews.filter { !$0.quantityKeys.isEmpty }.map { $0.quantityKeys })
        if values.count > 1 { return "보류 · 수치가 상충합니다. 단위·대상·시행일을 대조하세요." }
        return nil
    }

    private static func versionParts(_ text: String) -> [Int]? {
        let fields = text.split(separator: ".")
        let numbers = fields.compactMap { Int($0) }
        guard fields.count == numbers.count, (2...4).contains(fields.count) else { return nil }
        return numbers + Array(repeating: 0, count: 4 - fields.count)
    }
}

extension KnowledgeEvidenceQuestion {
    struct Sentence: Identifiable {
        let id: Int
        let text: String
        let citations: [Int]
    }

    // A substring is not a quote if it crops a decimal, sign or version:
    // "4시간" must never validate against "24시간".
    static func supports(_ sentence: String, in passage: String) -> Bool {
        guard !sentence.isEmpty else { return false }
        var start = passage.startIndex
        while start < passage.endIndex, let range = passage.range(of: sentence, options: .literal, range: start..<passage.endIndex) {
            let before = range.lowerBound == passage.startIndex ? nil : passage[passage.index(before: range.lowerBound)]
            let after = range.upperBound == passage.endIndex ? nil : passage[range.upperBound]
            let croppedStart = sentence.first?.isNumber == true && before.map { $0.isNumber || ".,-−+".contains($0) } == true
            let croppedEnd = sentence.last?.isNumber == true && after.map { $0.isNumber || ".,".contains($0) } == true
            if !croppedStart && !croppedEnd { return true }
            start = range.upperBound
        }
        return false
    }

    func sentences(_ answer: Answer) -> [Sentence] {
        var result: [Sentence] = []
        let tokenizer = NLTokenizer(unit: .sentence)
        for line in answer.answer.split(whereSeparator: \.isNewline) {
            let text = String(line)
            tokenizer.string = text
            tokenizer.enumerateTokens(in: text.startIndex..<text.endIndex) { range, _ in
                let sentence = text[range].trimmingCharacters(in: .whitespacesAndNewlines)
                // Citation numbers are 1-based and come from model output: ignore out-of-range and repeated ones.
                var seen = Set<Int>()
                let references = answer.citations.filter {
                    $0 > 0 && $0 <= evidence.count && seen.insert($0).inserted && Self.supports(sentence, in: evidence[$0 - 1].hit.text)
                }
                if !sentence.isEmpty { result.append(Sentence(id: result.count, text: sentence, citations: references)) }
                return true
            }
        }
        return result
    }
}
