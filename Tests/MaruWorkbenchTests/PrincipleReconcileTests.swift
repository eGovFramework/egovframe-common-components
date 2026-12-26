import Foundation
import Testing
@testable import MaruWorkbench

@MainActor struct PrincipleReconcileTests {
    private typealias Reconcile = PrincipleReconcile
    private let now = Date(timeIntervalSince1970: 1_700_000_000)
    private let source = UUID()

    private func observation(document: UUID = UUID(), revision: String = "v1", outcome: PrincipleOutcome,
                             conditions: String = "같은 장비 · 4코어", action: String = "동시 작업 수 변경",
                             comparison: String = "4개", policy: KnowledgePolicy = .local, lineage: String? = nil,
                             offset: Int = 0, source: UUID? = nil) -> PrincipleCase {
        let hit = KnowledgeHit(sourceID: source ?? self.source, documentID: document, relative: "trial.md", revision: revision,
                               location: "2행", text: "비교 관측", offset: offset)
        var item = PrincipleCase(KnowledgeEvidence(hit: hit, sourceName: "관측", policy: policy))
        item.basis = .observation
        item.outcome = outcome
        item.conditions = conditions
        item.action = action
        item.comparison = comparison
        item.result = "처리량 \(outcome.rawValue) 건"
        item.confounders = "없음"
        if let lineage { item.lineage = lineage }
        return item
    }

    private func study(_ cases: [PrincipleCase]) -> PrincipleStudy {
        var study = PrincipleStudy(projectID: "test")
        study.cases = cases
        study.hypothesis.author = "작성자"
        study.hypothesis.reviewer = "검토자"
        return study
    }

    // MARK: 30쌍 정답표 — 기대값은 엔진이 아니라 구성 방식에서 직접 정했다.

    private struct Sample {
        let name: String
        let cases: [PrincipleCase]
        let groups: Int
        let rows: Int
        let mismatches: Set<PrincipleReconcile.Mismatch>
    }

    private func samples() -> [Sample] {
        var result: [Sample] = []
        // 1~10 독립 성공 대 반례. 앞 5건은 관측 조건도 다르다.
        for i in 0..<10 {
            let differs = i < 5
            let counter: PrincipleOutcome = i % 2 == 0 ? .failure : .neutral
            result.append(Sample(name: "독립 \(i + 1)",
                cases: [observation(revision: "a\(i)", outcome: .success),
                        observation(revision: "b\(i)", outcome: counter, conditions: differs ? "저전력 모드 · 2코어" : "같은 장비 · 4코어")],
                groups: 2, rows: 1, mismatches: differs ? [.outcome, .conditions] : [.outcome]))
        }
        // 11~15 행동이 다른 쌍
        for i in 0..<5 {
            result.append(Sample(name: "행동 차이 \(i + 1)",
                cases: [observation(revision: "c\(i)", outcome: .success),
                        observation(revision: "d\(i)", outcome: .failure, action: "캐시 끄기")],
                groups: 2, rows: 1, mismatches: [.outcome, .action]))
        }
        // 16~20 같은 방향의 독립 사례: 충돌이 아니다.
        for i in 0..<3 {
            result.append(Sample(name: "성공끼리 \(i + 1)",
                cases: [observation(revision: "e\(i)", outcome: .success), observation(revision: "f\(i)", outcome: .success)],
                groups: 2, rows: 0, mismatches: []))
        }
        for i in 0..<2 {
            result.append(Sample(name: "실패와 변화 없음 \(i + 1)",
                cases: [observation(revision: "g\(i)", outcome: .failure), observation(revision: "h\(i)", outcome: .neutral)],
                groups: 2, rows: 0, mismatches: []))
        }
        // 21~24 같은 계보: 접혀서 한 사례이며 충돌 쌍이 되지 않는다.
        let sha = String(repeating: "a", count: 64), other = String(repeating: "b", count: 64)
        result.append(Sample(name: "해시 복사본 1",
            cases: [observation(revision: sha, outcome: .success), observation(revision: sha + ":structured", outcome: .failure)],
            groups: 1, rows: 0, mismatches: []))
        result.append(Sample(name: "해시 복사본 2",
            cases: [observation(revision: other + ":text", outcome: .failure), observation(revision: other, outcome: .success)],
            groups: 1, rows: 0, mismatches: []))
        let original = observation(revision: "orig", outcome: .success)
        result.append(Sample(name: "재인용",
            cases: [original, observation(revision: "reprint", outcome: .failure, lineage: original.reference.documentID.uuidString)],
            groups: 1, rows: 0, mismatches: []))
        let page = UUID()
        result.append(Sample(name: "같은 문서 다른 구절",
            cases: [observation(document: page, revision: "x", outcome: .success), observation(document: page, revision: "y", outcome: .failure, offset: 1)],
            groups: 1, rows: 0, mismatches: []))
        // 25~27 한쪽 계보 안에서 인용 판본이 갈린 경우
        for i in 0..<3 {
            let doc = UUID()
            result.append(Sample(name: "판본 이탈 \(i + 1)",
                cases: [observation(document: doc, revision: "v1", outcome: .success),
                        observation(document: doc, revision: "v2", outcome: .success, offset: 1),
                        observation(revision: "z\(i)", outcome: .failure)],
                groups: 2, rows: 1, mismatches: [.outcome, .revision]))
        }
        // 28~30 같은 계보 안의 결과 충돌
        for i in 0..<3 {
            let doc = UUID()
            result.append(Sample(name: "계보 내 충돌 \(i + 1)",
                cases: [observation(document: doc, revision: "v1", outcome: .success),
                        observation(document: doc, revision: "v1", outcome: .failure, offset: 1),
                        observation(revision: "w\(i)", outcome: .failure)],
                groups: 2, rows: 1, mismatches: [.outcome, .lineage]))
        }
        return result
    }

