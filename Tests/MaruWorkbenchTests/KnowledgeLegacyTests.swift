import CryptoKit
import Foundation
import SQLite3
import Testing
@testable import MaruWorkbench

struct KnowledgeLegacyTests {
    private let sha = String(repeating: "ab", count: 32)

    private func fixture(_ sql: String) throws -> Data {
        var connection: OpaquePointer?
        let status = sqlite3_open(":memory:", &connection)
        defer { sqlite3_close(connection) }
        try #require(status == SQLITE_OK)
        let db = try #require(connection)
        let schema = """
            CREATE TABLE docs(id INTEGER PRIMARY KEY, source TEXT DEFAULT 'raw', path TEXT,
                sha TEXT DEFAULT '\(sha)', size INTEGER DEFAULT 42, parser TEXT DEFAULT 'docx',
                status TEXT DEFAULT 'indexed');
            CREATE TABLE chunks(id INTEGER PRIMARY KEY, doc_id INTEGER, ord INTEGER, body TEXT);
            CREATE INDEX chunks_doc ON chunks(doc_id);
            """
        let result = sqlite3_exec(db, schema + sql, nil, nil, nil)
        try #require(result == SQLITE_OK)
        var size: Int64 = 0
        let serialized = sqlite3_serialize(db, "main", &size, 0)
        let bytes = try #require(serialized)
        defer { sqlite3_free(bytes) }
        return Data(bytes: bytes, count: Int(size))
    }

    @Test func onlyVerifiedExtractionsCanBeSearchedAndReopened() async throws {
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("shared")
        for subpath in ["index", "raw"] {
            try FileManager.default.createDirectory(at: root.appendingPathComponent(subpath), withIntermediateDirectories: true)
        }
        let original = root.appendingPathComponent("raw/receipt.webp")
        let content = Data([1, 2, 3])
        try content.write(to: original)
        let digest = SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined()
        let db = root.appendingPathComponent("index/ks.db")
        let image = try fixture("""
            INSERT INTO docs(id,path,parser,sha,size) VALUES (1,'receipt.webp','ocr(vision)','\(digest)',3);
            INSERT INTO chunks(doc_id,ord,body) VALUES (1,0,'발급 확인');
            """)
        try image.write(to: db)
        let source = KnowledgeSource(name: "공유", folder: try await KnowledgeVolume.register(root), legacyIndex: true)
        try await KnowledgePaths.$overrideRoot.withValue(base.appendingPathComponent("local")) {
            let first = try await KnowledgeIndex.update(source) { _ in }
            #expect(first.indexed == 1)
            let hits = try await KnowledgeIndex.search(source, query: "발급", limit: 2, format: "ocr")
            let hit = try #require(hits.first)
            let opened = try await KnowledgeIndex.validate(hit, source: source)
            #expect(opened.resolvingSymlinksInPath().path == original.resolvingSymlinksInPath().path)
            let unchanged = try await KnowledgeIndex.update(source) { _ in }
            #expect(unchanged.extracted == 0)
            let wal = root.appendingPathComponent("index/ks.db-wal")
            try Data().write(to: wal)
            let idle = try await KnowledgeIndex.preview(source)
            #expect(idle.indexed == 1)
            try Data([1]).write(to: wal)
            await #expect(throws: KnowledgeIssue.self) { try await KnowledgeIndex.preview(source) }
            try FileManager.default.removeItem(at: wal)
            try Data([3, 2, 1]).write(to: original)
            await #expect(throws: KnowledgeIssue.self) { try await KnowledgeIndex.validate(hit, source: source) }
            let stale = try await KnowledgeIndex.update(source) { _ in }
            #expect(stale.skipped == 1 && stale.indexed == 0)
            #expect(try await KnowledgeIndex.search(source, query: "발급", limit: 1).isEmpty)
            #expect(try Data(contentsOf: db) == image)
        }
    }

