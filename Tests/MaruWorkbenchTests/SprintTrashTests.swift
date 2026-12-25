import Foundation
import Testing
@testable import MaruWorkbench

struct SprintTrashTests {
    private let now = Date(timeIntervalSince1970: 1_900_000_000)
    private func workspace() -> SprintData {
        let sprint = Sprint(title: "QA", goal: "검증", start: now, end: now.addingTimeInterval(864000))
        let note = SprintNote(project: "", sprintID: sprint.id, revisions: [SprintRevision(title: "근거", body: "판단 기준")], externalID: "issue:42")
        let task = SprintTask(sprintID: sprint.id, project: "", title: "진단", sourceIDs: [note.id], externalID: note.externalID)
        let series = UUID()
        let blocks = [3600.0, 608400.0].map { offset in
            SprintBlock(taskID: task.id, start: now.addingTimeInterval(offset), end: now.addingTimeInterval(offset+900), reminder: now.addingTimeInterval(offset-300), seriesID: series)
        }
        return SprintData(sprints: [sprint], tasks: [task], blocks: blocks, notes: [note], drafts: [SprintNoteDraft(sprintID: sprint.id)])
    }

    @Test func keepingTasksDoesNotChangeTheirAppointmentsOrReassignMovedTasks() throws {
        var data = workspace()
        let original = data
        let plan = try SprintDeletion(SprintSelection(sprints: [data.sprints[0].id]), in: data, now: now)
        try plan.commit(to: &data)
        #expect(data.sprints.isEmpty && data.tasks[0].sprintID == nil)
        #expect(data.notes[0].sprintID == nil && data.drafts[0].sprintID == nil)
        #expect(data.blocks == original.blocks)
        let other = Sprint(title: "다른 계획", goal: "", start: now, end: now.addingTimeInterval(3600))
        data.sprints.append(other); data.tasks[0].sprintID = other.id
        try data.restore(plan.entry, now: now)
        #expect(data.tasks[0].sprintID == other.id)
        #expect(data.notes == original.notes && data.drafts == original.drafts)
    }

    @Test func cascadeRemovesAlertsAndRestoresWithoutReplayingOldIDs() throws {
        var data = workspace()
        let original = data
        let old = try #require(SprintReminder.schedule(data, now: now).first)
        let plan = try SprintDeletion(SprintSelection(sprints: [data.sprints[0].id]), in: data, includeTasks: true, now: now)
        try plan.commit(to: &data)
        #expect(data.tasks.isEmpty && data.blocks.isEmpty && data.notes.first?.externalID == "issue:42")
        #expect(SprintReminder.schedule(data, now: now).isEmpty)
        try data.restore(plan.entry, now: now)
        #expect(data.tasks == original.tasks && data.notes == original.notes)
        #expect(SprintReminder.destination(old.id, data: data) == nil)
        #expect(SprintReminder.schedule(data, now: now).count == 4)
        #expect(throws: SprintIssue.self) { try data.restore(plan.entry, now: now) }
    }

    @Test func singleAndSeriesDeletionAreDistinctAndOverlapNeedsConsent() throws {
        var data = workspace()
        let first = data.blocks[0], second = data.blocks[1]
        let selection = SprintSelection(blocks: [first.id])
        let one = try SprintDeletion(selection, in: data, now: now)
        try one.commit(to: &data)
        #expect(data.blocks == [second])
        var conflict = first; conflict.id = UUID(); conflict.seriesID = nil
        data.blocks.append(conflict)
        #expect(throws: SprintIssue.self) { try data.restore(one.entry, now: now) }
        try data.restore(one.entry, now: now, acceptOverlaps: true)
        let series = try SprintDeletion(selection, in: data, wholeSeries: true, now: now)
        try series.commit(to: &data)
        #expect(data.blocks == [conflict])
        try data.purge([series.entry])
        #expect(throws: SprintIssue.self) { try data.restore(series.entry, now: now) }
    }

