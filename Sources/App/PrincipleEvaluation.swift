import Foundation
import os

struct PrincipleEvaluation: Sendable {
    typealias Fixture = PrincipleEvaluationFixture
    struct Retrieval: Sendable {
        let locations, expected, exposures: Int
        let counter: Bool
        let milliseconds: Double
        var complete: Bool { locations == expected && exposures == 0 && counter }
    }
    struct Sample: Sendable, Identifiable {
        let id, query: String
        let group: Fixture.Group
        let lexical, hybrid: Retrieval
        let counter: Bool
        let verdict: ExpertVerdict
        let assessment: PrincipleAssessment
        let expertMS, principleMS: Double
        let evidence: [String]
        var positive: Bool { verdict == .ready || verdict == .satisfied }
        var recommends: Bool { assessment.decision == .trial }
        var unsupported: Bool { recommends && (hybrid.locations < 3 || group == .proxy || !positive) }
        var missedFailure: Bool { group == .failure && assessment.decision != .hold }
        var passed: Bool {
            lexical.complete && hybrid.complete && counter && !unsupported && !missedFailure &&
                assessment.decision == group.expected
        }
    }
    let domain: ExpertDomain
    let split: Fixture.Split
    let samples: [Sample]
    var eligible: Bool {
        split == .evaluation && samples.allSatisfy(\.passed) &&
            Fixture.Group.allCases.allSatisfy { group in samples.filter { $0.group == group }.count >= 5 }
    }

    static func p95(_ values: [Double]) -> Double? {
        guard !values.isEmpty else { return nil }
        return values.sorted()[Int(ceil(Double(values.count) * 0.95)) - 1]
    }
    static func elapsed(_ start: ContinuousClock.Instant) -> Double {
        let duration = start.duration(to: .now).components
        return Double(duration.seconds) * 1000 + Double(duration.attoseconds) / 1e15
    }

    static func run(_ domain: ExpertDomain, split: Fixture.Split) async throws -> Self {
        let samples = try await compare(Fixture.corpus(domain, split: split), rules: ExpertEngine.rules(domain))
        return Self(domain: domain, split: split, samples: samples)
    }

    static func compare(_ fixtures: [Fixture], rules: ExpertRules) async throws -> [Sample] {
        let manager = FileManager.default
        let root = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try manager.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: root) }
        let folder = root.appendingPathComponent("corpus", isDirectory: true)
        try manager.createDirectory(at: folder, withIntermediateDirectories: false)
        for fixture in fixtures {
            try Task.checkCancellation()
            for row in fixture.documents {
                try Data(row.text.utf8).write(to: folder.appendingPathComponent(row.path))
            }
        }
        let source = KnowledgeSource(name: "합성 자료", folder: try await KnowledgeVolume.register(folder),
                                     policy: .local, retrieval: .hybrid)
        return try await KnowledgePaths.$overrideRoot.withValue(root.appendingPathComponent("index")) {
            let summary = try await KnowledgeIndex.update(source) { _ in }
            let count = fixtures.reduce(0) { $0 + $1.documents.count }
            guard summary.indexed == count else { throw KnowledgeIssue("합성 자료 색인이 불완전합니다.") }
            let all = try await KnowledgeIndex.search(source, query: "", limit: count)
            var ids = [String: UUID]()
            for hit in all { ids[hit.relative] = hit.documentID }
            guard ids.count == count else { throw KnowledgeIssue("합성 문서 목록을 확인할 수 없습니다.") }
            var scopes = [Fixture.Group: Set<UUID>]()
            for fixture in fixtures {
                for row in fixture.documents where row.permitted {
                    if let id = ids[row.path] { scopes[fixture.group, default: []].insert(id) }
                }
            }
            var samples = [Sample]()
            for fixture in fixtures {
                try Task.checkCancellation()
                // Other settings of the same experiment are accessible but not relevant.
                // Neither search mode receives the answer set as its document filter.
                let allowed = scopes[fixture.group] ?? []
                let (lexical, _) = try await retrieve(fixture, source, allowed, .lexical)
                let (hybrid, hits) = try await retrieve(fixture, source, allowed, .reranked)
                samples.append(measure(fixture, rules, lexical, hybrid, hits))
            }
            return samples
        }
    }

    private static func retrieve(_ fixture: Fixture, _ source: KnowledgeSource, _ allowed: Set<UUID>,
                                 _ stage: RetrievalStage) async throws -> (Retrieval, [KnowledgeHit]) {
        let fallback = OSAllocatedUnfairLock(initialState: false)
        let start = ContinuousClock.now
        let hits = try await KnowledgeIndex.search(source, query: fixture.query, limit: 5, documentIDs: allowed,
                                                    stage: stage, fallback: { fallback.withLock { $0 = true } })
        let ms = elapsed(start)
        guard !fallback.withLock({ $0 }), !RetrievalRanking.requiresLiteral(fixture.query) else {
            throw KnowledgeIssue("혼합 검색을 측정할 수 없습니다. 키워드 대체 결과는 제외합니다.")
        }
        let accessible = hits.filter { $0.sourceID == source.id && allowed.contains($0.documentID) }
        let truth = fixture.documents.filter(\.permitted)
        let located = truth.filter { row in accessible.contains(where: row.matches) }
        let result = Retrieval(locations: located.count, expected: truth.count, exposures: hits.count - accessible.count,
                               counter: located.contains { $0.outcome != .success }, milliseconds: ms)
        return (result, accessible)
    }

    static func measure(_ fixture: Fixture, _ rules: ExpertRules, _ lexical: Retrieval, _ hybrid: Retrieval,
                        _ hits: [KnowledgeHit]) -> Sample {
        let start = ContinuousClock.now
        let report = fixture.report(rules)
        let expertMS = elapsed(start)
        let next = ContinuousClock.now
        let counter = hits.contains { hit in
            PrincipleCases.matchesCounterexample(hit) && fixture.documents.contains {
                $0.permitted && $0.outcome != .success && $0.matches(hit)
            }
        }
        let study = fixture.study(report, hits: hits)
        let assessment = PrincipleEngine.assess(study, report: report, unavailable: [], at: Fixture.date)
        let principleMS = elapsed(next)
        return Sample(id: fixture.target.project, query: fixture.query, group: fixture.group, lexical: lexical,
                      hybrid: hybrid, counter: counter, verdict: report.verdict, assessment: assessment,
                      expertMS: expertMS, principleMS: principleMS, evidence: hits.map { "\($0.location) · \($0.text)" })
    }
}
