import Foundation

/// 근거 태그·관련 사례·중복 계보 제안의 적용/철회 이력. 추가만 하며, 철회도 새 기록으로 남긴다.
struct PrincipleSuggestionRecord: Codable, Equatable, Identifiable, Sendable {
    enum Kind: String, Codable, CaseIterable, Sendable { case tag = "근거 태그", relation = "관련 사례", duplicate = "중복 계보" }
    enum Phase: String, Codable, Sendable { case applied = "반영", withdrawn = "철회" }

    var id = UUID()
    let contract: UUID
    let projectID: String
    let studyID: UUID
    let version: Int
    let suggestion: String
    let kind: Kind
    let phase: Phase
    let subject: UUID
    let other: UUID?
    let document: UUID
    /// 반영 전·후 값(태그 문자열 또는 계보 이름). 철회가 정확히 되돌리기 위한 값이며 원문 발췌는 담지 않는다.
    let before: String
    let after: String
    let target: UUID?
    let at: Date
}

extension PrincipleAdjustmentLog {
    func activeSuggestions(_ projectID: String, _ studyID: UUID) -> [PrincipleSuggestionRecord] {
        let withdrawn = Set(suggestions.compactMap { $0.phase == .withdrawn ? $0.target : nil })
        return suggestions.filter {
            $0.projectID == projectID && $0.studyID == studyID && $0.phase == .applied && !withdrawn.contains($0.id)
        }
    }

    mutating func append(_ record: PrincipleSuggestionRecord) throws {
        guard !suggestions.contains(where: { $0.id == record.id || $0.contract == record.contract }) else {
            throw PrincipleApplyError.refused("이미 처리한 승인입니다. 같은 요청은 다시 실행하지 않습니다.")
        }
        let active = activeSuggestions(record.projectID, record.studyID)
        switch record.phase {
        case .applied:
            guard record.target == nil, !active.contains(where: { $0.suggestion == record.suggestion }) else {
                throw PrincipleApplyError.refused("이미 반영된 제안입니다.")
            }
        case .withdrawn:
            guard let target = record.target, active.contains(where: { $0.id == target }) else {
                throw PrincipleApplyError.refused("철회할 반영 기록이 바뀌었습니다. 다시 확인하세요.")
            }
        }
        suggestions.append(record)
    }
}

enum PrincipleSuggestions {
    typealias Record = PrincipleSuggestionRecord

    struct Item: Identifiable, Equatable {
        let id: String
        let kind: Record.Kind
        let subject: UUID
        let other: UUID?
        let document: UUID
        let value: String
        /// 왜 제안하는지. 근거 위치와 함께 보여 준다.
        let reason: String
        let location: String
        let before: String
        let after: String
        /// 있으면 적용할 수 없다(예: 다른 접근 범위의 문서).
        let blocked: String?
        let revision: String
        let scope: String
    }

    static let crossScope = "서로 다른 저장소·접근 범위의 문서는 병합하거나 연결하지 않습니다."

    private static func tokens(_ tags: String) -> [String] {
        tags.split { $0 == "," || $0.isWhitespace }.map(String.init)
    }

    private static func described(_ item: PrincipleCase, _ labels: [UUID: String]) -> String {
        [labels[item.id] ?? "", item.reference.location].filter { !$0.isEmpty }.joined(separator: " · ")
    }

    private static func digestRevision(_ items: [PrincipleCase]) -> String {
        PrincipleDigest.of(items.flatMap { [$0.reference.documentID.uuidString, $0.reference.revision, $0.policy.rawValue, $0.lineage] })
    }

    private static func scope(_ study: PrincipleStudy, _ items: [PrincipleCase]) -> String {
        PrincipleDigest.of(["scope", study.projectID, study.id.uuidString] +
            Set(items.map { $0.reference.sourceID.uuidString.lowercased() + ":" + $0.policy.rawValue }).sorted())
    }

