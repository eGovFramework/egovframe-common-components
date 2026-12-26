import Foundation
import Testing
@testable import MaruWorkbench

@MainActor struct PrincipleSuggestionTests {
    private typealias Suggestions = PrincipleSuggestions
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let source = UUID()

    private final class Box<Value> {
        var value: Value
        init(_ value: Value) { self.value = value }
    }

    private func observation(document: UUID = UUID(), revision: String, outcome: PrincipleOutcome,
                             conditions: String = "같은 장비", action: String = "동시 작업 수 변경",
                             policy: KnowledgePolicy = .local, source: UUID? = nil, lineage: String? = nil) -> PrincipleCase {
        let hit = KnowledgeHit(sourceID: source ?? self.source, documentID: document, relative: "trial.md", revision: revision,
                               location: "7행", text: "비교 관측", offset: 0)
        var item = PrincipleCase(KnowledgeEvidence(hit: hit, sourceName: "관측", policy: policy))
        item.basis = .observation
        item.outcome = outcome
        item.conditions = conditions
        item.action = action
        item.comparison = "4개"
        item.result = "처리량 5 건"
        item.confounders = "없음"
        if let lineage { item.lineage = lineage }
        return item
    }

    private func study(_ cases: [PrincipleCase]) -> PrincipleStudy {
        var study = PrincipleStudy(projectID: "test")
        study.cases = cases
        return study
    }

    private func scratch() -> (PrincipleAdjustmentFile, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return (PrincipleAdjustmentFile(directory: directory), directory)
    }

    private func items(_ study: PrincipleStudy, hidden: Set<UUID> = [], tags: [UUID: String] = [:],
                       log: PrincipleAdjustmentLog = PrincipleAdjustmentLog()) -> [PrincipleSuggestions.Item] {
        Suggestions.items(study: study, hidden: hidden, labels: [:], tags: tags, log: log)
    }

    private func apply(_ item: PrincipleSuggestions.Item, study: PrincipleStudy, tags: [UUID: String] = [:],
                       file: PrincipleAdjustmentFile, hidden: Set<UUID> = [], contract: PrincipleContract? = nil,
                       commit: @escaping (PrincipleSuggestions.Item) async throws -> Void = { _ in }) async throws {
        let ticket = contract ?? Suggestions.contract(for: item, now: now)
        try await Suggestions.apply(ticket, item: item.id, current: { study }, labels: { [:] }, tags: { tags }, file: file,
                                    recheck: { hidden }, commit: commit, clock: { now })
    }

    // MARK: 제안 내용

    @Test func tagsCarryReasonAndLocationAndSkipExistingOrRevokedEvidence() {
        let success = observation(revision: "a", outcome: .success)
        let failure = observation(revision: "b", outcome: .failure)
        let subject = study([success, failure])
        let all = items(subject)
        let tags = Dictionary(uniqueKeysWithValues: all.filter { $0.kind == .tag }.map { ($0.subject, $0.value) })
        #expect(tags[success.id] == "성공 관측" && tags[failure.id] == "반례")
        #expect(all.filter { $0.kind == .tag }.allSatisfy { !$0.reason.isEmpty && $0.location.contains("7행") })
        let known = items(subject, tags: [failure.id: "반례, 메모"])
        #expect(!known.contains { $0.kind == .tag && $0.subject == failure.id })
        let revoked = items(subject, hidden: [failure.id])
        #expect(!revoked.contains { $0.subject == failure.id || $0.other == failure.id })
        let appended = all.first { $0.subject == success.id && $0.kind == .tag }
        #expect(appended?.before == "" && appended?.after == "성공 관측")
        let combined = items(subject, tags: [success.id: "중요"]).first { $0.subject == success.id && $0.kind == .tag }
        #expect(combined?.after == "중요, 성공 관측")
    }

