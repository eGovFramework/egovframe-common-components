import Foundation

// Wire data deliberately excludes local project mappings, file paths, credentials and grants.
struct PeerGrant: Codable, Equatable {
    var sprints: Set<UUID> = []
    var notes: Set<UUID> = []
    var blocks = false
    var metadata = false
    var configurations = false

    init(_ device: PeerDevice) {
        guard !device.paused, device.direction.canReceive else { return }
        sprints = device.scope.sprints; notes = device.scope.notes
        blocks = device.scope.blocks; metadata = device.metadata; configurations = device.configurations
    }
    func allows(_ item: PeerRecord) -> Bool {
        if item.kind == .device { return metadata }
        return sprints.contains(item.scope) && (item.kind != .note || notes.contains(item.id)) && (item.kind != .block || blocks)
    }
}

struct PeerDelta: Codable, Equatable, Identifiable {
    var id = UUID()
    var base: PeerRecord?
    var value: PeerRecord?
    var key: UUID? { (value ?? base)?.id }
}

struct PeerFrame: Codable {
    var version = 1
    enum Message: Codable {
        case hello(PeerGrant, [UUID], [UUID:UUID], request: UUID?, reply: UUID?)
        case changes(UUID, [PeerDelta])
        case received(UUID)
        case manifest(UUID, Data)
        case status(String, [PeerStatus.Capability])
    }
    var message: Message
}

struct PeerLink: Codable, Equatable {
    var device: PeerDevice
    var known: [UUID:PeerRecord] = [:]
    var queue: [PeerDelta] = []
    var sending: [PeerDelta] = []
    var batch: UUID?
    var previousBatch: UUID?
    var mirrors: [UUID:PeerRecord] = [:]
    var declined = Set<UUID>()
    var tombstones: [UUID:Date] = [:]
    var backup: PeerBackup?
    var lastManifest: UUID?

    func permits(_ row: PeerRecord) -> Bool {
        row.kind == .device ? device.metadata : device.scope.sprints.contains(row.scope) &&
            (row.kind != .note || device.scope.notes.contains(row.id)) && (row.kind != .block || device.scope.blocks)
    }

    mutating func restrict() {
        let copy = self
        known = known.filter { copy.permits($0.value) }
        mirrors = mirrors.filter { copy.permits($0.value) }
        if !device.metadata { device.profile = nil; device.status = nil }
        queue = []; sending = []; batch = nil
    }

    // Coalesce unsent edits, never mutate a batch that might already be committed by the recipient.
    mutating func capture(_ rows: [PeerRecord], excluding blocked: Set<UUID>, existing: Set<UUID>) {
        guard device.direction.canSend else { queue = []; return }
        var base = known
        for delta in sending { if let id = delta.key { base[id] = delta.value } }
        var changes = [PeerDelta]()
        for row in rows where !blocked.contains(row.id) {
            let prior = base.removeValue(forKey:row.id)
            if prior != row { changes.append(PeerDelta(base:prior,value:row)) }
        }
        // A filtered, moved or no-longer-authorized row is not a deletion.
        let removed = base.values.filter { $0.kind != .device && !existing.contains($0.id) &&
            !blocked.contains($0.id) && permits($0) && mirrors[$0.id] == nil }
        for kind in [PeerRecord.Kind.block,.note,.task,.sprint] {
            for row in removed where row.kind == kind { changes.append(PeerDelta(base:row,value:nil)) }
        }
        if changes.count != queue.count || !zip(changes,queue).allSatisfy({ $0.base == $1.base && $0.value == $1.value }) {
            queue = changes
        }
    }

