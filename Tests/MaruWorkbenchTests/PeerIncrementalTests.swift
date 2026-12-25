import Foundation
import Testing
@testable import MaruWorkbench

struct PeerIncrementalTests {
    private let peer = "peer"

    private func workspace() throws -> SprintData {
        let start = Date(timeIntervalSince1970:1_700_000_000)
        let sprint = Sprint(title:"출시",goal:"확인",start:start,end:start.addingTimeInterval(3600),zone:"UTC")
        let task = SprintTask(sprintID:sprint.id,project:"",title:"첫 작업")
        let other = SprintTask(sprintID:sprint.id,project:"",title:"다음 작업")
        let block = SprintBlock(taskID:task.id,start:start,end:sprint.end,zone:"UTC",reminder:start)
        let note = SprintNote(project:"",sprintID:sprint.id,revisions:[SprintRevision(title:"계획",body:"내용")])
        var data = SprintData(sprints:[sprint],tasks:[task,other],blocks:[block],notes:[note])
        let scope = PeerScope(sprints:[sprint.id],notes:[note.id],blocks:true)
        var ledger = PeerLedger()
        ledger.links[peer] = PeerLink(device:PeerDevice(id:peer,scope:scope))
        try ledger.capture(data)
        data.peer = ledger
        return data
    }

    private func advance(_ data: inout SprintData, _ edit: (inout SprintData, inout PeerLedger) throws -> Void) throws {
        let old = data
        var ledger = try #require(old.peer)
        try edit(&data,&ledger)
        var full = ledger
        try full.capture(data)
        try ledger.capture(data,replacing:old)
        let expected = try #require(full.links[peer]), actual = try #require(ledger.links[peer])
        #expect(actual.queue.map(\.base) == expected.queue.map(\.base))
        #expect(actual.queue.map(\.value) == expected.queue.map(\.value))
        #expect(actual.queue.map(\.resolves) == expected.queue.map(\.resolves))
        #expect(actual.sending == expected.sending)
        #expect(actual.restored == expected.restored)
        #expect(ledger.conflicts == full.conflicts)
        data.peer = ledger
    }

    @Test func editsKeepOrderAndInvalidateDescendantsWithoutDeletingFilteredRows() throws {
        var data = try workspace()
        let untouched = try #require(data.peer?.links[peer]?.queue.last)
        try advance(&data) { data,_ in data.tasks[1].title = "새 이름" }
        #expect(data.peer?.links[peer]?.queue.last == untouched)
        try advance(&data) { data,_ in data.tasks[0].externalID = "imported" }
        #expect(data.peer?.links[peer]?.queue.contains { $0.key == untouched.key } == false)
        try advance(&data) { data,_ in data.tasks[0].externalID = nil; data.tasks.swapAt(0,1) }
        try advance(&data) { data,ledger in ledger.origins[data.sprints[0].id] = "third" }
        #expect(data.peer?.links[peer]?.queue.isEmpty == true)
        try advance(&data) { data,ledger in ledger.origins[data.sprints[0].id] = nil }
        try advance(&data) { data,_ in data.sprints[0].goal = "password: private" }
        #expect(data.peer?.links[peer]?.queue.isEmpty == true)
        try advance(&data) { data,_ in data.sprints[0].goal = "복원" }
        #expect(data.peer?.links[peer]?.queue.last?.key == untouched.key)
    }

    @Test func filteringInFlightCancelsBatchAndRequeuesOtherRows() throws {
        var data = try workspace()
        try advance(&data) { _,ledger in
            let device = try #require(ledger.links[peer]?.device)
            _ = try ledger.links[peer]?.prepare(PeerGrant(device))
        }
        try advance(&data) { data,_ in data.tasks[0].criteria = "client_secret=private" }
        let link = try #require(data.peer?.links[peer])
        #expect(link.batch == nil)
        #expect(link.queue.compactMap(\.key) == [data.sprints[0].id,data.tasks[1].id,data.notes[0].id])
    }

    @Test func ackKeepsLiveEditAndDeletionUsesDependencyOrder() throws {
        var data = try workspace()
        try advance(&data) { _,ledger in
            let device = try #require(ledger.links[peer]?.device)
            _ = try ledger.links[peer]?.prepare(PeerGrant(device))
        }
        try advance(&data) { data,_ in data.tasks[0].title = "전송 중 편집" }
        let edit = try #require(data.peer?.links[peer]?.queue.first)
        try advance(&data) { _,ledger in
            var link = try #require(ledger.links[peer])
            for delta in link.sending { if let id = delta.key { link.known[id] = delta.value } }
            link.sending = []; link.batch = nil; ledger.links[peer] = link
        }
        #expect(data.peer?.links[peer]?.queue == [edit])
        try advance(&data) { data,_ in data.tasks[0].title = "password: private" }
        #expect(data.peer?.links[peer]?.queue.isEmpty == true)
        try advance(&data) { data,_ in data.blocks = []; data.tasks.removeFirst(); data.notes = [] }
        #expect(data.peer?.links[peer]?.queue.compactMap { $0.base?.kind } == [.block,.note,.task])
    }

