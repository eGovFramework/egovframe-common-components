import AppKit
import Combine
import Foundation

struct PeerConnectionCounts {
    private(set) var clients = 0
    private(set) var servers = 0
    private(set) var hybrid = 0
    private(set) var unclassified = 0
    var total: Int { clients + servers + hybrid + unclassified }

    init(links: [String:PeerLink], connected: Set<String>) {
        // A pause or revocation can reach the ledger before the wire closes.
        for id in connected {
            guard let device = links[id]?.device, !device.paused else { continue }
            switch device.profile?.category {
            case .client: clients += 1
            case .server, .compute: servers += 1
            case .hybrid: hybrid += 1
            case nil: unclassified += 1
            }
        }
    }

    var breakdown: String {
        var text = "단말 \(clients) · 서버 \(servers)"
        if hybrid > 0 { text += " · 복합 \(hybrid)" }
        if unclassified > 0 { text += " · 미분류 \(unclassified)" }
        return text
    }
}

@MainActor final class PeerSync: ObservableObject {
    static let shared = PeerSync()
    private let wire: PeerTransport
    private weak var store: SprintStore?
    private var observation: AnyCancellable?
    private var expiry: Task<Void,Never>?
    private var timer: Task<Void,Never>?
    private var grants = [String:PeerGrant]()
    private var sessions = [String:UUID]()
    private var scheduled = [String:Task<Void,Never>]()
    private enum Work {
        case packet(Data), approval(UUID)
    }
    private var backlog = [(id:String,work:Work)]()
    private var processing = false
    @Published private(set) var progress = [String:PeerProgress]()
    private var inflight = Set<String>()
    // One unacknowledged batch per session. The sender retains the durable copy.
    struct Incoming {
        let batch: UUID
        let items: [PeerDelta]
        let reviewCount: Int?
        let remaining: Int?
    }
    @Published private(set) var incoming = [String:Incoming]()
    @Published private(set) var held = Set<String>()
    var reconnect: Bool { ledger.reconnect == true }
    private var requested = [String:UUID]()
    private var retries = [String:Date]()
    private var attempts = [String:Int]()
    private var lease: Int32 = -1
    private let home: URL
    private var ledger = PeerLedger()
    @Published private(set) var connected = Set<String>()
    @Published private(set) var awaiting = Set<String>()
    @Published private(set) var pairing = [String:String]()
    @Published private(set) var services = [String]()
    @Published private(set) var port: UInt16?
    @Published private(set) var localID = ""
    @Published private(set) var online = false
    @Published private(set) var discovering = false
    @Published var error = ""
    var local: PeerProfile { ledger.local }
    var connectionCounts: PeerConnectionCounts { PeerConnectionCounts(links: ledger.links, connected: connected) }
    var peers: [PeerDevice] { ledger.links.values.map(\.device).sorted { $0.id < $1.id } }
    var conflicts: [PeerConflict] { ledger.conflicts }
    var offers: [PeerOffer] { ledger.offers }
    var history: [PeerLog] { ledger.history }
    var inbox: [PeerManifest] { ledger.inbox }
    var pending: [String:Int] { ledger.links.mapValues { $0.queue.count + $0.sending.count } }
    func name(_ id: String) -> String { ledger.links[id]?.device.name ?? "해제한 기기" }
    private(set) var allowedProjects = Set<String>()
    func setProjects(_ projects: [Inventory.Project]) {
        allowedProjects = Set(projects.filter(\.personalAllowed).map(\.path))
    }
    init(transport: PeerTransport? = nil, home: URL = FileManager.default.homeDirectoryForCurrentUser) {
        self.home = home
        wire = transport ?? PeerTransport()
        wire.onEvent = { [weak self] event in self?.handle(event) }
    }
    func bind(_ store: SprintStore) {
        guard self.store !== store else { return }
        if self.store != nil { stop() }
        self.store = store
        ledger = store.data.peer ?? PeerLedger()
        observation = store.$data.sink { [weak self] data in
            guard let self, let journal = data.peer, journal != ledger else { return }
            for id in connected {
                guard let link = journal.links[id],link.device.automatic,link.device.direction.canSend,
                      !link.device.paused,link.batch == nil,!link.queue.isEmpty,
                      link.queue != ledger.links[id]?.queue else { continue }
                scheduleSend(id)
            }
            objectWillChange.send(); ledger = journal
        }
        if reconnect { start(discover:false) }
    }
    func setReconnect(_ enabled: Bool) {
        perform {
            if enabled { try permitted() }
            try commit { journal,_ in journal.reconnect = enabled }
            if enabled && !online { start(discover:false) }
            else if online { updateReconnect() }
        }
    }
    func turnOff() {
        if reconnect { setReconnect(false) }
        stop()
    }
    private func updateReconnect() {
        wire.setReconnection(reconnect,paused:Set(ledger.links.compactMap { $0.value.device.paused ? $0.key : nil }))
    }
    private func perform(_ body: () throws -> Void) {
        do { error = ""; try body() } catch { self.error = error.localizedDescription }
    }
    private func commit(_ edit: (inout PeerLedger,inout SprintData) throws -> Void) throws {
        guard let store else { throw SprintIssue("스프린트 저장소를 열어 주세요.") }
        guard store.update({ data in
            var journal = data.peer ?? ledger
            if data.peer == nil { journal.beforePairing = try PeerBackup.snapshot(data) }
            try edit(&journal,&data)
            data.peer = journal
        }) else { throw SprintIssue(store.error) }
    }
    private func permitted() throws {
        try DevelopmentNetwork.check(home: home, operation: "기기 연결")
    }
    func start(discover: Bool) {
        perform {
            do { try permitted() } catch { stop(); throw error }
            if online {
                wire.setDiscovery(discover)
                updateDiscovery(discover)
                return
            }
            guard let store,store.error.isEmpty else { throw SprintIssue("로컬 작업 저장소를 확인하세요.") }
            let file = home.appendingPathComponent("Library/Application Support/MARU WorkBench/sprints/.peer-session")
            let fd = open(file.path,O_CREAT | O_RDWR | O_NOFOLLOW | O_CLOEXEC,0o600)
            guard fd >= 0 else { throw SprintIssue("기기 연결 잠금 파일을 열 수 없습니다.") }
            guard flock(fd,LOCK_EX | LOCK_NB) == 0 else { close(fd); throw SprintIssue("다른 WorkBench에서 이미 연결 중입니다.") }
            lease = fd
            do {
                let identity = try wire.localID
                if ledger.identity != identity {
                    try commit { journal,_ in
                        if journal.identity != nil { journal = PeerLedger(local:journal.local) }
                        journal.identity = identity
                    }
                }
                localID = identity
                try wire.start(trusted:Set(ledger.links.keys),discover:discover)
                updateReconnect()
            } catch { stop(); throw error }
            online = true
            updateDiscovery(discover)
            timer = Task { [weak self] in
                while !Task.isCancelled {
                    try? await Task.sleep(for:.seconds(5))
                    guard !Task.isCancelled,let self else {return}
                    self.tick()
                }
            }
        }
    }
    private func updateDiscovery(_ enabled: Bool) {
        expiry?.cancel()
        discovering = enabled
        services = []
        guard enabled else { return }
        expiry = Task { [weak self] in
            try? await Task.sleep(for:.seconds(120))
            guard !Task.isCancelled else {return}
            self?.discovering = false; self?.services = []
        }
    }
    func stop() {
        expiry?.cancel(); timer?.cancel(); wire.stop()
        if lease >= 0 { close(lease); lease = -1 }
        online = false; discovering = false; port = nil; services = []; connected = []; pairing = [:]; awaiting = []
        grants = [:]; inflight = []; requested = [:]; retries = [:]; attempts = [:]
        incoming = [:]; held = []
        sessions.removeAll(); backlog.removeAll(); progress.removeAll()
        for task in scheduled.values { task.cancel() }
        scheduled.removeAll()
    }
    func connect(host: String, port: UInt16) { perform { try permitted(); try wire.connect(host:host,port:port) } }
    func connect(service: String) { perform { try permitted(); try wire.connect(service:service) } }
    func approve(_ id: String) {
        guard pairing[id] != nil else {return}
        perform { try permitted(); awaiting.insert(id); wire.approve(id) }
    }
    func reject(_ id: String) { wire.reject(id) }
    func revoke(_ id: String) {
        wire.revoke(id)
        perform {
            try commit { journal,_ in
                journal.links[id] = nil
                journal.inbox.removeAll { $0.peer == id }; journal.offers.removeAll { $0.peer == id }
                journal.conflicts.removeAll { $0.peer == id }
                journal.log(id,"신뢰 해제 · 병합한 작업은 이 Mac에 유지")
            }
        }
    }
    func decline(_ offer: PeerOffer) {
        perform { try commit { journal,_ in
            journal.links[offer.peer]?.declined.insert(offer.id); journal.offers.removeAll { $0 == offer }
        } }
    }
    func saveProfile(_ profile: PeerProfile) throws {
        guard profile.id == local.id else { throw SprintIssue("기기 정보가 바뀌었습니다.") }
        try commit { journal,_ in journal.local = try profile.checked() }
    }
    func saveRemote(_ profile: PeerProfile,peer: String) throws {
        try commit { journal,_ in
            guard let device = journal.links[peer]?.device,device.metadata, device.direction.canSend,
                  device.profile?.id == profile.id else { throw SprintIssue("기기 정보 송신 범위를 확인하세요.") }
            journal.links[peer]?.device.profile = try profile.checked()
        }
    }
    func save(_ device: PeerDevice) throws {
        let id = device.id
        guard Set(device.scope.projects.values).isSubset(of:allowedProjects),device.scope.sprints.count <= 256,
              device.scope.notes.count <= 1024 else { throw SprintIssue("개인 프로젝트 연결과 공유 범위를 확인하세요.") }
        try commit { journal,_ in
            guard var link = journal.links[id], device.profile == link.device.profile else { throw SprintIssue("기기 정보가 변경되었습니다. 다시 확인하세요.") }
            let changed = link.device.scope != device.scope || link.device.direction != device.direction || link.device.metadata != device.metadata
            link.device = device
            if changed {
                link.restrict()
                link.backup = nil
                journal.conflicts.removeAll { item in
                    guard item.peer == id, let row = item.remote ?? item.local ?? item.base else {return false}
                    return !link.permits(row) || !device.direction.canReceive
                }
            }
            journal.links[id] = link
            if !device.configurations || !device.direction.canReceive { journal.inbox.removeAll { $0.peer == id } }
            journal.offers.removeAll { $0.peer == id && ($0.isNote ? device.scope.notes : device.scope.sprints).contains($0.id) }
            journal.log(id,device.paused ? "동기화 일시 정지" : "기기 설정 저장")
        }
        if online { updateReconnect() }
        if ledger.links[id]?.batch == nil {
            if inflight.remove(id) != nil { progress[id] = nil }
            held.remove(id)
        }
        if device.paused { inflight.remove(id); grants[id] = nil; wire.disconnect(id) }
        else if connected.contains(id) {
            perform {
                if let waiting = incoming[id] {
                    guard accepts(waiting.items,device) else { wire.disconnect(id); return }
                    if device.receivesAutomatically { enqueue(.approval(waiting.batch),from:id); return }
                }
                try hello(id,request:device.automatic && device.direction.canSend)
            }
        }
    }
    func restore(_ id: String) {
        perform {
            try commit { journal,data in
                guard var link = journal.links[id],let snapshot = link.backup else { throw SprintIssue("저장된 수신 전 복원점이 없습니다.") }
                let decoder = JSONDecoder()
                var now = data; now.peer = nil
                guard try decoder.decode(SprintData.self,from:snapshot.after) == now else { throw SprintIssue("수신 이후 로컬 변경이 있어 복원하지 않았습니다.") }
                data = try decoder.decode(SprintData.self,from:snapshot.before)
                // Keep the remote baseline and previously queued local edits. Only the
                // rows changed by this undo must not be echoed back as edits/deletions.
                let scope = link.device.scope
                let after = try PeerMerge.export(now,scope:scope) + Array(link.mirrors.values)
                let before = try PeerMerge.export(data,scope:scope) + Array(snapshot.mirrors.values)
                var undo = link.restored ?? []
                let previous = Dictionary(before.map { ($0.id,$0) },uniquingKeysWith:{ first,_ in first })
                let current = Dictionary(after.map { ($0.id,$0) },uniquingKeysWith:{ first,_ in first })
                let changed = Set(current.keys).union(previous.keys).filter { current[$0] != previous[$0] }
                undo.removeAll { $0.key.map(changed.contains) == true }
                for key in changed { undo.append(PeerDelta(base:current[key],value:previous[key])) }
                link.restored = undo.isEmpty ? nil : undo
                link.mirrors = snapshot.mirrors; link.backup = nil
                link.device.paused = true
                if link.sending.contains(where:{ $0.key.map(changed.contains) == true }) {
                    link.sending = []; link.batch = nil
                }
                journal.links[id] = link
                journal.log(id,"수신 전 상태 복원 · 동기화 일시 정지")
            }
            updateReconnect()
            wire.disconnect(id)
        }
    }
    func reviewRecords(_ conflict: PeerConflict) -> [PeerRecord] {
        guard conflicts.contains(conflict),let scope = (conflict.local ?? conflict.remote)?.scope,
              let data = store?.data,let device = ledger.links[conflict.peer]?.device,device.direction.canSend,
              let rows = try? PeerMerge.export(data,scope:device.scope) else {return []}
        return rows.filter { $0.scope == scope && $0.kind != .note && (ledger.origins[$0.id] ?? conflict.peer) == conflict.peer }
    }
    func resolve(_ conflict: PeerConflict,choice: PeerChoice) throws {
        let id = conflict.peer
        try commit { journal,data in
            guard let index = journal.conflicts.firstIndex(of:conflict),var link = journal.links[id],
                  let row = conflict.local ?? conflict.remote ?? conflict.base,PeerGrant(link.device).allows(row),
                  try journal.current(row,link:link,data:data) == conflict.local else { throw SprintIssue("원본이 변경되었습니다. 다시 비교하세요.") }
            var copy = false
            let result: PeerRecord?
            switch choice {
            case .local: result = conflict.local
            case .remote: result = conflict.remote
            case .copy: result = conflict.remote; copy = true
            case .manual(let edited):
                guard edited.id == row.id, edited.kind == row.kind,edited.scope == row.scope else {throw SprintIssue("대상이 변경되었습니다.")}
                result = edited
            }
            if result != conflict.local || copy {
                try journal.put(result,previous:conflict.local,link:&link,data:&data,resolving:true,copy:copy)
            }
            if let token = conflict.incomingChange, link.device.direction.canSend, row.kind != .block {
                let final = copy ? conflict.local : result
                let base = conflict.remote ?? (final == nil ? conflict.local : nil)
                if base != nil || final != nil {
                    link.queue.removeAll { $0.key == row.id }
                    link.queue.append(PeerDelta(base:base,value:final,resolves:token))
                }
            }
            journal.conflicts.remove(at:index); journal.links[id] = link; journal.log(id,"충돌 해결 1건")
        }
        if connected.contains(id) {
            perform { try hello(id,request:ledger.links[id]?.device.automatic == true) }
        }
    }
    func discard(_ item: PeerManifest) throws {
        try commit { journal,_ in journal.inbox.removeAll { $0 == item } }
    }
    func send(_ data: Data,to id: String) throws {
        guard let device = ledger.links[id]?.device,device.configurations,device.direction.canSend,grants[id]?.configurations == true else {
            throw SprintIssue("양쪽의 구성 공유 허용과 연결을 확인하세요.")
        }
        _ = try ManagementTransfer.decode(data)
        try transmit(.manifest(UUID(),data),to:id)
        try commit { journal,_ in journal.log(id,"구성 전송 요청 · 적용은 상대가 승인") }
    }
}

