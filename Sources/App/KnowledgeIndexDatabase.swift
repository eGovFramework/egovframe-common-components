import Accelerate
import Foundation
import SQLite3

// A connection belongs to one search or one scan. Only a completed traversal
// can retire unseen files; previously committed batches survive interruptions.
final class KnowledgeIndexDatabase {
    private let handle: OpaquePointer
    private lazy var encoder = RetrievalEncoder()
    private static let stride = 1_000_000
    private static let directory = "indexes"
    private static func folder(_ source: KnowledgeSource) -> URL {
        KnowledgePaths.root.appendingPathComponent(directory, isDirectory: true)
            .appendingPathComponent(source.id.uuidString, isDirectory: true)
    }

    static func clear(_ source: KnowledgeSource) throws {
        do { try FileManager.default.removeItem(at: folder(source)) }
        catch CocoaError.fileNoSuchFile { return }
    }

    init?(_ source: KnowledgeSource, writing: Bool) throws {
        var directory = Self.folder(source)
        let file = directory.appendingPathComponent(source.usesHybrid ? "hybrid.sqlite" : "search.sqlite")
        if writing {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
            var attributes = URLResourceValues()
            attributes.isExcludedFromBackup = true
            try directory.setResourceValues(attributes)
        } else if !FileManager.default.fileExists(atPath: file.path) { return nil }
        var db: OpaquePointer?
        let flags = writing ? SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE : SQLITE_OPEN_READONLY
        guard sqlite3_open_v2(file.path, &db, flags, nil) == SQLITE_OK, let db else {
            sqlite3_close(db)
            throw KnowledgeIssue("로컬 색인을 열 수 없습니다. 접근 권한과 여유 공간을 확인하세요.")
        }
        handle = db
        sqlite3_busy_timeout(db, 2000)
        sqlite3_progress_handler(db, 1000, { _ in Task.isCancelled ? 1 : 0 }, nil)
        try execute("PRAGMA temp_store=MEMORY")
        if writing {
            try execute("""
                PRAGMA journal_mode=WAL;
                PRAGMA synchronous=NORMAL;
                CREATE TABLE IF NOT EXISTS files(
                    n INTEGER PRIMARY KEY, id TEXT UNIQUE NOT NULL, identity TEXT NOT NULL,
                    relative TEXT NOT NULL, stamp TEXT NOT NULL, revision TEXT NOT NULL,
                    modified REAL NOT NULL, format TEXT NOT NULL, metadata INTEGER NOT NULL
                );
                CREATE INDEX IF NOT EXISTS identity_index ON files(identity);
                CREATE VIRTUAL TABLE IF NOT EXISTS excerpts USING fts5(title,body,location UNINDEXED,tokenize='trigram');
                CREATE TABLE IF NOT EXISTS embeddings(
                    segment INTEGER NOT NULL, model TEXT NOT NULL, vector BLOB NOT NULL,
                    PRIMARY KEY(segment,model)
                ) WITHOUT ROWID;
                CREATE TABLE IF NOT EXISTS ready(model TEXT PRIMARY KEY);
                CREATE TEMP TABLE seen(n INTEGER PRIMARY KEY);
                CREATE TEMP TABLE failures(relative TEXT PRIMARY KEY);
                """)
        }
    }

    deinit { sqlite3_close(handle) }

    private func check(_ code: Int32) throws {
        if code == SQLITE_OK { return }
        if code == SQLITE_INTERRUPT { throw CancellationError() }
        if code == SQLITE_FULL { throw KnowledgeIssue("로컬 저장 공간이 부족합니다. 공간을 확보하고 다시 시도하세요.") }
        throw KnowledgeIssue("로컬 색인 처리 실패 (SQLite \(code)). 저장 공간과 권한을 확인한 뒤 다시 시도하세요.")
    }

    private func execute(_ sql: String) throws {
        try check(sqlite3_exec(handle, sql, nil, nil, nil))
    }

    // Row pointers never escape the synchronous statement lifetime.
    private func query(_ sql: String, _ bindings: [String] = [],
                       row: (OpaquePointer) throws -> Bool = { _ in true }) throws {
        var pointer: OpaquePointer?
        try check(sqlite3_prepare_v2(handle, sql, -1, &pointer, nil))
        guard let statement = pointer else { throw KnowledgeIssue("색인 요청을 준비할 수 없습니다.") }
        defer { sqlite3_finalize(statement) }
        for (index, value) in bindings.enumerated() {
            try check(sqlite3_bind_text(statement, Int32(index + 1), value, Int32(value.utf8.count),
                                        unsafeBitCast(-1, to: sqlite3_destructor_type.self)))
        }
        while true {
            let result = sqlite3_step(statement)
            if result == SQLITE_DONE { return }
            if result != SQLITE_ROW { try check(result); return }
            if try !row(statement) { return }
        }
    }