    @Test func undoSuppressionAndConflictRefreshArePerRecord() throws {
        var data = try workspace()
        let first = try #require(data.peer?.links[peer]?.queue[1].value)
        let second = try #require(data.peer?.links[peer]?.queue[2].value)
        try advance(&data) { _,ledger in
            ledger.links[peer]?.restored = [PeerDelta(base:nil,value:first)]
            ledger.conflicts = [PeerConflict(peer:peer,base:nil,local:second,remote:second,reason:"검토")]
        }
        try advance(&data) { data,_ in data.tasks[1].title = "검토 중 편집" }
        #expect(data.peer?.conflicts.first?.local?.fields["title"] == "검토 중 편집")
        #expect(data.peer?.links[peer]?.restored?.first?.key == first.id)
        try advance(&data) { data,ledger in
            data.tasks[0].title = "되돌린 뒤 편집"
            ledger.conflicts.removeAll()
        }
        #expect(data.peer?.links[peer]?.restored == nil)
    }

    @Test func offerAndCountRespectBothEndpointsAndExcludeSending() throws {
        var data = try workspace()
        var link = try #require(data.peer?.links[peer])
        let scope = link.device.scope
        let note = data.notes[0].id, sprint = data.sprints[0].id
        let offered = try PeerMerge.offerIDs(data,scope:scope,origins:[note:"third"],peer:peer)
        #expect(offered.0 == [sprint] && offered.1.isEmpty)
        let hidden = try PeerMerge.offerIDs(data,scope:scope,origins:[sprint:"third"],peer:peer)
        #expect(hidden.0.isEmpty && hidden.1.isEmpty)
        data.notes[0].accessible = false
        let privateOffer = try PeerMerge.offerIDs(data,scope:scope,origins:[:],peer:peer)
        #expect(privateOffer.1.isEmpty)
        var grant = PeerGrant(link.device)
        grant.blocks = false; grant.notes = []
        var denied = try #require(link.queue[1].value)
        denied.scope = UUID()
        link.queue[1].base = denied
        #expect(link.sendableCount(grant) == 2)
        _ = try link.prepare(grant)
        #expect(link.sendableCount(grant) == 0)
        #expect(link.sendableCount(PeerGrant(link.device)) == 2)
    }

    @Test func crossedAckRebasesOnlyTheDivergedValue() throws {
        var data = try workspace()
        try advance(&data) { _,ledger in
            let device = try #require(ledger.links[peer]?.device)
            _ = try ledger.links[peer]?.prepare(PeerGrant(device))
        }
        let sent = try #require(data.peer?.links[peer]?.sending[1].value)
        var crossed = sent
        crossed.fields["title"] = "상대 편집"
        try advance(&data) { _,ledger in ledger.links[peer]?.known[sent.id] = crossed }
        try advance(&data) { _,ledger in
            var link = try #require(ledger.links[peer])
            for delta in link.sending {
                if let id = delta.key, link.known[id] == delta.base { link.known[id] = delta.value }
            }
            link.batch = nil; link.sending = []; ledger.links[peer] = link
        }
        let queue = try #require(data.peer?.links[peer]?.queue)
        #expect(queue.map(\.base) == [crossed])
        #expect(queue.map(\.value) == [sent])
    }

    @Test func progressDoesNotRequireAVersionChange() throws {
        struct LegacyFrame: Codable {
            var version = 1
            var message: PeerFrame.Message
        }
        let id = UUID()
        let legacy = try JSONEncoder().encode(LegacyFrame(message:.received(id)))
        let decoded = try JSONDecoder().decode(PeerFrame.self,from:legacy)
        #expect(decoded.remaining == nil)
        let frame = try JSONEncoder().encode(PeerFrame(message:.received(id),remaining:12))
        let older = try JSONDecoder().decode(LegacyFrame.self,from:frame)
        #expect(older.version == 1)
        guard case .received(let receipt) = older.message else {
            Issue.record("진행 정보가 기존 수신 확인을 변경했습니다.")
            return
        }
        #expect(receipt == id)
    }

    @Test func batchTitleChecksSeeEarlierRenames() throws {
        var data = try workspace()
        var ledger = try #require(data.peer)
        var link = try #require(ledger.links[peer])
        let rows = link.queue.compactMap(\.value)
        link.known = Dictionary(uniqueKeysWithValues:rows.map { ($0.id,$0) })
        link.queue = []; ledger.links[peer] = link
        var first = rows[1], second = rows[2]
        first.fields["title"] = "New Name"
        second.fields["title"] = "NEW    NAME"
        try ledger.receive(UUID(),changes:[PeerDelta(base:rows[1],value:first),PeerDelta(base:rows[2],value:second)],from:peer,data:&data)
        #expect(data.tasks[0].title == "New Name")
        #expect(data.tasks[1].title == rows[2].fields["title"])
        #expect(ledger.conflicts.first?.remote == second)
    }
}