    @Test func thirtyPairsMatchTheAnswerKeyAndNeverDoubleCountALineage() {
        let table = samples()
        #expect(table.count == 30)
        let later = Date().addingTimeInterval(86400)
        for sample in table {
            let subject = study(sample.cases)
            #expect(PrincipleCases.groups(sample.cases).count == sample.groups, "\(sample.name) 계보 수")
            // 같은 입력으로 기존 판정 엔진도 같은 독립 사례 수를 센다.
            let assessed = PrincipleEngine.assess(subject, report: nil, unavailable: [], at: later)
            #expect(assessed.independent == sample.groups, "\(sample.name) 독립 사례")
            let rows = Reconcile.rows(study: subject, hidden: [], log: PrincipleAdjustmentLog(), now: now)
            #expect(rows.count == sample.rows, "\(sample.name) 충돌 쌍")
            if let row = rows.first {
                #expect(Set(row.detail?.mismatches ?? []) == sample.mismatches, "\(sample.name) 불일치")
                #expect(row.status == .open && !row.redacted && row.effective == nil, "\(sample.name) 초기 상태")
            }
        }
    }

    // MARK: 작업 도구

    private func scratch() -> (PrincipleAdjustmentFile, URL) {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        return (PrincipleAdjustmentFile(directory: directory), directory)
    }

    private func pair() -> (PrincipleStudy, PrincipleCase, PrincipleCase) {
        let a = observation(document: UUID(), revision: "a", outcome: .success)
        let b = observation(document: UUID(), revision: "b", outcome: .failure, conditions: "저전력 모드 · 2코어")
        return (study([a, b]), a, b)
    }

    private func board(_ study: PrincipleStudy, _ file: PrincipleAdjustmentFile, hidden: Set<UUID> = [],
                       at date: Date? = nil) throws -> PrincipleReconcile.Row {
        try #require(Reconcile.rows(study: study, hidden: hidden, log: try file.read(), now: date ?? now).first)
    }

    private func decide(_ action: PrincipleReconcile.Action, on row: PrincipleReconcile.Row, study: PrincipleStudy,
                        file: PrincipleAdjustmentFile, author: String = "작성자", reason: String = "조건을 대조해 판단함",
                        deadline: Date? = nil, hidden: Set<UUID> = [], at date: Date? = nil,
                        contract: PrincipleContract? = nil) async throws {
        let moment = date ?? now
        let ticket = contract ?? Reconcile.contract(for: row, action: action, now: moment)
        try await Reconcile.apply(ticket, action: action, author: author, reason: reason, deadline: deadline,
                                  current: { study }, file: file, recheck: { hidden }, clock: { moment })
    }

