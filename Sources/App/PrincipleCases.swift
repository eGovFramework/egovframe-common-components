import Foundation

enum PrincipleCases {
    // One observation can connect otherwise unrelated groups (a copied file
    // that in turn cites an earlier publication). Keep first-seen order.
    static func groups(_ cases: [PrincipleCase]) -> [[PrincipleCase]] {
        var roots = Array(cases.indices)
        var origins: [String: Int] = [:]
        var revisions: [Substring: Int] = [:]
        func root(_ index: Int) -> Int {
            var current = index
            while roots[current] != current {
                roots[current] = roots[roots[current]]
                current = roots[current]
            }
            return current
        }
        func merge(_ index: Int, _ previous: Int?) {
            guard let previous else { return }
            let a = root(index), b = root(previous)
            roots[max(a, b)] = min(a, b)
        }
        for (index, item) in cases.enumerated() {
            let ref = item.reference
            let document = ref.documentID.uuidString.lowercased()
            merge(index, origins.updateValue(index, forKey: document))
            let lineage = item.lineage.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
            if !lineage.isEmpty && lineage != document {
                merge(index, origins.updateValue(index, forKey: lineage))
            }
            // The part after ':' describes extraction, not the original bytes.
            let sha = ref.revision.prefix { $0 != ":" }
            if sha.utf8.count == 64 && sha.allSatisfy(\.isHexDigit) {
                merge(index, revisions.updateValue(index, forKey: sha))
            }
        }
        var buckets: [Int: Int] = [:]
        var groups: [[PrincipleCase]] = []
        for index in cases.indices {
            let key = root(index)
            if let bucket = buckets[key] { groups[bucket].append(cases[index]) }
            else { buckets[key] = groups.count; groups.append([cases[index]]) }
        }
        return groups
    }

    static func remove(_ id: UUID, from study: inout PrincipleStudy) {
        study.cases.removeAll { $0.id == id }
        study.hypothesis.supporting.remove(id)
        study.hypothesis.opposing.remove(id)
    }

    static func select(_ item: KnowledgeEvidence, replacing id: UUID?, in study: inout PrincipleStudy) throws {
        let reference = ExpertReference(item)
        guard !study.cases.contains(where: { $0.id != id && $0.reference == reference }) else {
            throw KnowledgeIssue("이미 비교표에 있는 구절입니다.")
        }
        let fresh = PrincipleCase(item)
        if let id {
            guard let index = study.cases.firstIndex(where: { $0.id == id }) else {
                throw KnowledgeIssue("교체할 사례를 다시 선택하세요.")
            }
            remove(id, from: &study)
            study.cases.insert(fresh, at: index)
        } else { study.cases.append(fresh) }
    }

    enum Match: String, CaseIterable {
        case counter = "반례", failure = "실패", neutral = "변화 없음", success = "성공", any = "전체"

        func accepts(_ hit: KnowledgeHit) -> Bool {
            let terms: [String]
            switch self {
            case .counter: return PrincipleCases.matchesCounterexample(hit)
            case .failure: terms = ["실패", "악화", "감소", "저하", "중단", "기각", "반례", "부작용", "fail", "worse", "regression", "decline"]
            case .neutral: terms = ["변화 없", "변화가 없", "변화없", "차이 없", "차이가 없", "개선 없", "개선되지 않", "효과 없", "효과가 없", "무효", "동일", "no change", "unchanged", "no improvement", "no effect", "no difference", "neutral"]
            case .success: terms = ["성공", "개선", "향상", "증가", "통과", "success", "improv", "pass"]
            case .any: return true
            }
            return terms.contains(where: hit.text.localizedCaseInsensitiveContains)
        }
    }

    static func matchesCounterexample(_ hit: KnowledgeHit) -> Bool {
        Match.failure.accepts(hit) || Match.neutral.accepts(hit)
    }

    struct Citation: Identifiable {
        let reference: ExpertReference
        let label: String
        let policy: KnowledgePolicy
        var id: ExpertReference { reference }
        init(_ item: KnowledgeEvidence) {
            reference = ExpertReference(item)
            label = item.citation
            policy = item.policy
        }
    }