    /// `hidden`(회수·미확인) 사례는 제안의 주체도 상대도 될 수 없다. 이유·위치 문구는 보이는 사례에서만 만든다.
    static func items(study: PrincipleStudy, hidden: Set<UUID>, labels: [UUID: String], tags: [UUID: String],
                      log: PrincipleAdjustmentLog) -> [Item] {
        let visible = study.selected.filter { !hidden.contains($0.id) && $0.outcome != .unknown }
        let taken = Set(log.activeSuggestions(study.projectID, study.id).map(\.suggestion))
        var result: [Item] = []

        for item in visible {
            let value = item.outcome == .success ? "성공 관측" : "반례"
            let before = tags[item.id] ?? ""
            guard !tokens(before).contains(value) else { continue }
            result.append(Item(id: PrincipleDigest.of(["tag", item.id.uuidString, value]), kind: .tag, subject: item.id, other: nil,
                               document: item.reference.documentID, value: value,
                               reason: "사례 결과 구분이 ‘\(item.outcome.rawValue)’로 기록됨",
                               location: described(item, labels), before: before,
                               after: before.isEmpty ? value : before + ", " + value, blocked: nil,
                               revision: digestRevision([item]) + before, scope: scope(study, [item])))
        }

        for i in visible.indices {
            for j in visible.indices where j > i {
                let a = visible[i], b = visible[j]
                guard a.reference.documentID != b.reference.documentID else { continue }
                let crossed = a.reference.sourceID != b.reference.sourceID || a.policy != b.policy
                let pairKey = [a.id.uuidString, b.id.uuidString].sorted()

                var reasons: [String] = []
                let shaA = PrincipleDigest.baseRevision(a.reference.revision).lowercased()
                if shaA.utf8.count == 64, shaA.allSatisfy(\.isHexDigit), shaA == PrincipleDigest.baseRevision(b.reference.revision).lowercased() {
                    reasons.append("같은 원본 해시")
                }
                // 결과 구분이 다른 사례는 같은 문구여도 중복이 아니라 서로 모순되는 관측이다.
                let factsA = [a.conditions, a.action, a.result].map(PrincipleDigest.key)
                if a.outcome == b.outcome, !factsA.contains(where: \.isEmpty),
                   factsA == [b.conditions, b.action, b.result].map(PrincipleDigest.key) {
                    reasons.append("같은 조건·행동·결과를 기재")
                }
                if !reasons.isEmpty, PrincipleDigest.key(a.lineage) != PrincipleDigest.key(b.lineage) {
                    // 병합은 연구 사본의 계보 이름만 맞춘다. 원문과 문서 분류는 건드리지 않는다.
                    result.append(Item(id: PrincipleDigest.of(["duplicate"] + pairKey), kind: .duplicate, subject: b.id, other: a.id,
                                       document: b.reference.documentID, value: "같은 계보로 접기",
                                       reason: reasons.joined(separator: " · "),
                                       location: described(a, labels) + " ↔ " + described(b, labels),
                                       before: b.lineage, after: a.lineage, blocked: crossed ? crossScope : nil,
                                       revision: digestRevision([a, b]), scope: scope(study, [a, b])))
                }

                let (win, lose) = a.outcome == .success ? (a, b) : (b, a)
                if win.outcome == .success, lose.outcome != .success,
                   !PrincipleDigest.key(win.action).isEmpty, PrincipleDigest.key(win.action) == PrincipleDigest.key(lose.action),
                   !PrincipleDigest.key(win.conditions).isEmpty, !PrincipleDigest.key(lose.conditions).isEmpty,
                   PrincipleDigest.key(win.conditions) != PrincipleDigest.key(lose.conditions),
                   PrincipleDigest.key(a.lineage) != PrincipleDigest.key(b.lineage) {
                    result.append(Item(id: PrincipleDigest.of(["relation"] + pairKey), kind: .relation, subject: win.id, other: lose.id,
                                       document: win.reference.documentID, value: "조건 차이로 결과가 갈린 대조 사례",
                                       reason: "같은 행동인데 관측 조건이 달라 결과가 ‘\(win.outcome.rawValue)’와 ‘\(lose.outcome.rawValue)’로 갈림",
                                       location: described(win, labels) + " ↔ " + described(lose, labels),
                                       before: "", after: "연결", blocked: crossed ? crossScope : nil,
                                       revision: digestRevision([win, lose]), scope: scope(study, [win, lose])))
                }
            }
        }
        return result.filter { !taken.contains($0.id) }
    }

    // MARK: 계약

    static func contract(for item: Item, id: UUID = UUID(), now: Date, lifetime: TimeInterval = 600,
                         expires: Date? = nil) -> PrincipleContract {
        PrincipleContract(id: id, action: "suggest." + item.kind.rawValue, target: item.id, revision: item.revision,
                          diff: PrincipleDigest.of([item.before, item.after]), scope: item.scope,
                          expires: expires ?? now.addingTimeInterval(lifetime))
    }

