import Foundation

/// 조정 판정 한 건. 추가만 하며 지우거나 고치지 않는다.
/// 조정(amendment)은 앞선 판정을 대체하고, 취소(withdrawal)는 앞선 판정을 되살린다.
struct PrincipleReconcileRecord: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, Sendable { case decision = "판정", amendment = "조정", withdrawal = "취소" }
    enum Choice: String, Codable, CaseIterable, Sendable { case adoptA = "A 채택", adoptB = "B 채택", hold = "보류" }

    var id = UUID()
    let contract: UUID
    let projectID: String
    let studyID: UUID
    let version: Int
    let pair: String
    /// 판정 당시의 두 계보 상태(판본·정책·결과·조건). 이후 달라지면 재검토로 돌린다.
    let binding: String
    let kind: Kind
    let choice: Choice?
    let author: String
    let reason: String
    let deadline: Date?
    let target: UUID?
    let at: Date
}

extension PrincipleAdjustmentLog {
    mutating func append(_ record: PrincipleReconcileRecord) throws {
        typealias Failure = PrincipleApplyError
        guard !decisions.contains(where: { $0.id == record.id || $0.contract == record.contract }) else {
            throw Failure.refused("이미 처리한 승인입니다. 같은 요청은 다시 실행하지 않습니다.")
        }
        guard !PrincipleDigest.blank(record.author) else { throw Failure.refused("작성자를 입력하세요.") }
        let current = PrincipleReconcile.effective(decisions.filter {
            $0.projectID == record.projectID && $0.studyID == record.studyID && $0.pair == record.pair
        })
        func validate() throws {
            guard let choice = record.choice, !PrincipleDigest.blank(record.reason) else {
                throw Failure.refused("판단과 근거를 입력하세요.")
            }
            if choice == .hold {
                guard let deadline = record.deadline, deadline > record.at else {
                    throw Failure.refused("보류에는 지금보다 늦은 기한이 필요합니다.")
                }
            } else {
                guard record.deadline == nil else { throw Failure.refused("채택에는 보류 기한을 붙이지 않습니다.") }
            }
        }
        switch record.kind {
        case .decision:
            guard record.target == nil, current == nil else {
                throw Failure.refused("이미 판정이 있습니다. 조정 또는 취소로 추가하세요.")
            }
            try validate()
        case .amendment:
            guard let current, record.target == current.id else {
                throw Failure.refused("현재 판정이 바뀌었습니다. 다시 확인하세요.")
            }
            try validate()
        case .withdrawal:
            guard let current, record.target == current.id, record.choice == nil, record.deadline == nil else {
                throw Failure.refused("취소할 판정이 바뀌었습니다. 다시 확인하세요.")
            }
        }
        decisions.append(record)
    }
}

enum PrincipleReconcile {
    typealias Record = PrincipleReconcileRecord

    enum Mismatch: String, Equatable, Hashable, CaseIterable {
        case outcome = "결과", conditions = "관측 조건", action = "행동", comparison = "비교 대상"
        case revision = "인용 판본", lineage = "같은 계보 안의 결과"
    }

    enum Status: String, Equatable {
        case open = "판정 없음"
        case adopted = "채택"
        case held = "보류"
        case expired = "보류 기한 만료 · 재검토 필요"
        case stale = "근거·조건이 바뀜 · 재검토 필요"
        case revoked = "접근 회수됨"
    }

    /// 같은 계보로 접힌 한쪽. 접힌 사례는 한 건으로만 센다.
    struct Side: Equatable {
        let anchor: String
        let members: [UUID]
        let representative: UUID
        let outcome: PrincipleOutcome
        let conditions: String
        let action: String
        let comparison: String
        let revisions: [String]
        let mixed: Bool
        let signature: String
        let policies: [String]
    }

    struct Detail: Equatable {
        let a: Side
        let b: Side
        let mismatches: [Mismatch]
    }

    struct Row: Identifiable, Equatable {
        let id: String
        /// 접근 회수·연결 끊김이면 nil. 제목·조건·판본 같은 파생 내용은 담지 않는다.
        let detail: Detail?
        let members: [UUID]
        let redacted: Bool
        let detached: Bool
        let binding: String
        let scope: String
        let status: Status
        let effective: Record?
        let history: [Record]
    }

    enum Action: Equatable {
        case decide(Record.Choice), amend(Record.Choice), withdraw
        var choice: Record.Choice? {
            switch self {
            case .decide(let value), .amend(let value): return value
            case .withdraw: return nil
            }
        }
    }

    // MARK: 판정 접기

    static func effective(_ records: [Record]) -> Record? {
        let withdrawn = Set(records.compactMap { $0.kind == .withdrawal ? $0.target : nil })
        return records.last { $0.kind != .withdrawal && !withdrawn.contains($0.id) }
    }

