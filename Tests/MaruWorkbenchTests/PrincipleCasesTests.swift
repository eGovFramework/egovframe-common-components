import Combine
import Foundation
import Testing
@testable import MaruWorkbench

@MainActor struct PrincipleCasesTests {
    private func evidence(document: UUID = UUID(), revision: String, offset: Int = 0) -> KnowledgeEvidence {
        let hit = KnowledgeHit(sourceID: UUID(), documentID: document, relative: "trial.md", revision: revision,
                               location: "2행", text: "비교 관측", offset: offset)
        return KnowledgeEvidence(hit: hit, sourceName: "관측", policy: .local)
    }

    @Test func documentCopyAndReprintAreOneObservationEvenWhenBridgeComesLast() {
        let sha = String(repeating: "e", count: 64)
        let original = PrincipleCase(evidence(revision: sha))
        let independent = PrincipleCase(evidence(revision: "v1"))
        let reprint = PrincipleCase(evidence(revision: "v1"))
        var copy = PrincipleCase(evidence(revision: sha + ":structured"))
        copy.lineage = reprint.reference.documentID.uuidString
        var differentPassage = PrincipleCase(evidence(document: original.reference.documentID, revision: "new", offset: 1))
        differentPassage.lineage = "another label"
        #expect(PrincipleCases.groups([original, independent, reprint, differentPassage, copy]) ==
                [[original, reprint, differentPassage, copy], [independent]])
    }

    @Test func reselectionCannotInheritNotesOrVotesOrDropOtherCases() throws {
        let old = evidence(revision: "old"), other = evidence(revision: "other")
        var study = PrincipleStudy(projectID: "test")
        try PrincipleCases.select(old, replacing: nil, in: &study)
        try PrincipleCases.select(other, replacing: nil, in: &study)
        let id = study.cases[0].id, keep = study.cases[1]
        study.cases[0].result = "이전 판본의 관측"
        study.hypothesis.supporting = [id, keep.id]
        study.hypothesis.opposing = [id]
        let previous = study
        #expect(throws: KnowledgeIssue.self) { try PrincipleCases.select(other, replacing: id, in: &study) }
        #expect(study == previous)
        try PrincipleCases.select(evidence(revision: "new"), replacing: id, in: &study)
        #expect(study.cases[0].result.isEmpty && study.cases[0].id != id)
        #expect(study.cases[1] == keep)
        #expect(study.hypothesis.supporting == [keep.id] && study.hypothesis.opposing.isEmpty)
        PrincipleCases.remove(keep.id, from: &study)
        #expect(study.hypothesis.supporting.isEmpty && study.cases.count == 1)
    }

    private func registered(_ body: (KnowledgeStore, KnowledgeSource, URL) async throws -> Void) async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = base.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let rows = ["comparison 성공", "comparison 실패", "comparison 변화 없음\n| 단위 | 처리량 |\n| 분 | 4 |\n* 각주: 승인 건수만", "comparison 실패 · 정정"]
        for (index, row) in rows.enumerated() {
            try Data(row.utf8).write(to: folder.appendingPathComponent("trial-\(index).md"))
        }
        try await KnowledgePaths.$overrideRoot.withValue(base.appendingPathComponent("catalog")) {
            let source = KnowledgeSource(name: "실험", folder: try await KnowledgeVolume.register(folder), policy: .local)
            var catalog = KnowledgeCatalog()
            try catalog.put(source)
            let progress = try await KnowledgeIndex.update(source) { _ in }
            catalog.records[source.id] = KnowledgeRecord(completed: Date(), progress: progress)
            try KnowledgeCatalogFile(directory: KnowledgePaths.root).write(catalog, replacing: KnowledgeCatalog())
            let library = KnowledgeStore()
            library.refresh()
            for await pending in library.$reconnecting.values where !pending.contains(source.id) { break }
            try #require(library.connected[source.id] != nil)
            try await body(library, source, folder)
        }
    }

    @Test func lexicalCounterexamplesPreserveContextAndRespectProjectAndRevocation() async throws {
        try await registered { library, source, folder in
            var filter = KnowledgeFilter(query: "comparison", source: source.id, format: "md")
            let results = try await PrincipleCases.search(in: library, filter: filter, match: .counter, offset: 0)
            #expect(results.citations.count == 2 && results.skipped)
            let neutral = try #require(results.citations.first { $0.label.contains("trial-2.md") })
            let item = try await PrincipleCases.resolve(neutral.reference, policy: neutral.policy, in: library, filter: filter)
            #expect(item.hit.text.contains("| 분 | 4 |\n* 각주: 승인 건수만"))
            #expect(library.setMark(item.hit, KnowledgeMark(sourceID: source.id, project: "P")))
            filter.project = "P"
            let scoped = try await PrincipleCases.search(in: library, filter: filter, match: .counter, offset: 0)
            #expect(scoped.citations.map(\.reference) == [neutral.reference])
            let file = KnowledgeCatalogFile(directory: KnowledgePaths.root)
            var updated = library.catalog
            updated.marks.removeAll()
            try file.write(updated, replacing: library.catalog)
            await #expect(throws: KnowledgeIssue.self) {
                try await PrincipleCases.search(in: library, filter: filter, match: .any, offset: 0)
            }
            try Data("comparison 성공".utf8).write(to: folder.appendingPathComponent("trial-2.md"))
            await #expect(throws: KnowledgeIssue.self) {
                try await PrincipleCases.resolve(neutral.reference, policy: neutral.policy, in: library)
            }
        }
    }

    @Test func noReuseOutsideSourceScopeOrAfterDisconnect() async throws {
        try await registered { library, source, _ in
            var filter = KnowledgeFilter(query: "comparison")
            let page = try await PrincipleCases.search(in: library, filter: filter, match: .any, offset: 0, limit: 1)
            #expect(page.more)
            let full = try await PrincipleCases.search(in: library, filter: filter, match: .success, offset: 0)
            let citation = try #require(full.citations.first)
            filter.source = UUID()
            let different = try await PrincipleCases.search(in: library, filter: filter, match: .any, offset: 0)
            #expect(different.citations.isEmpty)
            filter.source = source.id
            filter.modelScope = .any
            let remote = try await PrincipleCases.search(in: library, filter: filter, match: .any, offset: 0)
            #expect(remote.citations.isEmpty)
            filter.modelScope = nil
            library.pause(source)
            let disconnected = try await PrincipleCases.search(in: library, filter: filter, match: .any, offset: 0)
            #expect(disconnected.citations.isEmpty)
            await #expect(throws: KnowledgeIssue.self) {
                try await PrincipleCases.resolve(citation.reference, policy: citation.policy, in: library)
            }
        }
    }
}
