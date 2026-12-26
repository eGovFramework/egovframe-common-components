import Foundation
import Testing
@testable import MaruWorkbench

struct KnowledgeWorkflowTests {
    @Test func catalogProtectsAnnotationsAndRejectsNestedFolders() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let folder = base.appendingPathComponent("Docs")
        let nested = folder.appendingPathComponent("Notes")
        try FileManager.default.createDirectory(at: nested, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: base) }
        let file = KnowledgeCatalogFile(directory: base.appendingPathComponent("local"))
        var catalog = try file.read()
        let source = KnowledgeSource(name: "외장", folder: try await KnowledgeVolume.register(folder))
        let second = KnowledgeSource(name: "중첩", folder: try await KnowledgeVolume.register(nested))
        try catalog.put(source)
        #expect(throws: KnowledgeIssue.self) { try catalog.put(second) }
        let id = UUID()
        catalog.marks[id] = KnowledgeMark(sourceID: source.id, favorite: true, tags: "회의", collection: "인증", memo: "갱신")
        try file.write(catalog, replacing: KnowledgeCatalog())
        let reopened = try file.read()
        #expect(reopened == catalog)
        var filter = KnowledgeFilter(tag: "회의", collection: "인증", favorite: true)
        #expect(filter.selection(in: reopened, for: source) == [id])
        filter.collection = "예산"
        #expect(filter.selection(in: reopened, for: source)?.isEmpty == true)
        catalog.forget(source.id)
        #expect(throws: KnowledgeIssue.self) { try file.write(catalog, replacing: KnowledgeCatalog()) }
        #expect(try file.read() == reopened)
        try file.write(catalog, replacing: reopened)
        #expect(try file.read().marks.isEmpty)
        #expect(FileManager.default.fileExists(atPath: nested.path))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MARU_KNOWLEDGE_SMB_FIXTURE"] != nil))
    func mountedSMBFolder() async throws {
        let path = try #require(ProcessInfo.processInfo.environment["MARU_KNOWLEDGE_SMB_FIXTURE"])
        let url = URL(fileURLWithPath: path, isDirectory: true)
        let folder = try await KnowledgeVolume.register(url)
        try #require(folder.network)
        let source = KnowledgeSource(name: "SMB", folder: folder)
        let local = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: local) }
        try await KnowledgePaths.$overrideRoot.withValue(local) {
            let preview = try await KnowledgeIndex.preview(source)
            try #require(preview.indexed == 2)
            let report = try await KnowledgeIndex.update(source) { _ in }
            #expect(report.indexed == 2)
            let second = try await KnowledgeIndex.update(source) { _ in }
            #expect(second.extracted == 0)
            let rows = try await KnowledgeIndex.search(source, query: "인증서", limit: 2)
            let hit = try #require(rows.first)
            #expect(hit.relative == "renew.md")
            let original = try await KnowledgeIndex.validate(hit, source: source)
            try await KnowledgeIndex.clear(source)
            #expect(try String(contentsOf: original, encoding: .utf8).contains("인증서"))
        }
    }

    private func disk(_ arguments: String...) throws {
        let tool = Process()
        tool.executableURL = URL(fileURLWithPath: "/usr/bin/hdiutil")
        tool.arguments = arguments
        try tool.run()
        tool.waitUntilExit()
        guard tool.terminationStatus == 0 else { throw KnowledgeIssue("디스크 이미지 작업 실패 · \(arguments[0])") }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MARU_KNOWLEDGE_DISK"] == "1"))
    func fullIndexVolumeAndLostReadPermissionRecover() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let mount = base.appendingPathComponent("mount")
        let docs = base.appendingPathComponent("docs")
        try fm.createDirectory(at: docs, withIntermediateDirectories: true)
        let image = base.appendingPathComponent("small.dmg")
        try disk("create", "-quiet", "-size", "128m", "-fs", "APFS", "-volname", "WBIndexTest", image.path)
        try disk("attach", "-quiet", "-nobrowse", "-mountpoint", mount.path, image.path)
        defer {
            if (try? disk("detach", "-quiet", mount.path)) != nil { try? fm.removeItem(at: base) }
        }
        let file = docs.appendingPathComponent("readme.txt")
        try Data("권한 확인".utf8).write(to: file)
        let source = KnowledgeSource(name: "권한 복구", folder: try await KnowledgeVolume.register(docs))
        try await KnowledgePaths.$overrideRoot.withValue(mount.appendingPathComponent("local")) {
            _ = try await KnowledgeIndex.update(source) { _ in }
            let hits = try await KnowledgeIndex.search(source, query: "권한", limit: 1)
            let hit = try #require(hits.first)
            try fm.setAttributes([.posixPermissions: 0], ofItemAtPath: file.path)
            defer { try? fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path) }
            await #expect(throws: (any Error).self) { try await KnowledgeIndex.validate(hit, source: source) }
            try fm.setAttributes([.posixPermissions: 0o600], ofItemAtPath: file.path)
            #expect(try await KnowledgeIndex.validate(hit, source: source).lastPathComponent == file.lastPathComponent)
            let filler = mount.appendingPathComponent("pressure")
            try Data().write(to: filler)
            let handle = try FileHandle(forWritingTo: filler)
            let block = Data(repeating: 65, count: 65536)
            do {
                for _ in 0..<2048 { try handle.write(contentsOf: block) }
                Issue.record("테스트 볼륨 용량 제한 미도달")
            } catch { #expect((error as NSError).code == NSFileWriteOutOfSpaceError || (error as NSError).code == 28) }
            try handle.close()
            try Data(String(repeating: "복구 확인\n", count: 32000).utf8).write(to: file)
            await #expect(throws: (any Error).self) { try await KnowledgeIndex.update(source) { _ in } }
            try fm.removeItem(at: filler)
            let report = try await KnowledgeIndex.update(source) { _ in }
            #expect(report.indexed == 1)
            #expect(try await !KnowledgeIndex.search(source, query: "복구", limit: 1).isEmpty)
        }
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MARU_KNOWLEDGE_DISK"] == "1"))
    func diskImageRemovalReplacementAndReturn() async throws {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        let mount = base.appendingPathComponent("mount", isDirectory: true)
        let docs = mount.appendingPathComponent("Docs", isDirectory: true)
        let file = docs.appendingPathComponent("테스트.md")
        try fm.createDirectory(at: base, withIntermediateDirectories: true)
        var mounted = false
        defer {
            if mounted { try? disk("detach", "-quiet", mount.path) }
            if !fm.fileExists(atPath: docs.path) { try? fm.removeItem(at: base) }
        }
        let original = base.appendingPathComponent("original.dmg").path
        let other = base.appendingPathComponent("other.dmg").path
        for image in [original, other] {
            try disk("create", "-quiet", "-size", "128m", "-fs", "APFS", "-volname", "WorkbenchQA", image)
        }
        func attach(_ image: String) throws {
            try disk("attach", "-quiet", "-nobrowse", "-mountpoint", mount.path, image)
            mounted = true
        }
        func detach() throws { try disk("detach", "-quiet", mount.path); mounted = false }
        try attach(original)
        try fm.createDirectory(at: docs, withIntermediateDirectories: false)
        let bytes = Data("정기 인증서 갱신".utf8)
        try bytes.write(to: file)
        let source = KnowledgeSource(name: "검증용", folder: try await KnowledgeVolume.register(docs))
        try await KnowledgePaths.$overrideRoot.withValue(base.appendingPathComponent("local")) {
            let report = try await KnowledgeIndex.update(source) { _ in }
            #expect(report.indexed == 1)
            let hits = try await KnowledgeIndex.search(source, query: "갱신", limit: 5)
            let hit = try #require(hits.first)
            try detach()
            await #expect(throws: (any Error).self) { try await KnowledgeIndex.validate(hit, source: source) }
            try attach(other)
            try fm.createDirectory(at: docs, withIntermediateDirectories: false)
            try Data("정기 인증서 갱신 · 다른 기기".utf8).write(to: file)
            await #expect(throws: (any Error).self) { try await KnowledgeVolume.resolve(source.folder) }
            try detach()
            try attach(original)
            let restored = try await KnowledgeIndex.validate(hit, source: source)
            #expect(try Data(contentsOf: restored) == bytes)
            try await KnowledgeIndex.clear(source)
            #expect(try Data(contentsOf: file) == bytes)
        }
    }
}
