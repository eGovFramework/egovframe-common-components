import Foundation
import Testing
@testable import MaruWorkbench

@MainActor struct SprintTreeLinkTests {
    private func code(_ key: String, path: String, branch: String = "feature") -> SprintTreeCode {
        SprintTreeCode(path:path,key:key,revision:"abc123",branch:branch,count:0,conflicts:0,remote:"")
    }

    @Test func multipleTreesAndTasksSurviveReloadAndUnlinkIndependently() throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:directory) }
        let store = SprintStore(directory:directory)
        let first = SprintTask(project:"/project",title:"첫 작업")
        let second = SprintTask(project:"/project",title:"둘째 작업")
        let a = code("one",path:"/a"), b = code("two",path:"/b")
        let saved = store.update { data in
            try a.attach(first,creating:true,to:&data)
            try a.attach(second,creating:true,to:&data)
            try b.attach(first,creating:false,to:&data)
            try a.attach(first,creating:false,to:&data)
        }
        try #require(saved)
        let reopened = SprintStore(directory:directory)
        #expect(reopened.data.links(for:first).map(\.key).sorted() == ["one","two"])
        let link = try #require(reopened.data.links(for:first).first { $0.key == a.key })
        #expect(code("one",path:"/moved").review(link) != nil)
        #expect(code("other",path:"/a").review(link) != nil)
        #expect(code("one",path:"/a",branch:"").review(link) != nil)
        let removed = reopened.update { $0.unlinkWorkspace(link.id) }
        try #require(removed)
        store.reload()
        #expect(store.data.tasks == [first,second])
        #expect(store.data.links(for:first).map(\.key) == ["two"])
        #expect(store.data.links(for:second).map(\.key) == ["one"])
    }
}
