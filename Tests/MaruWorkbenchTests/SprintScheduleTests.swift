import Foundation
import Testing
@testable import MaruWorkbench

struct SprintScheduleTests {
    private let task = SprintTask(project: "", title: "재현 확인")

    private func date(_ iso: String) -> Date { ISO8601DateFormatter().date(from: iso)! }

    private func block(_ start: Date, _ duration: TimeInterval = 3600) -> SprintBlock {
        SprintBlock(taskID: task.id, start: start, end: start.addingTimeInterval(duration), zone: "America/New_York", reminder: start)
    }

    @Test func projectMoveRequiresUnlinkAndCannotReuseCheckpoint() throws {
        let note = SprintNote(project: "", revisions: [SprintRevision(title: "결정", body: "근거")])
        var original = task
        original.sourceIDs = [note.id]
        original.checkpoint = "previous-session"
        var data = SprintData(tasks: [original], notes: [note])
        var moved = original
        moved.project = "/fixture/project"
        #expect(throws: SprintIssue.self) { try SprintSchedule.saveTask(moved, replacing: original, in: &data) }
        #expect(data.tasks == [original])
        moved.sourceIDs = []
        try SprintSchedule.saveTask(moved, replacing: original, in: &data)
        #expect(data.tasks[0].checkpoint == nil)
        #expect(data.notes == [note])
    }

    @Test func revokedSourceAndSpoofedIssueCannotBeLinked() {
        let note = SprintNote(project: "", revisions: [SprintRevision(title: "자료", body: "본문")], accessible: false)
        var data = SprintData(notes: [note])
        var linked = task
        linked.sourceIDs = [note.id]
        #expect(throws: SprintIssue.self) { try SprintSchedule.saveTask(linked, replacing: nil, in: &data) }
        linked.sourceIDs = []
        linked.externalID = UUID().uuidString + ":remote-object"
        #expect(throws: SprintIssue.self) { try SprintSchedule.saveTask(linked, replacing: nil, in: &data) }
        #expect(data.tasks.isEmpty)
    }

    @Test func springGapRequiresReselectionRatherThanNormalization() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let before = SprintSlot(block(date("2026-03-01T07:30:00Z")))
        let gap = before.shifted(days: 7, series: UUID())
        #expect(throws: SprintIssue.self) { try gap.block(taskID: task.id, zone: zone, version: 1) }
        let ordinary = try before.shifted(days: 14, series: nil).block(taskID: task.id, zone: zone, version: 1)
        #expect(ordinary.start == date("2026-03-15T06:30:00Z"))
    }

    @Test func weeklyFoldNeedsExplicitChoiceAndRoundTrips() throws {
        let zone = try #require(TimeZone(identifier: "America/New_York"))
        let prior = SprintSlot(block(date("2026-10-25T05:30:00Z")))
        var fold = prior.shifted(days: 7, series: UUID())
        #expect(throws: SprintIssue.self) { try fold.start.resolved(in: zone) }
        fold.start.occurrence = 0
        #expect(try fold.start.resolved(in: zone) == date("2026-11-01T05:30:00Z"))
        fold.start.occurrence = 1
        let later = try fold.block(taskID: task.id, zone: zone, version: 1)
        #expect(later.start == date("2026-11-01T06:30:00Z"))
        #expect(SprintSlot(later).start.occurrence == 1)
    }

    @Test func onlyLiveOccurrencesReserveTime() {
        let start = date("2026-06-10T14:00:00Z")
        let candidate = block(start)
        var other = block(start)
        for status in ["완료", "건너뜀", "취소"] {
            other.status = status
            #expect(SprintSchedule.conflicts([candidate], with: [other]).isEmpty)
            #expect(SprintSchedule.conflicts([candidate, other], with: []).isEmpty)
        }
        for status in ["예약", "승인 대기", "진행 중", "일시 중지"] {
            other.status = status
            #expect(SprintSchedule.conflicts([candidate], with: [other]).count == 1)
        }
    }

    @Test func conflictApprovalIncludesExactOverlapAndVersion() throws {
        let start = date("2026-10-09T01:00:00Z")
        let existing = block(start)
        let proposed = block(start.addingTimeInterval(1800))
        let adjacent = block(existing.end)
        var data = SprintData(tasks: [task], blocks: [existing])
        #expect(SprintSchedule.conflicts([adjacent], with: data.blocks).isEmpty)
        let collisions = SprintSchedule.conflicts([proposed], with: data.blocks)
        let conflict = try #require(collisions.first)
        #expect(conflict.start == proposed.start)
        #expect(conflict.end == existing.end)
        #expect(SprintSchedule.conflicts([existing, proposed], with: []).count == 1)
        data.blocks[0].version += 1
        #expect(throws: SprintIssue.self) {
            try SprintSchedule.save([proposed], replacing: nil, accepted: collisions, in: &data)
        }
        #expect(data.blocks.map(\.id) == [existing.id])
        let approved = SprintSchedule.conflicts([proposed], with: data.blocks)
        try SprintSchedule.save([proposed], replacing: nil, accepted: approved, in: &data)
        #expect(throws: SprintIssue.self) {
            try SprintSchedule.save([proposed], replacing: nil, accepted: approved, in: &data)
        }
        #expect(data.blocks.map(\.id) == [existing.id, proposed.id])
    }

    @Test func completedTaskRejectsBookingsEvenWithApprovedOverlap() throws {
        var finished = task
        finished.status = "완료"
        let existing = block(date("2026-06-10T14:00:00Z"))
        let proposed = block(existing.start)
        let original = SprintData(tasks: [finished], blocks: [existing])
        var data = original
        let approved = SprintSchedule.conflicts([proposed], with: data.blocks)
        #expect(throws: SprintIssue.self) {
            try SprintSchedule.save([proposed], replacing: nil, accepted: approved, in: &data)
        }
        var moved = existing
        moved.reminder = moved.start.addingTimeInterval(-600)
        #expect(throws: SprintIssue.self) {
            try SprintSchedule.save([moved], replacing: existing, accepted: [], in: &data)
        }
        #expect(data == original)
    }

    @Test func cancelOneOccurrenceRejectsStaleEditsAndPreservesOthers() throws {
        let start = date("2026-06-10T14:00:00Z")
        var first = block(start)
        first.seriesID = UUID()
        let zone = try #require(TimeZone(identifier: first.zone))
        let next = try SprintSlot(first).shifted(days: 7, series: first.seriesID).block(taskID: task.id, zone: zone, version: 1)
        var data = SprintData(tasks: [task], blocks: [first, next])
        try SprintSchedule.change(first, in: &data) { $0.status = "취소" }
        #expect(data.blocks[0].version == 2)
        #expect(SprintSchedule.conflicts([block(start)], with: data.blocks).isEmpty)
        #expect(throws: SprintIssue.self) { try SprintSchedule.save([first], replacing: first, accepted: [], in: &data) }
        #expect(data.blocks[0].status == "취소")
        #expect(data.blocks[1] == next)
        data.blocks[1].status = "승인 대기"
        let pending = data.blocks[1]
        #expect(throws: SprintIssue.self) { try SprintSchedule.change(pending, in: &data) { $0.status = "취소" } }
        #expect(data.blocks[1] == pending)
    }
}