    static func mayChange(_ author: String, record: Record, study: PrincipleStudy) -> Bool {
        let name = PrincipleDigest.identity(author)
        guard !name.isEmpty else { return false }
        return name == PrincipleDigest.identity(record.author) || name == PrincipleDigest.identity(study.hypothesis.reviewer)
    }

    // MARK: 충돌 쌍

    private static func side(_ group: [PrincipleCase]) -> Side {
        let rep = group[0]
        var revisions: [String] = []
        for item in group {
            let base = PrincipleDigest.baseRevision(item.reference.revision)
            if !revisions.contains(base) { revisions.append(base) }
        }
        let anchors = group.map {
            $0.reference.sourceID.uuidString.lowercased() + "/" + $0.reference.documentID.uuidString.lowercased()
        }
        let members = group.map { item in
            PrincipleDigest.of([item.reference.documentID.uuidString, item.reference.revision, item.policy.rawValue,
                                item.outcome.rawValue, PrincipleDigest.key(item.conditions),
                                PrincipleDigest.key(item.action), PrincipleDigest.key(item.comparison)])
        }.sorted()
        let policies = Set(group.map { $0.reference.sourceID.uuidString.lowercased() + ":" + $0.policy.rawValue }).sorted()
        return Side(anchor: anchors.min() ?? "", members: group.map(\.id), representative: rep.id, outcome: rep.outcome,
                    conditions: rep.conditions, action: rep.action, comparison: rep.comparison, revisions: revisions.sorted(),
                    mixed: group.contains { $0.outcome != rep.outcome }, signature: PrincipleDigest.of(members), policies: policies)
    }

    /// `hidden`은 권한 회수·원문 미확인으로 보여 줄 수 없는 사례 ID다. 그 사례가 낀 쌍은 파생 내용을 모두 숨긴다.
    static func rows(study: PrincipleStudy, hidden: Set<UUID>, log: PrincipleAdjustmentLog, now: Date) -> [Row] {
        let observations = study.selected.filter {
            ($0.basis == .observation || $0.basis == .measurement) && $0.outcome != .unknown
        }
        let sides = PrincipleCases.groups(observations).map(side)
        let history = log.decisions.filter { $0.projectID == study.projectID && $0.studyID == study.id }
        var rows: [Row] = []
        for i in sides.indices {
            for j in sides.indices where j > i {
                let (x, y) = sides[i].anchor <= sides[j].anchor ? (sides[i], sides[j]) : (sides[j], sides[i])
                // 한쪽만 성공일 때만 충돌이다. 실패와 변화 없음끼리, 성공끼리는 충돌이 아니다.
                guard (x.outcome == .success) != (y.outcome == .success) else { continue }
                var mismatches: [Mismatch] = [.outcome]
                if PrincipleDigest.key(x.conditions) != PrincipleDigest.key(y.conditions) { mismatches.append(.conditions) }
                if PrincipleDigest.key(x.action) != PrincipleDigest.key(y.action) { mismatches.append(.action) }
                if PrincipleDigest.key(x.comparison) != PrincipleDigest.key(y.comparison) { mismatches.append(.comparison) }
                if x.revisions.count > 1 || y.revisions.count > 1 { mismatches.append(.revision) }
                if x.mixed || y.mixed { mismatches.append(.lineage) }
                let id = PrincipleDigest.of(["pair", x.anchor, y.anchor])
                let members = x.members + y.members
                let redacted = !hidden.isDisjoint(with: members)
                let binding = PrincipleDigest.of(["binding", x.signature, y.signature])
                let own = history.filter { $0.pair == id }
                let current = effective(own)
                rows.append(Row(id: id, detail: redacted ? nil : Detail(a: x, b: y, mismatches: mismatches), members: members,
                                redacted: redacted, detached: false, binding: binding,
                                scope: PrincipleDigest.of(["scope", study.projectID, study.id.uuidString] + x.policies + y.policies),
                                status: status(current, binding: binding, redacted: redacted, now: now),
                                effective: current, history: own))
            }
        }
        // 근거 구성이 바뀌어 더 이상 같은 쌍이 아닌 판정은 새 쌍에 옮기지 않는다. 기록만 남겨 재검토를 요구한다.
        let known = Set(rows.map(\.id))
        let orphaned = Dictionary(grouping: history.filter { !known.contains($0.pair) }, by: \.pair)
        for pair in orphaned.keys.sorted() {
            guard let own = orphaned[pair], let current = effective(own) else { continue }
            rows.append(Row(id: pair, detail: nil, members: [], redacted: false, detached: true, binding: "", scope: "",
                            status: .stale, effective: current, history: own))
        }
        return rows
    }

