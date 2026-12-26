import Foundation
import Testing
@testable import MaruWorkbench

@MainActor struct ProjectMemoryTests {
    private func sample(_ body: (URL, UserDefaults) throws -> Void) throws {
        let id = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appending(path: id)
        let defaults = try #require(UserDefaults(suiteName: id))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { defaults.removePersistentDomain(forName: id); try? FileManager.default.removeItem(at: root) }
        try body(root, defaults)
    }

    @Test func reopeningTenProjectsOnlyRestoresWhitelistedLocalReferences() throws {
        try sample { root, defaults in
            let projects = (0..<10).map { root.appending(path: "demo-\($0)") }
            for (index, folder) in projects.enumerated() {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                let memory = ProjectMemory(folder.path, defaults: defaults)
                memory.record(24)
                #expect(memory.saved == nil)
                memory.setEnabled(true)
                memory.update {
                    $0.route = index.isMultiple(of: 2) ? 24 : ProjectSection.tasks
                    $0.page = index; $0.filter = "검토 필요"; $0.sortByTitle = true
                    $0.remember("지운 문서.md"); $0.remember("내부 문서.md")
                }
                let key = ProjectMemory.key(folder.path)
                let data = try #require(defaults.data(forKey: key))
                let text = String(decoding: data, as: UTF8.self)
                #expect(!text.contains("내부 문서") && !text.contains("demo-"))
                var fields = try #require(JSONSerialization.jsonObject(with: data) as? [String: Any])
                fields["permissions"] = "all"; fields["approval"] = true; fields["command"] = "do-not-execute"
                defaults.set(try JSONSerialization.data(withJSONObject: fields), forKey: key)
            }
            var timings = [Double]()
            for _ in 0..<5 {
                for (index, folder) in projects.enumerated().reversed() {
                    let start = ProcessInfo.processInfo.systemUptime
                    let memory = ProjectMemory(folder.path, defaults: defaults)
                    timings.append(1000 * (ProcessInfo.processInfo.systemUptime - start))
                    let view = try #require(memory.saved)
                    #expect(view.page == index && view.sortByTitle && view.filter == "검토 필요")
                    #expect(view.route == (index.isMultiple(of: 2) ? 24 : ProjectSection.tasks))
                    #expect(view.resolve(["내부 문서.md", "다른 문서.md"]) == ["내부 문서.md"])
                    let clean = String(decoding: try JSONEncoder().encode(view), as: UTF8.self)
                    #expect(!clean.contains("permissions") && !clean.contains("approval") && !clean.contains("command"))
                }
            }
            timings.sort()
            print("ProjectMemory read 50 median=\(timings[24]) p95=\(timings[47]) max=\(timings[49]) ms")
        }
    }

    @Test func invalidStateAndReusedPathDoNotReopenOrOverwriteAnotherProject() throws {
        try sample { root, defaults in
            let a = root.appending(path: "demo-A"), b = root.appending(path: "demo-B")
            for folder in [a, b] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
                let memory = ProjectMemory(folder.path, defaults: defaults)
                memory.setEnabled(true); memory.record(24)
            }
            let key = ProjectMemory.key(a.path)
            let original = try #require(ProjectMemory(a.path, defaults: defaults).saved)
            var old = original, invalid = original, bad = original
            old.version = 0; invalid.route = 7; bad.documents = ["/tmp/private.md"]
            for data in try [Data("{".utf8), JSONEncoder().encode(old), JSONEncoder().encode(invalid), JSONEncoder().encode(bad)] {
                defaults.set(data, forKey: key)
                let memory = ProjectMemory(a.path, defaults: defaults)
                #expect(memory.saved == nil && !memory.notice.isEmpty)
                #expect(ProjectMemory(b.path, defaults: defaults).saved?.route == 24)
            }
            defaults.set(try JSONEncoder().encode(original), forKey: key)
            let stale = ProjectMemory(a.path, defaults: defaults)
            ProjectMemory(a.path, defaults: defaults).record(12)
            stale.record(21)
            #expect(ProjectMemory(a.path, defaults: defaults).saved?.route == 12)
            try FileManager.default.moveItem(at: b, to: root.appending(path: "old"))
            #expect(ProjectMemory(b.path, defaults: defaults).saved == nil)
            try FileManager.default.createDirectory(at: b, withIntermediateDirectories: false)
            #expect(ProjectMemory(b.path, defaults: defaults).saved == nil)
            let fresh = ProjectMemory(a.path, defaults: defaults)
            fresh.setEnabled(false); stale.record(0)
            #expect(defaults.object(forKey: key) == nil)
            #expect(!ProjectMemory(a.path, defaults: defaults).enabled)
        }
    }
}