    mutating func prepare(_ grant: PeerGrant) throws -> (UUID,[PeerDelta])? {
        func allowed(_ delta: PeerDelta) -> Bool {
            [delta.base,delta.value].compactMap { $0 }.allSatisfy(grant.allows)
        }
        if let batch {
            guard sending.allSatisfy(allowed) else { throw SprintIssue("상대의 공유 범위가 변경되었습니다. 대기 항목을 다시 검토하세요.") }
            return (batch,sending)
        }
        var bytes = 2048
        let encoder = JSONEncoder()
        for delta in queue where allowed(delta) {
            let size = try encoder.encode(delta).count + 1
            guard size < 1_046_000 else { throw SprintIssue("변경 한 건이 전송 한도를 초과했습니다. 문서를 나누세요.") }
            if bytes + size >= 1_048_576 || sending.count >= 100 { break }
            sending.append(delta); bytes += size
        }
        guard !sending.isEmpty else { return nil }
        let ids = Set(sending.map(\.id)); queue.removeAll { ids.contains($0.id) }
        let id = UUID(); batch = id
        return (id,sending)
    }
}

// Recovery is local only. Never roll back unrelated changes made after the receipt.
struct PeerBackup: Codable, Equatable {
    var before: Data
    var after: Data
    var mirrors: [UUID:PeerRecord]
    var date = Date()

    static func snapshot(_ data: SprintData) throws -> Data {
        var value = data; value.peer = nil
        let encoder = JSONEncoder(); encoder.outputFormatting = [.sortedKeys]
        return try encoder.encode(value)
    }
}

struct PeerLedger: Codable, Equatable {
    var local = PeerProfile()
    var identity: String?
    var beforePairing: Data?
    var links: [String:PeerLink] = [:]
    var history: [PeerLog] = []
    var conflicts: [PeerConflict] = []
    var inbox: [PeerManifest] = []
    var offers: [PeerOffer] = []
    // Received content never becomes another peer's source by transitively enabling sharing.
    var origins: [UUID:String] = [:]

    mutating func log(_ peer: String, _ text: String) {
        history.insert(PeerLog(peer:peer,message:text),at:0)
        if history.count > 150 { history.removeLast(history.count-150) }
    }
    mutating func capture(_ data: SprintData) throws {
        guard !links.isEmpty else { return }
        let existing = Set(data.sprints.map(\.id)+data.tasks.map(\.id)+data.notes.map(\.id)+data.blocks.map(\.id))
        for (index,conflict) in conflicts.enumerated() {
            guard let link = links[conflict.peer], let row = conflict.local ?? conflict.remote ?? conflict.base else {continue}
            let value = try current(row,link:link,data:data)
            if value != conflict.local { conflicts[index].local = value }
        }
        for (id,var link) in links where link.device.direction.canSend {
            var rows = try PeerMerge.export(data,scope:link.device.scope).filter { row in
                (origins[row.id] ?? id) == id && (origins[row.scope] ?? id) == id
            }
            if link.device.metadata {
                rows.append(try local.record())
                if let other = link.device.profile { rows.append(try other.record()) }
            }
            let blocked = Set(conflicts.filter { $0.peer == id }.compactMap { ($0.remote ?? $0.local ?? $0.base)?.id })
            if !link.sending.isEmpty {
                let allowed = Set(rows.map(\.id))
                if link.sending.contains(where: { change in
                    guard let key = change.key else {return true}
                    return blocked.contains(key) || (change.value != nil && !allowed.contains(key))
                }) {
                    link.sending.removeAll(); link.batch = nil
                }
            }
            link.capture(rows,excluding:blocked,existing:existing)
            links[id] = link
        }
    }

    func current(_ row: PeerRecord, link: PeerLink, data: SprintData) throws -> PeerRecord? {
        if row.kind == .device {
            if row.id == local.id { return try local.record() }
            return try link.device.profile?.record()
        }
        if row.kind == .block { return link.mirrors[row.id] }
        return try PeerMerge.record(row.id,kind:row.kind,in:data,scope:link.device.scope)
    }