    /// `state`는 철회 직전에 다시 읽은 현재 값(태그 문자열·계보 이름)이다.
    static func contract(withdrawing record: Record, state: String?, id: UUID = UUID(), now: Date,
                         lifetime: TimeInterval = 600, expires: Date? = nil) -> PrincipleContract {
        PrincipleContract(id: id, action: "withdraw." + record.kind.rawValue, target: record.id.uuidString,
                          revision: PrincipleDigest.of([state ?? "-"]),
                          diff: PrincipleDigest.of([record.after, record.before]),
                          scope: PrincipleDigest.of([record.projectID, record.studyID.uuidString]),
                          expires: expires ?? now.addingTimeInterval(lifetime))
    }

    // MARK: 적용·철회

    /// 반영 기록을 먼저 쓰고 상태를 바꾼다. 상태 변경이 실패하면 같은 잠금 규칙으로 철회 기록을 남긴다.
    /// 철회 기록마저 못 쓰면 `.unknown`으로 멈추고 다시 실행하지 않는다.
    @MainActor static func apply(_ contract: PrincipleContract, item id: String, current: () -> PrincipleStudy,
                                 labels: () -> [UUID: String], tags: () -> [UUID: String], file: PrincipleAdjustmentFile,
                                 recheck: () async throws -> Set<UUID>, commit: (Item) async throws -> Void,
                                 clock: () -> Date = Date.init) async throws {
        guard clock() < contract.expires else { throw PrincipleApplyError.expired }
        let hidden = try await recheck()
        try Task.checkCancellation()
        let study = current()
        let now = clock()
        var applied: Record?
        var chosen: Item?
        try file.update { log in
            let all = Self.items(study: study, hidden: hidden, labels: labels(), tags: tags(), log: log)
            guard let item = all.first(where: { $0.id == id }) else { throw PrincipleApplyError.changed("제안") }
            if let blocked = item.blocked { throw PrincipleApplyError.refused(blocked) }
            try contract.verify(against: Self.contract(for: item, id: contract.id, now: now, expires: contract.expires), at: now)
            let record = Record(contract: contract.id, projectID: study.projectID, studyID: study.id, version: study.version,
                                suggestion: item.id, kind: item.kind, phase: .applied, subject: item.subject, other: item.other,
                                document: item.document, before: item.before, after: item.after, target: nil, at: now)
            try log.append(record)
            applied = record
            chosen = item
        }
        guard let applied, let chosen else { throw PrincipleApplyError.unknown }
        do { try await commit(chosen) }
        catch {
            let undo = Record(contract: UUID(), projectID: applied.projectID, studyID: applied.studyID, version: applied.version,
                              suggestion: applied.suggestion, kind: applied.kind, phase: .withdrawn, subject: applied.subject,
                              other: applied.other, document: applied.document, before: applied.after, after: applied.before,
                              target: applied.id, at: clock())
            guard (try? file.update { try $0.append(undo) }) != nil else { throw PrincipleApplyError.unknown }
            throw PrincipleApplyError.refused("분류를 반영하지 못해 기록을 철회했습니다. 원문과 기존 분류는 그대로입니다.")
        }
    }

    /// 철회는 권한 회수와 무관하게 막지 않는다. 다만 이후 사용자가 직접 바꾼 값을 덮어쓰지 않는다.
    @MainActor static func withdraw(_ target: Record, contract: PrincipleContract, state: () -> String?,
                                    file: PrincipleAdjustmentFile, restore: (Record) async throws -> Void,
                                    clock: () -> Date = Date.init) async throws {
        let now = clock()
        guard now < contract.expires else { throw PrincipleApplyError.expired }
        let log = try file.read()
        guard log.activeSuggestions(target.projectID, target.studyID).contains(where: { $0.id == target.id }) else {
            throw PrincipleApplyError.changed("반영 기록")
        }
        let value = state()
        try contract.verify(against: Self.contract(withdrawing: target, state: value, id: contract.id, now: now,
                                                   expires: contract.expires), at: now)
        if target.kind != .relation {
            if value == target.after { try await restore(target) }
            else if value != target.before {
                throw PrincipleApplyError.refused("반영 뒤 직접 바꾼 값이 있어 되돌리지 않았습니다. 현재 값을 확인하세요.")
            }
        }
        // 복원은 되풀이해도 같은 결과(멱등)다. 이 기록이 실패하면 값은 이미 원래대로이며 다시 읽어 확인한다.
        do {
            try file.update {
                try $0.append(Record(contract: contract.id, projectID: target.projectID, studyID: target.studyID,
                                     version: target.version, suggestion: target.suggestion, kind: target.kind, phase: .withdrawn,
                                     subject: target.subject, other: target.other, document: target.document,
                                     before: target.after, after: target.before, target: target.id, at: now))
            }
        } catch let error as PrincipleApplyError { throw error }
        catch { throw PrincipleApplyError.unknown }
    }
}
