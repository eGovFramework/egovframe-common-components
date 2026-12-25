import Foundation
import Testing
@testable import MaruWorkbench

@MainActor struct SprintWorkspaceTests {
    @Test func atomicWorkspaceAndTwoWindows() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:path) }
        let first = SprintStore(directory:path), second = SprintStore(directory:path)
        try #require(first.error == "")
        try #require(second.error == "")
        let note = SprintNote(project:"/p",revisions:[SprintRevision(title:"검토",body:"결정")],externalID:"ref:42")
        let task = SprintTask(project:"/p",title:"재현",sourceIDs:[note.id],externalID:"ref:42")
        let block = SprintBlock(taskID:task.id,start:Date(),end:Date().addingTimeInterval(900),reminder:Date())
        let link = SprintCalendarLink(blockID:block.id,version:1,reminder:false,calendar:"personal")
        let saved = first.update { data in
            data.tasks = [task]; data.blocks = [block]; data.notes = [note]; data.calendarLinks = [link]
        }
        try #require(saved)
        let stale = second.update { $0.notes = [note] }
        #expect(!stale && !second.error.isEmpty)
        let duplicate = first.update { data in data.tasks[0].title = "손실"; data.notes.append(note) }
        #expect(!duplicate)
        second.reload()
        #expect(second.data == first.data)
        #expect(second.data.tasks.first == task)
        let removed = second.update { $0.removeNote(note.id) }
        try #require(removed)
        first.reload()
        #expect(first.data.tasks[0].externalID == nil && first.data.tasks[0].sourceIDs.isEmpty)
        #expect(first.data.blocks == [block] && first.data.calendarLinks == [link])
    }

    @Test func obsoleteBookingsAreRetiredOnceOnReopen() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:path) }
        let store = SprintStore(directory:path)
        let task = SprintTask(project:"",title:"이전 버전",status:"완료")
        let time = Date(timeIntervalSince1970:1_800_000_000)
        let stale = SprintBlock(taskID:task.id,start:time,end:time.addingTimeInterval(900),reminder:time)
        let saved = store.update { $0.tasks = [task]; $0.blocks = [stale] }
        try #require(saved)
        let reopened = SprintStore(directory:path)
        var cancelled = stale
        cancelled.status = "취소"; cancelled.version += 1
        #expect(reopened.data.blocks == [cancelled])
        let second = SprintStore(directory:path)
        #expect(second.data.blocks == [cancelled])
        let canStillSave = reopened.update { $0.tasks[0].title = "보존된 이력" }
        #expect(canStillSave)
    }

    @Test func calendarInjectionAndKoreanFolding() {
        let time = Date(timeIntervalSince1970:0)
        let block = SprintBlock(taskID:UUID(),start:time,end:time.addingTimeInterval(3600),zone:"Asia/Seoul",reminder:time)
        let title = String(repeating:"한글",count:50)+"; ,\nATTENDEE:invalid"
        let text = SprintICS.document(block:block,title:title,stamped:time)
        #expect(text.components(separatedBy:"\r\n").allSatisfy { $0.utf8.count <= 75 })
        #expect(text.contains("DTEND:19700101T010000Z\r\n"))
        #expect(!text.contains("\r\nATTENDEE:"))
        #expect(text.replacingOccurrences(of:"\r\n ",with:"").contains("한글\\; \\,\\nATTENDEE:"))
    }

    @Test func selectiveImportAndDuplicateApproval() throws {
        var data = SprintData()
        let scope = SprintConnection(service:"Slack",host:"slack.com",account:"team:user",workspace:"chan",project:"/p",allowWrite:true)
        data.connections.append(scope)
        let response = SprintRemoteResult(account:scope.account,version:"v1",object:"ts",title:"내용",body:"첫 부분\n다음 부분",link:"https://invalid.example/",result:nil,problem:nil,truncated:false,retry:nil)
        let view = try SprintRemotePreview(response,scope:scope,target:"ts")
        #expect(view.link == nil)
        let id = try view.save("첫 부분",in:&data)
        let again = try view.save("첫 부분",in:&data)
        #expect(again == id && data.notes[0].revisions.count == 1 && data.notes[0].localOnly)
        #expect(throws:SprintIssue.self) { try view.save("임의 내용",in:&data) }
        let note = SprintNote(project:"/p",revisions:[SprintRevision(title:"답글",body:"반영했습니다.")],localOnly:false)
        data.notes.append(note)
        _ = try view.approve(note:note,operation:"답글",in:&data)
        #expect(throws:SprintIssue.self) { try view.approve(note:note,operation:"답글",in:&data) }
        data.connections[0].revoked = true
        #expect(throws:SprintIssue.self) { try view.save("다음 부분",in:&data) }
    }
}
