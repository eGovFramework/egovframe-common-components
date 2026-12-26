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

    init(_ item: KnowledgeEvidence) {
        let body = item.hit.text
        text = body
        effective = Self.matches(#"(?:시행일|적용일|발효일|effective date)\s*[:：]?\s*(\d{4}[-./]\d{1,2}[-./]\d{1,2})"#, body, group: 1).first
        withdrawn = ["철회", "폐기됨", "효력 상실", "withdrawn", "revoked"].contains(where: body.localizedCaseInsensitiveContains)
        corrected = ["정정", "수정 공지", "erratum", "superseded"].contains(where: body.localizedCaseInsensitiveContains)
        grade = item.hit.revision.contains(":") && ["docx", "pptx", "hwpx", "png", "jpg"].contains((item.hit.relative as NSString).pathExtension.lowercased())
            ? "기존 추출문 · 인식 대조 필요" : "등록 원본 · 공신력 미확인"
        quantities = Self.matches(#"(?<![\d.])\d+(?:\.\d+)?\s*(?:시간|분|일|주|개월|년|회|개|GB|MB|ms|%)|매일|매주|매월"#, body)
    }

    private static func matches(_ pattern: String, _ text: String, group: Int = 0) -> [String] {
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive) else { return [] }
        return regex.matches(in: text, range: NSRange(text.startIndex..., in: text)).compactMap { result in
            Range(result.range(at: group), in: text).map { String(text[$0]) }
        }
    }

    var summary: String {
        [grade, "시행일 " + (effective ?? "미확인"), withdrawn ? "철회 의심" : "", corrected ? "정정 확인 필요" : "",
         quantities.prefix(8).joined(separator: " · ")].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    static func decision(_ items: [KnowledgeEvidence], question: String) -> String? {
        let reviews = items.map(Self.init)
        if reviews.contains(where: \.withdrawn) { return "보류 · 철회·효력 상실 표시가 있습니다. 유효한 공지를 선택하세요." }
        if reviews.contains(where: \.corrected) { return "보류 · 정정 공지와 적용 판본을 먼저 대조하세요." }
        if question.contains("패치") || question.localizedCaseInsensitiveContains("patch") {
            let versions = Set(reviews.flatMap { matches(#"(?:설치(?:된)?\s*(?:판본|버전)|installed version)\s*[:：]?\s*v?(\d+(?:\.\d+){1,3})(?![\w.\-])"#, $0.text, group: 1) })
            let bounds = Set(reviews.flatMap { matches(#"(?:영향|대상|affected)\s*[:：]?\s*v?\d+(?:\.\d+){1,3}\s*(?:이상|<=)\s*~?\s*v?\d+(?:\.\d+){1,3}\s*(?:미만|이하)"#, $0.text) })
            guard versions.count == 1, let version = versions.first, bounds.count == 1, let bound = bounds.first,
                  let installed = versionParts(version) else { return "보류 · 설치 판본 기록과 같은 제품의 영향 범위(예: 영향 1.0 이상 2.0 미만)를 추가하세요." }
            let range = matches(#"\d+(?:\.\d+){1,3}"#, bound).compactMap(versionParts)
            guard range.count == 2, range[0].lexicographicallyPrecedes(range[1]) else { return "보류 · 판본 범위를 확인하세요." }
            let inside = !installed.lexicographicallyPrecedes(range[0]) && (installed.lexicographicallyPrecedes(range[1]) || (bound.hasSuffix("이하") && installed == range[1]))
            return "설치 \(version) · \(bound) · 숫자 범위 \(inside ? "안" : "밖") · 제품·빌드 일치와 적용 여부는 별도 확인"
        }
        let values = Set(reviews.filter { !$0.quantities.isEmpty }.map { $0.quantities })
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
                let references = answer.citations.filter { Self.supports(sentence, in: evidence[$0 - 1].hit.text) }
                if !sentence.isEmpty { result.append(Sentence(id: result.count, text: sentence, citations: references)) }
                return true
            }
        }
        return result
    }
}
