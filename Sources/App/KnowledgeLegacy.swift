import Foundation
import SQLite3

// One scan owns this connection. Never open a path from the vault with SQLite:
// even a read-only file connection can look for journals and sidecars.
final class KnowledgeLegacy {
    struct Document {
        let id: Int64
        let relative: String
        let sha: String
        let size: Int64
        let parser: String
    }

    let documents: [Document]
    private let handle: OpaquePointer
    private static let invalid = KnowledgeIssue("기존 지식 색인의 형식 또는 크기를 확인하세요.")

    init(data: Data) throws {
        try Task.checkCancellation()
        guard (512...128 * 1024 * 1024).contains(data.count), data.starts(with: "SQLite format 3\0".utf8),
              (1...2).contains(data[data.startIndex + 18]),
              data[data.startIndex + 18] == data[data.startIndex + 19] else { throw Self.invalid }
        var connection: OpaquePointer?
        guard sqlite3_open(":memory:", &connection) == SQLITE_OK, let db = connection else {
            sqlite3_close(connection)
            throw Self.invalid
        }
        do {
            // Data's borrowed pointer cannot outlive withUnsafeBytes. SQLite owns
            // this stable copy even when deserialization fails.
            guard let buffer = sqlite3_malloc64(UInt64(data.count)) else { throw Self.invalid }
            let bytes = buffer.assumingMemoryBound(to: UInt8.self)
            data.copyBytes(to: bytes, count: data.count)
            // The caller rejects live journals. A checkpointed file may still
            // advertise WAL, which sqlite3_deserialize cannot read. Switch only
            // the private image to rollback mode as documented by SQLite.
            bytes[18] = 1
            bytes[19] = 1
            let flags = UInt32(SQLITE_DESERIALIZE_READONLY | SQLITE_DESERIALIZE_FREEONCLOSE)
            guard sqlite3_deserialize(db, "main", bytes, Int64(data.count), Int64(data.count), flags) == SQLITE_OK,
                  sqlite3_exec(db, "PRAGMA trusted_schema=OFF; PRAGMA query_only=ON; PRAGMA temp_store=MEMORY;",
                               nil, nil, nil) == SQLITE_OK else { throw Self.invalid }
            sqlite3_limit(db, SQLITE_LIMIT_ATTACHED, 0)
            sqlite3_limit(db, SQLITE_LIMIT_LENGTH, 8 * 1024 * 1024)
            sqlite3_limit(db, SQLITE_LIMIT_SQL_LENGTH, 32 * 1024)
            sqlite3_limit(db, SQLITE_LIMIT_COLUMN, 64)
            sqlite3_limit(db, SQLITE_LIMIT_EXPR_DEPTH, 20)
            sqlite3_limit(db, SQLITE_LIMIT_VDBE_OP, 25_000)
            documents = try Self.loadDocuments(db)
        } catch {
            sqlite3_close(db)
            throw error
        }
        handle = db
    }

    deinit { sqlite3_close(handle) }

