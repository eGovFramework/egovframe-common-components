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
        #expect(sync.pending["origin"] == 0)
        var resumed = try #require(sync.peers.first { $0.id == "origin" })
        resumed.paused = false
        try sync.save(resumed)
        #expect(sync.pending["origin"] == 0)
        #expect(store.data.peer?.links["origin"]?.known[sprint.id]?.fields["title"] == sprint.title)
    }

    @Test func pendingMergeRebasesLocalEditsAndChecksAuthorityBeforeSaving() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let (sync,store) = try endpoint(root)
        defer { sync.stop() }
        let sprint = Sprint(title:"초기",goal:"초기",start:Date(),end:Date().addingTimeInterval(3600))
        try #require(store.update { $0.sprints = [sprint] })
        var checks = 0
        try await store.updatePeer(authorize: {
            checks += 1
            if checks == 2 { try #require(store.update { $0.sprints[0].goal = "동시 로컬 편집" }) }
        }) { journal,data in
            data.sprints[0].title = "수신 제목"
            journal.log("peer","전달")
        }
        #expect(store.data.sprints.first?.goal == "동시 로컬 편집")
        #expect(store.data.sprints.first?.title == "수신 제목")
        #expect(sync.history.filter { $0.message == "전달" }.count == 1)
        checks = 0
        do {
            try await store.updatePeer(authorize: {
                checks += 1
                if checks == 2 { throw PeerWireError.revoked }
            }) { _,data in data.sprints.removeAll() }
            Issue.record("승인 철회 후 변경이 저장됨")
        } catch PeerWireError.revoked {}
        store.reload()
        #expect(store.data.sprints.first?.title == "수신 제목")
    }

    @Test func automaticBurstAcrossBatchesAcknowledgesOnlyFinalValues() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let (a,source) = try endpoint(root.appendingPathComponent("a"))
        let (b,target) = try endpoint(root.appendingPathComponent("b"))
        defer { a.stop(); b.stop() }
        try await until(a,b) { a.port != nil && b.port != nil }
        let x = a.localID,y = b.localID
        a.connect(host:"127.0.0.1",port:try #require(b.port))
        try await until(a,b) { a.pairing[y] != nil && b.pairing[x] != nil }
        a.approve(y); b.approve(x)
        try await until(a,b) { a.connected.contains(y) && b.connected.contains(x) }
        let sprint = Sprint(title:"일괄",goal:"동기화",start:Date(),end:Date().addingTimeInterval(7200))
        let tasks = (1...205).map { SprintTask(sprintID:sprint.id,project:"",title:"작업 \($0)") }
        try #require(source.update { $0.sprints = [sprint]; $0.tasks = tasks })
        var sender = try #require(a.peers.first)
        sender.scope.sprints = [sprint.id]; sender.automatic = true
        try a.save(sender)
        try await until(a,b) { b.offers.contains { $0.id == sprint.id } }
        var receiver = try #require(b.peers.first)
        receiver.scope = sender.scope; receiver.automaticReceive = true
        try b.save(receiver)
        try await until(a,b) { a.pending[y] == 0 && target.data.tasks.count == tasks.count }
        #expect(a.progress[y]?.send.completed == 206)
        #expect(b.progress[x]?.receive.remaining == 0)
        #expect(b.progress[x]?.receive.completed == 206)
        #expect(Set(target.data.tasks.map(\.id)) == Set(tasks.map(\.id)))
        for i in 1...12 { try #require(source.update { $0.tasks[0].title = "수정 \(i)" }) }
        try await until(a,b) { a.pending[y] == 0 && target.data.tasks.first(where: { $0.id == tasks[0].id })?.title == "수정 12" }
        #expect(b.conflicts.isEmpty && a.conflicts.isEmpty)
        #expect(a.progress[y]?.send.completed == 1 && b.progress[x]?.receive.completed == 1)
        #expect(target.data.tasks.count == tasks.count)
    }

    @Test func crossedChangesConvergeAndRestoreDoesNotEcho() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let (a,left) = try endpoint(root.appendingPathComponent("left"))
        let (b,right) = try endpoint(root.appendingPathComponent("right"))
        defer { a.stop(); b.stop() }
        try await until(a,b) { a.port != nil && b.port != nil }
        let x = a.localID, y = b.localID
        let port = try #require(b.port)
        a.connect(host:"127.0.0.1",port:port)
        try await until(a,b) { a.pairing[y] != nil && b.pairing[x] != nil }
        #expect(a.connectionCounts.total == 0)
        a.approve(y); b.approve(x)
        try await until(a,b) { a.connected.contains(y) && b.connected.contains(x) }
        #expect(a.connectionCounts.total == 1 && b.connectionCounts.unclassified == 1)
        b.start(discover:false); b.start(discover:true); b.start(discover:false)
        #expect(b.port == port && b.connected.contains(x))
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let sprint = Sprint(title:"원본",goal:"확인",start:start,end:start.addingTimeInterval(7200))
        let task = SprintTask(sprintID:sprint.id,project:"",title:"복원 기준")
        try #require(left.update { $0.sprints = [sprint]; $0.tasks = [task] })
        var receiver = try #require(a.peers.first)
        receiver.scope.sprints.insert(sprint.id)
        receiver.automaticReceive = true
        try a.save(receiver)
        try await until(a,b) { b.offers.contains { $0.id == sprint.id } }
        var sender = try #require(b.peers.first)
        sender.scope = receiver.scope
        sender.automaticReceive = true
        try b.save(sender); a.synchronize(y)
        try await until(a,b) { right.data.tasks.first?.title == task.title && a.pending[y] == 0 }

        // Stage both outgoing batches before either endpoint can observe the other's edit.
        for (store,id,title) in [(left,y,"왼쪽"),(right,x,"오른쪽")] {
            try #require(store.update { $0.sprints[0].title = title })
            let staged = store.update { data in
                var link = try #require(data.peer?.links[id])
                let grant = PeerGrant(link.device)
                let prepared = try link.prepare(grant)
                try #require(prepared != nil)
                data.peer?.links[id] = link
            }
            try #require(staged)
        }
        a.synchronize(y); b.synchronize(x)
        try await until(a,b) { a.conflicts.count == 1 && b.conflicts.count == 1 && a.pending[y] == 0 && b.pending[x] == 0 }
        try #require(a.peers.first?.remoteConflicts == 1 && b.peers.first?.remoteConflicts == 1)
        try b.resolve(try #require(b.conflicts.first),choice:.remote)
        b.synchronize(x)
        try await until(a,b) { a.conflicts.isEmpty && b.conflicts.isEmpty && b.pending[x] == 0 && b.peers.first?.remoteConflicts == 0 }
        #expect(left.data.sprints == right.data.sprints)
        #expect(left.data.sprints.first?.title == "왼쪽")

        try #require(left.update { $0.tasks[0].title = "되돌릴 수정" })
        a.synchronize(y)
        try await until(a,b) { right.data.tasks.first?.title == "되돌릴 수정" && a.pending[y] == 0 }
        b.restore(x)
        try await until(a,b) { a.connected.isEmpty && b.connected.isEmpty }
        #expect(a.connectionCounts.total == 0 && b.connectionCounts.total == 0)
        #expect(right.data.tasks.first?.title == "복원 기준")
        #expect(b.pending[x] == 0)
        var resumed = try #require(b.peers.first)
        resumed.paused = false
        try b.save(resumed)
        b.connect(host:"192.0.2.1",port:port)
        #expect(!b.error.isEmpty)
        a.connect(host:"127.0.0.1",port:port)
        try await until(a,b) { a.connected.contains(y) && b.connected.contains(x) }
        #expect(b.error.isEmpty)
        b.synchronize(x)
        try #require(right.update { $0.sprints[0].goal = "새 목표" })
        b.synchronize(x)
        try await until(a,b) { left.data.sprints.first?.goal == "새 목표" && b.pending[x] == 0 }
        #expect(left.data.tasks.first?.title == "되돌릴 수정")
        #expect(a.conflicts.isEmpty && b.conflicts.isEmpty)
        try #require(right.update { $0.tasks[0].title = "복원 후 새 편집" })
        b.synchronize(x)
        try await until(a,b) { left.data.tasks.first?.title == "복원 후 새 편집" && b.pending[x] == 0 }
    }

    @Test func decisionCannotReplaceAnEditMadeDuringReview() throws {
        let start = Date(timeIntervalSince1970: 1_800_000_000)
        let sprint = Sprint(title:"기준",goal:"목표",start:start,end:start.addingTimeInterval(7200))
        var data = SprintData(sprints:[sprint])
        let scope = PeerScope(sprints:[sprint.id])
        let original = try #require(try PeerMerge.export(data,scope:scope).first)
        let id = "peer"
        var ledger = PeerLedger()
        var link = PeerLink(device:PeerDevice(id:id,scope:scope))
        link.known[sprint.id] = original
        data.sprints[0].title = "전송한 편집"
        let sent = try #require(try PeerMerge.export(data,scope:scope).first)
        link.capture([sent],excluding:[],existing:[sprint.id])
        let batch = try link.prepare(PeerGrant(link.device))
        let change = try #require(batch?.1.first)
        ledger.links[id] = link
        var incoming = original
        incoming.fields["title"] = "상대 편집"
        try ledger.receive(UUID(),changes:[PeerDelta(base:original,value:incoming)],from:id,data:&data)
        try #require(ledger.conflicts.count == 1)
        data.sprints[0].title = "검토 중 새 편집"
        try ledger.capture(data)
        try ledger.receive(UUID(),changes:[PeerDelta(base:sent,value:incoming,resolves:change.id)],from:id,data:&data)
        #expect(data.sprints[0].title == "검토 중 새 편집")
        #expect(ledger.conflicts.first?.local?.fields["title"] == "검토 중 새 편집")
        #expect(ledger.conflicts.first?.remote == incoming)
    }

    @Test func reconnectRequiresOptInAndNeverOpensRegistrationOnLaunch() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at:root) }
        let (sync,store) = try endpoint(root)
        defer { sync.stop() }
        sync.setReconnect(true)
        let directory = root.appendingPathComponent("Library/Application Support/MARU WorkBench/sprints")
        sync.stop()
        let reopened = SprintStore(directory:directory)
        sync.bind(reopened)
        #expect(sync.reconnect && sync.online && !sync.discovering)
        sync.turnOff()
        let again = SprintStore(directory:directory)
        sync.bind(again)
        #expect(!sync.online && !sync.reconnect)
        #expect(store.data.peer?.reconnect == true)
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

    @Test func localWorkspaceSurvivesConcurrentTaskEditsWithoutCrossingTheWire() async throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: root) }
        let (a, left) = try endpoint(root.appendingPathComponent("a"))
        let (b, right) = try endpoint(root.appendingPathComponent("b"))
        defer { a.stop(); b.stop() }
        try await until(a,b) { a.port != nil && b.port != nil }
        let x = a.localID, y = b.localID
        a.connect(host:"127.0.0.1",port:try #require(b.port))
        try await until(a,b) { a.pairing[y] != nil && b.pairing[x] != nil }
        a.approve(y); b.approve(x)
        try await until(a,b) { a.connected.contains(y) && b.connected.contains(x) }

        let sprint = Sprint(title:"연결 검토",goal:"상태 비교",start:Date(),end:Date().addingTimeInterval(86400))
        let project = UUID()
        let task = SprintTask(sprintID:sprint.id,project:"/private/localA",title:"확인",assignee:"private-owner")
        try #require(left.update { data in
            data.sprints.append(sprint)
            data.tasks.append(task)
            for kind in ["source","tree","run"] {
                try data.linkWorkspace(.init(taskID:task.id,project:task.project,kind:kind,key:"private-receipt",
                                             revision:"private-hash",label:"private-text",path:"/private/socket"))
            }
        })
        var outbound = try #require(a.peers.first), inbound = try #require(b.peers.first)
        func projectAt(_ path: String) -> Inventory.Project {
            Inventory.Project(worktrees: [], worktreeError: false, id: path, group: "personal", name: "api",
                              path: path, branch: "main", stack: [], notes: [], stackKey: nil, attention: false)
        }
        a.setProjects([projectAt(task.project)])
        b.setProjects([projectAt("/other/localB")])
        outbound.scope = PeerScope(sprints:[sprint.id],projects:[project:task.project])
        inbound.scope = PeerScope(sprints:[sprint.id],projects:[project:"/other/localB"])
        outbound.automaticReceive = true
        inbound.automaticReceive = true
        let wire = try JSONEncoder().encode(PeerMerge.export(left.data,scope:outbound.scope))
        #expect(!String(decoding:wire,as:UTF8.self).contains("private"))
        try b.save(inbound); try a.save(outbound)
        a.synchronize(y)
        try await until(a,b) { right.data.tasks.first?.id == task.id && a.pending[y] == 0 }
        let received = try #require(right.data.tasks.first)
        #expect(received.project == "/other/localB" && received.assignee == nil)
        #expect(right.data.workspaceLinks == nil)
        try #require(right.update { data in
            try data.linkWorkspace(.init(taskID:task.id,project:received.project,kind:"tree",key:"other",revision:"v1",label:"localB"))
            data.tasks[0].title = "수신 편집"
        })
        try #require(left.update { $0.tasks[0].title = "송신 편집" })
        a.synchronize(y)
        try await until(a,b) { !b.conflicts.isEmpty }
        #expect(right.data.tasks.first?.title == "수신 편집")
        try b.resolve(try #require(b.conflicts.first),choice:.remote)
        #expect(right.data.tasks.first?.title == "송신 편집")
        #expect(right.data.links(for:received).map(\.key) == ["other"])
        #expect(left.data.links(for:task).count == 3)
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
        receiver.automaticReceive = true
        try a.save(receiver)
        try await until(a,b) { b.offers.contains { $0.id == item.id } }
        #expect(target.data.sprints.isEmpty)
        var sender = try #require(b.peers.first); sender.scope.sprints.insert(item.id); sender.metadata = true
        try b.save(sender); a.synchronize(y)
        try await until(a,b) { b.incoming[x] != nil && a.held.contains(y) }
        #expect(target.data.tasks.isEmpty && b.peers.first?.profile == nil)
        #expect(a.pending[y] != 0 && a.peers.first?.lastSync == nil)
        b.synchronize(x)
        try await until(a,b) { target.data.tasks.first?.title == task.title && a.pending[y] == 0 && b.peers.first?.profile != nil }
        #expect(b.incoming.isEmpty && a.held.isEmpty)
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
        try await until(a,b) { b.incoming[x] != nil && a.held.contains(y) }
        #expect(target.data.tasks.first?.title == task.title)
        var receiveOnlyAuto = try #require(b.peers.first)
        receiveOnlyAuto.automaticReceive = true
        try b.save(receiveOnlyAuto)
        try await until(a,b) { target.data.tasks.first?.title == "오프라인 편집" && a.pending[y] == 0 }
        #expect(!receiveOnlyAuto.automatic && a.held.isEmpty)
        try #require(target.update { $0.sprints[0].title = "수신 측" })
        try #require(source.update { $0.sprints[0].title = "송신 측" })
        a.synchronize(y)
        try await until(a,b) { !b.conflicts.isEmpty && a.peers.first?.remoteConflicts == 1 && a.pending[y] == 0 }
        #expect(a.history.first?.message.contains("상대 충돌 검토 1건") == true)
        #expect(target.data.sprints.first?.title == "수신 측")
        try b.resolve(try #require(b.conflicts.first),choice:.remote)
        #expect(target.data.sprints.first?.title == "송신 측")
        b.synchronize(x)
        try await until(a,b) { a.peers.first?.remoteConflicts == 0 && b.pending[x] == 0 }
        #expect(a.conflicts.isEmpty)
        let reopened = SprintStore(directory:root.appendingPathComponent("b/Library/Application Support/MARU WorkBench/sprints"))
        #expect(reopened.data == target.data)
        b.revoke(x)
        try await until(a,b) { a.connected.isEmpty && b.peers.isEmpty }
        #expect(target.data.tasks.first?.id == task.id)
    }
}
