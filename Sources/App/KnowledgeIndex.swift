import Foundation

enum KnowledgeIndex {
    static func preview(_ source: KnowledgeSource) async throws -> KnowledgeProgress {
        try await scan(source, database: nil) { _ in }
    }

    static func update(_ source: KnowledgeSource,
                       progress: @escaping @Sendable (KnowledgeProgress) -> Void) async throws -> KnowledgeProgress {
        try Task.checkCancellation()
        guard !source.paused else { throw KnowledgeIssue("일시 정지된 저장소입니다.") }
        guard let database = try KnowledgeIndexDatabase(source, writing: true) else {
            throw KnowledgeIssue("로컬 색인을 열 수 없습니다.")
        }
        return try await scan(source, database: database, progress: progress)
    }

    static func clear(_ source: KnowledgeSource) async throws {
        try KnowledgeIndexDatabase.clear(source)
    }

    private static func file(_ relative: String, source: KnowledgeSource,
                             root: KnowledgeRoot) async throws -> KnowledgeIndexFile {
        guard !KnowledgeVolume.excluded(relative, rules: source.exclusions) else {
            throw KnowledgeIssue("제외된 경로")
        }
        let info = try await KnowledgeVolume.statFile(root, relative: relative)
        let file = KnowledgeIndexFile(relative, info: info, metadata: source.metadataOnly)
        guard source.metadataOnly || file.size <= byteLimit(source) else {
            throw KnowledgeIssue("파일 크기 \(source.limitMB) MB 초과")
        }
        return file
    }

    private static func byteLimit(_ source: KnowledgeSource) -> Int {
        max(0, min(source.limitMB, Int.max / 1_048_576)) * 1_048_576
    }

    private static func read(_ original: KnowledgeIndexFile, source: KnowledgeSource,
                             root: KnowledgeRoot) async throws -> Data? {
        if original.metadata { return nil }
        let data = try await KnowledgeVolume.read(root, relative: original.relative, limit: byteLimit(source))
        let current = try await file(original.relative, source: source, root: root)
        guard data.count == original.size, current.matches(original) else {
            throw KnowledgeIssue("읽는 중 문서가 변경되었습니다. 다시 갱신하세요.")
        }
        return data
    }

    private static func scan(_ source: KnowledgeSource, database: KnowledgeIndexDatabase?,
                             progress: @Sendable (KnowledgeProgress) -> Void) async throws -> KnowledgeProgress {
        let root = try await KnowledgeVolume.resolve(source.folder)
        var result = KnowledgeProgress()
        var directories = [""]
        var pending = 0
        func skip(_ relative: String, _ reason: String) {
            result.skipped += 1
            if result.failures.count < 50 { result.failures.append("\(relative): \(reason)") }
        }
        try database?.begin()
        while let parent = directories.popLast() {
            try Task.checkCancellation()
            let entries = try await KnowledgeVolume.list(root, relative: parent)
            for entry in entries {
                try Task.checkCancellation()
                let relative = parent.isEmpty ? entry.name : parent + "/" + entry.name
                if KnowledgeVolume.excluded(relative, rules: source.exclusions) {
                    skip(relative, "사용자 제외 경로")
                    continue
                }
                if entry.directory {
                    directories.append(relative)
                    continue
                }
                result.scanned += 1
                let ext = KnowledgeIndexFile.format((entry.name as NSString).pathExtension)
                guard ["txt", "md", "pdf"].contains(ext) else {
                    skip(relative, "지원하지 않는 형식")
                    continue
                }
                let candidate: KnowledgeIndexFile
                do {
                    candidate = try await file(relative, source: source, root: root)
                } catch {
                    try Task.checkCancellation()
                    // Distinguish one unavailable file from a disconnected volume
                    // before trying the remaining paths on an unresponsive NAS.
                    _ = try await KnowledgeVolume.resolve(source.folder)
                    try database?.preserve(relative)
                    skip(relative, (error as? KnowledgeIssue)?.message ?? "파일 접근 실패")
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
                        excerpts = try KnowledgeIndexExcerpt.extract(data, format: ext)
                    } catch {
                        try Task.checkCancellation()
                        if let match { try database.mark(match.number) }
                        try database.preserve(relative)
                        skip(relative, (error as? KnowledgeIssue)?.message ?? "읽기 실패 · 권한 확인 후 다시 갱신하세요.")
                        continue
                    }
                    try database.store(candidate, sourceID: source.id, match: match,
                                       revision: candidate.revision(data), excerpts: excerpts)
                    if !source.metadataOnly { result.extracted += 1 }
                }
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
        _ = try await KnowledgeVolume.resolve(source.folder)
        if result.skipped > result.failures.count {
            result.failures.append("그 외 \(result.skipped - result.failures.count)건 건너뜀")
        }
        if let database {
            try database.retireMissing()
            try database.commit()
            result.bytes = try database.size()
            progress(result)
        }
        return result
    }

    static func search(_ source: KnowledgeSource, query: String, limit: Int, offset: Int = 0,
                       since: Date? = nil, format: String = "", documentIDs: Set<UUID>? = nil) async throws -> [KnowledgeHit] {
        try Task.checkCancellation()
        guard limit > 0, documentIDs?.isEmpty != true else { return [] }
        guard query.utf8.count <= 4096, !query.utf8.contains(0) else { throw KnowledgeIssue("검색어를 확인하세요.") }
        let root = try await KnowledgeVolume.resolve(source.folder)
        guard let database = try KnowledgeIndexDatabase(source, writing: false) else { return [] }
        var hits: [KnowledgeHit] = []
        var skip = max(0, offset), start = 0
        // Stale entries must not consume a page slot. Only inspect metadata
        // for the candidates, not the body of every match on the network.
        let batch = min(128, max(16, limit))
        while hits.count < limit {
            try Task.checkCancellation()
            let rows = try database.candidates(source, query: query, since: since, format: format,
                                               documentIDs: documentIDs, start: start, count: batch)
            for row in rows {
                try Task.checkCancellation()
                let current: KnowledgeIndexFile
                do {
                    current = try await file(row.hit.relative, source: source, root: root)
                } catch {
                    try Task.checkCancellation()
                    _ = try await KnowledgeVolume.resolve(source.folder)
                    continue
                }
                guard current.identity == row.identity, current.stamp == row.stamp else { continue }
                if skip > 0 { skip -= 1; continue }
                hits.append(row.hit)
                if hits.count == limit { break }
            }
            if rows.count < batch { break }
            start += rows.count
        }
        try Task.checkCancellation()
        _ = try await KnowledgeVolume.resolve(source.folder)
        return hits
    }

    static func validate(_ hit: KnowledgeHit, source: KnowledgeSource) async throws -> URL {
        try Task.checkCancellation()
        let changed = KnowledgeIssue("문서가 변경되었거나 원문이 없습니다. 저장소를 갱신한 뒤 다시 선택하세요.")
        guard hit.sourceID == source.id, let database = try KnowledgeIndexDatabase(source, writing: false) else {
            throw changed
        }
        let root = try await KnowledgeVolume.resolve(source.folder)
        let current = try await file(hit.relative, source: source, root: root)
        guard try database.contains(hit, file: current) else { throw changed }
        let data = try await read(current, source: source, root: root)
        guard current.revision(data) == hit.revision else { throw changed }
        try Task.checkCancellation()
        return root.url.appendingPathComponent(hit.relative)
    }
}
