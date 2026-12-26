import Foundation
import Darwin

enum RetrievalStage: String, CaseIterable, Sendable {
    case lexical = "기존 FTS", hybrid = "혼합", reranked = "재정렬"
}

struct RetrievalEvaluation: Sendable {
    struct Sample: Sendable {
        let rank: Int?
        let validCitation: Bool?
        let abstained: Bool?
        let elapsedMS: Double
    }

    private(set) var samples: [RetrievalStage: [Sample]] = [:]
    private(set) var bytes: Int64 = 0
    private(set) var peakMemory: Int64 = 0

    mutating func record(_ next: Self) {
        for (stage, values) in next.samples { samples[stage, default: []].append(contentsOf: values) }
        bytes = next.bytes
        peakMemory = max(peakMemory, next.peakMemory)
    }

    func summary(_ stage: RetrievalStage) -> String {
        let observations = samples[stage] ?? []
        let durations = observations.map(\.elapsedMS).sorted()
        let expected = observations.filter { $0.abstained == nil }
        let valid = expected.compactMap(\.validCitation)
        let abstentions = observations.compactMap(\.abstained)
        let rank = observations.last?.rank.map(String.init) ?? "–"
        let p95 = durations.isEmpty ? 0 : durations[Int(ceil(Double(durations.count) * 0.95)) - 1]
        return "\(stage.rawValue) · 재현@5 \(expected.filter { $0.rank != nil }.count)/\(expected.count) · 이번 첫 순위 \(rank) · 첫 인용 정답 \(valid.filter { $0 }.count)/\(valid.count) · 보류 \(abstentions.filter { $0 }.count)/\(abstentions.count) · p95 \(Int(p95.rounded())) ms"
    }

    static func measure(_ source: KnowledgeSource, query: String, expected: KnowledgeHit?,
                        since: Date? = nil, format: String = "", ids: Set<UUID>? = nil) async throws -> Self {
        guard source.usesHybrid, !query.allSatisfy(\.isWhitespace) else { throw KnowledgeIssue("혼합 색인과 검색어를 확인하세요.") }
        if let expected { _ = try await KnowledgeIndex.validate(expected, source: source) }
        var result = Self()
        for stage in RetrievalStage.allCases {
            let start = ContinuousClock.now
            let hits = try await KnowledgeIndex.search(source, query: query, limit: 5, since: since, format: format,
                                                       documentIDs: ids, stage: stage)
            let duration = start.duration(to: .now).components
            let ms = Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
            let rank = expected.flatMap { hits.firstIndex(of: $0).map { $0 + 1 } }
            let first = hits.first
            if let first { _ = try await KnowledgeIndex.validate(first, source: source) }
            result.samples[stage] = [Sample(rank: rank, validCitation: expected.map { $0 == first },
                                            abstained: expected == nil ? hits.isEmpty : nil, elapsedMS: ms)]
        }
        if let expected { _ = try await KnowledgeIndex.validate(expected, source: source) }
        result.bytes = try KnowledgeIndexDatabase(source, writing: false)?.size() ?? 0
        var usage = rusage()
        if getrusage(RUSAGE_SELF, &usage) == 0 { result.peakMemory = Int64(usage.ru_maxrss) }
        return result
    }
}