    private static func loadDocuments(_ db: OpaquePointer) throws -> [Document] {
        // Reject views, virtual tables and generated columns before selecting
        // any fields. The legacy FTS tables are neither needed nor queried.
        var tables = Set<String>()
        try rows(db, "SELECT name FROM main.sqlite_schema WHERE type='table' AND rootpage>0 AND name IN ('docs','chunks')") { row in
            guard let name = text(row, 0, limit: 6), tables.insert(name).inserted else { throw invalid }
        }
        guard tables == ["docs", "chunks"] else { throw invalid }
        for sql in ["PRAGMA main.table_xinfo(docs)", "PRAGMA main.table_xinfo(chunks)"] {
            try rows(db, sql) { row in
                guard sqlite3_column_int(row, 6) == 0 else { throw invalid }
            }
        }
        guard sqlite3_set_authorizer(db, { _, action, _, _, _, context in
            context == nil && (action == SQLITE_SELECT || action == SQLITE_READ) ? SQLITE_OK : SQLITE_DENY
        }, nil) == SQLITE_OK else { throw invalid }

        var result: [Document] = [], ids = Set<Int64>(), paths = Set<String>()
        try rows(db, "SELECT id,source,path,sha,size,parser,status FROM main.docs NOT INDEXED") { row in
            guard text(row, 6, limit: 7) == "indexed", let source = text(row, 1, limit: 4),
                  source == "raw" || source == "wiki", let path = text(row, 2, limit: 4096),
                  !path.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
                  !path.utf8.contains(92), !path.utf8.contains(58),
                  !KnowledgeVolume.excluded(path, rules: []),
                  let sha = text(row, 3, limit: 64), sha.utf8.count == 64,
                  sha.utf8.allSatisfy({ (48...57).contains($0) || (97...102).contains($0) }),
                  let parser = text(row, 5, limit: 128), !parser.isEmpty,
                  parser.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }),
                  sqlite3_column_type(row, 0) == SQLITE_INTEGER, sqlite3_column_type(row, 4) == SQLITE_INTEGER else { return }
            let id = sqlite3_column_int64(row, 0), size = sqlite3_column_int64(row, 4)
            guard id > 0, size >= 0 else { return }
            let relative = source + "/" + path
            guard ids.insert(id).inserted, paths.insert(relative).inserted else { throw invalid }
            result.append(Document(id: id, relative: relative, sha: sha, size: size, parser: parser))
        }
        return result
    }

    func excerpts(_ document: Document) throws -> [KnowledgeIndexExcerpt] {
        var remaining = 32 * 1024 * 1024
        var chunks: [(ordinal: Int64, parts: [KnowledgeIndexExcerpt])] = []
        var count = 0
        // Sort only bounded, decoded results; never let SQLite materialize an
        // unbounded sort of body text. ord is zero-based in ks.db.
        try Self.rows(handle, "SELECT ord,body FROM main.chunks WHERE doc_id=?", id: document.id) { row in
            let ordinal = sqlite3_column_int64(row, 0)
            guard sqlite3_column_type(row, 0) == SQLITE_INTEGER, (0..<100_000).contains(ordinal),
                  sqlite3_column_type(row, 1) == SQLITE_TEXT, let body = sqlite3_column_text(row, 1) else { throw Self.invalid }
            let length = Int(sqlite3_column_bytes(row, 1))
            remaining -= length
            guard remaining >= 0 else { throw Self.invalid }
            // Reuse the native text windowing, normalization and overlap rules.
            let data = Data(bytesNoCopy: UnsafeMutableRawPointer(mutating: body), count: length, deallocator: .none)
            let parts = try KnowledgeIndexExcerpt.extract(data, format: "txt")
            count += parts.count
            guard count <= 100_000 else { throw Self.invalid }
            chunks.append((ordinal, parts))
        }
        guard !chunks.isEmpty else { throw Self.invalid }
        chunks.sort { $0.ordinal < $1.ordinal }
        var result: [KnowledgeIndexExcerpt] = []
        result.reserveCapacity(count)
        var previous: Int64 = -1
        let label = document.parser.lowercased().hasPrefix("ocr") ? "OCR" : "원본"
        for (ordinal, parts) in chunks {
            try Task.checkCancellation()
            guard ordinal > previous else { throw Self.invalid }
            previous = ordinal
            let location = "\(label) 청크 \(ordinal + 1)"
            for part in parts {
                result.append(KnowledgeIndexExcerpt(location: location, body: part.body))
            }
        }
        return result
    }

    private static func text(_ row: OpaquePointer, _ column: Int32, limit: Int) -> String? {
        guard sqlite3_column_type(row, column) == SQLITE_TEXT, let bytes = sqlite3_column_text(row, column) else { return nil }
        let length = Int(sqlite3_column_bytes(row, column))
        guard length <= limit else { return nil }
        let buffer = UnsafeBufferPointer(start: bytes, count: length)
        guard !buffer.contains(0) else { return nil }
        return String(bytes: buffer, encoding: .utf8)
    }

    private static func rows(_ db: OpaquePointer, _ sql: String, id: Int64? = nil,
                             _ visit: (OpaquePointer) throws -> Void) throws {
        try Task.checkCancellation()
        var budget = 5_000
        try withUnsafeMutablePointer(to: &budget) { pointer in
            sqlite3_progress_handler(db, 1000, { context in
                guard let remaining = context?.assumingMemoryBound(to: Int.self) else { return 1 }
                remaining.pointee -= 1
                return Task.isCancelled || remaining.pointee <= 0 ? 1 : 0
            }, pointer)
            defer { sqlite3_progress_handler(db, 0, nil, nil) }
            var statement: OpaquePointer?
            guard sqlite3_prepare_v3(db, sql, -1, UInt32(SQLITE_PREPARE_NO_VTAB), &statement, nil) == SQLITE_OK,
                  let statement else {
                try Task.checkCancellation()
                throw invalid
            }
            defer { sqlite3_finalize(statement) }
            if let id, sqlite3_bind_int64(statement, 1, id) != SQLITE_OK { throw invalid }
            var count = 0
            while true {
                let status = sqlite3_step(statement)
                try Task.checkCancellation()
                if status == SQLITE_DONE { return }
                guard status == SQLITE_ROW, count < 100_000 else { throw invalid }
                count += 1
                try visit(statement)
            }
        }
    }
}