extension PeerSync {
    private func handle(_ event: PeerTransportEvent) {
        switch event {
        case .listening(let value): port = value
        case .discovered(let values): services = values
        case .pairing(let id,let code): pairing[id] = code
        case .failed(let message): error = message
        case .disconnected(let id):
            sessions[id] = nil; progress[id] = nil
            scheduled.removeValue(forKey:id)?.cancel()
            backlog.removeAll { $0.id == id }
            connected.remove(id); pairing[id] = nil; awaiting.remove(id); grants[id] = nil; inflight.remove(id)
            requested[id] = nil; incoming[id] = nil; held.remove(id)
        case .connected(let id):
            do {
                try permitted()
                guard ledger.links[id] != nil || awaiting.contains(id) else { throw PeerWireError.approval }
                try commit { journal,_ in
                    guard journal.links[id] != nil || journal.links.count < 32 else { throw PeerWireError.limit }
                    var link = journal.links[id] ?? PeerLink(device:PeerDevice(id:id))
                    guard !link.device.paused else { throw SprintIssue("일시 정지한 기기입니다.") }
                    if let date = link.device.lastConnected, date.timeIntervalSinceNow < -90*86400 {
                        link.device.automatic = false
                        link.device.automaticReceive = false
                        link.device.scope = PeerScope(); link.device.metadata = false; link.device.configurations = false
                        link.restrict(); journal.log(id,"장기 미접속 · 공유 범위를 다시 선택하세요.")
                    }
                    link.device.lastConnected = Date(); link.device.remoteConflicts = nil
                    journal.links[id] = link
                    journal.log(id,"상호 인증 연결 완료")
                }
                sessions[id] = UUID()
                connected.insert(id); pairing[id] = nil; awaiting.remove(id)
                error = ""; attempts[id] = nil; retries[id] = nil
                try hello(id,request:ledger.links[id]?.device.automatic == true)
            } catch { self.error = error.localizedDescription; wire.disconnect(id) }
        case .received(let id,let bytes): enqueue(.packet(bytes),from:id)
        }
    }

