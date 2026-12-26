import Accelerate
import Foundation
import NaturalLanguage

enum RetrievalMode: String, Codable, CaseIterable {
    case keyword = "기존 키워드"
    case hybrid = "혼합 검색"
    case vault = "원격 검색 연결"
    static let vaultContract = "Vault 계약 미확인 · 검색 서비스 이름만 확인됨. 검색 방식·문서 ID·판본·원문 위치·접근 필터·삭제 전파가 증명되지 않아 원격 요청·인용·SMB 병합을 차단합니다. 등록한 폴더의 로컬 키워드 검색만 사용합니다."
}

// An encoder belongs to a single DB connection. Language-specific system models
// occupy disjoint channels; the shared channel carries cross-language concepts
// and character features, even on machines without installed NL assets.
struct RetrievalEncoder {
    private let korean = NLEmbedding.sentenceEmbedding(for: .korean)
    private let english = NLEmbedding.sentenceEmbedding(for: .english)
    private static let width = 512
    var revision: String {
        "structure2:concept2:ko\(korean?.revision ?? 0):en\(english?.revision ?? 0):\(dimension)"
    }
    var dimension: Int { Self.width + (korean?.dimension ?? 0) + (english?.dimension ?? 0) }
    static let label = "Maru 다국어 개념·문자 v2 + 설치된 macOS 문장 임베딩(한·영)"
    private static let concepts = [
        ["백업", "예비 사본", "안전 사본", "backup", "back up"], ["복구", "복원", "되돌리", "restore", "recovery"],
        ["간격", "주기", "빈도", "얼마나 자주", "frequency", "interval"], ["갱신", "연장", "renew"],
        ["인증서", "certificate"], ["취약점", "보안 결함", "vulnerability"], ["패치", "보안 업데이트", "patch"],
        ["정전", "전원 장애", "전력 중단", "power outage"], ["오류", "에러", "실패", "error", "failure"],
        ["장애", "중단", "먹통", "outage"], ["디스크", "저장 공간", "저장공간", "스토리지", "disk", "storage"],
        ["삭제", "제거", "지우기", "delete", "remove"], ["속도", "성능", "지연", "latency", "performance"],
        ["권한", "접근 제어", "permission", "access control"], ["암호", "비밀번호", "password"],
        ["설치", "install"], ["버전", "판본", "version"], ["가격", "비용", "요금", "cost", "price"],
        ["규정", "지침", "정책", "policy", "guideline"], ["배터리", "전지", "battery"],
        ["매일", "하루마다", "일일", "daily"], ["매주", "주간", "weekly"], ["매월", "월별", "monthly"]
    ]

    func encode(_ text: String) -> [Float] {
        let normalized = text.precomposedStringWithCanonicalMapping.lowercased()
        var values = [Float](repeating: 0, count: dimension)
        for (index, forms) in Self.concepts.enumerated() where forms.contains(where: normalized.contains) {
            values[index] = 4
        }
        var hasKorean = false, hasEnglish = false
        for word in normalized.split(whereSeparator: { !$0.isLetter && !$0.isNumber }) {
            var previous: UInt32 = 0
            for scalar in word.unicodeScalars {
                let value = scalar.value
                hasKorean = hasKorean || (0xac00...0xd7a3).contains(value)
                hasEnglish = hasEnglish || (97...122).contains(value)
                if previous != 0 || word.utf8.count == scalar.utf8.count {
                    let hash = (previous &* 16777619 ^ value) &* 2654435761
                    values[32 + Int(hash % UInt32(Self.width - 32))] = hash & 0x80000000 == 0 ? 0.45 : -0.45
                }
                previous = value
            }
        }
        func append(_ model: NLEmbedding?, at offset: Int) {
            guard let model, let vector = model.vector(for: String(normalized.prefix(512))),
                  vector.count == model.dimension else { return }
            let length = sqrt(vector.reduce(0) { $0 + $1 * $1 })
            guard length.isFinite, length > 0 else { return }
            for i in vector.indices { values[offset + i] = Float(2 * vector[i] / length) }
        }
        if hasKorean { append(korean, at: Self.width) }
        if hasEnglish { append(english, at: Self.width + (korean?.dimension ?? 0)) }
        let norm = sqrt(vDSP.dot(values, values))
        if norm > 0 { vDSP.divide(values, norm, result: &values) }
        return values
    }
}

struct RetrievalRanking {
    typealias Candidate = KnowledgeIndexDatabase.Candidate
    let lexical: [Candidate]
    let semantic: [Candidate]
    let query: String

    // Never broaden a part number, version, CVE or error code by proximity.
    static func requiresLiteral(_ query: String) -> Bool {
        let term = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return term.count == 1 || term.contains { $0.isNumber || $0 == "_" || $0 == "-" } ||
            (term.count <= 5 && term.allSatisfy { $0.isASCII && $0.isUppercase })
    }

    func ranked(rerank: Bool) -> [Candidate] {
        let terms = query.lowercased().split(whereSeparator: \.isWhitespace)
        var scores: [String: Double] = [:]
        var rows: [Candidate] = []
        for list in [lexical, semantic] {
            for (rank, row) in list.enumerated() {
                if scores[row.hit.id] == nil { rows.append(row) }
                scores[row.hit.id, default: 0] += 1 / Double(60 + rank + 1)
            }
        }
        rows.sort { scores[$0.hit.id, default: 0] > scores[$1.hit.id, default: 0] }
        if rerank {
            let end = min(32, rows.count)
            for row in rows.prefix(end) {
                let body = row.hit.text.lowercased(), title = row.hit.relative.lowercased()
                let coverage = terms.filter { body.contains($0) || title.contains($0) }.count
                scores[row.hit.id, default: 0] += 0.02 * Double(coverage) / Double(max(1, terms.count))
                if body.contains(query.lowercased()) { scores[row.hit.id, default: 0] += 0.01 }
            }
            rows[..<end].sort { scores[$0.hit.id, default: 0] > scores[$1.hit.id, default: 0] }
        }
        var seen: [UUID: Set<String>] = [:]
        return rows.filter { seen[$0.hit.documentID, default: []].insert($0.hit.text).inserted }
    }
}