    @Test func deniedPathsAreReportedAndRecoverAfterAccessIsRestored() async throws {
        guard geteuid() != 0 else { return }
        let base = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: base) }
        let root = base.appendingPathComponent("shared")
        let folder = root.appendingPathComponent("raw/private")
        let file = folder.appendingPathComponent("note.md")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("index"), withIntermediateDirectories: true)
        let content = Data("note".utf8)
        try content.write(to: file)
        let digest = SHA256.hash(data: content).map { String(format: "%02x", $0) }.joined()
        try fixture("""
            INSERT INTO docs(id,path,parser,sha,size) VALUES (1,'private/note.md','md','\(digest)',4);
            INSERT INTO chunks(doc_id,ord,body) VALUES (1,0,'note');
            """).write(to: root.appendingPathComponent("index/ks.db"))
        let source = KnowledgeSource(name: "공유", folder: try await KnowledgeVolume.register(root), legacyIndex: true)
        try await KnowledgePaths.$overrideRoot.withValue(base.appendingPathComponent("local")) {
            for (url, mode) in [(folder, mode_t(0o400)), (file, mode_t(0))] {
                try #require(chmod(url.path, mode) == 0)
                defer { chmod(url.path, 0o700) }
                let report = try await KnowledgeIndex.update(source) { _ in }
                #expect(report.skipped == 1 && report.indexed == 0)
                #expect(report.failures.first?.contains("읽기 권한") == true)
            }
            let restored = try await KnowledgeIndex.update(source) { _ in }
            #expect(restored.indexed == 1 && restored.skipped == 0)
        }
    }

    @Test func preservesSourceAndChunkOrderAcrossNativeTextWindows() throws {
        let long = String(repeating: "가", count: 700)
        let reader = try KnowledgeLegacy(data: fixture("""
            INSERT INTO docs(id,path,parser) VALUES (1,'문서.docx','docx'),(2,'스캔.png','ocr(vision)'),
                (3,'발표.pptx','pptx'),(4,'보고서.hwpx','hwpx');
            INSERT INTO docs(id,source,path,parser) VALUES (5,'wiki','노트.md','text(utf-8)');
            INSERT INTO chunks(doc_id,ord,body) VALUES (1,2,'마지막'),(2,0,'그림'),(1,0,'\(long)'),
                (3,0,'발표 자료'),(4,0,'보고서 본문'),(5,0,'위키');
            """))
        let docs = reader.documents.sorted { $0.id < $1.id }
        #expect(docs.map(\.relative) == ["raw/문서.docx", "raw/스캔.png", "raw/발표.pptx", "raw/보고서.hwpx", "wiki/노트.md"])
        let first = try #require(docs.first)
        #expect(first.sha == sha)
        #expect(first.size == 42)
        #expect(first.parser == "docx")
        let parts = try reader.excerpts(first)
        #expect(parts.map(\.location) == ["원본 청크 1", "원본 청크 1", "원본 청크 3"])
        #expect(parts.map(\.body) == [String(long.prefix(600)), String(long.dropFirst(536)), "마지막"])
        let rest = try docs.dropFirst().flatMap { try reader.excerpts($0) }
        #expect(rest.first?.location == "OCR 청크 1")
        #expect(rest.map(\.body) == ["그림", "발표 자료", "보고서 본문", "위키"])
    }

    @Test func excludesUnsafePathsAndInvalidMetadataBeforeImport() throws {
        let reader = try KnowledgeLegacy(data: fixture("""
            INSERT INTO docs(path) VALUES ('/root.md'),('../outside.md'),('a/../b.md'),('a//b'),
                ('a/./b'),('.hidden/file.md'),('a/.hidden'),('a/\u{301}../b'),('a/keys.PEM'),
                ('id_ed25519.pub'),('folder.app/file'),('a\\b'),('C:/b'),('a'||char(0)||'b'),
                ('a'||char(10)||'b'),('안전/문서.docx');
            INSERT INTO docs(path,source) VALUES ('file.md','other'),('file.md','raw/..');
            INSERT INTO docs(path,status) VALUES ('pending.md','failed');
            INSERT INTO docs(path,size) VALUES ('negative.md',-1),('wrong.md','large');
            INSERT INTO docs(path,sha) VALUES ('bad.md','short'),('missing.md',NULL);
            """))
        #expect(reader.documents.map(\.relative) == ["raw/안전/문서.docx"])
    }

    @Test func readsCheckpointedWALSnapshotWithoutChangingInput() throws {
        var data = try fixture("""
            INSERT INTO docs(id,path) VALUES (1,'문서.docx');
            INSERT INTO chunks(doc_id,ord,body) VALUES (1,0,'내용');
            """)
        data[18] = 2
        data[19] = 2
        let reader = try KnowledgeLegacy(data: data)
        let doc = try #require(reader.documents.first)
        let excerpts = try reader.excerpts(doc)
        #expect(excerpts.map(\.body) == ["내용"])
        #expect(data[18] == 2 && data[19] == 2)
        data[19] = 3
        #expect(throws: KnowledgeIssue.self) { try KnowledgeLegacy(data: data) }
    }

    @Test func refusesCorruptImagesViewsAndGeneratedContent() throws {
        #expect(throws: KnowledgeIssue.self) { try KnowledgeLegacy(data: Data(repeating: 0, count: 512)) }
        for sql in [
            "ALTER TABLE docs RENAME TO other; CREATE VIEW docs AS SELECT * FROM other;",
            "ALTER TABLE chunks RENAME TO other; CREATE VIEW chunks AS SELECT * FROM other;",
            "DROP TABLE chunks; CREATE TABLE chunks(doc_id, ord, body AS (printf('%s',ord)));"
        ] {
            let data = try fixture(sql)
            #expect(throws: KnowledgeIssue.self) { try KnowledgeLegacy(data: data) }
        }
    }

    @Test func refusesAmbiguousOrMalformedPassages() throws {
        for rows in ["(1,0,'a'),(1,0,'b')", "(1,-1,'a')", "(1,0,'a'||char(0)||'b')", "(1,0,x'61')"] {
            let reader = try KnowledgeLegacy(data: fixture("""
                INSERT INTO docs(id,path) VALUES (1,'문서.docx');
                INSERT INTO chunks(doc_id,ord,body) VALUES \(rows);
                """))
            let doc = try #require(reader.documents.first)
            #expect(throws: KnowledgeIssue.self) { try reader.excerpts(doc) }
        }
    }

    @Test func cancellationStopsBeforeReadingPassages() async throws {
        let data = try fixture("""
            INSERT INTO docs(id,path) VALUES (1,'문서.docx');
            INSERT INTO chunks(doc_id,ord,body) VALUES (1,0,'본문');
            """)
        try await Task {
            let reader = try KnowledgeLegacy(data: data)
            let doc = try #require(reader.documents.first)
            withUnsafeCurrentTask { $0?.cancel() }
            #expect(throws: CancellationError.self) { try reader.excerpts(doc) }
        }.value
    }
}
