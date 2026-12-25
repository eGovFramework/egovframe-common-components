import Foundation
import Security
import Testing
@testable import MaruWorkbench

@MainActor struct PeerSyncTests {
    private func endpoint(_ root: URL) throws -> (PeerSync,SprintStore) {
        let attributes: [CFString:Any] = [kSecAttrKeyType:kSecAttrKeyTypeECSECPrimeRandom,kSecAttrKeySizeInBits:256]
        let key = try #require(SecKeyCreateRandomKey(attributes as CFDictionary,nil))
        let wire = PeerTransport(identity:try PeerIdentity(key:key),loopbackOnly:true)
        let store = SprintStore(directory:root.appendingPathComponent("Library/Application Support/MARU WorkBench/sprints"))
        let sync = PeerSync(transport:wire,home:root)
        sync.bind(store); sync.start(discover:true)
        try #require(sync.error.isEmpty,"\(sync.error)")
        return (sync,store)
    }
    private func until(_ a: PeerSync,_ b: PeerSync, line: SourceLocation = #_sourceLocation, _ check: () -> Bool) async throws {
        let end = ContinuousClock.now + .seconds(4)
        while !check() && ContinuousClock.now < end { try await Task.sleep(for:.milliseconds(15)) }
        try #require(check(),"A: \(a.error) B: \(b.error)",sourceLocation:line)
    }
    @Test func replayDoesNotDuplicateOrForwardAndRestorePauses() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let (sync,store) = try endpoint(root)
        defer {sync.stop()}
        let sprint = Sprint(title:"원격 전용",goal:"분리",start:Date(),end:Date().addingTimeInterval(3600))
        let task = SprintTask(sprintID:sprint.id,project:"",title:"전달 금지")
        let source = SprintData(sprints:[sprint],tasks:[task])
        let scope = PeerScope(sprints:[sprint.id])
        let batch = UUID()
        let items = try PeerMerge.export(source,scope:scope).map { PeerDelta(base:nil,value:$0) }
        try #require(store.update { data in
            var ledger = try #require(data.peer)
            for id in ["origin","third"] { ledger.links[id] = PeerLink(device:PeerDevice(id:id,scope:scope)) }
            try ledger.receive(batch,changes:items,from:"origin",data:&data)
            data.peer = ledger
        })
        try #require(store.data.tasks.count == 1)
        #expect(sync.pending["third"] == 0)
        let initial = store.data
        try #require(store.update { data in
            var ledger = try #require(data.peer)
            try ledger.receive(batch,changes:items,from:"origin",data:&data)
            data.peer = ledger
        })
        #expect(initial == store.data)
        sync.restore("origin")
        #expect(store.data.sprints.isEmpty && store.data.tasks.isEmpty)
        #expect(store.data.peer?.links["origin"]?.device.paused == true)
        #expect(sync.pending["third"] == 0)
    }

    @Test func restrictedProfileStopsBeforeListening() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let (sync,store) = try endpoint(root)
        defer {sync.stop()}
        let directory = root.appendingPathComponent("Library/Application Support/MARU WorkBench/network")
        try FileManager.default.createDirectory(at:directory,withIntermediateDirectories:true)
        for profile in ["public","si","unknown"] {
            try profile.write(to:directory.appendingPathComponent("profile"),atomically:true,encoding:.utf8)
            sync.start(discover:true)
            #expect(!sync.online && sync.port == nil && !sync.error.isEmpty)
        }
        #expect(store.data.peer?.links.isEmpty == true)
    }

    @Test func pairOfferSyncConflictAndRevoke() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let (a,source) = try endpoint(root.appendingPathComponent("a"))
        let (b,target) = try endpoint(root.appendingPathComponent("b"))
        defer { a.stop(); b.stop() }
        try await until(a,b) { a.port != nil && b.port != nil }
        let x = a.localID,y = b.localID
        a.connect(host:"127.0.0.1",port:try #require(b.port))
        try await until(a,b) { a.pairing[y] != nil && b.pairing[x] != nil }
        #expect(a.pairing[y] == b.pairing[x]); a.approve(y); b.approve(x)
        try await until(a,b) { a.connected.contains(y) && b.connected.contains(x) }
        let item = Sprint(title:"검토",goal:"공통 목표",start:Date(),end:Date().addingTimeInterval(86400))
        let task = SprintTask(sprintID:item.id,project:"",title:"검토할 작업")
        try #require(source.update { $0.sprints.append(item); $0.tasks.append(task) })
        var receiver = try #require(a.peers.first); receiver.scope.sprints.insert(item.id); receiver.metadata = true
        try a.save(receiver)
        try await until(a,b) { b.offers.contains { $0.id == item.id } }
        #expect(target.data.sprints.isEmpty)
        var sender = try #require(b.peers.first); sender.scope.sprints.insert(item.id); sender.metadata = true
        try b.save(sender); a.synchronize(y)
        try await until(a,b) { target.data.tasks.first?.title == task.title && a.pending[y] == 0 && b.peers.first?.profile != nil }
        #expect(b.conflicts.isEmpty)
        try await until(a,b) { b.peers.first?.status?.capabilities.contains(.sprint) == true }
        #expect(target.data.peer?.beforePairing != nil)
        a.stop(); b.stop()
        try #require(source.update { $0.tasks[0].title = "오프라인 편집" })
        #expect(a.pending[y] == 1)
        a.start(discover:false); b.start(discover:false)
        try await until(a,b) { a.port != nil && b.port != nil }
        a.connect(host:"127.0.0.1",port:try #require(b.port))
        try await until(a,b) { a.connected.contains(y) && b.connected.contains(x) }
        a.synchronize(y)
        try await until(a,b) { target.data.tasks.first?.title == "오프라인 편집" && a.pending[y] == 0 }
        try #require(target.update { $0.sprints[0].title = "수신 측" })
        try #require(source.update { $0.sprints[0].title = "송신 측" })
        a.synchronize(y)
        try await until(a,b) { !b.conflicts.isEmpty }
        #expect(target.data.sprints.first?.title == "수신 측")
        try b.resolve(try #require(b.conflicts.first),choice:.remote)
        #expect(target.data.sprints.first?.title == "송신 측")
        let reopened = SprintStore(directory:root.appendingPathComponent("b/Library/Application Support/MARU WorkBench/sprints"))
        #expect(reopened.data == target.data)
        b.revoke(x)
        try await until(a,b) { a.connected.isEmpty && b.peers.isEmpty }
        #expect(target.data.tasks.first?.id == task.id)
    }
}
