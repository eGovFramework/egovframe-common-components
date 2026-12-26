import Foundation
import Testing
@testable import MaruWorkbench

@MainActor struct ExpertReferencesTests {
    private func index(_ folder: URL, query: String) async throws -> (KnowledgeSource, KnowledgeEvidence) {
        let source = KnowledgeSource(name: "검증 자료", folder: try await KnowledgeVolume.register(folder), policy: .any)
        var catalog = KnowledgeCatalog()
        try catalog.put(source)
        try KnowledgeCatalogFile(directory: KnowledgePaths.root).write(catalog, replacing: KnowledgeCatalog())
        _ = try await KnowledgeIndex.update(source) { _ in }
        let matches = try await KnowledgeIndex.search(source, query: query, limit: 1)
        let hit = try #require(matches.first)
        return (source, KnowledgeEvidence(hit: hit, sourceName: source.name, policy: source.policy))
    }

    private func local(_ body: (KnowledgeSource, KnowledgeEvidence, URL) async throws -> Void) async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = base.appendingPathComponent("Docs")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let file = folder.appendingPathComponent("private-report.md")
        try Data((String(repeating: "a", count: 900) + "실제검사결과").utf8).write(to: file)
        try await KnowledgePaths.$overrideRoot.withValue(base.appendingPathComponent("local")) {
            let (source, item) = try await index(folder, query: "실제검사결과")
            try await body(source, item, file)
        }
    }

    @Test func changedReceiptNeedsExplicitReplacementWithoutDroppingOtherSelections() {
        let source = UUID(), document = UUID()
        func item(_ revision: String, offset: Int = 0, from id: UUID? = nil) -> KnowledgeEvidence {
            let hit = KnowledgeHit(sourceID: id ?? source, documentID: document, relative: "tests.txt",
                                   revision: revision, location: "1행", text: revision, offset: offset)
            return KnowledgeEvidence(hit: hit, sourceName: "검사", policy: .local)
        }
        let old = item("failed"), replacement = item("passed"), other = item("stable", from: UUID())
        let session = ExpertSession()
        session.select(old, enabled: true)
        session.select(other, enabled: true)
        let basket = [replacement, other]
        session.reconcileEvidence(basket)
        #expect(session.matchesSelection([other], in: basket))
        #expect(!session.matchesSelection([old, other], in: basket))
        #expect(session.replacement(for: replacement) == ExpertReference(old))
        #expect(session.replacement(for: other) == nil)
        #expect(session.replacement(for: item("passed", offset: 1)) == nil)
        session.select(replacement, enabled: true)
        #expect(session.matchesSelection(basket, in: basket))
        #expect(session.unavailableEvidence.isEmpty)
        session.restoreEvidence([ExpertReference(old)], from: basket)
        #expect(session.selectedEvidence.isEmpty)
        #expect(!session.matchesSelection([replacement], in: basket))
        session.clearEvidence()
        #expect(session.replacement(for: replacement) == nil)
    }

    @Test func exactPassageAfterReopeningWithoutBasket() async throws {
        try await local { source, item, file in
            let data = try JSONEncoder().encode(ExpertReference(item))
            let json = String(decoding: data, as: UTF8.self)
            #expect(!json.contains(file.lastPathComponent))
            #expect(!json.contains("실제검사결과"))
            let reference = try JSONDecoder().decode(ExpertReference.self, from: data)
            try #require(reference.offset > 0)
            let library = KnowledgeStore()
            let restored = try await reference.resolve(in: library)
            #expect(restored == item)
            #expect(library.evidence.isEmpty)
            let missing = ExpertReference(sourceID: source.id, documentID: reference.documentID,
                                          revision: reference.revision, offset: Int.max, location: reference.location)
            await #expect(throws: KnowledgeIssue.self) { try await missing.resolve(in: library) }
            try await KnowledgeIndex.clear(source)
            await #expect(throws: KnowledgeIssue.self) { try await reference.resolve(in: library) }
        }
    }

    @Test func trialReferenceMustReproduceTheRecordedMeasurement() async throws {
        let target = ExpertTarget(domain: .image, project: "sample", projectID: "", commit: "v1", build: "", environment: "QA")
        let time = Date(timeIntervalSince1970: 1_700_000_000)
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let folder = root.appendingPathComponent("docs")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let text = "WB1 \(target.fingerprint) profile \(ISO8601DateFormatter().string(from: time)) P3,P3,RGB,RGB,1"
        try Data(text.utf8).write(to: folder.appendingPathComponent("checks.txt"))
        try await KnowledgePaths.$overrideRoot.withValue(root.appendingPathComponent("local")) {
            let (_, item) = try await index(folder, query: "WB1")
            let recorded = try #require(ExpertReceipt.facts(item, target: target, at: time).first)
            let forged = ExpertFact(target: target, ruleID: recorded.ruleID, state: .pass, observed: recorded.observed,
                                    date: time, reference: recorded.reference)
            let checked = await ExpertReference.revalidated([recorded, forged], in: KnowledgeStore())
            #expect(checked[0].state == .fail)
            #expect(checked[1].state == .unknown)
        }
    }

    @Test func changedRevisionAndSameNameReplacementInvalidateOnlyLinkedFacts() async throws {
        try await local { source, item, file in
            let library = KnowledgeStore()
            let reference = ExpertReference(item)
            let target = ExpertTarget(domain: .release, project: "project", projectID: "id", commit: "abc", build: "1", environment: "qa")
            let fact = ExpertFact(target: target, ruleID: "test", state: .pass, observed: "통과", date: Date(), reference: reference)
            let probe = ExpertFact(target: target, ruleID: "check", state: .fail, observed: "실패", date: fact.date)
            let original = try Data(contentsOf: file)
            try Data(repeating: 98, count: original.count).write(to: file)
            let invalid = await ExpertReference.revalidated([fact, probe], in: library)
            #expect(invalid[0].state == .unknown)
            #expect(invalid[0].reference == reference)
            #expect(invalid[1] == probe)
            _ = try await KnowledgeIndex.update(source) { _ in }
            await #expect(throws: KnowledgeIssue.self) { try await reference.resolve(in: library) }
            try original.write(to: file)
            _ = try await KnowledgeIndex.update(source) { _ in }
            let restored = await ExpertReference.revalidated([fact, invalid[0]], in: library)
            #expect(restored == [fact, invalid[0]])
            try original.write(to: file, options: .atomic)
            await #expect(throws: KnowledgeIssue.self) { try await reference.resolve(in: library) }
            _ = try await KnowledgeIndex.update(source) { _ in }
            await #expect(throws: KnowledgeIssue.self) { try await reference.resolve(in: library) }
        }
    }

    @Test func revokedAccessAndChangedTransmissionPolicy() async throws {
        try await local { source, item, file in
            let reference = ExpertReference(item)
            let library = KnowledgeStore()
            let fm = FileManager.default
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
            await #expect(throws: (any Error).self) { try await reference.resolve(in: library) }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            let catalog = KnowledgeCatalogFile(directory: KnowledgePaths.root)
            var updated = library.catalog
            var restricted = source
            restricted.policy = .blocked
            try updated.put(restricted)
            try catalog.write(updated, replacing: library.catalog)
            await #expect(throws: KnowledgeIssue.self) { try await reference.resolve(in: library) }
            let reopened = KnowledgeStore()
            let current = try await reference.resolve(in: reopened)
            #expect(current.policy == .blocked)
            reopened.pause(restricted)
            await #expect(throws: KnowledgeIssue.self) { try await reference.resolve(in: reopened) }
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MARU_KNOWLEDGE_SMB_FIXTURE"] != nil))
    func mountedSMBPassageAfterReopening() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["MARU_KNOWLEDGE_SMB_FIXTURE"])
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        try await KnowledgePaths.$overrideRoot.withValue(root) {
            let (source, item) = try await index(URL(fileURLWithPath: path, isDirectory: true), query: "인증서")
            try #require(source.folder.network)
            let reference = ExpertReference(item)
            let restored = try await reference.resolve(in: KnowledgeStore())
            #expect(restored.hit.relative == "renew.md")
            #expect(restored == item)
        }
    }
}
