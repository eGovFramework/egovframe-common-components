import Foundation
import SQLite3
import SwiftUI

enum SprintSection: String, CaseIterable {
    case today = "오늘", schedule = "일정과 작업", notes = "자료함", review = "개선안 검토", trash = "휴지통"
}

// Each record is its own row. Draft autosaves never rewrite unrelated documents.
// A generation fence covers all collections, including the notification process.
private final class SprintDatabase {
    private let db: OpaquePointer
    private(set) var generation: Int64 = -1
    private static let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

    init(directory: URL) throws {
        let fm = FileManager.default
        try fm.createDirectory(at:directory, withIntermediateDirectories:true, attributes:[.posixPermissions:0o700])
        let attrs = try fm.attributesOfItem(atPath:directory.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory, attrs[.ownerAccountID] as? UInt32 == getuid() else {
            throw SprintIssue("스프린트 저장 폴더 소유자와 실제 경로를 확인하세요.")
        }
        try fm.setAttributes([.posixPermissions:0o700],ofItemAtPath:directory.path)
        // macOS redirects /var to /private/var. Resolve parents only; never follow a database symlink.
        guard let parent = realpath(directory.deletingLastPathComponent().path,nil) else {
            throw SprintIssue("스프린트 저장 폴더의 상위 경로를 확인하세요.")
        }
        defer { free(parent) }
        let file = String(cString:parent) + "/" + directory.lastPathComponent + "/workspace.sqlite3"
        var handle: OpaquePointer?
        guard sqlite3_open_v2(file,&handle,SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_NOFOLLOW,nil) == SQLITE_OK,
              let handle else {
            sqlite3_close(handle)
            throw SprintIssue("스프린트 저장소를 열 수 없습니다.")
        }
        db = handle
        sqlite3_busy_timeout(db, 250)
        try exec("PRAGMA secure_delete=ON; PRAGMA foreign_keys=ON;")
        let version = try number("PRAGMA user_version")
        guard version <= 2 else { throw SprintIssue("더 새 버전에서 생성한 저장소입니다. 앱을 업데이트하세요.") }
        if version == 0 {
            try exec("""
            BEGIN IMMEDIATE;
            CREATE TABLE IF NOT EXISTS revision (id INTEGER PRIMARY KEY CHECK(id=1), generation INTEGER NOT NULL);
            INSERT OR IGNORE INTO revision VALUES (1,0);
            CREATE TABLE IF NOT EXISTS records (kind TEXT, id TEXT, position INTEGER, payload BLOB NOT NULL, PRIMARY KEY(kind,id));
            PRAGMA user_version=1;
            COMMIT;
            """)
        }
        // Older clients reject unknown record kinds. Keep local receipts in a side table.
        try exec("CREATE TABLE IF NOT EXISTS expert_links (kind TEXT, id TEXT PRIMARY KEY, position INTEGER, payload BLOB NOT NULL)")
        try exec("""
        CREATE TABLE IF NOT EXISTS principle_experiments (kind TEXT, id TEXT PRIMARY KEY, position INTEGER, payload BLOB NOT NULL);
        CREATE TABLE IF NOT EXISTS workspace_links (kind TEXT, id TEXT PRIMARY KEY, position INTEGER, payload BLOB NOT NULL);
        CREATE UNIQUE INDEX IF NOT EXISTS workspace_target ON workspace_links(
            json_extract(CAST(payload AS TEXT),'$.taskID'), json_extract(CAST(payload AS TEXT),'$.kind'),
            json_extract(CAST(payload AS TEXT),'$.key'));
        """)
    }
    deinit { sqlite3_close(db) }
    private var failure: SprintIssue { SprintIssue("스프린트 저장 실패 · 저장 공간과 다른 창의 작업을 확인하세요. (\(sqlite3_errcode(db)))") }
    private func exec(_ sql: String) throws {
        guard sqlite3_exec(db,sql,nil,nil,nil) == SQLITE_OK else { throw failure }
    }
    private func statement<T>(_ sql: String, _ body: (OpaquePointer) throws -> T) throws -> T {
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db,sql,-1,&stmt,nil) == SQLITE_OK, let stmt else { throw failure }
        defer { sqlite3_finalize(stmt) }
        return try body(stmt)
    }
    private func number(_ sql: String) throws -> Int64 {
        try statement(sql) { stmt in
            guard sqlite3_step(stmt) == SQLITE_ROW else { throw failure }
            return sqlite3_column_int64(stmt,0)
        }
    }
    private func transaction<T>(write: Bool, _ body: () throws -> T) throws -> T {
        try exec(write ? "BEGIN IMMEDIATE" : "BEGIN")
        do {
            let rev = try number("SELECT generation FROM revision WHERE id=1")
            if write && rev != generation { throw SprintIssue("다른 창에서 수정했습니다. 새로고침 후 다시 확인하세요.") }
            let result = try body()
            if write { try exec("UPDATE revision SET generation=generation+1 WHERE id=1") }
            try exec("COMMIT")
            generation = rev + (write ? 1 : 0)
            return result
        } catch {
            try? exec("ROLLBACK")
            throw error
        }
    }
    func read() throws -> SprintData {
        try transaction(write:false) {
            var state = SprintData()
            try statement("""
            SELECT kind,id,payload,position FROM records
            UNION ALL SELECT kind,id,payload,position FROM expert_links
            UNION ALL SELECT kind,id,payload,position FROM principle_experiments
            UNION ALL SELECT 'workspaceLink',id,payload,position FROM workspace_links ORDER BY kind,position
            """) { stmt in
                let decoder = JSONDecoder()
                func append<T: Decodable & Identifiable>(_ rows: inout [T], _ raw: Data, _ id: String) throws where T.ID == UUID {
                    let item = try decoder.decode(T.self, from:raw)
                    guard item.id.uuidString == id else { throw SprintIssue("저장된 항목 식별자를 확인하세요.") }
                    rows.append(item)
                }
                while true {
                    let step = sqlite3_step(stmt)
                    if step == SQLITE_DONE { break }
                    guard step == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt,2) else { throw failure }
                    let raw = Data(bytesNoCopy:UnsafeMutableRawPointer(mutating:bytes),count:Int(sqlite3_column_bytes(stmt,2)),deallocator:.none)
                    let id = String(cString:sqlite3_column_text(stmt,1))
                    switch String(cString:sqlite3_column_text(stmt,0)) {
                    case "sprint": try append(&state.sprints,raw,id)
                    case "task": try append(&state.tasks,raw,id)
                    case "workspaceLink":
                        if state.workspaceLinks == nil { state.workspaceLinks = [] }
                        try append(&state.workspaceLinks!,raw,id)
                    case "principleExperiment":
                        if state.principleExperiments == nil { state.principleExperiments = [] }
                        try append(&state.principleExperiments!,raw,id)
                    case "expertLink":
                        if state.expertLinks == nil { state.expertLinks = [] }
                        try append(&state.expertLinks!,raw,id)
                    case "block": try append(&state.blocks,raw,id)
                    case "note": try append(&state.notes,raw,id)
                    case "draft": try append(&state.drafts,raw,id)
                    case "proposal": try append(&state.proposals,raw,id)
                    case "connection": try append(&state.connections,raw,id)
                    case "publication": try append(&state.publications,raw,id)
                    case "calendar": try append(&state.calendarLinks,raw,id)
                    case "trash": try append(&state.trash,raw,id)
                    default: throw SprintIssue("지원하지 않는 항목이 있습니다. 앱을 업데이트하세요.")
                    }
                }
            }
            if try number("PRAGMA user_version") == 2 {
                try statement("SELECT payload FROM peer_state WHERE id=1") { stmt in
                    guard sqlite3_step(stmt) == SQLITE_ROW, let bytes = sqlite3_column_blob(stmt,0) else { throw failure }
                    let payload = Data(bytesNoCopy:UnsafeMutableRawPointer(mutating:bytes),count:Int(sqlite3_column_bytes(stmt,0)),deallocator:.none)
                    state.peer = try JSONDecoder().decode(PeerLedger.self,from:payload)
                }
            }
            try state.validate()
            return state
        }
    }
    func save(_ state: SprintData, replacing old: SprintData, encodedLedger: Data? = nil) throws {
        let encoder = JSONEncoder()
        func sync<T: Encodable & Equatable & Identifiable>(_ kind: String, _ before: [T], _ after: [T]) throws where T.ID == UUID {
            guard before != after else { return }
            var index = Dictionary(uniqueKeysWithValues: before.indices.map { (before[$0].id,$0) })
            var seen = Set<UUID>()
            let table = switch kind {
            case "expertLink": "expert_links"
            case "principleExperiment": "principle_experiments"
            case "workspaceLink": "workspace_links"
            default: "records"
            }
            try statement("INSERT OR REPLACE INTO \(table)(kind,id,position,payload) VALUES(?,?,?,?)") { stmt in
                for (i,item) in after.enumerated() {
                    guard seen.insert(item.id).inserted else { throw SprintIssue("중복된 항목은 저장할 수 없습니다.") }
                    if index.removeValue(forKey:item.id) == i && before[i] == item { continue }
                    let payload = try encoder.encode(item)
                    sqlite3_reset(stmt)
                    let rowKind = (item as? SprintWorkspaceLink)?.kind ?? kind
                    guard sqlite3_bind_text(stmt,1,rowKind,-1,Self.transient) == SQLITE_OK,
                          sqlite3_bind_text(stmt,2,item.id.uuidString,-1,Self.transient) == SQLITE_OK,
                          sqlite3_bind_int64(stmt,3,Int64(i)) == SQLITE_OK,
                          payload.withUnsafeBytes({ sqlite3_bind_blob(stmt,4,$0.baseAddress,Int32($0.count),Self.transient) }) == SQLITE_OK,
                          sqlite3_step(stmt) == SQLITE_DONE else { throw failure }
                }
            }
            for (id, position) in index {
                try statement("DELETE FROM \(table) WHERE kind=? AND id=?") { stmt in
                    let rowKind = (before[position] as? SprintWorkspaceLink)?.kind ?? kind
                    guard sqlite3_bind_text(stmt,1,rowKind,-1,Self.transient) == SQLITE_OK,
                          sqlite3_bind_text(stmt,2,id.uuidString,-1,Self.transient) == SQLITE_OK,
                          sqlite3_step(stmt) == SQLITE_DONE else { throw failure }
                }
            }
        }
        try transaction(write:true) {
            try sync("sprint",old.sprints,state.sprints)
            try sync("task",old.tasks,state.tasks)
            try sync("expertLink",old.expertLinks ?? [],state.expertLinks ?? [])
            try sync("principleExperiment",old.principleExperiments ?? [],state.principleExperiments ?? [])
            try sync("workspaceLink",old.workspaceLinks ?? [],state.workspaceLinks ?? [])
            try sync("block",old.blocks,state.blocks)
            try sync("note",old.notes,state.notes)
            try sync("draft",old.drafts,state.drafts)
            try sync("proposal",old.proposals,state.proposals)
            try sync("connection",old.connections,state.connections)
            try sync("publication",old.publications,state.publications)
            try sync("calendar",old.calendarLinks,state.calendarLinks)
            try sync("trash",old.trash,state.trash)
            if let ledger = state.peer, encodedLedger != nil || ledger != old.peer {
                if old.peer == nil {
                    // Existing v1 binaries must not silently write without journaling changes.
                    try exec("""
                    CREATE TABLE peer_state (id INTEGER PRIMARY KEY CHECK(id=1), payload BLOB NOT NULL);
                    PRAGMA user_version=2;
                    """)
                }
                let payload = try encodedLedger ?? encoder.encode(ledger)
                try statement("INSERT OR REPLACE INTO peer_state(id,payload) VALUES(1,?)") { stmt in
                    guard payload.withUnsafeBytes({ sqlite3_bind_blob(stmt,1,$0.baseAddress,Int32($0.count),Self.transient) }) == SQLITE_OK,
                          sqlite3_step(stmt) == SQLITE_DONE else { throw failure }
                }
            }
        }
    }
}

