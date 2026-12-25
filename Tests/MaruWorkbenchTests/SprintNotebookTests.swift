import Foundation
import Testing
@testable import MaruWorkbench

struct SprintNotebookTests {
    @Test func resumedWindowsKeepBothDraftsAndRequireRebase() throws {
        let note = SprintNote(project: "", revisions: [SprintRevision(title: "", body: "시작")])
        var data = SprintData(notes: [note])
        let shared = try SprintNotebook.save(SprintNoteDraft(note), expected: nil, in: &data)
        var first = shared, second = shared
        first.body = "첫 창"
        second.body = "두 번째 창"
        first = try SprintNotebook.save(first, expected: shared.stamp, in: &data)
        second = try SprintNotebook.save(second, expected: shared.stamp, in: &data)
        #expect(first.id != second.id)
        #expect(throws: SprintIssue.self) { try SprintNotebook.discard(shared, in: &data) }
        try SprintNotebook.commit(first, in: &data)
        #expect(throws: SprintIssue.self) { try SprintNotebook.commit(second, in: &data) }
        let restored = try JSONDecoder().decode(SprintData.self, from: JSONEncoder().encode(data))
        #expect(restored.drafts.map(\.body) == ["두 번째 창"])
        #expect(restored.notes[0].latest.body == "첫 창")
        second.base = restored.notes[0].latest.id
        second = try SprintNotebook.save(second, expected: second.stamp, in: &data)
        try SprintNotebook.commit(second, in: &data)
        #expect(data.notes[0].revisions.map(\.body) == ["시작", "첫 창", "두 번째 창"])
        #expect(data.drafts.isEmpty)
    }

    @Test func inboxCannotBeExposedAndDeletedNotesCannotBeResurrected() throws {
        var data = SprintData()
        var seed = SprintNoteDraft(sprintID: nil)
        seed.body = "모델 잔여량 확인"
        seed.tags = " 회의, 회의 , 전환 "
        seed.localOnly = false
        for _ in 0..<2 {
            let draft = try SprintNotebook.save(seed, expected: nil, in: &data)
            try SprintNotebook.commit(draft, in: &data)
            seed.noteID = UUID()
        }
        let note = data.notes[0]
        #expect(note.localOnly && note.tags == ["회의", "전환"])
        #expect(SprintNotebook.matches(note, query: "잔여량", source: "직접", tag: "전환", since: note.latest.created))
        #expect(!SprintNotebook.matches(note, query: "", source: "", tag: "", since: note.latest.created.addingTimeInterval(1)))
        var inaccessible = note
        inaccessible.accessible = false
        #expect(!SprintNotebook.matches(inaccessible, query: "잔여량", source: "", tag: "", since: nil))
        let editing = try SprintNotebook.save(SprintNoteDraft(note), expected: nil, in: &data)
        data.removeNote(note.id)
        #expect(throws: SprintIssue.self) { _ = try SprintNotebook.save(editing, expected: editing.stamp, in: &data) }
        #expect(data.drafts.isEmpty)
        #expect(data.notes.map(\.latest.body) == [seed.body])
    }

    @Test func restoringAppendsAndUnlinkingDoesNotCancelRunningTasks() throws {
        let old = SprintRevision(title: "계획", body: "가")
        let note = SprintNote(project: "", revisions: [old, SprintRevision(title: "계획", body: "나")])
        let task = SprintTask(project: "", title: "진행 작업", status: "진행 중")
        let other = SprintTask(project: "/fixture/other", title: "다른 프로젝트")
        var data = SprintData(tasks: [task, other], notes: [note])
        #expect(throws: SprintIssue.self) { try SprintNotebook.link(note, taskID: other.id, connected: true, in: &data) }
        try SprintNotebook.link(note, taskID: task.id, connected: true, in: &data)
        try SprintNotebook.restore(old, of: note, unlink: false, in: &data)
        #expect(data.notes[0].latest.id != old.id)
        #expect(data.notes[0].revisions.map(\.body) == ["가", "나", "가"])
        #expect(data.tasks[0].sourceIDs == [note.id])
        #expect(throws: SprintIssue.self) { try SprintNotebook.restore(old, of: note, unlink: true, in: &data) }
        let latest = data.notes[0]
        try SprintNotebook.restore(old, of: latest, unlink: true, in: &data)
        #expect(data.tasks[0].sourceIDs.isEmpty && data.tasks[0].status == "진행 중")
    }

    @Test func snapshotsVersionStableObjectsButDoNotRelinkByLineNumber() throws {
        var data = SprintData()
        func add(_ key: String, _ title: String) throws -> UUID {
            let row = ProjectTaskRow(id: key, kind: "작업", source: "MARU", title: title, status: "대기", detail: "", closed: false)
            return try SprintNotebook.importTask(row, project: "/fixture/project", list: ProjectTaskList(rows: [row], notes: [], revision: "", repo: ""), into: &data)
        }
        let first = try add("task:a", "초기")
        let same = try add("task:a", "초기")
        let updated = try add("task:a", "변경")
        #expect(first == same && same == updated)
        #expect(data.notes[0].revisions.map(\.title) == ["초기", "변경"])
        let snapshot = data.notes[0]
        #expect(throws: SprintIssue.self) { _ = try SprintNotebook.save(SprintNoteDraft(snapshot), expected: nil, in: &data) }
        let here = try add("line:a:1", "한 작업")
        let moved = try add("line:a:1", "다른 작업")
        #expect(here != moved)
        #expect(SprintNotebook.link("file:///fixture") == nil)
        #expect(SprintNotebook.link("https://example.invalid/issues/2")?.scheme == "https")
    }
}
