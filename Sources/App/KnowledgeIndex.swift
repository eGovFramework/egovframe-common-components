import CryptoKit
import Darwin
import Foundation

enum KnowledgeIndex {
    static func preview(_ source: KnowledgeSource) async throws -> KnowledgeProgress {
        try await scan(source, database: nil) { _ in }
    }

    static func update(_ source: KnowledgeSource, checkpoint: (@Sendable () throws -> Void)? = nil,
                       progress: @escaping @Sendable (KnowledgeProgress) -> Void) async throws -> KnowledgeProgress {
        try Task.checkCancellation()
        try checkpoint?()
        guard !source.paused else { throw KnowledgeIssue("일시 정지된 저장소입니다.") }
        guard source.retrieval != .hybrid || source.usesHybrid else { throw KnowledgeIssue("혼합 검색 권한을 확인하세요.") }
        guard let database = try KnowledgeIndexDatabase(source, writing: true) else {
            throw KnowledgeIssue("로컬 색인을 열 수 없습니다.")
        }
        return try await scan(source, database: database, checkpoint: checkpoint, progress: progress)
    }

    static func clear(_ source: KnowledgeSource) async throws {
        try KnowledgeIndexDatabase.clear(source)
    }

    private static func file(_ relative: String, source: KnowledgeSource,
                             root: KnowledgeRoot, snapshot: String = "") async throws -> KnowledgeIndexFile {
        guard !KnowledgeVolume.excluded(relative, rules: source.exclusions) else {
            throw KnowledgeIssue("제외된 경로")
        }
        let info = try await KnowledgeVolume.statFile(root, relative: relative)
        let extractor = source.usesHybrid && !source.usesLegacyIndex ? ":structure2" : ""
        let file = KnowledgeIndexFile(relative, info: info, metadata: source.metadataOnly, snapshot: snapshot + extractor)
        guard source.metadataOnly || file.size <= byteLimit(source) else {
            throw KnowledgeIssue("파일 크기 \(source.limitMB) MB 초과")
        }
        return file
    }

    private static func byteLimit(_ source: KnowledgeSource) -> Int {
        max(0, min(source.limitMB, Int.max / 1_048_576)) * 1_048_576
    }

    private static func read(_ original: KnowledgeIndexFile, source: KnowledgeSource,
                             root: KnowledgeRoot, snapshot: String = "") async throws -> Data? {
        if original.metadata { return nil }
        let data = try await KnowledgeVolume.read(root, relative: original.relative, limit: byteLimit(source))
        let current = try await file(original.relative, source: source, root: root, snapshot: snapshot)
        guard data.count == original.size, current.matches(original) else {
            throw KnowledgeIssue("읽는 중 문서가 변경되었습니다. 다시 갱신하세요.")
        }
        return data
    }

    private static let legacyPath = "index/ks.db"

    private static func snapshot(_ source: KnowledgeSource, root: KnowledgeRoot) async throws -> String {
        guard source.usesLegacyIndex else { return "" }
        guard !KnowledgeVolume.excluded(legacyPath, rules: source.exclusions) else {
            throw KnowledgeIssue("기존 지식 색인이 제외 경로에 있습니다.")
        }
        try await KnowledgeVolume.checkLegacyJournals(root)
        let info: Darwin.stat
        do { info = try await KnowledgeVolume.statFile(root, relative: legacyPath) }
        catch let issue as KnowledgeIssue where issue.timedOut { throw issue }
        catch {
            try Task.checkCancellation()
            throw KnowledgeIssue("선택한 폴더에서 index/ks.db를 읽을 수 없습니다. 지식 색인의 상위 폴더와 권한을 확인하세요.")
        }
        let file = KnowledgeIndexFile(legacyPath, info: info, metadata: false)
        return ":ks:\(file.identity):\(file.stamp)"
    }

    // A receipt must not silently move to new extraction text when only the
    // upstream parser changed. Keep the original hash for live byte checks.
    private static func legacyRevision(_ sha: String, _ excerpts: [KnowledgeIndexExcerpt]) -> String {
        var hash = SHA256()
        for excerpt in excerpts {
            for field in [excerpt.location, excerpt.body] {
                withUnsafeBytes(of: UInt64(field.utf8.count).bigEndian) { hash.update(bufferPointer: $0) }
                hash.update(data: Data(field.utf8))
            }
        }
        return sha + ":" + hash.finalize().map { String(format: "%02x", $0) }.joined()
    }