extension SprintData {
    func validate() throws {
        if let links = workspaceLinks {
            var targets = Set<SprintWorkspaceLink.Target>()
            guard links.allSatisfy({ targets.insert($0.target).inserted }) else {
                throw SprintIssue("같은 작업에 연결 대상이 중복됩니다. 다시 확인하세요.")
            }
        }
        guard notes.allSatisfy({ !$0.revisions.isEmpty }) else { throw SprintIssue("본문 버전이 없는 자료입니다.") }
        let ids = Set(tasks.map(\.id))
        guard blocks.allSatisfy({ ids.contains($0.taskID) && $0.end > $0.start && TimeZone(identifier:$0.zone) != nil }) else {
            throw SprintIssue("예약의 연결 작업, 시간대와 종료 시각을 확인하세요.")
        }
    }
}

@MainActor final class SprintStore: ObservableObject {
    @Published private(set) var data = SprintData()
    @Published var error = ""
    @Published var selectedSprint: UUID?
    @Published var selectedTask: UUID?
    @Published var selectedNote: UUID?
    @Published var section: SprintSection = .today
    @Published var evidenceIDs: Set<UUID> = []
    private var database: SprintDatabase?
    var revision: Int64? { database?.generation }
    private let directory: URL

    init(directory: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Application Support/MARU WorkBench/sprints")) {
        self.directory = directory
        reload()
    }
    func reload() {
        do {
            let db = try database ?? SprintDatabase(directory:directory)
            let stored = try db.read()
            var loaded = stored
            // Older releases allowed reservations after completion. Preserve their history and invalidate old alerts.
            let completed = Set(stored.tasks.lazy.filter { $0.status == "완료" }.map(\.id))
            let now = Date()
            loaded.trash.removeAll { $0.expires <= now }
            loaded.pruneWorkspaceLinks()
            if loaded.cancelRemainingBlocks(for: completed) || loaded.trash.count != stored.trash.count ||
                loaded.workspaceLinks != stored.workspaceLinks {
                try db.save(loaded, replacing: stored)
            }
            database = db
            if loaded != data { publish(loaded) }
            error = ""
        } catch { self.error = error.localizedDescription }
    }
    @discardableResult func update(_ body: (inout SprintData) throws -> Void) -> Bool {
        guard let database else { error = "저장소를 먼저 다시 여세요."; return false }
        do {
            var change = data
            try body(&change)
            change.pruneWorkspaceLinks()
            try change.validate()
            if change != data {
                if var ledger = change.peer, change.sprints != data.sprints || change.tasks != data.tasks ||
                    change.notes != data.notes || change.blocks != data.blocks || ledger != data.peer {
                    try ledger.capture(change,replacing:data)
                    change.peer = ledger
                }
                try database.save(change,replacing:data)
                publish(change)
            }
            error = ""
            return true
        } catch { self.error = error.localizedDescription; return false }
    }
    // Merge immutable snapshots away from AppKit. A local edit during the await
    // invalidates the plan; never publish it or acknowledge an unsaved batch.
    func updatePeer<T: Sendable>(authorize: () throws -> Void,
                                 edit: @escaping @Sendable (inout PeerLedger,inout SprintData) throws -> T) async throws -> T {
        guard let database else { throw SprintIssue("저장소를 먼저 다시 여세요.") }
        while true {
            try authorize()
            let old = data, generation = database.generation
            let work = Task.detached(priority: .userInitiated) { () throws -> (T,SprintData,Data?) in
                guard var journal = old.peer else { throw PeerWireError.unavailable }
                var change = old
                let result = try edit(&journal,&change)
                if journal == old.peer && change == old { return (result,old,nil) }
                change.pruneWorkspaceLinks()
                try change.validate()
                try journal.capture(change,replacing:old)
                change.peer = journal
                return (result,change,try JSONEncoder().encode(journal))
            }
            let outcome = await work.result
            try authorize()
            guard database.generation == generation else { continue }
            let (result,change,encoded) = try outcome.get()
            if let encoded {
                try database.save(change,replacing:old,encodedLedger:encoded)
                publish(change)
                if !error.isEmpty { error = "" }
            }
            return result
        }
    }

    private func publish(_ value: SprintData) {
        if let id = selectedSprint, !value.sprints.contains(where: { $0.id == id }) { selectedSprint = nil }
        if let id = selectedTask, !value.tasks.contains(where: { $0.id == id }) { selectedTask = nil }
        data = value
    }
    func open(matching query: String) {
        if query.contains("휴지통") { section = .trash }
        else if ["메모","노트","자료","계획서"].contains(where:query.contains) { section = .notes }
        else if ["제안","개선","승인","LLM"].contains(where:query.localizedCaseInsensitiveContains) { section = .review }
        else if ["시간표","예약","주간"].contains(where:query.contains) { section = .schedule }
        else { section = .today }
    }
}