    // Serialize network writes against a single store. Cap pending frames per
    // session so a slow merge never creates an unbounded chain of detached tasks.
    private func enqueue(_ work: Work,from id: String) {
        guard sessions[id] != nil else { return }
        if case let .approval(batch) = work, backlog.contains(where: {
            if case let .approval(other) = $0.work { return $0.id == id && batch == other }
            return false
        }) { return }
        guard backlog.lazy.filter({ $0.id == id }).prefix(16).count < 16 else {
            error = PeerWireError.limit.localizedDescription; wire.disconnect(id); return
        }
        backlog.append((id,work))
        guard !processing else { return }
        processing = true
        Task { [weak self] in await self?.drain() }
    }
    private func drain() async {
        defer { processing = false }
        while !backlog.isEmpty {
            let (id,work) = backlog.removeFirst()
            guard let session = sessions[id] else { continue }
            do {
                switch work {
                case let .approval(batch):
                    guard let waiting = incoming[id], waiting.batch == batch else { continue }
                    try await apply(waiting,from:id,session:session,approved:true)
                    try hello(id,request:true)
                case let .packet(bytes):
                    let packet = try await Task.detached(priority:.userInitiated) {
                        try JSONDecoder().decode(PeerFrame.self,from:bytes)
                    }.value
                    try authorize(id,session)
                    guard packet.version == 1, (packet.reviewCount ?? 0) >= 0,
                          (0...Int.max-100).contains(packet.remaining ?? 0) else { throw PeerWireError.incompatible }
                    if let batch = packet.awaitingApproval, ledger.links[id]?.batch == batch, inflight.contains(id) {
                        held.insert(id)
                    }
                    try await receive(packet,from:id,session:session)
                }
            } catch {
                guard sessions[id] == session else { continue }
                self.error = error.localizedDescription; wire.disconnect(id)
            }
        }
    }
    private func authorize(_ id: String,_ session: UUID) throws {
        guard sessions[id] == session,ledger.links[id]?.device.paused == false else { throw PeerWireError.approval }
        try permitted()
    }
    private func commitNetwork<T: Sendable>(_ id: String,_ session: UUID,projects: Bool = false,
        edit: @escaping @Sendable (inout PeerLedger,inout SprintData) throws -> T) async throws -> T {
        guard let store else { throw PeerWireError.unavailable }
        return try await store.updatePeer(authorize: {
            try self.authorize(id,session)
            if projects, let device = self.ledger.links[id]?.device,
               !Set(device.scope.projects.values).isSubset(of:self.allowedProjects) {
                throw SprintIssue("개인 프로젝트 연결을 확인하세요.")
            }
        },edit:edit)
    }
    private func transmit(_ message: PeerFrame.Message,to id: String) throws {
        try permitted()
        guard online,connected.contains(id),ledger.links[id]?.device.paused == false else { throw PeerWireError.unavailable }
        let count = conflicts.lazy.filter { $0.peer == id }.count
        let frame = PeerFrame(message:message,reviewCount:count,awaitingApproval:incoming[id]?.batch)
        try wire.send(JSONEncoder().encode(frame),to:id)
    }
    private func hello(_ id: String,request: Bool,reply: UUID? = nil) throws {
        guard let link = ledger.links[id],let data = store?.data else {throw PeerWireError.unavailable}
        let device = link.device
        let (scopes,notes) = device.direction.canSend
            ? try PeerMerge.offerIDs(data,scope:device.scope,origins:ledger.origins,peer:id) : ([],[:])
        let token = request ? UUID() : nil
        try transmit(.hello(PeerGrant(device),scopes,notes,request:token,reply:reply),to:id)
        if let token { requested[id] = token }
    }
    private func scheduleSend(_ id: String) {
        guard scheduled[id] == nil else { return }
        // A fixed window combines typing bursts without starving a continuous writer.
        scheduled[id] = Task { [weak self] in
            do { try await Task.sleep(for:.milliseconds(120)) } catch { return }
            guard let self else { return }
            self.scheduled[id] = nil
            guard let link = self.ledger.links[id],link.device.automatic,!link.device.paused,
                  !link.queue.isEmpty,self.requested[id] == nil,!self.inflight.contains(id) else { return }
            self.perform { try self.hello(id,request:true) }
        }
    }
    func synchronize(_ id: String) {
        if let waiting = incoming[id] { enqueue(.approval(waiting.batch),from:id); return }
        guard requested[id] == nil,!inflight.contains(id) else { return }
        scheduled.removeValue(forKey:id)?.cancel()
        perform { try hello(id,request:true) }
    }
    private func accepts(_ items: [PeerDelta],_ device: PeerDevice) -> Bool {
        let grant = PeerGrant(device)
        return !items.isEmpty && items.count <= 100 && items.allSatisfy { delta in
            delta.key != nil && delta.base.map(grant.allows) != false && delta.value.map(grant.allows) != false
        }
    }
    private func apply(_ change: Incoming,from id: String,session: UUID,approved: Bool = false) async throws {
        guard let link = ledger.links[id],accepts(change.items,link.device) else { throw PeerWireError.approval }
        if link.previousBatch != change.batch {
            progress[id,default:PeerProgress()].start(sending:false,batch:change.batch,count:change.items.count,remaining:change.remaining)
            try await commitNetwork(id,session,projects:true) { journal,data in
                guard approved || journal.links[id]?.device.receivesAutomatically == true else { throw PeerWireError.approval }
                try journal.receive(change.batch,changes:change.items,from:id,data:&data)
                journal.links[id]?.device.remoteConflicts = change.reviewCount
            }
            progress[id]?.finish(sending:false,batch:change.batch)
        }
        if incoming[id]?.batch == change.batch { incoming[id] = nil }
        try transmit(.received(change.batch),to:id)
    }
    private struct Outgoing {
        let batch: UUID
        let count: Int
        let remaining: Int
        let bytes: Data
    }
    private func flush(_ id: String,session: UUID) async throws {
        guard !inflight.contains(id),let grant = grants[id],let link = ledger.links[id],link.device.direction.canSend,
              !link.queue.isEmpty || link.batch != nil else {return}
        let waiting = incoming[id]?.batch
        let outgoing: Outgoing? = try await commitNetwork(id,session,projects:true) { journal,_ in
            guard journal.links[id]?.device.direction.canSend == true,
                  let (batch,items) = try journal.links[id]?.prepare(grant) else { return nil }
            let remaining = journal.links[id]?.sendableCount(grant) ?? 0
            let count = journal.conflicts.lazy.filter { $0.peer == id }.count
            let frame = PeerFrame(message:.changes(batch,items),reviewCount:count,awaitingApproval:waiting,remaining:remaining)
            return try Outgoing(batch:batch,count:items.count,remaining:remaining,bytes:JSONEncoder().encode(frame))
        }
        guard let outgoing, ledger.links[id]?.batch == outgoing.batch else { return }
        try wire.send(outgoing.bytes,to:id)
        inflight.insert(id); retries[id] = Date().addingTimeInterval(20)
        progress[id,default:PeerProgress()].start(sending:true,batch:outgoing.batch,count:outgoing.count,remaining:outgoing.remaining)
    }
    private func receive(_ packet: PeerFrame,from id: String,session: UUID) async throws {
        guard let device = ledger.links[id]?.device else {throw PeerWireError.approval}
        let reviewCount = packet.reviewCount
        switch packet.message {
        case let .hello(grant,scopes,notes,request,reply):
            guard scopes.count <= 256,notes.count <= 1024, grant.sprints.count <= 256, grant.notes.count <= 1024,
                  Set(scopes).count == scopes.count, Set(notes.values).isSubset(of:Set(scopes)) else {throw PeerWireError.size}
            grants[id] = grant
            try await commitNetwork(id,session) { journal,_ in
                guard let device = journal.links[id]?.device else {throw PeerWireError.approval}
                journal.links[id]?.device.remoteConflicts = reviewCount
                journal.offers.removeAll { $0.peer == id }
                guard device.direction.canReceive else {return}
                let ignored = journal.links[id]?.declined ?? []
                for key in scopes where !device.scope.sprints.contains(key) && !ignored.contains(key) {
                    journal.offers.append(PeerOffer(id:key,peer:id,sprint:key,isNote:false))
                }
                for (key,parent) in notes where !device.scope.notes.contains(key) && !ignored.contains(key) && !ignored.contains(parent) {
                    journal.offers.append(PeerOffer(id:key,peer:id,sprint:parent,isNote:true))
                }
            }
            guard let device = ledger.links[id]?.device else {throw PeerWireError.approval}
            if let request { try hello(id,request:false,reply:request) }
            if grant.metadata && device.metadata && device.direction.canSend {
                let version = Bundle.main.object(forInfoDictionaryKey:"CFBundleShortVersionString") as? String ?? "0"
                try transmit(.status(version,PeerStatus.Capability.allCases),to:id)
            }
            // A crossed request or a late response must not consume a newer manual sync.
            if let reply, requested[id] == reply {
                requested[id] = nil
                try await flush(id,session:session)
            } else if device.automatic && requested[id] == nil { try await flush(id,session:session) }
        case let .changes(batch,items):
            let change = Incoming(batch:batch,items:items,reviewCount:reviewCount,remaining:packet.remaining)
            if device.receivesAutomatically || ledger.links[id]?.previousBatch == batch {
                try await apply(change,from:id,session:session)
            } else {
                guard accepts(items,device) else { throw PeerWireError.approval }
                if let waiting = incoming[id] {
                    guard waiting.batch == batch && waiting.items == items else { throw PeerWireError.incompatible }
                } else { incoming[id] = change }
                try hello(id,request:false)
            }
        case .received(let batch):
            guard ledger.links[id]?.batch == batch else {return}
            try await commitNetwork(id,session) { journal,_ in
                guard var link = journal.links[id], link.batch == batch else {throw PeerWireError.approval}
                for delta in link.sending {
                    guard let key = delta.key else {continue}
                    if link.known[key] == delta.base { link.known[key] = delta.value }
                    if delta.value == nil { link.tombstones[key] = Date() }
                }
                link.device.remoteConflicts = reviewCount
                let result = reviewCount.map { $0 == 0 ? "상대 충돌 없음" : "상대 충돌 검토 \($0)건" } ?? "상대 병합 결과 미확인"
                journal.log(id,"전달 확인 \(link.sending.count)건 · \(result)")
                link.batch = nil; link.sending = []; link.device.lastSync = Date(); journal.links[id] = link
            }
            held.remove(id); inflight.remove(id); retries[id] = nil; attempts[id] = nil
            progress[id]?.finish(sending:true,batch:batch)
            try await flush(id,session:session)
        case let .status(version,capabilities):
            guard PeerGrant(device).metadata, version.utf8.count <= 24, version.range(of:#"^[0-9]+(\.[0-9]+)*$"#,options:.regularExpression) != nil,
                  Set(capabilities).count == capabilities.count else {throw PeerWireError.approval}
            if let status = device.status,status.version == version,status.capabilities == capabilities,
               status.observed >= (device.lastConnected ?? .distantPast) { return }
            try await commitNetwork(id,session) { journal,_ in
                guard let device = journal.links[id]?.device,PeerGrant(device).metadata else { throw PeerWireError.approval }
                journal.links[id]?.device.status = PeerStatus(version:version,capabilities:capabilities)
            }
        case let .manifest(token,data):
            guard PeerGrant(device).configurations else { throw PeerWireError.approval }
            try await commitNetwork(id,session) { journal,_ in
                guard let device = journal.links[id]?.device,PeerGrant(device).configurations else { throw PeerWireError.approval }
                guard journal.links[id]?.lastManifest != token else {return}
                _ = try ManagementTransfer.decode(data)
                journal.links[id]?.lastManifest = token
                if !journal.inbox.contains(where: { $0.data == data && $0.peer == id }) {
                    guard journal.inbox.count < 64 else {throw SprintIssue("구성 수신함이 가득 찼습니다.")}
                    journal.inbox.append(PeerManifest(id:token,peer:id,data:data))
                }
                journal.log(id,"구성 수신 · 적용 전 검토 필요")
            }
        }
    }
    private func tick() {
        do { try permitted() } catch { stop(); self.error = error.localizedDescription; return }
        for id in connected where !held.contains(id) {
            if let deadline = retries[id],deadline > Date() {continue}
            if inflight.remove(id) != nil { error = "수신 확인 대기 · 같은 변경만 다시 시도합니다." }
            guard let link = ledger.links[id],link.device.automatic,!link.device.paused,
                  link.batch != nil || !link.queue.isEmpty else {continue}
            let n = min(6,attempts[id,default:0]+1); attempts[id] = n
            retries[id] = Date().addingTimeInterval(TimeInterval(1 << n))
            perform { try hello(id,request:true) }
        }
    }
}
