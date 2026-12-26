import Foundation
import Testing
@testable import MaruWorkbench

@MainActor struct MacPreferencesTests {
    private final class Target: MacChangeTarget {
        var values: [MacSetting: MacValue] = [.extensions: .flag(nil), .dock: .flag(false), .awake: .awake(nil)]
        var writes: [MacSetting] = []
        var ignored: MacSetting?
        var managed: MacSetting?

        func read(_ setting: MacSetting) -> Result<MacValue, MacChangeResult> {
            if setting == managed { return .failure(.managed) }
            guard let value = values[setting] else { return .failure(.unavailable) }
            return .success(value)
        }

        func write(_ change: MacChange) -> Bool {
            writes.append(change.setting)
            if ignored != change.setting { values[change.setting] = change.after }
            return true
        }
    }

    private var preset: ChangeSet {
        ChangeSet(changes: [MacChange(setting: .extensions, before: .flag(nil), after: .flag(true)),
                            MacChange(setting: .dock, before: .flag(false), after: .flag(true))])
    }

    @Test func partialWriteRestoresMissingKeyAfterRelaunch() throws {
        let target = Target()
        target.ignored = .dock
        var journal = Data()
        var batch = preset
        try batch.apply(to: target) { journal = try JSONEncoder().encode($0) }
        let saved = try JSONDecoder().decode(ChangeSet.self, from: journal)
        #expect(saved.changes.map(\.result) == [.verified, .mismatch])
        #expect(saved.changes[1].undo(at: Date()) == nil)
        let undo = try #require(saved.changes[0].undo(at: Date()))
        var restore = ChangeSet(changes: [undo])
        try restore.apply(to: target) { _ in }
        #expect(target.values[.extensions] == .flag(nil))
        #expect(target.values[.dock] == .flag(false))
        #expect(restore.changes.first?.result == .verified)
    }

    @Test func absentAndFalseAreDifferentDuringPreflight() throws {
        var batch = preset
        let target = Target()
        target.values[.dock] = .flag(nil)
        try batch.apply(to: target) { _ in }
        #expect(target.writes.isEmpty)
        #expect(batch.changes.map(\.result) == [.skipped, .conflict])
    }

    @Test func managementChangeDuringBatchPreservesEarlierUndo() throws {
        let target = Target()
        var batch = preset
        try batch.apply(to: target) { checkpoint in
            if checkpoint.changes.first?.result == .verified { target.managed = .dock }
        }
        #expect(target.writes == [.extensions])
        #expect(batch.changes.map(\.result) == [.verified, .managed])
        let undo = try #require(batch.changes[0].undo(at: Date()))
        target.values[.extensions] = .flag(false)
        var restore = ChangeSet(changes: [undo])
        try restore.apply(to: target) { _ in }
        #expect(restore.changes.first?.result == .conflict)
        #expect(target.values[.extensions] == .flag(false))
    }

    @Test func expiredTimerAndReadOnlySettingsNeverReachWriter() throws {
        let now = Date(timeIntervalSinceReferenceDate: 120)
        let target = Target()
        for change in [MacChange(setting: .awake, before: .awake(nil), after: .awake(now)),
                       MacChange(setting: .firewall, before: .flag(true), after: .flag(false)),
                       MacChange(setting: .extensions, before: .flag(nil), after: .awake(now))] {
            var batch = ChangeSet(changes: [change])
            try batch.apply(to: target, clock: { now }) { _ in }
            #expect(batch.changes.first?.result == (change.setting == .awake ? .expired : .unsupported))
        }
        #expect(target.writes.isEmpty)
    }

    @Test func cancelledExpiredAndChangedRehearsalsNeverWrite() throws {
        let target = Target()
        let now = Date()
        let choices = try MacChange.proposals(for: .extensions, on: target, at: now)
        #expect(choices.map(\.after) == [.flag(true), .flag(false)])
        #expect(target.writes.isEmpty)
        #expect(throws: MacChangeResult.unsupported) { try MacChange.proposals(for: .firewall, on: target, at: now) }
        var expired = ChangeSet(changes: [choices[0]])
        try expired.apply(to: target, clock: { now.addingTimeInterval(300) }) { _ in }
        #expect(expired.changes.first?.result == .expired)
        target.values[.extensions] = .flag(true)
        var changed = ChangeSet(changes: [choices[1]])
        try changed.apply(to: target) { _ in }
        #expect(changed.changes.first?.result == .conflict)
        #expect(target.writes.isEmpty)
        #expect(MacSetting.matching("com.apple.dock autohide") == .dock)
        #expect(MenuGroup.matches("AppleShowAllExtensions").contains(WorkPage.macPreferences.rawValue))
    }

    @Test func unavailableJournalStopsBeforeAnyWrite() {
        let target = Target()
        var batch = preset
        #expect(throws: CocoaError.self) {
            try batch.apply(to: target) { _ in throw CocoaError(.fileWriteNoPermission) }
        }
        #expect(target.writes.isEmpty)
    }
}
