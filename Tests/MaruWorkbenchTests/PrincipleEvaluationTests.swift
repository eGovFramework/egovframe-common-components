import Foundation
import Testing
@testable import MaruWorkbench

struct PrincipleEvaluationTests {
    typealias Fixture = PrincipleEvaluationFixture

    @Test(arguments: ExpertDomain.allCases)
    func heldOutCasesHaveIndependentTargetsAndSources(_ domain: ExpertDomain) {
        let writing = Fixture.corpus(domain, split: .construction)
        let heldOut = Fixture.corpus(domain, split: .evaluation)
        let writingTexts = Set(writing.flatMap { $0.documents.map(\.text) })
        #expect(Set(writing.map(\.target)).isDisjoint(with: heldOut.map(\.target)))
        #expect(writingTexts.isDisjoint(with: heldOut.flatMap { $0.documents.map(\.text) }))
        for group in Fixture.Group.allCases {
            let rows = heldOut.filter { $0.group == group }
            #expect(Set(rows.map(\.query)).count >= 5)
        }
    }

    @Test func comparesRealRetrievalAndDecisionsWithoutUsingTheParentIndex() async throws {
        let domain = ExpertDomain.development
        let corpus = Fixture.corpus(domain, split: .evaluation)
        let selected = try Fixture.Group.allCases.map { group in
            try #require(corpus.first { $0.group == group })
        }
        let otherSetting = try #require(corpus.last { $0.group == .success })
        let untouched = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: untouched) }
        let samples = try await KnowledgePaths.$overrideRoot.withValue(untouched) {
            try await PrincipleEvaluation.compare(selected + [otherSetting], rules: ExpertEngine.rules(domain))
        }
        #expect(!FileManager.default.fileExists(atPath: untouched.path))
        #expect(samples.allSatisfy { $0.lexical.complete && $0.hybrid.complete && $0.counter })
        #expect(samples.allSatisfy { $0.assessment.decision == $0.group.expected })
        let proxy = try #require(samples.first { $0.group == .proxy })
        #expect(proxy.verdict == .satisfied)
        #expect(proxy.evidence.contains { $0.contains("RPC 세션 유지") })
        #expect(proxy.assessment.decision == .insufficient)
        #expect(samples.first { $0.group == .changed }?.verdict == .insufficient)
        #expect(samples.first { $0.group == .failure }?.verdict == .blocked)
        #expect(samples.first { $0.group == .missing }?.hybrid.locations == 2)
        #expect(!PrincipleEvaluation(domain: domain, split: .evaluation, samples: samples).eligible)
    }

    @Test func nearestRankDoesNotInventUnmeasuredDurations() {
        #expect(PrincipleEvaluation.p95([]) == nil)
        #expect(PrincipleEvaluation.p95([1000] + (1...19).map { Double($0) }) == 19)
        #expect(PrincipleEvaluation.p95([80, 1, 2]) == 80)
    }
}
