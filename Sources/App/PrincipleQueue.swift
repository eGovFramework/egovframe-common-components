import CryptoKit
import Foundation

struct PrincipleQueue: Codable, Equatable, Sendable {
    enum Change: String, Codable, Sendable {
        case evidence = "근거 판본·구성 변경"
        case counterexample = "실패 사례 추가"
        case blocked = "원문·판본·권한 또는 유효기간 재확인 필요"
        case restored = "근거 재확인 · 이전 승인 복원 안 함"
        case scope = "목표·제약·가설 또는 검토자 변경"
        case policy = "자료 접근 정책 변경"
        case verified = "범위 내 검증"
        case rejected = "기각"
        case undecided = "판단 유보"
        case stopped = "중단"
        case result = "실험 결과 기록"
    }

    enum Decision: String, Codable, Sendable {
        case manual = "수동 확인", proposed = "마루 재검토 제안", opened = "검토 선택", held = "보류", cancelled = "제안 취소"
    }

    struct Item: Codable, Identifiable, Equatable, Sendable {
        var id = UUID()
        let projectID: String
        let studyID: UUID
        let version: Int
        let at: Date
        let change: Change
        let previousFailures: Int
        let failures: Int
        let taskIDs: [UUID]
        let resultTask: UUID?
        let proposedUntil: Date?
        var decision: Decision

        func status(at date: Date) -> Decision {
            if decision == .proposed, let proposedUntil, date >= proposedUntil { return .cancelled }
            return decision
        }
    }

    struct Grant: Codable, Equatable, Sendable {
        let expires: Date
        let limit: Int
        var used = 0
        var paused = false
    }

    // Digests deliberately exclude timestamps of saves, case ordering and generated case IDs.
    // Neither free-form reasons nor study text belong in the revalidation history.
    private struct Snapshot: Codable, Equatable, Sendable {
        let version: Int
        let scope: Data
        let evidence: Data
        let policies: [UUID: KnowledgePolicy]
        let failures: Int
        let unavailable: Set<UUID>
        let reportUnavailable: Bool
        let valid: Bool
        var blocked: Bool { !unavailable.isEmpty || reportUnavailable || !valid }

        init(_ study: PrincipleStudy, unavailable: Set<UUID>, reportUnavailable: Bool) {
            version = study.version
            let encoder = JSONEncoder()
            encoder.outputFormatting = .sortedKeys
            func digest<T: Encodable>(_ value: T) -> Data {
                // The inputs below contain only strings, integers, enums, UUIDs and data.
                guard let data = try? encoder.encode(value) else { return Data() }
                return Data(SHA256.hash(data: data))
            }
            var problem = study.problem
            problem.reportID = nil
            var hypothesis = study.hypothesis
            hypothesis.supporting = []
            hypothesis.opposing = []
            scope = digest([digest(problem), digest(hypothesis)])
            var sources: [UUID: KnowledgePolicy] = [:]
            var missing: Set<UUID> = []
            var hashes: [Data] = []
            var failed = 0
            var consistent = true
            for item in study.cases where item.included {
                let ref = item.reference
                if unavailable.contains(item.id) { missing.insert(item.id) }
                if item.outcome == .failure { failed += 1 }
                if let previous = sources.updateValue(item.policy, forKey: ref.sourceID), previous != item.policy { consistent = false }
                if ref.offset < 0 || ref.revision.allSatisfy(\.isWhitespace) || ref.location.allSatisfy(\.isWhitespace) { consistent = false }
                hashes.append(digest([digest(ref), digest(item.outcome)]))
            }
            hashes.sort { $0.lexicographicallyPrecedes($1) }
            hashes.append(digest(study.problem.reportID))
            evidence = digest(hashes)
            policies = sources
            failures = failed
            self.unavailable = missing
            self.reportUnavailable = reportUnavailable
            valid = consistent && !sources.isEmpty && !scope.isEmpty && !evidence.isEmpty
        }
    }

    private struct Watch: Codable, Equatable, Sendable {
        let projectID: String
        var head: Snapshot?
        var seen: Set<Data> = []
        var tasks: [UUID] = []
        var grant: Grant?
    }

    private var watches: [UUID: Watch] = [:]
    private(set) var items: [Item] = []
    init() {}

    func grant(for study: PrincipleStudy) -> Grant? {
        guard let watch = watches[study.id], watch.projectID == study.projectID else { return nil }
        return watch.grant
    }

    func obstacle(_ study: PrincipleStudy) -> String? {
        guard !study.projectID.allSatisfy(\.isWhitespace), let watch = watches[study.id], watch.projectID == study.projectID,
              let head = watch.head, head.version == study.version, !head.blocked,
              head == Snapshot(study, unavailable: [], reportUnavailable: false) else { return "최신 판본의 선택 근거와 접근 권한을 먼저 확인하세요." }
        let author = study.hypothesis.author
        guard !author.allSatisfy(\.isWhitespace),
              PrincipleHypothesis.independent(reviewer: study.hypothesis.reviewer, author: author) else {
            return "작성자와 다른 사람을 검토자로 지정하세요."
        }
        return nil
    }