    private static func scanLegacy(_ source: KnowledgeSource, root: KnowledgeRoot,
                                   database: KnowledgeIndexDatabase?, checkpoint: (@Sendable () throws -> Void)?,
                                   progress: @Sendable (KnowledgeProgress) -> Void) async throws -> KnowledgeProgress {
        let stamp = try await snapshot(source, root: root)
        let archive = try KnowledgeLegacy(data: await KnowledgeVolume.read(root, relative: legacyPath, limit: 128 * 1_048_576))
        try await KnowledgeVolume.checkLegacyJournals(root)
        var result = KnowledgeProgress()
        // Publish one coherent snapshot, never a mix of two database generations.
        try database?.begin()
        for document in archive.documents {
            try Task.checkCancellation()
            try checkpoint?()
            result.scanned += 1
            defer { if result.scanned.isMultiple(of: 16) { progress(result) } }
            let relative = document.relative
            let candidate: KnowledgeIndexFile
            do {
                candidate = try await file(relative, source: source, root: root, snapshot: stamp)
                guard candidate.size == document.size else { throw KnowledgeIssue("원본 크기 변경") }
            } catch {
                try Task.checkCancellation()
                if let issue = error as? KnowledgeIssue, issue.timedOut { throw issue }
                _ = try await KnowledgeVolume.resolve(source.folder)
                result.skip(relative, (error as? KnowledgeIssue)?.message ?? "원본 접근 권한 없음")
                continue
            }
            guard let database else {
                result.indexed += 1
                result.bytes += 1024 + candidate.size * 4
                continue
            }
            let match = try database.match(candidate)
            if let match, match.unchanged {
                try database.mark(match.number)
            } else {
                let excerpts: [KnowledgeIndexExcerpt]
                do {
                    let bytes = try await read(candidate, source: source, root: root, snapshot: stamp)
                    guard candidate.revision(bytes) == document.sha else {
                        throw KnowledgeIssue("원본 해시 불일치 · 기존 지식 색인을 갱신하세요.")
                    }
                    excerpts = try archive.excerpts(document)
                } catch {
                    try Task.checkCancellation()
                    if let issue = error as? KnowledgeIssue, issue.timedOut { throw issue }
                    result.skip(relative, (error as? KnowledgeIssue)?.message ?? "기존 추출문 확인 실패")
                    continue
                }
                try database.store(candidate, sourceID: source.id, match: match,
                                   revision: legacyRevision(document.sha, excerpts), excerpts: excerpts)
                result.extracted += 1
            }
            if source.usesHybrid { try database.embed(candidate) }
            result.indexed += 1
        }
        try checkpoint?()
        let current = try await KnowledgeVolume.resolve(source.folder)
        guard try await snapshot(source, root: current) == stamp else {
            throw KnowledgeIssue("기존 지식 색인이 변경되었습니다. 다시 갱신하세요.")
        }
        if let database {
            try database.retireMissing()
            try database.publish(source)
            try database.commit()
            result.bytes = try database.size()
        }
        result.finish()
        progress(result)
        return result
    }