    private func text(_ row: OpaquePointer, _ index: Int32) -> String {
        String(cString: sqlite3_column_text(row, index))
    }

    func begin() throws { try execute("BEGIN IMMEDIATE") }
    func readSnapshot() throws { try execute("BEGIN") }
    func commit() throws {
        try Task.checkCancellation()
        try execute("COMMIT")
    }

    func size() throws -> Int64 {
        var bytes: Int64 = 0
        try query("SELECT page_count * page_size FROM pragma_page_count, pragma_page_size") {
            bytes = sqlite3_column_int64($0, 0)
            return false
        }
        return bytes
    }

    struct Match {
        let number: Int64
        let unchanged: Bool
    }

    func match(_ file: KnowledgeIndexFile) throws -> Match? {
        var match: Match?
        try query("""
            SELECT n, relative, stamp, metadata FROM files
            WHERE identity=? AND n NOT IN seen ORDER BY relative=? DESC LIMIT 1
            """, [file.identity, file.relative]) { row in
            let samePath = text(row, 1) == file.relative
            if !file.multipleLinks || samePath {
                match = Match(number: sqlite3_column_int64(row, 0), unchanged: samePath &&
                    text(row, 2) == file.stamp && (sqlite3_column_int(row, 3) != 0) == file.metadata)
            }
            return false
        }
        return match
    }

    func mark(_ number: Int64) throws { try execute("INSERT INTO seen VALUES(\(number))") }

    func preserve(_ relative: String) throws {
        try query("INSERT OR IGNORE INTO failures VALUES(?)", [relative])
    }

    private func discardExcerpts(_ number: Int64) throws {
        let base = number * Int64(Self.stride)
        try execute("DELETE FROM embeddings WHERE segment >= \(base) AND segment < \(base + Int64(Self.stride))")
        try execute("DELETE FROM excerpts WHERE rowid >= \(base) AND rowid < \(base + Int64(Self.stride))")
    }

    func store(_ file: KnowledgeIndexFile, sourceID: UUID, match: Match?, revision: String,
               excerpts: [KnowledgeIndexExcerpt]) throws {
        let values = [file.relative, file.stamp, revision, String(file.modified), file.format, file.metadata ? "1" : "0"]
        let number: Int64
        if let match {
            number = match.number
            try discardExcerpts(number)
            try query("UPDATE files SET relative=?,stamp=?,revision=?,modified=?,format=?,metadata=? WHERE n=\(number)", values)
        } else {
            try query("INSERT INTO files(relative,stamp,revision,modified,format,metadata,id,identity) VALUES(?,?,?,?,?,?,?,?)",
                      values + [file.documentID(in: sourceID).uuidString, file.identity])
            number = sqlite3_last_insert_rowid(handle)
        }
        // Reserve a contiguous FTS rowid range per document. Replacement and
        // removal use the rowid index, never a scan of other documents' text.
        let base = number * Int64(Self.stride)
        for (offset, excerpt) in excerpts.enumerated() {
            try Task.checkCancellation()
            let title = offset == 0 ? file.relative.precomposedStringWithCanonicalMapping : ""
            try query("INSERT INTO excerpts(rowid,title,body,location) VALUES(\(base + Int64(offset)),?,?,?)",
                      [title, excerpt.body, excerpt.location])
        }
        try mark(number)
    }

    // Embeddings share the FTS segment's transaction and source-scoped rowid.
    // Replacement deletes every model's old segment, including interrupted builds.
    func embed(_ file: KnowledgeIndexFile) throws {
        let model = encoder.revision
        try query("""
            SELECT excerpts.rowid, body, location FROM files JOIN excerpts
              ON excerpts.rowid BETWEEN n * \(Self.stride) AND (n+1)*\(Self.stride)-1
            WHERE identity=? AND relative=? AND n IN seen AND metadata=0
              AND NOT EXISTS (SELECT 1 FROM embeddings WHERE segment=excerpts.rowid AND model=?)
            """, [file.identity, file.relative, model]) { row in
            try Task.checkCancellation()
            let vector = encoder.encode(text(row, 2) + "\n" + text(row, 1))
            var statement: OpaquePointer?
            try check(sqlite3_prepare_v2(handle, "INSERT INTO embeddings VALUES(?,?,?)", -1, &statement, nil))
            defer { sqlite3_finalize(statement) }
            try check(sqlite3_bind_int64(statement, 1, sqlite3_column_int64(row, 0)))
            try check(sqlite3_bind_text(statement, 2, model, -1, unsafeBitCast(-1, to: sqlite3_destructor_type.self)))
            try vector.withUnsafeBytes { bytes in
                defer { sqlite3_clear_bindings(statement) }
                try check(sqlite3_bind_blob(statement, 3, bytes.baseAddress, Int32(bytes.count), nil))
                let code = sqlite3_step(statement)
                if code != SQLITE_DONE { try check(code) }
            }
            return true
        }
    }

