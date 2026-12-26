import Combine
import CoreGraphics
import CoreText
import Foundation
import os
import Testing
@testable import MaruWorkbench

struct KnowledgeIndexTests {
    private func workspace(_ body: (URL, KnowledgeSource) async throws -> Void) async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("자료", isDirectory: true)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        let folder = try await KnowledgeVolume.register(root)
        try await KnowledgePaths.$overrideRoot.withValue(base.appendingPathComponent("local")) {
            try await body(root, KnowledgeSource(name: "자료", folder: folder))
        }
    }

    private func update(_ source: KnowledgeSource) async throws -> KnowledgeProgress {
        try await KnowledgeIndex.update(source) { _ in }
    }

    enum Resume: CaseIterable { case automatic, now, manual, revoked, newer, pause }

    @MainActor @Test(arguments: Resume.allCases)
    func deferredIndexRechecksTheStoreAtExecution(_ action: Resume) async throws {
        try await workspace { root, original in
            var source = original
            source.intervalMinutes = 15
            let id = source.id
            try Data("재개 확인".utf8).write(to: root.appendingPathComponent("sample.md"))
            let file = KnowledgeCatalogFile(directory: KnowledgePaths.root)
            var catalog = KnowledgeCatalog()
            try catalog.put(source)
            catalog.records[id] = KnowledgeRecord(completed: Date(timeIntervalSince1970: 1), progress: KnowledgeProgress())
            try file.write(catalog, replacing: KnowledgeCatalog())
            let ac = EnergyReading(supply: .ac, lowPower: false, thermal: .nominal)
            let budget = EnergyBudget(enabled: true, reading: ac)
            budget.beginInteraction()
            let store = KnowledgeStore(directory: KnowledgePaths.root, budget: budget)
            store.refresh()
            let requests = budget.$pending.compactMap { $0.first { $0.work == .index(id) }?.id }
                .first().timeout(.seconds(3), scheduler: DispatchQueue.main)
            let request = await requests.values.first { _ in true }
            let ticket = try #require(request)
            #expect(!store.busy.contains(id))
            #expect(try await KnowledgeIndex.search(source, query: "재개", limit: 1).isEmpty)
            switch action {
            case .automatic: budget.endInteraction()
            case .now: budget.runNow(id: ticket)
            case .manual: store.update(source)
            case .pause:
                store.pause(source)
                budget.runNow(id: ticket)
                budget.endInteraction()
                #expect(budget.pending.isEmpty && budget.running.isEmpty)
                #expect(store.connected[id] == nil)
                #expect(try file.read().sources.first?.paused == true)
                return
            case .revoked, .newer:
                var next = catalog
                if action == .revoked { next.enabled = false }
                else { next.records[id]?.completed = Date(timeIntervalSince1970: 2) }
                try file.write(next, replacing: catalog)
                budget.runNow(id: ticket)
                let failure = store.$status.compactMap { $0[id] }.filter { $0.contains("권한") }
                    .first().timeout(.seconds(3), scheduler: DispatchQueue.main)
                let refusal = await failure.values.first { _ in true }
                #expect(refusal != nil)
                #expect(try file.read() == next)
                #expect(try await KnowledgeIndex.search(source, query: "재개", limit: 1).isEmpty)
                budget.endInteraction()
                return
            }
            let completion = store.$catalog.compactMap { $0.records[id]?.progress.indexed }.filter { $0 == 1 }
                .first().timeout(.seconds(3), scheduler: DispatchQueue.main)
            let count = await completion.values.first { _ in true }
            #expect(count == 1)
            #expect(try await KnowledgeIndex.search(source, query: "재개", limit: 1).first?.relative == "sample.md")
            #expect(budget.pending.isEmpty && budget.running.isEmpty)
            if action != .automatic {
                #expect(budget.interactions == 1)
                budget.endInteraction()
            }
        }
    }

    @Test func pausedScanReleasesWriterWithoutRetiringUnseenFiles() async throws {
        try await workspace { root, source in
            let old = root.appendingPathComponent("previous.txt")
            try Data("기존 문서".utf8).write(to: old)
            _ = try await update(source)
            for n in 0..<70 {
                try Data("추가 문서".utf8).write(to: root.appendingPathComponent("file-\(n).txt"))
            }
            let paused = OSAllocatedUnfairLock(initialState: false)
            await #expect(throws: EnergyBudget.Paused.self) {
                try await KnowledgeIndex.update(source, checkpoint: {
                    if paused.withLock({ $0 }) { throw EnergyBudget.Paused() }
                }) { _ in paused.withLock { $0 = true } }
            }
            let prior = try await KnowledgeIndex.search(source, query: "기존", limit: 1)
            #expect(prior.first?.relative == old.lastPathComponent)
            let resumed = try await update(source)
            #expect(resumed.indexed == 71)
            #expect(resumed.extracted < 70)
            #expect(try await KnowledgeIndex.search(source, query: "추가", limit: 100).count == 70)
        }
    }

    @Test func normalizedLiteralSearchAndDocumentFilters() async throws {
        try await workspace { root, source in
            let path = root.appendingPathComponent("키체인_API.markdown")
            try Data("인증서갱신\nrenew_TLS(42)\n".decomposedStringWithCanonicalMapping.utf8).write(to: path)
            try Data("인증서갱신".utf8).write(to: root.appendingPathComponent("another.txt"))
            let summary = try await update(source)
            #expect(summary.indexed == 2)
            let hits = try await KnowledgeIndex.search(source, query: "갱신 renew_TLS(", limit: 2)
            let hit = try #require(hits.first)
            #expect(hit.location == "1–2행")
            #expect(hit.text.contains("renew_TLS(42)"))
            let byName = try await KnowledgeIndex.search(source, query: "키체인_api", limit: 1)
            #expect(byName.first?.id == hit.id)
            let filtered = try await KnowledgeIndex.search(source, query: "인증서".decomposedStringWithCanonicalMapping,
                                                           limit: 1, format: "md", documentIDs: [hit.documentID])
            #expect(filtered == [hit])
            let future = try await KnowledgeIndex.search(source, query: "", limit: 2, since: .distantFuture)
            #expect(future.isEmpty)
            let first = try await KnowledgeIndex.search(source, query: "갱", limit: 1)
            let second = try await KnowledgeIndex.search(source, query: "갱", limit: 1, offset: 1)
            #expect(Set((first + second).map(\.documentID)).count == 2)
            let injection = try await KnowledgeIndex.search(source, query: "\" OR *", limit: 5)
            #expect(injection.isEmpty)
            let validated = try await KnowledgeIndex.validate(hit, source: source)
            #expect(validated.lastPathComponent == path.lastPathComponent)
        }
    }

    @Test func identitySurvivesMoveButNotReplacementOrCopy() async throws {
        try await workspace { root, source in
            let a = root.appendingPathComponent("a.txt"), b = root.appendingPathComponent("b.txt")
            let moved = root.appendingPathComponent("moved.txt")
            let content = Data("same contents".utf8)
            try content.write(to: a)
            try content.write(to: b)
            _ = try await update(source)
            let original = try await KnowledgeIndex.search(source, query: "", limit: 3)
            let old = try #require(original.first { $0.relative == "a.txt" })
            #expect(Set(original.map(\.documentID)).count == 2)
            try FileManager.default.moveItem(at: a, to: moved)
            try content.write(to: a)
            try FileManager.default.removeItem(at: b)
            await #expect(throws: (any Error).self) { try await KnowledgeIndex.validate(old, source: source) }
            _ = try await update(source)
            let results = try await KnowledgeIndex.search(source, query: "same", limit: 5)
            #expect(results.count == 2)
            #expect(results.first { $0.relative == "moved.txt" }?.documentID == old.documentID)
            #expect(results.first { $0.relative == "a.txt" }?.documentID != old.documentID)
            try await KnowledgeIndex.clear(source)
            let cleared = try await KnowledgeIndex.search(source, query: "", limit: 1)
            #expect(cleared.isEmpty)
            #expect(try Data(contentsOf: moved) == content)
        }
    }

    @Test func clearingAndRebuildingPreservesCatalogKeysWithoutMergingHardLinks() async throws {
        try await workspace { root, source in
            let first = root.appendingPathComponent("one.txt")
            try Data("shared".utf8).write(to: first)
            try FileManager.default.linkItem(at: first, to: root.appendingPathComponent("two.txt"))
            try Data("separate".utf8).write(to: root.appendingPathComponent("three.txt"))
            _ = try await update(source)
            let before = try await KnowledgeIndex.search(source, query: "", limit: 10)
            #expect(Set(before.map(\.documentID)).count == 3)
            try await KnowledgeIndex.clear(source)
            _ = try await update(source)
            let after = try await KnowledgeIndex.search(source, query: "", limit: 10)
            #expect(Set(before) == Set(after))
        }
    }

    @Test func metadataPreviewAndFailuresNeverPublishStaleText() async throws {
        try await workspace { root, original in
            let file = root.appendingPathComponent("notes.md")
            try Data("old passage".utf8).write(to: file)
            var source = original
            source.exclusions = ["private"]
            let hidden = root.appendingPathComponent("private", isDirectory: true)
            try FileManager.default.createDirectory(at: hidden, withIntermediateDirectories: true)
            try Data("private".utf8).write(to: hidden.appendingPathComponent("hidden.txt"))
            _ = try await update(source)
            let old = try await KnowledgeIndex.search(source, query: "old", limit: 1)
            let hit = try #require(old.first)
            try Data([0xff, 0xff]).write(to: file)
            await #expect(throws: (any Error).self) { try await KnowledgeIndex.validate(hit, source: source) }
            let preview = try await KnowledgeIndex.preview(source)
            #expect(preview.indexed == 1)
            let partial = try await update(source)
            #expect(partial.failures.contains { $0.contains("UTF-8") })
            let stale = try await KnowledgeIndex.search(source, query: "", limit: 10)
            #expect(stale.isEmpty)
            try await KnowledgeIndex.clear(source)
            source.metadataOnly = true
            let metadata = try await update(source)
            #expect(metadata.indexed == 1)
            let results = try await KnowledgeIndex.search(source, query: "notes", limit: 1)
            let name = try #require(results.first)
            #expect(name.text.isEmpty)
            _ = try await KnowledgeIndex.validate(name, source: source)
        }
    }

    @Test func interruptedScanResumesWithoutDuplicatesOrLoss() async throws {
        try await workspace { root, source in
            for i in 0..<85 { try Data("base \(i)".utf8).write(to: root.appendingPathComponent("\(i).txt")) }
            let interrupted = Task {
                try await KnowledgeIndex.update(source) { progress in
                    if progress.indexed >= 64 { withUnsafeCurrentTask { $0?.cancel() } }
                }
            }
            await #expect(throws: CancellationError.self) { try await interrupted.value }
            let partial = try await KnowledgeIndex.search(source, query: "", limit: 100)
            #expect(!partial.isEmpty && partial.count < 85)
            let resumed = try await update(source)
            #expect(resumed.extracted == 85 - partial.count)
            let all = try await KnowledgeIndex.search(source, query: "base", limit: 100)
            #expect(all.count == 85)
            #expect(Set(all.map(\.relative)).count == 85)
            #expect(Set(partial.map(\.id)).isSubset(of: Set(all.map(\.id))))
            try Data("replaced".utf8).write(to: root.appendingPathComponent("7.txt"))
            let delta = try await update(source)
            #expect(delta.extracted == 1)
            let changed = try await KnowledgeIndex.search(source, query: "replaced", limit: 1)
            #expect(changed.first?.relative == "7.txt")
            let previous = try await KnowledgeIndex.search(source, query: "base", limit: 100)
            #expect(previous.count == 84)
        }
    }

    @Test func textPDFCarriesPageWhileScannedAndDamagedPDFsAreRejected() throws {
        let bytes = NSMutableData()
        let consumer = try #require(CGDataConsumer(data: bytes))
        var box = CGRect(x: 0, y: 0, width: 300, height: 300)
        let context = try #require(CGContext(consumer: consumer, mediaBox: &box, nil))
        context.beginPDFPage(nil)
        context.endPDFPage()
        context.beginPDFPage(nil)
        context.textPosition = CGPoint(x: 20, y: 150)
        CTLineDraw(CTLineCreateWithAttributedString(NSAttributedString(string: "Reference")), context)
        context.endPDFPage()
        context.closePDF()
        let excerpts = try KnowledgeIndexExcerpt.extract(bytes as Data, format: "pdf")
        #expect(excerpts.first?.location == "2쪽")
        #expect(excerpts.first?.body.contains("Reference") == true)
        let blank = NSMutableData()
        let output = try #require(CGDataConsumer(data: blank))
        let scan = try #require(CGContext(consumer: output, mediaBox: &box, nil))
        scan.beginPDFPage(nil)
        scan.fill(box)
        scan.endPDFPage()
        scan.closePDF()
        #expect(throws: KnowledgeIssue.self) { try KnowledgeIndexExcerpt.extract(blank as Data, format: "pdf") }
        #expect(throws: KnowledgeIssue.self) { try KnowledgeIndexExcerpt.extract(Data([1, 2, 3]), format: "pdf") }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MARU_KNOWLEDGE_BENCHMARK"] == "1"))
    func benchmark10k() async throws {
        try await workspace { root, source in
            for i in 0..<10_000 {
                let text = "인증서갱신 안내 \(i)\nRotate TLS_CERT_\(i) for the deployment.\n"
                try Data(text.utf8).write(to: root.appendingPathComponent("Guide_\(i).md"))
            }
            let summary = try await update(source)
            try #require(summary.indexed == 10_000)
            let queries = ["인증서", "갱신", "TLS_CERT_992", "Guide_84", "갱", "인증서갱신 Rotate"]
            var timings: [Double] = []
            for i in 0..<60 {
                let query = queries[i % queries.count]
                let start = DispatchTime.now().uptimeNanoseconds
                let hits = try await KnowledgeIndex.search(source, query: query, limit: 1)
                timings.append(Double(DispatchTime.now().uptimeNanoseconds - start) / 1_000_000)
                try #require(!hits.isEmpty)
            }
            let device = ProcessInfo.processInfo
            let p95 = timings.sorted()[56]
            print("Knowledge 10k · \(device.operatingSystemVersionString) · \(device.processorCount) CPUs · \(device.physicalMemory / 1_073_741_824) GiB · 60 first results p95 \(p95) ms")
            #expect(p95 < 1000)
        }
    }
}
