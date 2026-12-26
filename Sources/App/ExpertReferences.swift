import Foundation

extension ExpertReference {
    init(_ item: KnowledgeEvidence) {
        let hit = item.hit
        self.init(sourceID: hit.sourceID, documentID: hit.documentID, revision: hit.revision,
                  offset: hit.offset, location: hit.location)
    }

    private func passage(in source: KnowledgeSource) async throws -> KnowledgeHit {
        try Task.checkCancellation()
        guard let hit = try KnowledgeIndexDatabase(source, writing: false)?.passage(
            sourceID: sourceID, documentID: documentID, revision: revision, offset: offset, location: location
        ), !hit.text.isEmpty else {
            throw KnowledgeIssue("기록된 판본과 위치를 찾을 수 없습니다. 색인을 갱신하고 근거를 다시 선택하세요.")
        }
        // Resolve the volume and verify the current file identity and bytes,
        // even if the store hasn't populated its connection cache since launch.
        _ = try await KnowledgeIndex.validate(hit, source: source)
        return hit
    }

    @MainActor func resolve(in library: KnowledgeStore) async throws -> KnowledgeEvidence {
        guard let source = try library.evidenceSources().first(where: { $0.id == sourceID }) else {
            throw KnowledgeIssue("본문을 읽을 수 있는 저장소인지 확인하고 설정을 다시 불러오세요.")
        }
        let hit = try await passage(in: source)
        guard try library.evidenceSources().contains(source) else {
            throw KnowledgeIssue("저장소 설정이 변경되었습니다. 근거를 다시 확인하세요.")
        }
        let item = KnowledgeEvidence(hit: hit, sourceName: source.name, policy: source.policy)
        let review = RetrievalReview(item)
        guard !review.withdrawn && !review.corrected else { throw KnowledgeIssue("철회·정정된 근거입니다. 현재 판본으로 재검사하세요.") }
        return item
    }

    @MainActor static func revalidated(_ facts: [ExpertFact], in library: KnowledgeStore) async -> [ExpertFact] {
        guard facts.contains(where: { $0.reference != nil }) else { return facts }
        let sources = (try? library.evidenceSources()) ?? []
        var checked = facts
        let now = Date()
        var verified: [ExpertTarget: [ExpertReference: [ExpertFact]]] = [:]
        for (index, fact) in facts.enumerated() {
            guard let reference = fact.reference else { continue }
            if verified[fact.target]?[reference] == nil {
                guard let source = sources.first(where: { $0.id == reference.sourceID }),
                      library.enabled, library.sources.contains(source),
                      let hit = try? await reference.passage(in: source) else {
                    checked[index] = fact.unavailable
                    continue
                }
                let item = KnowledgeEvidence(hit: hit, sourceName: source.name, policy: source.policy)
                let review = RetrievalReview(item)
                guard !review.withdrawn && !review.corrected else {
                    checked[index] = fact.unavailable
                    continue
                }
                verified[fact.target, default: [:]][reference] = ExpertReceipt.facts(item, target: fact.target, at: now)
            }
            if fact.target.domain.trial || fact.target.domain.fieldReview || ["tests", "recovery"].contains(fact.ruleID) {
                guard let receipts = verified[fact.target]?[reference], receipts.contains(fact),
                      !receipts.contains(where: { $0.ruleID == fact.ruleID && $0.date == fact.date && $0.state != fact.state }) else {
                    checked[index] = fact.unavailable
                    continue
                }
            }
        }
        // A previous source may have been paused while checking another one.
        let current = (try? library.evidenceSources()) ?? []
        if current != sources {
            for (index, fact) in facts.enumerated() {
                guard let reference = fact.reference else { continue }
                if !sources.contains(where: { $0.id == reference.sourceID && current.contains($0) }) {
                    checked[index] = fact.unavailable
                }
            }
        }
        return checked
    }
}

private extension ExpertFact {
    var unavailable: Self {
        Self(target: target, ruleID: ruleID, state: .unknown, observed: "원문 또는 판본 확인 불가 · 저장소와 색인을 확인하고 재검사하세요.",
             date: date, reference: reference)
    }
}