    func publish(_ source: KnowledgeSource) throws {
        if source.usesHybrid {
            try query("INSERT OR REPLACE INTO ready VALUES(?)", [encoder.revision])
            try query("DELETE FROM ready WHERE model<>?", [encoder.revision])
            try query("DELETE FROM embeddings WHERE model<>?", [encoder.revision])
        } else {
            try execute("DELETE FROM ready; DELETE FROM embeddings")
        }
    }

    struct IndexedFile {
        let id: UUID
        let relative: String
        let identity: String
        let stamp: String
    }

    func scope(since: Date?, format: String, documentIDs: Set<UUID>?) throws -> [IndexedFile] {
        var rows: [IndexedFile] = []
        try query("SELECT id,relative,identity,stamp,modified,format FROM files WHERE metadata=0") { row in
            guard let id = UUID(uuidString: text(row, 0)), documentIDs?.contains(id) != false,
                  since.map({ sqlite3_column_double(row, 4) >= $0.timeIntervalSince1970 }) ?? true,
                  format.isEmpty || text(row, 5) == KnowledgeIndexFile.format(format) else { return true }
            rows.append(IndexedFile(id: id, relative: text(row, 1), identity: text(row, 2), stamp: text(row, 3)))
            return true
        }
        return rows
    }

    // nil means no complete, compatible vector space. SQL/access failures
    // propagate instead of silently widening the search.
    func semantic(_ source: KnowledgeSource, query search: String, ids: Set<UUID>, limit: Int) throws -> [Candidate]? {
        var available = false
        try query("SELECT 1 FROM sqlite_master WHERE name='ready' AND type='table'") { _ in available = true; return false }
        guard available else { return nil }
        available = false
        try query("SELECT 1 FROM ready WHERE model=?", [encoder.revision]) { _ in available = true; return false }
        guard available else { return nil }
        let vector = encoder.encode(search)
        guard vector.contains(where: { $0 != 0 }) else { return nil }
        var top: [(score: Float, segment: Int64)] = []
        var corrupt = false
        try query("""
            SELECT segment, vector FROM files CROSS JOIN embeddings
            WHERE id IN (SELECT value FROM json_each(?)) AND metadata=0 AND model=?
              AND segment BETWEEN n * \(Self.stride) AND (n+1)*\(Self.stride)-1
            """, [String(decoding: try JSONEncoder().encode(ids), as: UTF8.self), encoder.revision]) { row in
            try Task.checkCancellation()
            guard sqlite3_column_bytes(row, 1) == vector.count * MemoryLayout<Float>.size,
                  let data = sqlite3_column_blob(row, 1) else { corrupt = true; return false }
            var score: Float = 0
            vDSP_dotpr(vector, 1, data.assumingMemoryBound(to: Float.self), 1, &score, vDSP_Length(vector.count))
            guard score.isFinite, abs(score) < 1.001 else { corrupt = true; return false }
            if score >= 0.24 && (top.count < limit || score > top.last!.score) {
                let index = top.firstIndex { $0.score < score } ?? top.count
                top.insert((score, sqlite3_column_int64(row, 0)), at: index)
                if top.count > limit { top.removeLast() }
            }
            return true
        }
        guard !corrupt else { return nil }
        var rows: [Candidate] = []
        try query("""
            SELECT files.id,relative,revision,location,body,excerpts.rowid % \(Self.stride),modified,identity,stamp
            FROM json_each(?) AS ranked JOIN excerpts ON excerpts.rowid=ranked.value
            JOIN files ON files.n=excerpts.rowid / \(Self.stride) ORDER BY ranked.key
            """,
            [String(decoding: try JSONEncoder().encode(top.map(\.segment)), as: UTF8.self)]) { row in
            rows.append(try candidate(source, row))
            return true
        }
        return rows
    }

    func retireMissing() throws {
        // A failed replacement may have a different inode. Preserve the last
        // verified version by path without granting it the new file's identity.
        try execute("INSERT OR IGNORE INTO seen SELECT n FROM files WHERE relative IN failures")
        try query("SELECT n FROM files WHERE n NOT IN seen") { row in
            try Task.checkCancellation()
            try discardExcerpts(sqlite3_column_int64(row, 0))
            return true
        }
        try execute("DELETE FROM files WHERE n NOT IN seen")
    }