    private static func scan(_ source: KnowledgeSource, database: KnowledgeIndexDatabase?,
                             checkpoint: (@Sendable () throws -> Void)? = nil,
                             progress: @Sendable (KnowledgeProgress) -> Void) async throws -> KnowledgeProgress {
        let root = try await KnowledgeVolume.resolve(source.folder)
        if source.usesLegacyIndex {
            return try await scanLegacy(source, root: root, database: database, checkpoint: checkpoint, progress: progress)
        }
        var result = KnowledgeProgress()
        var directories = [""]
        var pending = 0
        try database?.begin()
        while let parent = directories.popLast() {
            try Task.checkCancellation()
            try checkpoint?()
            let entries: [(name: String, directory: Bool)]
            do {
                let listing = try await KnowledgeVolume.listing(root, relative: parent)
                entries = listing.entries
                for name in listing.denied {
                    result.skip(parent.isEmpty ? name : parent + "/" + name, "읽기 권한 없음")
                }
            } catch is KnowledgeVolume.PermissionDenied where !parent.isEmpty {
                _ = try await KnowledgeVolume.resolve(source.folder)
                result.skip(parent, "하위 폴더 읽기 권한 없음")
                continue
            }
            for entry in entries {
                try Task.checkCancellation()
                // Exit before the next file, never hold a writer while suspended.
                // A fresh traversal reuses committed batches and rechecks access.
                try checkpoint?()
                let relative = parent.isEmpty ? entry.name : parent + "/" + entry.name
                if KnowledgeVolume.excluded(relative, rules: source.exclusions) {
                    result.skip(relative, "사용자 제외 경로")
                    continue
                }
                if entry.directory {
                    directories.append(relative)
                    continue
                }
                result.scanned += 1
                let ext = KnowledgeIndexFile.format((entry.name as NSString).pathExtension)
                guard ["txt", "md", "pdf"].contains(ext) else {
                    result.skip(relative, "지원하지 않는 형식")
                    continue
                }
                let candidate: KnowledgeIndexFile
                do {
                    candidate = try await file(relative, source: source, root: root)
                } catch {
                    try Task.checkCancellation()
                    if let issue = error as? KnowledgeIssue, issue.timedOut { throw issue }
                    // Distinguish one unavailable file from a disconnected volume
                    // before trying the remaining paths on an unresponsive NAS.
                    _ = try await KnowledgeVolume.resolve(source.folder)
                    try database?.preserve(relative)
                    result.skip(relative, (error as? KnowledgeIssue)?.message ?? "파일 접근 실패")
                    continue
                }
                guard let database else {
                    result.indexed += 1
                    // Estimate the text plus trigram postings without reading content.
                    result.bytes += 1024 + (source.metadataOnly ? 0 : candidate.size * 4)
                    continue
                }
                let match = try database.match(candidate)
                if let match, match.unchanged {
                    try database.mark(match.number)
                } else {
                    let data: Data?, excerpts: [KnowledgeIndexExcerpt]
                    do {
                        data = try await read(candidate, source: source, root: root)
                        excerpts = try KnowledgeIndexExcerpt.extract(data, format: ext, structured: source.usesHybrid)
                    } catch {
                        try Task.checkCancellation()
                        if let issue = error as? KnowledgeIssue, issue.timedOut { throw issue }
                        if let match { try database.mark(match.number) }
                        try database.preserve(relative)
                        result.skip(relative, (error as? KnowledgeIssue)?.message ?? "읽기 실패 · 권한 확인 후 다시 갱신하세요.")
                        continue
                    }
                    let sha = candidate.revision(data)
                    try database.store(candidate, sourceID: source.id, match: match,
                                       revision: source.usesHybrid ? legacyRevision(sha, excerpts) : sha, excerpts: excerpts)
                    if !source.metadataOnly { result.extracted += 1 }
                }
                if source.usesHybrid { try database.embed(candidate) }
                result.indexed += 1
                pending += 1
                if pending == 64 {
                    try database.commit()
                    pending = 0
                    result.bytes = try database.size()
                    progress(result)
                    try Task.checkCancellation()
                    try database.begin()
                }
            }
        }
        try Task.checkCancellation()
        try checkpoint?()
        _ = try await KnowledgeVolume.resolve(source.folder)
        result.finish()
        if let database {
            try database.retireMissing()
            try database.publish(source)
            try database.commit()
            result.bytes = try database.size()
            progress(result)
        }
        return result
    }

