import Foundation
import Testing
@testable import MaruWorkbench

struct PeerScheduleTests {
    private func workspace() throws -> SprintData {
        let start = Date(timeIntervalSince1970: 999_999_999)
        let sprint = Sprint(title: "출시", goal: "", start: start, end: start.addingTimeInterval(3600), zone: "Asia/Seoul")
        let task = SprintTask(sprintID: sprint.id, project: "", title: "검토", checkpoint: "비공개")
        let block = SprintBlock(taskID: task.id, start: start, end: sprint.end, zone: "America/New_York", reminder: start)
        let scope = PeerScope(sprints: [sprint.id], blocks: true)
        let source = SprintData(sprints: [sprint], tasks: [task], blocks: [block])
        let mirror = try #require(try PeerMerge.export(source, scope: scope).first { $0.kind == .block })
        var later = mirror
        later.fields["start"] = "1000000000.0"
        let desktop = PeerDevice(id: "a", nickname: "서재", scope: scope)
        let laptop = PeerDevice(id: "b", profile: PeerProfile(name: "노트북"), scope: scope)
        var ledger = PeerLedger()
        ledger.links[desktop.id] = PeerLink(device: desktop, mirrors: [block.id: later])
        ledger.links[laptop.id] = PeerLink(device: laptop, mirrors: [block.id: mirror])
        return SprintData(sprints: [sprint], tasks: [task], peer: ledger)
    }

    @Test func sharedBlockUsesCurrentTitlesAndKeepsDistinctPeerIdentities() throws {
        var data = try workspace()
        data.tasks[0].title = "배포 확인"
        data.sprints[0].title = "정식 출시"
        let rows = PeerScheduleRow.rows(in: data)
        #expect(rows.map(\.deviceName) == ["노트북", "서재"])
        #expect(Set(rows.map(\.id)).count == 2)
        let first = try #require(rows.first)
        #expect(first.taskTitle == "배포 확인")
        #expect(first.sprintTitle == "정식 출시")
        #expect(first.start == data.sprints[0].start)
        #expect(first.end == data.sprints[0].end)
        #expect(first.zone == "America/New_York")
        #expect(first.status == "예약")
    }

    @Test func staleMirrorsDoNotBorrowTitlesFromMovedOrDeletedItems() throws {
        var data = try workspace()
        data.tasks[0].sprintID = nil
        let moved = try #require(PeerScheduleRow.rows(in: data).first)
        #expect(moved.taskTitle == "작업을 찾을 수 없음")
        #expect(moved.sprintTitle == "출시")
        data.tasks.removeAll()
        data.sprints.removeAll()
        let deleted = try #require(PeerScheduleRow.rows(in: data).first)
        #expect(deleted.id == moved.id)
        #expect(deleted.taskTitle == "작업을 찾을 수 없음")
        #expect(deleted.sprintTitle == "스프린트를 찾을 수 없음")
    }
}
