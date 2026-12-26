import Foundation

enum MacValue: Codable, Equatable {
    case flag(Bool?) // nil is a missing key, not false
    case awake(Date?)

    var label: String {
        switch self {
        case .flag(nil): return "기본값 · 키 없음"
        case .flag(let value?): return value ? "켬" : "끔"
        case .awake(nil): return "요청 없음"
        case .awake(let date?): return date.formatted(date: .abbreviated, time: .shortened) + "까지"
        }
    }
}

enum MacChangeResult: String, Codable, Error {
    case pending = "적용 중단 · 확인 필요"
    case verified = "다시 읽어 확인함"
    case conflict = "외부 변경 · 미적용"
    case managed = "관리자 관리"
    case unavailable = "확인 불가"
    case unsupported = "지원 안 됨"
    case expired = "종료 시각 지남"
    case failed = "적용 실패"
    case mismatch = "저장값 불일치"
    case skipped = "일괄 변경 중지"
}

struct MacChange: Identifiable, Codable, Equatable {
    var id = UUID()
    let setting: MacSetting
    let before: MacValue
    let after: MacValue
    var restoring: UUID?
    var result = MacChangeResult.pending
    var checked = Date()

    func undo(at now: Date) -> MacChange? {
        guard result == .verified, restoring == nil else { return nil }
        if case .awake(let end) = after, end.map({ $0 <= now }) ?? true { return nil }
        return MacChange(setting: setting, before: after, after: before, restoring: id)
    }

    var reviewUntil: Date { checked.addingTimeInterval(300) }

    func validate(at now: Date) -> MacChangeResult? {
        guard result == .pending, before != after else { return .conflict }
        guard now < reviewUntil else { return .expired }
        switch (setting, before, after) {
        case (.extensions, .flag, .flag(let value)), (.dock, .flag, .flag(let value)):
            return value == nil && restoring == nil ? .unsupported : nil
        case (.awake, .awake(nil), .awake(let end?)):
            return end > now ? nil : .expired
        case (.awake, .awake(let end?), .awake(nil)):
            return end > now ? nil : .expired
        default: return .unsupported
        }
    }
}

@MainActor protocol MacChangeTarget {
    func read(_ setting: MacSetting) -> Result<MacValue, MacChangeResult>
    func write(_ change: MacChange) -> Bool
}

struct ChangeSet: Identifiable, Codable, Equatable {
    var id = UUID()
    var changes: [MacChange]

    @MainActor private func issue(_ change: MacChange, on target: MacChangeTarget, now: Date) -> MacChangeResult? {
        if let issue = change.validate(at: now) { return issue }
        switch target.read(change.setting) {
        case .failure(let error): return error
        case .success(let current): return current == change.before ? nil : .conflict
        }
    }

    // Journal before writing, then checkpoint each result. A stale preview cancels the
    // entire batch; a race during a write cannot suppress the preceding undo records.
    @MainActor mutating func apply(to target: MacChangeTarget, clock: () -> Date = Date.init,
                                   save: (ChangeSet) throws -> Void) throws {
        for i in changes.indices {
            if let failure = issue(changes[i], on: target, now: clock()) {
                for j in changes.indices {
                    changes[j].result = j == i ? failure : .skipped
                    changes[j].checked = clock()
                }
                try save(self)
                return
            }
        }
        try save(self)
        var stop = false
        for i in changes.indices {
            let change = changes[i]
            let result: MacChangeResult
            if stop { result = .skipped }
            else if let problem = issue(change, on: target, now: clock()) {
                result = problem
                stop = true
            } else if !target.write(change) { result = .failed }
            else {
                switch target.read(change.setting) {
                case .failure(let error): result = error
                case .success(let value): result = value == change.after ? .verified : .mismatch
                }
            }
            changes[i].result = result
            changes[i].checked = clock()
            try save(self)
        }
    }
}