    mutating func put(_ value: PeerRecord?, previous: PeerRecord?, link: inout PeerLink,
                      data: inout SprintData, resolving: Bool = false, copy: Bool = false) throws {
        guard let target = value ?? previous else { return }
        switch target.kind {
        case .device:
            guard !copy, let value else { throw SprintIssue("기기 정보는 복사·삭제할 수 없습니다.") }
            let profile = try PeerProfile.decode(value)
            if target.id == local.id { local = profile } else { link.device.profile = profile }
        case .block:
            guard !copy else { throw SprintIssue("원격 일정은 보기 전용입니다.") }
            if let value {
                guard let taskID = UUID(uuidString:value.fields["taskID"] ?? ""),
                      try PeerMerge.record(taskID,kind:.task,in:data,scope:link.device.scope)?.scope == value.scope else {
                    throw SprintIssue("공유할 수 없는 작업의 일정입니다.")
                }
                let others = links.filter { $0.key != link.device.id }.values.flatMap { $0.mirrors.values }
                try PeerMerge.checkBlock(value,data:data,mirrors:others + Array(link.mirrors.values),resolving:resolving)
            }
            link.mirrors[target.id] = value
        default:
            try PeerMerge.apply(value,replacing:previous,to:&data,scope:link.device.scope,copy:copy,resolving:resolving)
            if value != previous, !copy { origins[target.id] = link.device.id }
        }
    }

    mutating func receive(_ batch: UUID, changes: [PeerDelta], from id: String, data: inout SprintData) throws {
        guard var link = links[id], !link.device.paused, link.device.direction.canReceive,
              !changes.isEmpty, changes.count <= 100, Set(changes.compactMap(\.key)).count == changes.count else {
            throw SprintIssue("수신 권한 또는 항목 수를 확인하세요.")
        }
        if link.previousBatch == batch { return }
        let grant = PeerGrant(link.device)
        let before = try PeerBackup.snapshot(data)
        let previousMirrors = link.mirrors
        for delta in changes {
            guard let row = delta.value ?? delta.base else { throw SprintIssue("빈 변경입니다.") }
            for case let item? in [delta.base,delta.value] {
                guard item.id == row.id, item.kind == row.kind, item.scope == row.scope, grant.allows(item),
                      (origins[item.id] ?? id) == id, (origins[item.scope] ?? id) == id else { throw SprintIssue("허용하지 않은 공유 항목입니다.") }
                if item.kind == .device { _ = try PeerProfile.decode(item) } else { try PeerMerge.validate(item) }
            }
            if row.kind == .device {
                guard delta.value != nil, row.id == local.id ? link.known[row.id] != nil || link.sending.contains(where:{$0.key == row.id}) :
                        link.device.profile == nil || link.device.profile?.id == row.id else { throw SprintIssue("기기 정보의 대상이 다릅니다.") }
            }
            let here = try current(row,link:link,data:data)
            let pending = conflicts.firstIndex { $0.peer == id && ($0.remote ?? $0.local ?? $0.base)?.id == row.id }
            do {
                guard pending == nil else { throw SprintIssue("검토 중에 상대 항목이 변경되었습니다.") }
                guard delta.base == link.known[row.id] || link.sending.contains(where: { $0.key == row.id && $0.base == delta.base }) || here == delta.value else {
                    throw SprintIssue("공통 버전이 다릅니다. 변경을 비교하세요.")
                }
                guard !(link.tombstones[row.id] != nil && here == nil && delta.value != nil) else { throw SprintIssue("삭제한 항목이 다시 수신됐습니다.") }
                if here != delta.value {
                    let merged = try PeerMerge.merge(base:delta.base,local:here,remote:delta.value)
                    if merged != here {
                        var staged = data
                        try put(merged,previous:here,link:&link,data:&staged)
                        data = staged
                    }
                }
            } catch {
                if let pending { conflicts.remove(at:pending) }
                conflicts.append(PeerConflict(peer:id,base:link.known[row.id],local:here,remote:delta.value,reason:error.localizedDescription))
            }
            link.known[row.id] = delta.value
            if delta.value == nil { link.tombstones[row.id] = Date() }
        }
        let after = try PeerBackup.snapshot(data)
        if before != after || previousMirrors != link.mirrors { link.backup = PeerBackup(before:before,after:after,mirrors:previousMirrors) }
        link.previousBatch = batch; link.device.lastSync = Date(); links[id] = link
        log(id,"수신 \(changes.count)건 · 충돌 검토 \(conflicts.filter { $0.peer == id }.count)건")
    }
}