    @Test func documentsOfAnotherAccessScopeAreNeverMergedOrLinked() async throws {
        let sha = String(repeating: "c", count: 64)
        let local = observation(revision: sha, outcome: .success)
        let remote = observation(revision: sha, outcome: .success, policy: .any)
        let otherSource = observation(revision: sha, outcome: .success, source: UUID())
        for other in [remote, otherSource] {
            let subject = study([local, other])
            let duplicates = items(subject).filter { $0.kind == .duplicate }
            #expect(duplicates.count == 1 && duplicates.allSatisfy { $0.blocked == Suggestions.crossScope })
            let (file, directory) = scratch()
            defer { try? FileManager.default.removeItem(at: directory) }
            var committed = false
            await #expect(throws: PrincipleApplyError.self) {
                try await apply(duplicates[0], study: subject, file: file) { _ in committed = true }
            }
            let log = try file.read()
            #expect(!committed && log.suggestions.isEmpty)
        }
        // 결과가 갈리는 관련 사례도 접근 범위가 다르면 막는다.
        let good = observation(revision: "g", outcome: .success, conditions: "A 조건")
        let bad = observation(revision: "h", outcome: .failure, conditions: "B 조건", policy: .any)
        let relations = items(study([good, bad])).filter { $0.kind == .relation }
        #expect(relations.count == 1 && relations[0].blocked == Suggestions.crossScope)
    }

    // MARK: 적용과 철회

    @Test func appliedTagCanBeWithdrawnToTheExactPreviousValueOnlyIfNobodyChangedItSince() async throws {
        let (file, directory) = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let failure = observation(revision: "b", outcome: .failure)
        let subject = study([failure])
        let item = try #require(items(subject, tags: [failure.id: "원래 태그"]).first { $0.kind == .tag })
        let tags = Box("원래 태그")
        try await apply(item, study: subject, tags: [failure.id: "원래 태그"], file: file) { chosen in tags.value = chosen.after }
        #expect(tags.value == "원래 태그, 반례")
        let applied = try #require(try file.read().activeSuggestions("test", subject.id).first)
        // 같은 제안을 다시 반영할 수 없다.
        await #expect(throws: PrincipleApplyError.self) {
            try await apply(item, study: subject, tags: [failure.id: tags.value], file: file)
        }
        // 이후 사용자가 직접 바꿨다면 덮어쓰지 않는다.
        let user = Box("원래 태그, 반례, 사용자 추가")
        await #expect(throws: PrincipleApplyError.self) {
            try await Suggestions.withdraw(applied, contract: Suggestions.contract(withdrawing: applied, state: user.value, now: now),
                                           state: { user.value }, file: file, restore: { _ in user.value = "덮어씀" }, clock: { now })
        }
        #expect(user.value == "원래 태그, 반례, 사용자 추가")
        // 직접 바꾸지 않았다면 정확히 이전 값으로 돌아간다.
        let state = Box(tags.value)
        try await Suggestions.withdraw(applied, contract: Suggestions.contract(withdrawing: applied, state: state.value, now: now),
                                       state: { state.value }, file: file, restore: { target in state.value = target.before }, clock: { now })
        let log = try file.read()
        #expect(state.value == "원래 태그")
        #expect(log.activeSuggestions("test", subject.id).isEmpty)
        #expect(log.suggestions.count == 2 && log.suggestions[0] == applied)
        // 철회한 기록은 다시 철회할 수 없다.
        await #expect(throws: PrincipleApplyError.self) {
            try await Suggestions.withdraw(applied, contract: Suggestions.contract(withdrawing: applied, state: state.value, now: now),
                                           state: { state.value }, file: file, restore: { _ in }, clock: { now })
        }
    }

    @Test func changedValuesExpiredApprovalAndRevocationStopTheApplication() async throws {
        let (file, directory) = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let failure = observation(revision: "b", outcome: .failure)
        let subject = study([failure])
        let item = try #require(items(subject).first { $0.kind == .tag })
        var committed = 0
        // 검토 뒤 분류가 바뀜 → 차이가 달라져 쓰지 않는다.
        await #expect(throws: PrincipleApplyError.self) {
            try await apply(item, study: subject, tags: [failure.id: "그 사이 추가된 태그"], file: file) { _ in committed += 1 }
        }
        // 승인 기한 초과
        let late = Suggestions.contract(for: item, now: now.addingTimeInterval(-601))
        await #expect(throws: PrincipleApplyError.self) { try await apply(item, study: subject, file: file, contract: late) { _ in committed += 1 } }
        // 근거 접근 회수: 대상이 숨겨지면 제안 자체가 사라져 적용할 수 없다.
        await #expect(throws: PrincipleApplyError.self) {
            try await apply(item, study: subject, file: file, hidden: [failure.id]) { _ in committed += 1 }
        }
        // 재조회가 실패해도 쓰지 않는다.
        await #expect(throws: PrincipleApplyError.self) {
            try await Suggestions.apply(Suggestions.contract(for: item, now: now), item: item.id, current: { subject }, labels: { [:] },
                                        tags: { [:] }, file: file, recheck: { throw PrincipleApplyError.refused("연결 끊김") },
                                        commit: { _ in committed += 1 }, clock: { now })
        }
        let log = try file.read()
        #expect(committed == 0 && log.suggestions.isEmpty)
    }

    @Test func failedCommitIsCompensatedAndHistoryKeepsBothRecords() async throws {
        let (file, directory) = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let subject = study([observation(revision: "b", outcome: .failure)])
        let item = try #require(items(subject).first { $0.kind == .tag })
        await #expect(throws: PrincipleApplyError.self) {
            try await apply(item, study: subject, file: file) { _ in throw PrincipleApplyError.refused("저장소 연결 끊김") }
        }
        let log = try file.read()
        #expect(log.activeSuggestions("test", subject.id).isEmpty)
        #expect(log.suggestions.map(\.phase) == [.applied, .withdrawn])
        #expect(log.suggestions[1].target == log.suggestions[0].id)
        // 같은 승인을 다시 쓰지 못하지만 새 검토로는 다시 반영할 수 있다.
        try await apply(item, study: subject, file: file)
        let retried = try file.read()
        #expect(retried.activeSuggestions("test", subject.id).count == 1)
    }

    @Test func duplicateFoldChangesOnlyTheLineageNameAndWithdrawalRestoresTwoIndependentCases() async throws {
        let (file, directory) = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let first = observation(revision: "x1", outcome: .success)
        let second = observation(revision: "x2", outcome: .success)
        let holder = Box(study([first, second]))
        #expect(PrincipleCases.groups(holder.value.cases).count == 2)
        let item = try #require(items(holder.value).first { $0.kind == .duplicate })
        #expect(item.blocked == nil && item.reason.contains("같은 조건·행동·결과"))
        try await apply(item, study: holder.value, file: file) { chosen in
            if let index = holder.value.cases.firstIndex(where: { $0.id == chosen.subject }) { holder.value.cases[index].lineage = chosen.after }
        }
        #expect(PrincipleCases.groups(holder.value.cases).count == 1)
        #expect(!items(holder.value).contains { $0.kind == .duplicate })
        let applied = try #require(try file.read().activeSuggestions("test", holder.value.id).first)
        func lineage() -> String? { holder.value.cases.first { $0.id == applied.subject }?.lineage }
        try await Suggestions.withdraw(applied, contract: Suggestions.contract(withdrawing: applied, state: lineage(), now: now),
                                       state: { lineage() }, file: file, restore: { target in
            if let index = holder.value.cases.firstIndex(where: { $0.id == target.subject }) { holder.value.cases[index].lineage = target.before }
        }, clock: { now })
        #expect(PrincipleCases.groups(holder.value.cases).count == 2)
        #expect(holder.value.cases[1].lineage == second.reference.documentID.uuidString)
        #expect(holder.value.cases[1].reference == second.reference && holder.value.cases[1].result == second.result)
    }

    @Test func withdrawalIsNotBlockedByRevocationAndKeepsOnlyUserValues() async throws {
        let (file, directory) = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let good = observation(revision: "g", outcome: .success, conditions: "A 조건")
        let bad = observation(revision: "h", outcome: .failure, conditions: "B 조건")
        let subject = study([good, bad])
        let relation = try #require(items(subject).first { $0.kind == .relation })
        try await apply(relation, study: subject, file: file)
        let applied = try #require(try file.read().activeSuggestions("test", subject.id).first)
        // 관계는 상태 값이 없고 회수 뒤에도 철회할 수 있다. 숨김 대상에서는 제안이 다시 나오지 않는다.
        let current = try file.read()
        let afterRevocation = items(subject, hidden: [bad.id], log: current)
        #expect(!afterRevocation.contains { $0.kind == .relation })
        try await Suggestions.withdraw(applied, contract: Suggestions.contract(withdrawing: applied, state: applied.after, now: now),
                                       state: { applied.after }, file: file, restore: { _ in }, clock: { now })
        let log = try file.read()
        #expect(log.activeSuggestions("test", subject.id).isEmpty && log.suggestions.count == 2)
        let json = String(decoding: try JSONEncoder().encode(log), as: UTF8.self)
        #expect(!json.contains("비교 관측") && !json.contains("trial.md") && !json.contains("A 조건"))
    }
}