    // MARK: 취소·조정은 이력만 늘리고 원래 판정으로 되돌린다

    @Test func amendmentAndCancellationAddHistoryAndRestoreTheOriginalVerdict() async throws {
        let (file, directory) = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (subject, _, _) = pair()
        try await decide(.decide(.hold), on: try board(subject, file), study: subject, file: file, deadline: now.addingTimeInterval(3600))
        let first = try file.read().decisions
        let held = try board(subject, file)
        #expect(first.count == 1)
        #expect(held.status == .held)
        try await decide(.amend(.adoptA), on: held, study: subject, file: file)
        let adopted = try board(subject, file)
        #expect(adopted.status == .adopted)
        try await decide(.withdraw, on: adopted, study: subject, file: file, reason: "")
        let restored = try board(subject, file)
        #expect(restored.status == .held && restored.effective?.choice == .hold && restored.effective?.id == first[0].id)
        let afterCancel = try file.read().decisions
        #expect(Array(afterCancel.prefix(1)) == first)
        #expect(afterCancel.count == 3)
        try await decide(.withdraw, on: restored, study: subject, file: file, reason: "")
        let open = try board(subject, file)
        let final = try file.read().decisions
        #expect(open.status == .open)
        #expect(final.count == 4)
    }

    @Test func expiredHoldNeedsReviewAndIsNeverAdoptedAutomatically() async throws {
        let (file, directory) = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (subject, _, _) = pair()
        let deadline = now.addingTimeInterval(3600)
        await #expect(throws: PrincipleApplyError.self) {
            try await decide(.decide(.hold), on: try board(subject, file), study: subject, file: file, deadline: now)
        }
        #expect(try file.read().decisions.isEmpty)
        try await decide(.decide(.hold), on: try board(subject, file), study: subject, file: file, deadline: deadline)
        let before = try file.read()
        for date in [deadline.addingTimeInterval(-1), deadline, deadline.addingTimeInterval(86400 * 400)] {
            let row = try board(subject, file, at: date)
            #expect(row.status == (date >= deadline ? .expired : .held))
            #expect(row.status != .adopted && row.effective?.choice == .hold)
        }
        #expect(try file.read() == before)
        await #expect(throws: PrincipleApplyError.self) {
            try await decide(.decide(.adoptA), on: try board(subject, file, at: deadline), study: subject, file: file, at: deadline)
        }
        #expect(try file.read() == before)
    }

    @Test func adoptionNeedsAuthorReasonAndNoHoldDeadline() async throws {
        let (file, directory) = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (subject, _, _) = pair()
        let row = try board(subject, file)
        for bad in [("  ", "근거"), ("작성자", "  ")] {
            await #expect(throws: PrincipleApplyError.self) {
                try await decide(.decide(.adoptB), on: row, study: subject, file: file, author: bad.0, reason: bad.1)
            }
        }
        // 채택에 보류 기한은 무시되어 기록되지 않는다.
        try await decide(.decide(.adoptB), on: row, study: subject, file: file, deadline: now.addingTimeInterval(60))
        let saved = try file.read().decisions
        let after = try board(subject, file)
        #expect(saved.count == 1 && saved.first?.deadline == nil)
        #expect(after.status == .adopted)
    }

    // MARK: 권한 회수

    @Test func revocationHidesEveryDerivedFieldButKeepsTheOwnMemo() async throws {
        let (file, directory) = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (subject, a, _) = pair()
        try await decide(.decide(.adoptA), on: try board(subject, file), study: subject, file: file, reason: "직접 쓴 판단 메모")
        let hidden = try board(subject, file, hidden: [a.id])
        #expect(hidden.redacted && hidden.detail == nil && hidden.status == .revoked)
        #expect(hidden.history.first?.reason == "직접 쓴 판단 메모")
        let dump = String(describing: hidden)
        for leaked in ["같은 장비", "저전력", "동시 작업", "trial.md", "비교 관측", "v1"] { #expect(!dump.contains(leaked)) }
        // 30쌍 모두에서 한 사례만 회수돼도 쌍 전체의 파생 내용이 사라진다.
        for sample in samples() where sample.rows > 0 {
            let rows = Reconcile.rows(study: study(sample.cases), hidden: [sample.cases[0].id], log: PrincipleAdjustmentLog(), now: now)
            #expect(rows.allSatisfy { $0.detail == nil && $0.redacted }, "\(sample.name) 회수")
        }
    }

    @Test func revokedOrUnconfirmedEvidenceBlocksWritesButNeverBlocksCancellation() async throws {
        let (file, directory) = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (subject, a, _) = pair()
        let row = try board(subject, file)
        await #expect(throws: PrincipleApplyError.self) {
            try await decide(.decide(.adoptA), on: row, study: subject, file: file, hidden: [a.id])
        }
        #expect(try file.read().decisions.isEmpty)
        // 재조회 자체가 실패해도 쓰지 않고 오류를 그대로 올린다.
        await #expect(throws: PrincipleApplyError.self) {
            try await Reconcile.apply(Reconcile.contract(for: row, action: .decide(.adoptA), now: now), action: .decide(.adoptA),
                                      author: "작성자", reason: "근거", deadline: nil, current: { subject }, file: file,
                                      recheck: { throw PrincipleApplyError.refused("저장소 연결 끊김") }, clock: { now })
        }
        #expect(try file.read().decisions.isEmpty)
        try await decide(.decide(.adoptA), on: row, study: subject, file: file)
        let adopted = try board(subject, file)
        // 취소는 재조회를 호출하지 않으며 회수된 뒤에도 가능하다.
        let ticket = Reconcile.contract(for: adopted, action: .withdraw, now: now)
        try await Reconcile.apply(ticket, action: .withdraw, author: "작성자", reason: "", deadline: nil, current: { subject },
                                  file: file, recheck: { throw PrincipleApplyError.refused("호출되면 안 됨") }, clock: { now })
        let open = try board(subject, file)
        let history = try file.read().decisions
        #expect(open.status == .open)
        #expect(history.count == 2)
    }

    // MARK: 정정 보호

    @Test func correctedOrReplacedEvidenceTurnsAdoptionIntoReviewNeededNotIntoACarriedVerdict() async throws {
        let (file, directory) = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let documentA = UUID()
        let a = observation(document: documentA, revision: "a", outcome: .success)
        let b = observation(revision: "b", outcome: .failure)
        let original = study([a, b])
        try await decide(.decide(.adoptA), on: try board(original, file), study: original, file: file)
        let stale = try board(original, file)
        #expect(stale.status == .adopted)
        // 같은 문서가 정정되어 판본이 바뀜(같은 검토 id·같은 문서 id)
        var corrected = original
        corrected.cases = [observation(document: documentA, revision: "a-corrected", outcome: .success), b]
        let moved = try board(corrected, file)
        #expect(moved.id == stale.id && moved.status == .stale && moved.effective?.choice == .adoptA)
        // 검토 때의 계약으로는 새 판본에 쓸 수 없다.
        let ticket = Reconcile.contract(for: stale, action: .amend(.adoptB), now: now)
        await #expect(throws: PrincipleApplyError.self) {
            try await decide(.amend(.adoptB), on: moved, study: corrected, file: file, contract: ticket)
        }
        let unchanged = try file.read().decisions
        #expect(unchanged.count == 1)
        // 조건 문구가 바뀌어도 마찬가지다.
        var edited = original
        edited.cases[1].conditions = "다른 조건"
        let reworded = try board(edited, file)
        #expect(reworded.status == .stale)
        // 쌍이 해소되면 판정은 연결 끊김으로만 남는다.
        var single = original
        single.cases = [a]
        let detached = try board(single, file)
        #expect(detached.detached && detached.status == .stale && detached.detail == nil)
    }

    // MARK: F01 계약

    @Test func contractRejectsExpiredChangedAndReplayedApprovals() async throws {
        let (file, directory) = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (subject, _, _) = pair()
        let row = try board(subject, file)
        let ticket = Reconcile.contract(for: row, action: .decide(.adoptA), now: now)
        do {
            try await decide(.decide(.adoptA), on: row, study: subject, file: file, at: now.addingTimeInterval(601), contract: ticket)
            Issue.record("만료된 승인이 적용됨")
        } catch { #expect((error as? PrincipleApplyError) == .expired) }
        // 다른 동작(채택 대상 변경)으로는 같은 승인을 쓸 수 없다.
        do {
            try await decide(.decide(.adoptB), on: row, study: subject, file: file, contract: ticket)
            Issue.record("다른 동작에 승인이 재사용됨")
        } catch { #expect((error as? PrincipleApplyError) == .changed("대상 또는 동작")) }
        #expect(try file.read().decisions.isEmpty)
        try await decide(.decide(.adoptA), on: row, study: subject, file: file, contract: ticket)
        // 같은 승인 재실행과, 낡은 화면에서의 두 번째 창 쓰기는 모두 막힌다.
        await #expect(throws: PrincipleApplyError.self) {
            try await decide(.decide(.adoptA), on: row, study: subject, file: file, contract: ticket)
        }
        await #expect(throws: PrincipleApplyError.self) {
            try await decide(.decide(.adoptB), on: row, study: subject, file: file)
        }
        #expect(try file.read().decisions.count == 1)
        var log = try file.read()
        let duplicate = PrincipleReconcileRecord(contract: ticket.id, projectID: "test", studyID: subject.id, version: 1, pair: row.id,
                                                 binding: row.binding, kind: .amendment, choice: .adoptB, author: "작성자",
                                                 reason: "근거", deadline: nil, target: log.decisions[0].id, at: now)
        #expect(throws: PrincipleApplyError.self) { try log.append(duplicate) }
    }

    @Test func onlyTheAuthorOrDesignatedReviewerMayAmendOrCancel() async throws {
        let (file, directory) = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        let (subject, _, _) = pair()
        try await decide(.decide(.adoptA), on: try board(subject, file), study: subject, file: file, author: "작성자")
        await #expect(throws: PrincipleApplyError.self) {
            try await decide(.withdraw, on: try board(subject, file), study: subject, file: file, author: "제3자")
        }
        await #expect(throws: PrincipleApplyError.self) {
            try await decide(.amend(.adoptB), on: try board(subject, file), study: subject, file: file, author: "")
        }
        #expect(try file.read().decisions.count == 1)
        try await decide(.withdraw, on: try board(subject, file), study: subject, file: file, author: " 검토자 ")
        let history = try file.read().decisions
        let open = try board(subject, file)
        #expect(history.count == 2)
        #expect(open.status == .open)
    }

    // MARK: 파일 보호

    @Test func corruptNewerOrLinkedFilesAreNeverOverwritten() async throws {
        let (file, directory) = scratch()
        defer { try? FileManager.default.removeItem(at: directory) }
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let url = directory.appendingPathComponent("adjustments.json")
        let (subject, _, _) = pair()
        for text in ["{not json", #"{"schema":2,"decisions":[]}"#] {
            try Data(text.utf8).write(to: url)
            #expect(throws: (any Error).self) { try file.read() }
            #expect(throws: (any Error).self) { try file.update { _ in } }
            await #expect(throws: (any Error).self) {
                try await decide(.decide(.adoptA), on: Reconcile.Row.sample(for: subject), study: subject, file: file)
            }
            #expect(try Data(contentsOf: url) == Data(text.utf8))
        }
        try FileManager.default.removeItem(at: url)
        let target = directory.appendingPathComponent("elsewhere.json")
        try Data(#"{"schema":1}"#.utf8).write(to: target)
        try FileManager.default.createSymbolicLink(at: url, withDestinationURL: target)
        #expect(throws: (any Error).self) { try file.read() }
    }
}

private extension PrincipleReconcile.Row {
    // 파일을 읽지 못하는 시험에서 쓸 자리표시 행. 대상 쌍을 계산하는 부분은 실제 엔진을 쓴다.
    static func sample(for study: PrincipleStudy) -> PrincipleReconcile.Row {
        PrincipleReconcile.rows(study: study, hidden: [], log: PrincipleAdjustmentLog(), now: Date())[0]
    }
}