    @MainActor private static func permits(_ source: KnowledgeSource, in library: KnowledgeStore, filter: KnowledgeFilter) -> Bool {
        guard library.enabled, !source.metadataOnly, !source.paused, library.connected[source.id] != nil,
              library.catalog.records[source.id] != nil, filter.source == nil || filter.source == source.id else { return false }
        guard let scope = filter.modelScope else { return true }
        return source.policy != .blocked && (scope == .local || source.policy == .any)
    }

    @MainActor static func resolve(_ ref: ExpertReference, policy: KnowledgePolicy, in library: KnowledgeStore,
                                   filter: KnowledgeFilter? = nil) async throws -> KnowledgeEvidence {
        let issue = KnowledgeIssue("연결·권한과 원문 판본을 확인한 뒤 다시 선택하세요.")
        guard let source = library.sources.first(where: { $0.id == ref.sourceID }),
              source.policy == policy, library.connected[source.id] != nil else { throw issue }
        if let filter {
            guard permits(source, in: library, filter: filter),
                  filter.selection(in: library.catalog, for: source)?.contains(ref.documentID) != false else { throw issue }
            try library.authorize(source, filter: filter)
        }
        let item = try await ref.resolve(in: library)
        try Task.checkCancellation()
        guard item.policy == policy, library.connected[source.id] != nil, !item.hit.text.allSatisfy(\.isWhitespace) else { throw issue }
        if let filter {
            try library.authorize(source, filter: filter)
            guard permits(source, in: library, filter: filter),
                  filter.selection(in: library.catalog, for: source)?.contains(ref.documentID) != false else { throw issue }
            if filter.days > 0, let since = Calendar.current.date(byAdding: .day, value: -filter.days, to: Date()),
               item.hit.modified < since { throw issue }
            if !filter.format.isEmpty {
                let ext = KnowledgeIndexFile.format((item.hit.relative as NSString).pathExtension)
                let image = ["jpg", "jpeg", "png", "webp", "tif", "tiff", "heic", "bmp"].contains(ext)
                let format = source.usesLegacyIndex && image ? "ocr" : ext
                guard format == KnowledgeIndexFile.format(filter.format) else { throw issue }
            }
        }
        return item
    }

    struct Page {
        var citations: [Citation] = []
        var more = false
        var skipped = false
    }

    // Search the existing index without changing the integrated search or
    // requesting even a local embedding. A page is a window of topic hits,
    // not a guarantee that an outcome keyword was found in that window.
    @MainActor static func search(in library: KnowledgeStore, filter: KnowledgeFilter, match: Match,
                                  offset: Int, limit: Int = 20) async throws -> Page {
        guard !filter.query.allSatisfy(\.isWhitespace) else { throw KnowledgeIssue("비교할 주제어를 입력하세요.") }
        let since = filter.days == 0 ? nil : Calendar.current.date(byAdding: .day, value: -filter.days, to: Date())
        var page = Page()
        for source in library.sources where permits(source, in: library, filter: filter) {
            let selection = filter.selection(in: library.catalog, for: source)
            if selection?.isEmpty == true { continue }
            try library.authorize(source, filter: filter)
            let hits = try await KnowledgeIndex.search(source, query: filter.query, limit: limit + 1, offset: offset,
                since: since, format: filter.format, documentIDs: selection, stage: .lexical)
            try Task.checkCancellation()
            try library.authorize(source, filter: filter)
            guard permits(source, in: library, filter: filter), selection == filter.selection(in: library.catalog, for: source) else {
                throw KnowledgeIssue("검색 범위가 변경되었습니다. 다시 검색하세요.")
            }
            if hits.count > limit { page.more = true }
            for hit in hits.prefix(limit) where match.accepts(hit) {
                let item = KnowledgeEvidence(hit: hit, sourceName: source.name, policy: source.policy)
                do {
                    let current = try await resolve(ExpertReference(item), policy: item.policy, in: library, filter: filter)
                    page.citations.append(Citation(current))
                } catch {
                    try Task.checkCancellation()
                    page.skipped = true
                }
            }
        }
        return page
    }
}
