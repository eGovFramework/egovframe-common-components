import Foundation
import Testing
@testable import MaruWorkbench

struct SprintSourceTests {
    let sprint = Sprint(title: "검증", goal: "", start: Date(), end: Date().addingTimeInterval(86400))
    let project = "/fixture/app"

    private func task() -> SprintTask {
        SprintTask(sprintID: sprint.id, project: project, title: "공유 제목", criteria: "검토 통과", assignee: "담당")
    }

    private func excerpt(_ path: String, revision: String = "v1", context: String = "hash") -> SprintSource {
        let row = ProjectTaskRow(id: "line:" + path, kind: "TODO", source: "TODO", title: "비공개 원문", status: "미완료",
                                 detail: path, closed: false, fileRevision: revision, contextHash: context)
        return SprintSource(project: project, row: row, list: ProjectTaskList(rows: [row], notes: [], revision: "new", repo: ""))
    }

    @MainActor @Test func repeatAfterReopenAndSafeUnlink() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let store = SprintStore(directory: path)
        let source = excerpt("Sources/private.swift:12")
        let planned = task()
        let initial = SprintData(sprints: [sprint])
        let saved = store.update { data in
            data.sprints = [sprint]
            try source.approve(planned, replacing: nil, previous: nil, baseline: initial, fresh: source.list, in: &data)
        }
        try #require(saved)
        let reopened = SprintStore(directory: path)
        let prior = reopened.data
        let original = try #require(prior.tasks.first)
        let link = try #require(source.linked(in: prior))
        #expect(original.title == planned.title && original.assignee == planned.assignee && prior.blocks.isEmpty)
        #expect(prior.notes[0].localOnly && original.sourceIDs == [prior.notes[0].id])
        #expect(link.noteID == prior.notes[0].id && link.path == source.row.detail)
        let duplicate = reopened.update { data in
            try source.approve(task(), replacing: nil, previous: nil, baseline: initial, fresh: source.list, in: &data)
        }
        #expect(!duplicate && reopened.data == prior)
        let refreshed = reopened.update { data in
            try source.approve(original, replacing: original, previous: link, baseline: prior, fresh: source.list, in: &data)
        }
        try #require(refreshed)
        #expect(reopened.data.tasks == prior.tasks && reopened.data.notes == prior.notes)
        let live = try #require(source.linked(in: reopened.data))
        let removed = reopened.update { try SprintSource.unlink(live, task: original, in: &$0) }
        #expect(removed && reopened.data.tasks.first?.id == planned.id && reopened.data.tasks.first?.sourceIDs.isEmpty == true)
        #expect(reopened.data.notes == prior.notes && source.linked(in: reopened.data) == nil)
    }

    @Test func movedExcerptRequiresReviewAndRetainsRevisions() throws {
        let first = excerpt("src/a:2")
        let moved = excerpt("new/b:7", revision: "v2")
        let replaced = excerpt("src/a:2", revision: "v2", context: "other")
        let initial = SprintData(sprints: [sprint])
        var data = initial
        #expect(throws: SprintIssue.self) {
            try first.approve(task(), replacing: nil, previous: nil, baseline: initial, fresh: replaced.list, in: &data)
        }
        #expect(data == initial)
        try first.approve(task(), replacing: nil, previous: nil, baseline: initial, fresh: first.list, in: &data)
        let before = data
        let original = before.tasks[0]
        let prior = try #require(first.linked(in: before))
        #expect(moved.linked(in: before) == nil && replaced.linked(in: before) == nil)
        #expect(moved.candidates(in: before) == [prior])
        let both = ProjectTaskList(rows: [first.row, moved.row], notes: [], revision: "new", repo: "")
        #expect(throws: SprintIssue.self) {
            try moved.approve(original, replacing: original, previous: prior, baseline: before, fresh: both, in: &data)
        }
        #expect(data == before)
        try moved.approve(original, replacing: original, previous: prior, baseline: before, fresh: moved.list, in: &data)
        #expect(data.tasks == before.tasks && data.notes.map(\.id) == before.notes.map(\.id))
        #expect(data.notes[0].revisions.map(\.body) == [first.body, moved.body])
        #expect(first.linked(in: data) == nil && moved.linked(in: data)?.noteID == prior.noteID)
    }

    @Test func localIDReusesNotebookAndRejectsConcurrentImport() throws {
        func local(_ title: String, status: String = "대기") -> SprintSource {
            let row = ProjectTaskRow(id: "persistent", kind: "작업", source: "MARU", title: title,
                                     status: status, detail: "", closed: status == "완료")
            return SprintSource(project: project, row: row, list: ProjectTaskList(rows: [row], notes: [], revision: "v", repo: ""))
        }
        let initial = local("검토")
        var data = SprintData(sprints: [sprint], tasks: [task()])
        let noteID = try SprintNotebook.importTask(initial.row, project: project, list: initial.list, into: &data)
        try SprintNotebook.link(data.notes[0], taskID: data.tasks[0].id, connected: true, in: &data)
        let before = data
        let edited = local("완료 보고", status: "완료")
        #expect(throws: SprintIssue.self) {
            try edited.approve(task(), replacing: nil, previous: nil, baseline: before, fresh: edited.list, in: &data)
        }
        let concurrent = local("작업 변경")
        _ = try SprintNotebook.importTask(concurrent.row, project: project, list: concurrent.list, into: &data)
        let current = data
        let original = before.tasks[0]
        #expect(throws: SprintIssue.self) {
            try edited.approve(original, replacing: original, previous: nil, baseline: before, fresh: edited.list, in: &data)
        }
        #expect(data == current)
        try edited.approve(original, replacing: original, previous: nil, baseline: current, fresh: edited.list, in: &data)
        #expect(data.tasks == before.tasks && data.notes.map(\.id) == [noteID])
        #expect(data.notes[0].revisions.map(\.title) == ["검토", "작업 변경", "완료 보고"])
        #expect(edited.linked(in: data)?.taskID == original.id)
    }

    @Test func githubSnapshotRejectsOriginOrTaskChangeAndNeverCompletesTask() throws {
        func item(_ kind: String, _ repo: String, _ status: String = "CLOSED") -> SprintSource {
            let row = ProjectTaskRow(id: kind + "8", kind: "작업", source: kind, title: "#8 원문", status: status,
                                     detail: repo, closed: status != "OPEN")
            return SprintSource(project: project, row: row, list: ProjectTaskList(rows: [row], notes: [], revision: "", repo: repo))
        }
        let source = item("Issue", "org/app")
        let original = task()
        let baseline = SprintData(sprints: [sprint], tasks: [original])
        var data = baseline
        let fresh = ProjectTaskList(rows: [], notes: [], revision: "new", repo: source.list.repo)
        #expect(throws: SprintIssue.self) { try source.check(item("Issue", "other/app").list) }
        data.tasks[0].criteria = "다른 창"
        #expect(throws: SprintIssue.self) {
            try source.approve(original, replacing: original, previous: nil, baseline: baseline, fresh: fresh, in: &data)
        }
        #expect(data.notes.isEmpty && data.tasks[0].criteria == "다른 창")
        data = baseline
        try source.approve(original, replacing: original, previous: nil, baseline: baseline, fresh: fresh, in: &data)
        #expect(data.tasks[0].status == "대기" && data.blocks.isEmpty)
        #expect(item("PR", "org/app").linked(in: data) == nil && item("Issue", "other/app").linked(in: data) == nil)
        let reopened = item("Issue", "ORG/App", "OPEN")
        let link = try #require(reopened.linked(in: data))
        let snapshot = data
        try reopened.approve(snapshot.tasks[0], replacing: snapshot.tasks[0], previous: link, baseline: snapshot,
                             fresh: reopened.list, in: &data)
        #expect(data.notes.count == 1 && data.notes[0].revisions.map(\.body) == [source.body, reopened.body])
    }
}