    struct Candidate {
        let hit: KnowledgeHit
        let identity: String
        let stamp: String
    }

    func candidates(_ source: KnowledgeSource, query search: String, since: Date?, format: String,
                    documentIDs: Set<UUID>?, start: Int, count: Int) throws -> [Candidate] {
        let terms = search.precomposedStringWithCanonicalMapping.split(whereSeparator: \.isWhitespace)
        var predicates = ["metadata=\(source.metadataOnly ? 1 : 0)"]
        var bindings: [String] = []
        if let since {
            predicates.append("modified>=?")
            bindings.append(String(since.timeIntervalSince1970))
        }
        if !format.isEmpty {
            predicates.append("format=?")
            bindings.append(KnowledgeIndexFile.format(format))
        }
        if let documentIDs {
            predicates.append("id IN (SELECT value FROM json_each(?))")
            bindings.append(String(decoding: try JSONEncoder().encode(documentIDs), as: UTF8.self))
        }
        // Trigram MATCH cannot return one- or two-scalar matches. Keep these
        // literal and local, including punctuation and Korean compound words.
        var phrases: [String] = []
        for term in terms {
            if term.unicodeScalars.count >= 3 {
                phrases.append("\"" + term.replacingOccurrences(of: "\"", with: "\"\"") + "\"")
            } else {
                predicates.append("(instr(lower(title),?)>0 OR instr(lower(body),?)>0)")
                let lower = term.lowercased()
                bindings += [lower, lower]
            }
        }
        if !phrases.isEmpty {
            predicates.append("excerpts MATCH ?")
            bindings.append(phrases.joined(separator: " AND "))
        }
        let stride = Self.stride
        let join = terms.isEmpty ? "excerpts.rowid = n * \(stride)" : "n = excerpts.rowid / \(stride)"
        let order = phrases.isEmpty ? "excerpts.rowid" : "rank, excerpts.rowid"
        var candidates: [Candidate] = []
        try query("""
            SELECT id, relative, revision, location, body, excerpts.rowid % \(stride), modified, identity, stamp
            FROM files JOIN excerpts ON \(join) WHERE \(predicates.joined(separator: " AND "))
            ORDER BY \(order) LIMIT \(count) OFFSET \(start)
            """, bindings) { row in
            candidates.append(try candidate(source, row))
            return true
        }
        return candidates
    }

    private func candidate(_ source: KnowledgeSource, _ row: OpaquePointer) throws -> Candidate {
        guard let id = UUID(uuidString: text(row, 0)) else { throw KnowledgeIssue("문서 ID가 손상되었습니다.") }
        let hit = KnowledgeHit(sourceID: source.id, documentID: id, relative: text(row, 1), revision: text(row, 2),
                               location: text(row, 3), text: text(row, 4), offset: Int(sqlite3_column_int(row, 5)),
                               modified: Date(timeIntervalSince1970: sqlite3_column_double(row, 6)))
        return Candidate(hit: hit, identity: text(row, 7), stamp: text(row, 8))
    }

    func passage(sourceID: UUID, documentID: UUID, revision: String, offset: Int, location: String) throws -> KnowledgeHit? {
        guard (0..<Self.stride).contains(offset) else { return nil }
        var hit: KnowledgeHit?
        try query("""
            SELECT relative, body, modified FROM files JOIN excerpts ON excerpts.rowid = n * \(Self.stride) + \(offset)
            WHERE id=? AND revision=? AND location=? AND metadata=0
            """, [documentID.uuidString, revision, location]) { row in
            hit = KnowledgeHit(sourceID: sourceID, documentID: documentID, relative: text(row, 0), revision: revision,
                               location: location, text: text(row, 1), offset: offset,
                               modified: Date(timeIntervalSince1970: sqlite3_column_double(row, 2)))
            return false
        }
        return hit
    }

    func contains(_ hit: KnowledgeHit, file: KnowledgeIndexFile, snapshot: String) throws -> Bool {
        guard (0..<Self.stride).contains(hit.offset) else { return false }
        var valid = false
        try query("""
            SELECT stamp FROM files JOIN excerpts ON excerpts.rowid = n * \(Self.stride) + \(hit.offset)
            WHERE id=? AND identity=? AND relative=? AND revision=? AND location=? AND body=? AND metadata=?
            """, [hit.documentID.uuidString, file.identity, hit.relative, hit.revision, hit.location, hit.text,
                  file.metadata ? "1" : "0"]) { row in
            // Permission changes affect ctime, not the original bytes checked by validate.
            valid = snapshot.isEmpty || text(row, 0).hasSuffix(snapshot)
            return false
        }
        return valid
    }
}