    static func search(_ source: KnowledgeSource, query: String, limit: Int, offset: Int = 0,
                       since: Date? = nil, format: String = "", documentIDs: Set<UUID>? = nil,
                       stage: RetrievalStage = .reranked, fallback: @Sendable () -> Void = {}) async throws -> [KnowledgeHit] {
        try Task.checkCancellation()
        guard !source.paused else { throw KnowledgeIssue("일시 정지된 저장소입니다.") }
        guard source.retrieval != .hybrid || source.usesHybrid else { throw KnowledgeIssue("혼합 검색 권한을 확인하세요.") }
        guard limit > 0, documentIDs?.isEmpty != true else { return [] }
        guard query.utf8.count <= 4096, !query.utf8.contains(0) else { throw KnowledgeIssue("검색어를 확인하세요.") }
        let root = try await KnowledgeVolume.resolve(source.folder)
        guard let database = try KnowledgeIndexDatabase(source, writing: false) else { return [] }
        let stamp = try await snapshot(source, root: root)
        var allowed = documentIDs
        var ranked: [KnowledgeIndexDatabase.Candidate]?
        if source.usesHybrid, !query.allSatisfy(\.isWhitespace) {
            // Freeze the generation while checking the filesystem. Never rank a
            // cached vector (or expose its score) before checking the live ACL.
            try database.readSnapshot()
            let scope = try database.scope(since: since, format: format, documentIDs: documentIDs)
            var ids = Set<UUID>()
            for row in scope {
                try Task.checkCancellation()
                let live = try await file(row.relative, source: source, root: root, snapshot: stamp)
                if live.identity == row.identity && live.stamp == row.stamp { ids.insert(row.id) }
            }
            guard !ids.isEmpty else { return [] }
            allowed = ids
            if stage != .lexical && !RetrievalRanking.requiresLiteral(query) {
                let depth = max(80, min(max(0, offset), Int.max - limit) + limit)
                if let semantic = try database.semantic(source, query: query, ids: ids, limit: depth) {
                    let lexical = try database.candidates(source, query: query, since: since, format: format,
                                                          documentIDs: ids, start: 0, count: depth)
                    ranked = RetrievalRanking(lexical: lexical, semantic: semantic, query: query).ranked(rerank: stage == .reranked)
                } else { fallback() }
            }
        }
        var hits: [KnowledgeHit] = []
        var skip = max(0, offset), start = 0
        // Stale entries must not consume a page slot. Only inspect metadata
        // for the candidates, not the body of every match on the network.
        let batch = min(128, max(16, limit))
        while hits.count < limit {
            try Task.checkCancellation()
            let rows = try ranked ?? database.candidates(source, query: query, since: since, format: format,
                                                         documentIDs: allowed, start: start, count: batch)
            for row in rows {
                try Task.checkCancellation()
                let current: KnowledgeIndexFile
                do {
                    current = try await file(row.hit.relative, source: source, root: root, snapshot: stamp)
                } catch {
                    try Task.checkCancellation()
                    if let issue = error as? KnowledgeIssue, issue.timedOut { throw issue }
                    _ = try await KnowledgeVolume.resolve(source.folder)
                    continue
                }
                guard current.identity == row.identity, current.stamp == row.stamp else { continue }
                if skip > 0 { skip -= 1; continue }
                hits.append(row.hit)
                if hits.count == limit { break }
            }
            if ranked != nil || rows.count < batch { break }
            start += rows.count
        }
        try Task.checkCancellation()
        let current = try await KnowledgeVolume.resolve(source.folder)
        guard try await snapshot(source, root: current) == stamp else {
            throw KnowledgeIssue("기존 지식 색인이 변경되었습니다. 다시 갱신하세요.")
        }
        return hits
    }

    static func validate(_ hit: KnowledgeHit, source: KnowledgeSource) async throws -> URL {
        try Task.checkCancellation()
        let changed = KnowledgeIssue("문서가 변경되었거나 원문이 없습니다. 저장소를 갱신한 뒤 다시 선택하세요.")
        guard !source.paused, source.retrieval != .hybrid || source.usesHybrid,
              hit.sourceID == source.id, let database = try KnowledgeIndexDatabase(source, writing: false) else {
            throw changed
        }
        let root = try await KnowledgeVolume.resolve(source.folder)
        let stamp = try await snapshot(source, root: root)
        let current = try await file(hit.relative, source: source, root: root, snapshot: stamp)
        guard try database.contains(hit, file: current, snapshot: stamp) else { throw changed }
        let data = try await read(current, source: source, root: root, snapshot: stamp)
        let sha = current.revision(data)
        guard (source.usesLegacyIndex || source.usesHybrid) ? hit.revision.hasPrefix(sha + ":") : hit.revision == sha,
              try await snapshot(source, root: root) == stamp else { throw changed }
        if source.usesHybrid && !source.usesLegacyIndex {
            // The local cache cannot attest to its own contents. Reproduce the
            // selected passage from the verified bytes before citing it.
            let passages = try KnowledgeIndexExcerpt.extract(data, format: current.format, structured: true)
            guard passages.indices.contains(hit.offset), passages[hit.offset].body == hit.text,
                  passages[hit.offset].location == hit.location, legacyRevision(sha, passages) == hit.revision else { throw changed }
        }
        try Task.checkCancellation()
        return root.url.appendingPathComponent(hit.relative)
    }
}

private extension KnowledgeProgress {
    mutating func skip(_ relative: String, _ reason: String) {
        skipped += 1
        if failures.count < 50 { failures.append("\(relative): \(reason)") }
    }

    mutating func finish() {
        if skipped > failures.count { failures.append("그 외 \(skipped - failures.count)건 건너뜀") }
    }
}