    static func status(_ current: Record?, binding: String, redacted: Bool, now: Date) -> Status {
        if redacted { return .revoked }
        guard let current, let choice = current.choice else { return .open }
        if current.binding != binding { return .stale }
        switch choice {
        case .hold:
            // 만료는 재검토 사유일 뿐 채택으로 바뀌지 않는다.
            if let deadline = current.deadline, deadline <= now { return .expired }
            return .held
        case .adoptA, .adoptB: return .adopted
        }
    }

    // MARK: 계약

    static func contract(for row: Row, action: Action, id: UUID = UUID(), now: Date, lifetime: TimeInterval = 600,
                         expires: Date? = nil) -> PrincipleContract {
        let name: String
        let revision: String
        let diff: String
        switch action {
        case .decide(let choice), .amend(let choice):
            name = (action == .decide(choice) ? "decide." : "amend.") + choice.rawValue
            revision = row.binding
            diff = PrincipleDigest.of([name, row.status.rawValue, row.effective?.id.uuidString ?? "-",
                                       row.effective?.choice?.rawValue ?? "-"])
        case .withdraw:
            name = "withdraw"
            // 취소는 근거 접근과 무관하게 막지 않는다. 판본 대신 취소할 판정 자체를 묶는다.
            revision = row.effective?.id.uuidString ?? "-"
            diff = PrincipleDigest.of([name, row.effective?.id.uuidString ?? "-"])
        }
        return PrincipleContract(id: id, action: name, target: row.id, revision: revision, diff: diff, scope: row.scope,
                                 expires: expires ?? now.addingTimeInterval(lifetime))
    }

    static func describe(_ action: Action, row: Row) -> String {
        switch action {
        case .decide(let choice), .amend(let choice): return "‘\(row.status.rawValue)’ → ‘\(choice.rawValue)’"
        case .withdraw: return "‘\(row.effective?.choice?.rawValue ?? "-")’ 판정 취소 → 이전 판정 복원"
        }
    }

    // MARK: 적용

    /// 적용 직전에 모든 것을 다시 조회한다. 권한 재조회 실패·불일치·만료·중복 승인은 쓰지 않고 던진다.
    /// 쓰기 결과를 확정하지 못하면 `.unknown`을 던지며 같은 계약을 다시 실행하지 않는다.
    @MainActor static func apply(_ contract: PrincipleContract, action: Action, author: String, reason: String,
                                 deadline: Date?, current: () -> PrincipleStudy, file: PrincipleAdjustmentFile,
                                 recheck: () async throws -> Set<UUID>, clock: () -> Date = Date.init) async throws {
        guard clock() < contract.expires else { throw PrincipleApplyError.expired }
        var hidden = Set<UUID>()
        // 취소는 권한 회수·정정 중에도 막지 않는다(차단이 아니라 되돌리기이므로).
        if action != .withdraw { hidden = try await recheck() }
        try Task.checkCancellation()
        let study = current()
        let now = clock()
        try file.update { log in
            let board = Self.rows(study: study, hidden: hidden, log: log, now: now)
            guard let row = board.first(where: { $0.id == contract.target }) else { throw PrincipleApplyError.changed("대상 쌍") }
            if action != .withdraw {
                guard !row.redacted else { throw PrincipleApplyError.refused("접근이 회수된 근거가 있어 기록하지 않았습니다.") }
                guard !row.detached else { throw PrincipleApplyError.changed("근거 구성") }
            }
            let fresh = Self.contract(for: row, action: action, id: contract.id, now: now, expires: contract.expires)
            try contract.verify(against: fresh, at: now)
            var target: UUID?
            switch action {
            case .decide: break
            case .amend, .withdraw:
                guard let existing = row.effective else { throw PrincipleApplyError.changed("현재 판정") }
                guard Self.mayChange(author, record: existing, study: study) else {
                    throw PrincipleApplyError.refused("처음 쓴 작성자 또는 지정 검토자만 조정·취소할 수 있습니다.")
                }
                target = existing.id
            }
            let kind: Record.Kind = action == .withdraw ? .withdrawal : (target == nil ? .decision : .amendment)
            try log.append(Record(contract: contract.id, projectID: study.projectID, studyID: study.id, version: study.version,
                                  pair: row.id, binding: row.binding, kind: kind, choice: action.choice,
                                  author: author.trimmingCharacters(in: .whitespacesAndNewlines),
                                  reason: reason.trimmingCharacters(in: .whitespacesAndNewlines),
                                  deadline: action.choice == .hold ? deadline : nil, target: target, at: now))
        }
    }
}
