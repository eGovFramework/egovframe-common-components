import Foundation
import Testing
import UserNotifications
@testable import MaruWorkbench

struct SprintExecutionTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let task = SprintTask(project: "", title: "비공개 작업 제목")

    private func occurrence(_ offset: TimeInterval = 0) -> SprintBlock {
        SprintBlock(taskID: task.id, start: now.addingTimeInterval(offset), end: now.addingTimeInterval(offset + 1800),
                    zone: "Asia/Seoul", reminder: now.addingTimeInterval(offset - 300))
    }

    @Test func simultaneousClaimsAndCancelledApproval() throws {
        let first = occurrence(), second = occurrence(3000)
        var data = SprintData(tasks: [task], blocks: [first, second])
        try SprintTransition.claim.apply(first, task: task, to: &data)
        #expect(throws: SprintIssue.self) { try SprintTransition.claim.apply(first, task: task, to: &data) }
        #expect(throws: SprintIssue.self) { try SprintTransition.start.apply(second, task: task, to: &data) }
        let pending = data.blocks[0]
        try SprintTransition.release.apply(pending, task: task, to: &data)
        #expect(throws: SprintIssue.self) { try SprintTransition.start.apply(pending, task: task, to: &data) }
        #expect(data.blocks[0].status == "예약")
        #expect(data.tasks[0] == task)
    }

    @Test func completingTaskRetiresOnlyItsUnfinishedOccurrences() throws {
        let other = SprintTask(project: "", title: "다른 작업")
        var paused = occurrence(-3000), skipped = occurrence(-6000), unrelated = occurrence(6000)
        paused.status = "일시 중지"
        skipped.status = "건너뜀"
        unrelated.taskID = other.id
        let first = occurrence(), next = occurrence(3000)
        var data = SprintData(tasks: [task, other], blocks: [first, next, paused, skipped, unrelated])
        try SprintTransition.start.apply(first, task: task, to: &data, now: now)
        let running = data.blocks[0], current = data.tasks[0]
        try SprintTransition.finish.apply(running, task: current, to: &data, now: now)
        #expect(data.tasks[0].status == "완료")
        #expect(data.blocks.map(\.status) == ["완료", "취소", "취소", "건너뜀", "예약"])
        #expect(data.blocks[1].version == next.version + 1)
        #expect(data.blocks[3] == skipped && data.blocks[4] == unrelated)
        #expect(SprintReminder.schedule(data, now: now).map(\.date) == [unrelated.reminder, unrelated.end])
    }

    @Test func nextOccurrenceContinuesWithoutClosingTheTask() throws {
        let first = occurrence(), second = occurrence(3000)
        var data = SprintData(tasks: [task], blocks: [first, second])
        try SprintTransition.start.apply(first, task: task, to: &data, now: now, checkpoint: "local")
        let active = data.blocks[0], current = data.tasks[0]
        try SprintTransition.endOccurrence.apply(active, task: current, to: &data, now: now, next: "검증")
        #expect(data.blocks[0].status == "완료")
        #expect(data.tasks[0].status == "일시 중지")
        #expect(data.tasks[0].next == "검증")
        #expect(data.tasks[0].checkpoint == "local")
        #expect(SprintReminder.schedule(data, now: now).map(\.date) == [second.reminder, second.end])
    }

    @Test func wakeReconciliationPreservesFutureOccurrencesAndPrivacy() throws {
        let past = occurrence(-7200), upcoming = occurrence(3600)
        var data = SprintData(tasks: [task], blocks: [past, upcoming])
        let planned = SprintReminder.schedule(data, now: now)
        #expect(planned.map(\.date) == [upcoming.reminder, upcoming.end])
        let first = try #require(planned.first)
        #expect(!first.request.content.body.contains(task.title))
        #expect(first.request.content.userInfo.isEmpty)
        #expect(first.request.trigger?.repeats == false)
        data.blocks[1].zone = "America/New_York"
        #expect(SprintReminder.schedule(data, now: now) == planned)
        data.blocks[1].version += 1
        #expect(SprintReminder.destination(first.id, data: data) == nil)
        data.blocks[1].status = "취소"
        #expect(SprintReminder.schedule(data, now: now).isEmpty)
    }

    @Test func snoozeDoesNotMoveMeetingOrReplayOldNotification() throws {
        let block = occurrence()
        var data = SprintData(tasks: [task], blocks: [block])
        let old = SprintReminder(block, ending: false)
        try SprintTransition.snooze.apply(block, task: task, to: &data, now: now)
        #expect(SprintReminder.destination(old.id, data: data) == nil)
        #expect(data.blocks[0].start == block.start)
        #expect(SprintReminder.schedule(data, now: now).map(\.date) == [now.addingTimeInterval(600), block.end])
        let snoozed = data.blocks[0]
        try SprintTransition.start.apply(snoozed, task: task, to: &data, now: now)
        #expect(SprintReminder.schedule(data, now: now).map(\.date) == [block.end])
        #expect(SprintReminder.schedule(data, now: block.end).isEmpty)
        #expect(data.tasks[0].status == "진행 중")
    }
}
