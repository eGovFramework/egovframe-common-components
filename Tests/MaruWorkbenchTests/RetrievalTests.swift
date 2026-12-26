import Foundation
import Testing
@testable import MaruWorkbench

struct RetrievalTests {
    private func fixture(_ body: (URL, KnowledgeSource) async throws -> Void) async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let root = base.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        try Data("# 지침\n백업 주기: 매일\n".utf8).write(to: root.appendingPathComponent("guide.md"))
        try Data("보안 공지 CVE-2025-1324".utf8).write(to: root.appendingPathComponent("public.txt"))
        let source = KnowledgeSource(name: "자료", folder: try await KnowledgeVolume.register(root), policy: .local, retrieval: .hybrid)
        try await KnowledgePaths.$overrideRoot.withValue(base.appendingPathComponent("index")) {
            try await body(root, source)
        }
    }

    @Test func sameRevisionBaselineAndPermissionPrefilter() async throws {
        try await fixture { root, source in
            _ = try await KnowledgeIndex.update(source) { _ in }
            let expected = try #require(try await KnowledgeIndex.search(source, query: "백업", limit: 5, stage: .lexical).first)
            let metrics = try await RetrievalEvaluation.measure(source, query: "예비 사본 간격", expected: expected)
            #expect(metrics.samples[.lexical]?.first?.rank == nil)
            #expect(metrics.samples[.hybrid]?.first?.rank == 1)
            #expect(metrics.samples[.reranked]?.first?.validCitation == true)
            let publicHit = try #require(try await KnowledgeIndex.search(source, query: "CVE-2025-1324", limit: 5).first)
            #expect(publicHit.relative == "public.txt")
            for stage in RetrievalStage.allCases {
                #expect(try await KnowledgeIndex.search(source, query: "CVE-2025-1325", limit: 5, stage: stage).isEmpty)
                #expect(try await KnowledgeIndex.search(source, query: "백", limit: 5, stage: stage).first == expected)
            }
            var revoked = source
            revoked.policy = .blocked
            await #expect(throws: KnowledgeIssue.self) { try await KnowledgeIndex.search(revoked, query: "백업", limit: 5) }
            await #expect(throws: KnowledgeIssue.self) { try await KnowledgeIndex.validate(expected, source: revoked) }
            let guide = root.appendingPathComponent("guide.md")
            try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: guide.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: guide.path) }
            await #expect(throws: (any Error).self) { try await KnowledgeIndex.search(source, query: "백업", limit: 5) }
            let allowed = try await KnowledgeIndex.search(source, query: "CVE-2025-1324", limit: 5, documentIDs: [publicHit.documentID])
            #expect(allowed == [publicHit])
            await #expect(throws: (any Error).self) { try await KnowledgeIndex.validate(expected, source: source) }
        }
    }

    @Test func keywordRollbackAndStaleVectorCannotReviveDeletedEvidence() async throws {
        try await fixture { root, source in
            var keyword = source
            keyword.retrieval = nil
            _ = try await KnowledgeIndex.update(keyword) { _ in }
            let baseline = try #require(try await KnowledgeIndex.search(keyword, query: "백업", limit: 1).first)
            _ = try await KnowledgeIndex.update(source) { _ in }
            let hit = try #require(try await KnowledgeIndex.search(source, query: "backup interval", limit: 1).first)
            #expect(hit.documentID == baseline.documentID)
            #expect(try await KnowledgeIndex.validate(baseline, source: keyword).lastPathComponent == "guide.md")
            try Data("새 정책: 수동 확인".utf8).write(to: root.appendingPathComponent("guide.md"))
            await #expect(throws: KnowledgeIssue.self) { try await KnowledgeIndex.validate(hit, source: source) }
            let report = try await KnowledgeIndex.update(source) { _ in }
            #expect(report.extracted == 1)
            #expect(try await KnowledgeIndex.search(source, query: "backup interval", limit: 5).allSatisfy { $0.revision != hit.revision })
            var paused = source
            paused.paused = true
            await #expect(throws: KnowledgeIssue.self) { try await KnowledgeIndex.search(paused, query: "정책", limit: 5) }
            try await KnowledgeIndex.clear(source)
            #expect(try await KnowledgeIndex.search(keyword, query: "공지", limit: 5).isEmpty)
            #expect(FileManager.default.fileExists(atPath: root.appendingPathComponent("guide.md").path))
        }
    }

    @Test func tableUnitFootnoteAndFencedCodeStayTogether() throws {
        let table = "| 항목 | 주기 (시간) |\n|---|---|\n" + String(repeating: "| 갱신 | 24 |\n", count: 100) + "※ 영업일 기준\n"
        let code = "```swift\n" + String(repeating: "let x = 42\n", count: 90) + "```\n"
        let pieces = try KnowledgeIndexExcerpt.extract(Data(("# 정책\n\n" + table + code).utf8), format: "md", structured: true)
        #expect(pieces.contains { $0.body == table && $0.location.contains("정책") })
        #expect(pieces.contains { $0.body == code && $0.location.contains("코드") })
    }

    @Test func groundedSentencesAndExpertHolds() throws {
        let item = evidence
        let a = item("시행일: 2026-01-01\n백업 주기는 24시간입니다."), b = item("백업 주기는 12시간입니다.")
        let local = SprintModelTarget(id: "maru-local/demo", label: "demo", location: "이 Mac", approval: "local")
        let request = try KnowledgeEvidenceQuestion([a, b], question: "백업 주기는?", target: local, project: "")
        let result = try request.answer(#"{"answer":"백업 주기는 24시간입니다.\n백업 주기는 12시간입니다.","citations":[1,2]}"#)
        #expect(request.sentences(result).map(\.citations) == [[1], [2]])
        let noisy = KnowledgeEvidenceQuestion.Answer(answer: result.answer, citations: [Int.min, 1, 1, 2, 3])
        #expect(request.sentences(noisy).map(\.citations) == [[1], [2]])
        #expect(throws: KnowledgeIssue.self) { try request.answer(#"{"answer":"백업 주기는 24시간입니다.","citations":[2]}"#) }
        #expect(throws: KnowledgeIssue.self) { try request.answer(#"{"answer":"4시간입니다.","citations":[1]}"#) }
        #expect(RetrievalReview(a).effective == "2026-01-01")
        #expect(RetrievalReview.decision([a, b], question: "주기")?.contains("상충") == true)
        #expect(item("철회된 지침").exclusion(for: local) != nil)
        let advisory = item("영향 1.2 이상 1.10 미만")
        #expect(RetrievalReview.decision([advisory], question: "패치")?.contains("보류") == true)
        #expect(RetrievalReview.decision([advisory, item("설치 판본 1.9")], question: "패치")?.contains("범위 안") == true)
        #expect(RetrievalReview.decision([advisory, item("설치 판본 1.10")], question: "패치")?.contains("범위 밖") == true)
    }

    private func evidence(_ text: String) -> KnowledgeEvidence {
        let hit = KnowledgeHit(sourceID: UUID(), documentID: UUID(), relative: "자료", revision: "r", location: "1행", text: text, offset: 0)
        return KnowledgeEvidence(hit: hit, sourceName: "기준", policy: .local)
    }

    @Test func impossibleAndConflictingEffectiveDatesHold() {
        let impossible = RetrievalReview(evidence("시행일: 2026-02-30"))
        #expect(impossible.effective == nil)
        #expect(impossible.summary.contains("달력에 없는"))
        #expect(RetrievalReview.decision([evidence("시행일: 2027-02-29")], question: "주기")?.contains("달력") == true)
        #expect(RetrievalReview.decision([evidence("시행일: 2026-13-01")], question: "주기")?.contains("달력") == true)
        // 2028 is a leap year, 2100 is not.
        #expect(RetrievalReview(evidence("시행일: 2028-02-29")).effective == "2028-02-29")
        #expect(RetrievalReview(evidence("시행일: 2100-02-29")).effective == nil)
        let twice = evidence("시행일: 2026-01-01\n적용일: 2026-03-01")
        #expect(RetrievalReview(twice).summary.contains("시행일 상충"))
        #expect(RetrievalReview.decision([twice], question: "주기")?.contains("서로 다른 시행일") == true)
        // The same date written two ways is not a conflict.
        let same = evidence("시행일: 2026-01-01\n적용일: 2026년 1월 1일")
        #expect(RetrievalReview.decision([same], question: "주기") == nil)
        // Different documents may carry different dates unless the question is about the date.
        let early = evidence("시행일: 2026-01-01"), late = evidence("시행일: 2026-06-01")
        #expect(RetrievalReview.decision([early, late], question: "주기") == nil)
        #expect(RetrievalReview.decision([early, late], question: "시행일은 언제인가?")?.contains("시행일이 다릅니다") == true)
    }

    @Test func equivalentQuantitiesAreNotConflictsAndDatesAreNotQuantities() {
        #expect(RetrievalReview.decision([evidence("백업 60분마다"), evidence("백업 1시간마다")], question: "주기") == nil)
        #expect(RetrievalReview.decision([evidence("보관 1.5시간"), evidence("보관 90분")], question: "주기") == nil)
        #expect(RetrievalReview.decision([evidence("보관 7일"), evidence("보관 1주")], question: "주기") == nil)
        #expect(RetrievalReview.decision([evidence("보관 12개월"), evidence("보관 1년")], question: "주기") == nil)
        // Order and repetition do not matter.
        #expect(RetrievalReview.decision([evidence("24시간, 12시간, 24시간"), evidence("12시간 그리고 24시간")], question: "주기") == nil)
        #expect(RetrievalReview(evidence("24시간, 1일, 24시간")).quantities == ["24시간"])
        // Year/month/day numbers of a date are not quantities.
        #expect(RetrievalReview(evidence("시행일: 2026년 1월 1일 백업 24시간")).quantities == ["24시간"])
        #expect(RetrievalReview(evidence("2026-01-01부터 12월 5일까지 24시간")).quantities == ["24시간"])
        #expect(RetrievalReview.decision([evidence("시행일: 2026-01-01 백업 24시간"), evidence("2026년 3월 2일 백업 24시간")], question: "주기") == nil)
        // Genuinely different values, and units that are not exactly equal, still hold.
        #expect(RetrievalReview.decision([evidence("백업 24시간"), evidence("백업 12시간")], question: "주기")?.contains("상충") == true)
        #expect(RetrievalReview.decision([evidence("보관 1년"), evidence("보관 365일")], question: "주기")?.contains("상충") == true)
        #expect(RetrievalReview.decision([evidence("용량 1GB"), evidence("용량 1024MB")], question: "주기")?.contains("상충") == true)
    }

    @Test func patchComparisonHoldsForDifferentNamedProducts() {
        let advisory = evidence("제품: Alpha\n영향 1.2 이상 1.10 미만")
        #expect(RetrievalReview.decision([advisory, evidence("제품: Beta\n설치 판본 1.9")], question: "패치")?.contains("서로 다른 제품") == true)
        #expect(RetrievalReview.decision([advisory, evidence("제품: alpha\n설치 판본 1.9")], question: "패치")?.contains("범위 안") == true)
        #expect(RetrievalReview.decision([advisory, evidence("제품: ALPHA  설치 판본 1.10")], question: "패치")?.contains("범위 밖") == true)
        // Only one side naming a product keeps the existing numeric check with its manual-confirmation note.
        #expect(RetrievalReview.decision([advisory, evidence("설치 판본 1.9")], question: "패치")?.contains("제품·빌드 일치") == true)
    }
}
