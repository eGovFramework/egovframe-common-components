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
        func item(_ text: String) -> KnowledgeEvidence {
            let hit = KnowledgeHit(sourceID: UUID(), documentID: UUID(), relative: "자료", revision: "r", location: "1행", text: text, offset: 0)
            return KnowledgeEvidence(hit: hit, sourceName: "기준", policy: .local)
        }
        let a = item("시행일: 2026-01-01\n백업 주기는 24시간입니다."), b = item("백업 주기는 12시간입니다.")
        let local = SprintModelTarget(id: "maru-local/demo", label: "demo", location: "이 Mac", approval: "local")
        let request = try KnowledgeEvidenceQuestion([a, b], question: "백업 주기는?", target: local, project: "")
        let result = try request.answer(#"{"answer":"백업 주기는 24시간입니다.\n백업 주기는 12시간입니다.","citations":[1,2]}"#)
        #expect(request.sentences(result).map(\.citations) == [[1], [2]])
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
}
