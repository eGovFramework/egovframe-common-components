import Foundation
import SQLite3
import Testing
@testable import MaruWorkbench

@MainActor struct SprintWorkspaceLinkTests {
    private let task = SprintTask(project: "/p", title: "확인")
    private var tree: SprintWorkspaceLink {
        .init(taskID:task.id, project:task.project, kind:"tree", key:"git-id", revision:"A", label:"main", path:"/p")
    }

    @Test func oldBackupAndConcurrentUpdatesPreserveOnlyApprovedLinks() throws {
        let fm = FileManager.default
        let root = fm.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? fm.removeItem(at:root) }
        let file = root.appendingPathComponent("workspace.sqlite3")
        let backup = root.appendingPathComponent("prior.sqlite3")
        do {
            let store = SprintStore(directory:root)
            try #require(store.update { $0.tasks.append(task) })
        }
        // Restore the pre-link schema, including its original revision and task rows.
        var handle: OpaquePointer?
        try #require(sqlite3_open(file.path, &handle) == SQLITE_OK)
        let result = sqlite3_exec(handle, "DROP TABLE workspace_links", nil, nil, nil)
        sqlite3_close(handle)
        try #require(result == SQLITE_OK)
        try fm.copyItem(at:file,to:backup)
        do {
            let writer = SprintStore(directory:root), stale = SprintStore(directory:root)
            #expect(writer.data.tasks == [task])
            let first = tree
            try #require(writer.update { try $0.linkWorkspace(first) })
            #expect(!stale.update { $0.tasks.removeAll() })
            var next = tree
            next.revision = "B"
            try #require(writer.update { try $0.linkWorkspace(next) })
            stale.reload()
            #expect(stale.data.links(for:task).map(\.id) == [first.id])
            #expect(stale.data.links(for:task).first?.revision == "B")
            #expect(!writer.update { data in
                data.tasks[0].title = "롤백 대상"
                data.workspaceLinks?.append(tree)
            })
            #expect(SprintStore(directory:root).data.tasks == [task])
            var moved = task; moved.project = "/other"
            #expect(!writer.update { try SprintSchedule.saveTask(moved,replacing:task,in:&$0) })
        }
        try fm.removeItem(at:file)
        try fm.copyItem(at:backup,to:file)
        let restored = SprintStore(directory:root)
        #expect(restored.data.tasks == [task])
        #expect(restored.data.links(for:task).isEmpty)
    }

    @Test func reversibleDeletionAndUnlinkDoNotLoseOtherLinks() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let store = SprintStore(directory:root)
        let note = SprintNote(project:task.project, revisions:[SprintRevision(title:"참조", body:"본문")])
        let first = tree
        try #require(store.update { data in
            data.notes.append(note)
            data.tasks.append(task)
            data.tasks[0].sourceIDs = [note.id]
            try data.linkWorkspace(first)
            try data.linkWorkspace(.init(taskID:task.id,project:task.project,kind:"source",key:"task:1",revision:"A",label:"참조",noteID:note.id))
        })
        try #require(store.update { $0.removeNote(note.id) })
        #expect(store.data.links(for:task) == [first])
        let deletion = try SprintDeletion(SprintSelection(tasks:[task.id]),in:store.data)
        try #require(store.update { try deletion.commit(to:&$0) })
        let reopened = SprintStore(directory:root)
        try #require(reopened.update { try $0.restore(deletion.entry) })
        #expect(reopened.data.links(for:task) == [first])
        try #require(reopened.update { try deletion.commit(to:&$0); try $0.purge([deletion.entry]) })
        #expect(SprintStore(directory:root).data.workspaceLinks == nil)
    }
}