    @Test func staleAndBusyBulkDeletesAreAtomic() throws {
        var data = workspace()
        let other = SprintTask(project: "", title: "대기")
        data.tasks.append(other)
        let selection = SprintSelection(tasks: Set(data.tasks.map(\.id)), blocks: [data.blocks[0].id])
        let plan = try SprintDeletion(selection, in: data)
        data.tasks[0].title = "변경됨"
        #expect(throws: SprintIssue.self) { try plan.commit(to: &data) }
        for state in ["진행 중", "승인 대기"] {
            data.blocks[1].status = state
            #expect(throws: SprintIssue.self) { try SprintDeletion(selection, in: data) }
            #expect(throws: SprintIssue.self) { try SprintDeletion(SprintSelection(sprints: [data.sprints[0].id]), in: data) }
        }
        #expect(data.tasks.count == 2 && data.trash.isEmpty)
    }

    @Test func restoredHistoryDoesNotRequireConsentForOccupiedTime() throws {
        var data = workspace()
        var replacement = data.blocks[0]
        let deletion = try SprintDeletion(SprintSelection(blocks: [replacement.id]), in: data, now: now)
        try deletion.commit(to: &data)
        data.tasks[0].status = "완료"
        data.blocks[0].status = "완료"
        let other = SprintTask(project: "", title: "다른 작업")
        data.tasks.append(other)
        replacement.id = UUID()
        replacement.taskID = other.id
        data.blocks.append(replacement)
        try data.restore(deletion.entry, now: now)
        #expect(data.blocks.last?.status == "취소")
        #expect(data.blocks.contains(replacement))
    }

    @Test func separateBookingCannotBeOrphanedByPurgingItsTaskFirst() throws {
        var data = workspace()
        let one = try SprintDeletion(SprintSelection(blocks: [data.blocks[0].id]), in: data, now: now)
        try one.commit(to: &data)
        let task = try SprintDeletion(SprintSelection(tasks: [data.tasks[0].id]), in: data, now: now)
        try task.commit(to: &data)
        #expect(throws: SprintIssue.self) { try data.purge([task.entry]) }
        #expect(data.trash == [one.entry, task.entry])
        try data.restore(task.entry, now: now)
        try data.restore(one.entry, now: now)
        #expect(data.blocks.count == 2 && data.blocks.allSatisfy { $0.taskID == data.tasks.first?.id })
    }

    @Test func removedSourcesStayRemovedAndExpiredEntriesCannotReturn() throws {
        var data = workspace()
        let plan = try SprintDeletion(SprintSelection(tasks: [data.tasks[0].id]), in: data, now: now)
        try plan.commit(to: &data)
        data.removeNote(data.notes[0].id)
        let entry = try #require(data.trash.first)
        #expect(throws: SprintIssue.self) { try data.restore(entry, now: now.addingTimeInterval(30 * 86400)) }
        try data.restore(entry, now: entry.expires.addingTimeInterval(-1))
        #expect(data.tasks[0].sourceIDs.isEmpty && data.tasks[0].externalID == nil)
    }

    @MainActor @Test func persistedTrashExpiresWithoutPurgingRecentEntries() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: path) }
        let store = SprintStore(directory: path)
        var data = workspace()
        let old = try SprintDeletion(SprintSelection(blocks: [data.blocks[0].id]), in: data, now: Date().addingTimeInterval(-31*86400))
        try old.commit(to: &data)
        let recent = try SprintDeletion(SprintSelection(tasks: [data.tasks[0].id]), in: data)
        try recent.commit(to: &data)
        let saved = store.update { $0 = data }
        try #require(saved)
        let reopened = SprintStore(directory: path)
        #expect(reopened.data.trash == [recent.entry])
        let restored = reopened.update { try $0.restore(recent.entry) }
        try #require(restored)
        let result = SprintStore(directory: path).data
        #expect(result.trash.isEmpty && result.tasks == recent.entry.tasks && result.blocks.count == 1)
    }
}