    @discardableResult
    mutating func authorize(_ study: PrincipleStudy, expires: Date, limit: Int = 2, at: Date) -> Bool {
        guard obstacle(study) == nil, expires > at, (1...10).contains(limit) else { return false }
        if let existing = grant(for: study), existing.expires > at, existing.used < existing.limit { return false }
        withdraw(study.id)
        watches[study.id]?.grant = Grant(expires: expires, limit: limit)
        return true
    }

    mutating func pause(_ study: PrincipleStudy, paused: Bool, at: Date) {
        guard let grant = grant(for: study), paused || (grant.expires > at && obstacle(study) == nil) else { return }
        watches[study.id]?.grant?.paused = paused
        if paused { withdraw(study.id) }
    }

    mutating func cancel(_ study: PrincipleStudy) {
        guard grant(for: study) != nil else { return }
        watches[study.id]?.grant = nil
        withdraw(study.id)
    }

    mutating func cancel(projectID: String) {
        for id in watches.keys where watches[id]?.projectID == projectID { watches[id]?.grant = nil }
        for i in items.indices where items[i].projectID == projectID && items[i].decision == .proposed { items[i].decision = .cancelled }
    }

    private mutating func withdraw(_ id: UUID) {
        for i in items.indices where items[i].studyID == id && items[i].decision == .proposed { items[i].decision = .cancelled }
    }

    mutating func decide(_ id: UUID, projectID: String, decision: Decision, at: Date) {
        guard let i = items.firstIndex(where: { $0.id == id && $0.projectID == projectID }),
              [.manual, .proposed].contains(items[i].status(at: at)), [.opened, .held, .cancelled].contains(decision) else { return }
        items[i].decision = decision
    }

    mutating func observe(_ study: PrincipleStudy, unavailable: Set<UUID>, reason: String, at: Date) {
        var watch = watches[study.id] ?? Watch(projectID: study.projectID)
        let old = watch.head
        guard watch.projectID == study.projectID, study.version >= (old?.version ?? 1) else { return }
        let next = Snapshot(study, unavailable: unavailable, reportUnavailable: reason == "reportUnavailable")
        if let grant = watch.grant, grant.expires <= at {
            watch.grant = nil
            withdraw(study.id)
            watches[study.id] = watch
        }
        guard old != next else { return }
        let policyChanged = old?.policies.contains { source, policy in next.policies[source].map { $0 != policy } ?? false } ?? false
        let changedScope = old != nil && old?.scope != next.scope
        if next.blocked || policyChanged || changedScope {
            watch.grant = nil
            withdraw(study.id)
        }
        let fresh = watch.seen.insert(next.evidence).inserted
        if !fresh && old?.evidence != next.evidence { withdraw(study.id) }
        watch.head = next
        watches[study.id] = watch
        let change: Change
        if next.blocked {
            guard old?.unavailable != next.unavailable || old?.reportUnavailable != next.reportUnavailable || old?.valid != next.valid || old?.evidence != next.evidence else { return }
            if old == nil && next.policies.isEmpty && !next.reportUnavailable { return }
            change = .blocked
        } else if old?.policies.isEmpty == true && old?.reportUnavailable == false { return }
        else if policyChanged { change = .policy }
        else if old?.blocked == true { change = .restored }
        else if changedScope { change = .scope }
        else if let old, old.evidence != next.evidence { change = next.failures > old.failures ? .counterexample : .evidence }
        else { return }
        append(study, change: change, previous: old?.failures ?? 0, failures: next.failures, tasks: watch.tasks,
               resultTask: nil, eligible: fresh && (change == .evidence || change == .counterexample), at: at)
    }

    mutating func record(_ study: PrincipleStudy, taskID: UUID, outcome: String, reason: String, at: Date) {
        var watch = watches[study.id] ?? Watch(projectID: study.projectID)
        guard watch.projectID == study.projectID else { return }
        if !watch.tasks.contains(taskID) {
            watch.tasks.append(taskID)
            watches[study.id] = watch
        }
        guard outcome != "시험 중", !items.contains(where: { $0.projectID == study.projectID && $0.resultTask == taskID }) else { return }
        let change: Change
        switch outcome {
        case "범위 내 검증", "성공": change = .verified
        case "기각", "실패": change = .rejected
        case "판단 유보": change = .undecided
        case "중단": change = .stopped
        default: change = .result
        }
        let failures = watch.head?.failures ?? 0
        append(study, change: change, previous: failures, failures: failures, tasks: [taskID], resultTask: taskID,
               eligible: change == .rejected, at: at)
    }

    private mutating func append(_ study: PrincipleStudy, change: Change, previous: Int, failures: Int,
                                 tasks: [UUID], resultTask: UUID?, eligible: Bool, at: Date) {
        var expires: Date?
        if eligible, var grant = grant(for: study), !grant.paused, grant.expires > at,
           grant.used < grant.limit, obstacle(study) == nil {
            grant.used += 1
            watches[study.id]?.grant = grant
            expires = grant.expires
        }
        items.append(Item(projectID: study.projectID, studyID: study.id, version: study.version, at: at, change: change,
                          previousFailures: previous, failures: failures, taskIDs: tasks, resultTask: resultTask,
                          proposedUntil: expires, decision: expires == nil ? .manual : .proposed))
    }
}
