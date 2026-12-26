import Foundation
import Testing
@testable import MaruWorkbench


@MainActor private final class RBTarget: MacChangeTarget {
    var values: [MacSetting: MacValue] = [.extensions: .flag(nil), .dock: .flag(false), .awake: .awake(nil)]
    var writes: [MacSetting] = []

    func read(_ setting: MacSetting) -> Result<MacValue, MacChangeResult> {
        guard let value = values[setting] else { return .failure(.unavailable) }
        return .success(value)
    }

    func write(_ change: MacChange) -> Bool {
        writes.append(change.setting)
        values[change.setting] = change.after
        return true
    }
}

@MainActor struct RenewalBoundaryTests {
    private let ac = EnergyReading(supply: .ac, lowPower: false, thermal: .nominal)
    private let battery = EnergyReading(supply: .battery, lowPower: false, thermal: .nominal)
    private let low = EnergyReading(supply: .ac, lowPower: true, thermal: .fair)
    private let hot = EnergyReading(supply: .ac, lowPower: false, thermal: .serious)
    private let service = EnergyBudget.Work.service(profile: "personal", category: "database")

    /// 타이머 없이 액터 턴만 양보하며 조건을 기다린다.
    private func settle(_ condition: () -> Bool) async -> Bool {
        for _ in 0..<2000 {
            if condition() { return true }
            await Task.yield()
        }
        return condition()
    }

    private func project(_ body: (URL, UserDefaults) throws -> Void) throws {
        let id = UUID().uuidString
        let root = FileManager.default.temporaryDirectory.appending(path: id)
        let defaults = try #require(UserDefaults(suiteName: id))
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { defaults.removePersistentDomain(forName: id); try? FileManager.default.removeItem(at: root) }
        try body(root, defaults)
    }

    // MARK: R32 · 프로젝트 복원

    @Test("저장 필드는 닫힌 목록과 상한 안에서만 유효하다")
    func storedViewStateAcceptsOnlyClosedAndBoundedFields() {
        func hex(_ index: Int) -> String { ExpertTarget.digest("boundary-\(index)") }
        let base = ProjectViewState(identity: hex(-1))
        func invalid(_ edit: (inout ProjectViewState) -> Void) -> Bool {
            var state = base
            edit(&state)
            return !state.valid
        }
        #expect(base.valid)
        #expect(invalid { $0.route = ProjectSection.settings })
        #expect(invalid { $0.relatedRoute = 9_999 })
        #expect(invalid { $0.version = 2 })
        #expect(invalid { $0.page = -1 })
        #expect(invalid { $0.page = 100_001 })
        #expect(!invalid { $0.page = 100_000 })
        #expect(invalid { $0.taskKind = "rm -rf /" })
        #expect(invalid { $0.sprintView = "임의 입력" })
        #expect(!invalid { $0.sprintView = SprintSection.today.rawValue })
        #expect(!invalid { $0.selection = Set((0..<300).map(hex)) })
        #expect(invalid { $0.selection = Set((0...300).map(hex)) })
        #expect(invalid { $0.selection = [hex(1).uppercased()] })
        #expect(invalid { $0.selection = [String(hex(1).dropLast())] })
        #expect(!invalid { $0.documents = (0..<5).map(hex) })
        #expect(invalid { $0.documents = (0..<6).map(hex) })
    }

    @Test("최근 문서 참조는 최신 5개만 중복 없이 유지한다")
    func recentDocumentReferencesKeepFiveNewestWithoutDuplicates() {
        var state = ProjectViewState(identity: ExpertTarget.digest("ring"))
        let paths = (0..<7).map { "문서-\($0).md" }
        for path in paths { state.remember(path) }
        #expect(state.documents.count == 5 && state.valid)
        #expect(state.resolve(paths) == Array(paths.reversed().prefix(5)))
        state.remember(paths[4])
        #expect(state.documents.count == 5 && Set(state.documents).count == 5)
        #expect(state.resolve(paths).first == paths[4])
        #expect(state.resolve([paths[0], paths[1]]).isEmpty)
        #expect(ProjectViewState(identity: "x").resolve(paths).isEmpty)
    }

    @Test("첫 쓰기 경합과 기록 지움 뒤의 오래된 창은 저장값을 덮거나 되살리지 못한다")
    func firstWriteRaceAndClearedRecordCannotBeRevivedByStaleWindows() throws {
        try project { root, defaults in
            let folder = root.appending(path: "demo-race")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let first = ProjectMemory(folder.path, defaults: defaults)
            let second = ProjectMemory(folder.path, defaults: defaults)
            first.setEnabled(true); second.setEnabled(true)
            first.record(12)
            second.record(21)
            #expect(!second.notice.isEmpty)
            #expect(ProjectMemory(folder.path, defaults: defaults).saved?.route == 12)

            let stale = ProjectMemory(folder.path, defaults: defaults)
            first.clear()
            stale.record(24)
            #expect(!stale.notice.isEmpty)
            #expect(defaults.object(forKey: ProjectMemory.key(folder.path)) == nil)
        }
    }

    @Test(.disabled(if: getuid() == 0, "root는 폴더 접근 거부를 재현할 수 없습니다."))
    func revokedOrSwappedFolderRestoresNothingAndLeavesTheRecordUntouched() throws {
        try project { root, defaults in
            let folder = root.appending(path: "demo-revoked")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let memory = ProjectMemory(folder.path, defaults: defaults)
            memory.setEnabled(true); memory.record(12)
            let key = ProjectMemory.key(folder.path)
            let stored = try #require(defaults.data(forKey: key))

            try FileManager.default.setAttributes([.posixPermissions: 0o000], ofItemAtPath: folder.path)
            defer { try? FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path) }
            let denied = ProjectMemory(folder.path, defaults: defaults)
            #expect(denied.saved == nil && denied.previous == nil && !denied.notice.isEmpty)
            denied.record(21)
            #expect(defaults.data(forKey: key) == stored)

            try FileManager.default.setAttributes([.posixPermissions: 0o755], ofItemAtPath: folder.path)
            #expect(ProjectMemory(folder.path, defaults: defaults).saved?.route == 12)

            let moved = root.appending(path: "moved")
            try FileManager.default.moveItem(at: folder, to: moved)
            try FileManager.default.createSymbolicLink(at: folder, withDestinationURL: moved)
            let swapped = ProjectMemory(folder.path, defaults: defaults)
            #expect(swapped.saved == nil && !swapped.notice.isEmpty)
            swapped.record(24)
            #expect(defaults.data(forKey: key) == stored)
        }
    }

    @Test("복원을 끈 동안 남은 기록은 다시 켜도 되살아나지 않는다")
    func leftoverRecordWhileDisabledIsNeverRevivedByEnabling() throws {
        try project { root, defaults in
            let folder = root.appending(path: "demo-off")
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            let writer = ProjectMemory(folder.path, defaults: defaults)
            writer.setEnabled(true); writer.record(12)
            let key = ProjectMemory.key(folder.path)
            let leftover = try #require(defaults.data(forKey: key))
            defaults.set(false, forKey: key + ".enabled")

            let reopened = ProjectMemory(folder.path, defaults: defaults)
            #expect(!reopened.enabled && reopened.saved == nil && reopened.previous == nil && reopened.notice.isEmpty)
            reopened.record(21)
            #expect(defaults.data(forKey: key) == leftover)
            reopened.setEnabled(true)
            #expect(reopened.saved == nil && reopened.previous == nil)
            reopened.setEnabled(false)
            #expect(defaults.object(forKey: key) == nil)
        }
    }

    // MARK: R33 · 작업 예산

    @Test("짝 없는 대화 종료가 다음 실제 대화를 가리지 않는다")
    func strayInteractionEndCannotHideTheNextRealInteraction() {
        let budget = EnergyBudget(enabled: true, reading: ac)
        budget.endInteraction()
        budget.beginInteraction()
        #expect(budget.interactions == 1)
        #expect(budget.summary.contains("대화·직접 실행 작업 우선"))
        #expect(!budget.available)
    }

    @Test("지금 실행 직후 만료되면 실행하지 않고 자리도 남기지 않는다")
    func expiryBetweenRunNowAndItsTurnNeverRunsAndFreesTheSlot() async throws {
        var now = Date(timeIntervalSince1970: 1_000)
        let budget = EnergyBudget(enabled: true, reading: low, now: { now })
        let task = Task { await budget.admit(service) }
        let queued = await settle { budget.pending.contains { $0.work == service } }
        #expect(queued)
        let item = try #require(budget.pending.first)
        budget.runNow(id: item.id)
        now = item.expires.addingTimeInterval(1)
        #expect(await task.value == false)
        #expect(budget.running.isEmpty && budget.pending.isEmpty)
        budget.receive(ac)
        #expect(await budget.admit(service))
        #expect(budget.running == [service])
        budget.finish(service)
    }

    @Test("한 항목 지금 실행 허용은 그 실행이 끝나면 다음 승인으로 넘어가지 않는다")
    func oneItemOverrideEndsWithItsRunAndDoesNotPassToTheNextAdmission() async throws {
        let budget = EnergyBudget(enabled: true, reading: hot)
        let work = EnergyBudget.Work.index(UUID())
        let first = Task { await budget.admit(work) }
        let firstQueued = await settle { !budget.pending.isEmpty }
        #expect(firstQueued)
        let ticket = try #require(budget.pending.first).id
        budget.runNow(id: ticket)
        #expect(await first.value)
        #expect(budget.checkpoint(for: work) == nil)
        budget.finish(work)

        let checkpoint = try #require(budget.checkpoint(for: work))
        #expect(throws: EnergyBudget.Paused.self) { try checkpoint() }
        let second = Task { await budget.admit(work) }
        let secondQueued = await settle { !budget.pending.isEmpty }
        #expect(secondQueued)
        #expect(budget.running.isEmpty)
        budget.receive(ac)
        #expect(await second.value)
        #expect(budget.running == [work])
        budget.finish(work)
    }

    @Test("앱을 다시 열면 켜기 설정만 남고 대기·실행·지금 실행 허용은 복원되지 않는다")
    func relaunchRestoresOnlyTheOptInAndNeverQueuedOrForcedWork() async throws {
        let suite = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let first = EnergyBudget(enabled: false, reading: battery, defaults: defaults)
        first.enable(true)
        let work = EnergyBudget.Work.index(UUID())
        let task = Task { await first.admit(work) }
        let queued = await settle { !first.pending.isEmpty }
        #expect(queued)
        let ticket = try #require(first.pending.first).id
        first.runNow(id: ticket)
        #expect(await task.value)

        let second = EnergyBudget(enabled: defaults.bool(forKey: "workbench.energyBudget.enabled"),
                                  reading: battery, defaults: defaults)
        #expect(second.enabled && second.pending.isEmpty && second.running.isEmpty)
        let checkpoint = try #require(second.checkpoint(for: work))
        #expect(throws: EnergyBudget.Paused.self) { try checkpoint() }
        first.finish(work)
    }

    @Test("지금 실행이 끼어들어도 대기 순서가 뒤바뀌지 않는다")
    func interruptedReleaseKeepsTheOriginalQueuePosition() async throws {
        let budget = EnergyBudget(enabled: true, reading: battery)
        let a = EnergyBudget.Work.index(UUID()), b = EnergyBudget.Work.index(UUID())
        let first = Task { await budget.admit(a) }
        let firstQueued = await settle { budget.pending.map(\.work) == [a] }
        #expect(firstQueued)
        let second = Task { await budget.admit(b) }
        let secondQueued = await settle { budget.pending.map(\.work) == [a, b] }
        #expect(secondQueued)

        budget.receive(ac)           // a가 해제되어 예약됨
        budget.beginInteraction()    // a의 액터 턴 전에 대화가 시작됨
        let requeued = await settle { budget.pending.count == 2 }
        #expect(requeued)
        let order = budget.pending.map(\.work)

        budget.endInteraction()
        budget.enable(false)         // 정리: 모든 대기 해제
        #expect(await first.value)
        #expect(await second.value)
        budget.finish(a); budget.finish(b)
        #expect(order == [a, b])
    }

    // MARK: R34 · 리허설과 적용

    @Test("키 이름 검색은 다른 키의 설정을 대상으로 빌려 오지 않는다")
    func policyKeyLookupNeverBorrowsADifferentSettingsRehearsal() {
        #expect(MacSetting.matching("   ") == nil)
        #expect(MacSetting.matching("존재하지 않는 기능 zzzz") == nil)
        #expect(MacSetting.matching("defaults write com.apple.dock autohide") == .dock)
        #expect(MacSetting.matching("com.apple.dock autohide-delay") == nil)
        #expect(MacSetting.matching("AppleShowAllExtensionsOverride") == nil)
    }

    @Test("리허설은 추가·삭제·변경을 색이 아닌 문구로 구분한다")
    func rehearsalNamesAddRemoveAndChangeWithoutRelyingOnColor() {
        let end = Date(timeIntervalSince1970: 9_000)
        let add = MacChange(setting: .extensions, before: .flag(nil), after: .flag(true)).summary
        let change = MacChange(setting: .dock, before: .flag(false), after: .flag(true)).summary
        let remove = MacChange(setting: .extensions, before: .flag(true), after: .flag(nil), restoring: UUID()).summary
        let start = MacChange(setting: .awake, before: .awake(nil), after: .awake(end)).summary
        let release = MacChange(setting: .awake, before: .awake(end), after: .awake(nil)).summary
        #expect(add.change.hasPrefix("추가") && add.before == "기본값 · 키 없음" && add.after == "켬")
        #expect(change.change.hasPrefix("변경") && change.before == "끔" && change.after == "켬")
        #expect(remove.change.hasPrefix("삭제") && remove.after == "기본값 · 키 없음")
        #expect(start.change.hasPrefix("추가") && release.change.hasPrefix("삭제"))
        #expect(add.target == "이 Mac · 현재 사용자 · " + MacSetting.extensions.descriptor.title)
        #expect(start.recovery.contains("해제") && add.recovery.contains("변경 기록"))
    }

    @Test("리허설 제안은 실제 차이만 내고 끝난 요청에는 아무것도 제안하지 않는다")
    func rehearsalOffersOnlyRealDifferencesAndNothingForAnEndedRequest() throws {
        let target = RBTarget()
        let now = Date(timeIntervalSince1970: 5_000)
        target.values[.extensions] = .flag(true)
        #expect(try MacChange.proposals(for: .extensions, on: target, at: now).map(\.after) == [.flag(false)])

        let timers = try MacChange.proposals(for: .awake, on: target, at: now)
        #expect(timers.count == 4)
        #expect(timers.allSatisfy { $0.validate(at: now) == nil && $0.reviewUntil == now.addingTimeInterval(300) })
        var spans = [Double]()
        for timer in timers { if case .awake(let end?) = timer.after { spans.append(end.timeIntervalSince(now)) } }
        #expect(spans == [900, 1_800, 3_600, 7_200])

        target.values[.awake] = .awake(now.addingTimeInterval(-1))
        #expect(try MacChange.proposals(for: .awake, on: target, at: now).isEmpty)
        target.values[.awake] = .awake(now.addingTimeInterval(60))
        #expect(try MacChange.proposals(for: .awake, on: target, at: now).map(\.after) == [.awake(nil)])
        target.values[.extensions] = nil
        #expect(throws: MacChangeResult.unavailable) { try MacChange.proposals(for: .extensions, on: target, at: now) }
        #expect(target.writes.isEmpty)
    }

    @Test("같은 변경이 한 묶음에 두 번 있거나 복원을 두 번 승인해도 쓰기는 한 번이다")
    func duplicateChangesAndRepeatedUndoWriteOnce() throws {
        let target = RBTarget()
        let change = MacChange(setting: .extensions, before: .flag(nil), after: .flag(true))
        var batch = ChangeSet(changes: [change, change])
        try batch.apply(to: target) { _ in }
        #expect(batch.changes.map(\.result) == [.verified, .conflict])
        #expect(target.writes == [.extensions])

        let one = try #require(batch.changes[0].undo(at: Date()))
        let two = try #require(batch.changes[0].undo(at: Date()))
        var undoOne = ChangeSet(changes: [one]), undoTwo = ChangeSet(changes: [two])
        try undoOne.apply(to: target) { _ in }
        try undoTwo.apply(to: target) { _ in }
        #expect(undoOne.changes.first?.result == .verified)
        #expect(undoTwo.changes.first?.result == .conflict)
        #expect(target.writes == [.extensions, .extensions])
        #expect(target.values[.extensions] == .flag(nil))
    }

    @Test("묶음 중간에 기록이 실패하면 이후 쓰기를 멈추고 불명 항목은 되돌리거나 재실행하지 않는다")
    func midBatchJournalFailureStopsWritesAndPendingEntriesNeverReplay() throws {
        let target = RBTarget()
        var disk = Data()
        var calls = 0
        var batch = ChangeSet(changes: [MacChange(setting: .extensions, before: .flag(nil), after: .flag(true)),
                                        MacChange(setting: .dock, before: .flag(false), after: .flag(true))])
        do {
            try batch.apply(to: target) { value in
                calls += 1
                if calls == 2 { throw CocoaError(.fileWriteOutOfSpace) }
                disk = try JSONEncoder().encode(value)
            }
            Issue.record("기록 실패가 적용 흐름에 전달되지 않았습니다.")
        } catch let error as CocoaError {
            #expect(error.code == .fileWriteOutOfSpace)
        }
        #expect(target.writes == [.extensions])
        #expect(batch.changes.map(\.result) == [.verified, .pending])

        // 앱을 다시 연 뒤: 디스크에는 쓰기 전 기록(.pending)만 있다.
        var inWindow = try JSONDecoder().decode(ChangeSet.self, from: disk)
        #expect(inWindow.changes.map(\.result) == [.pending, .pending])
        #expect(inWindow.changes.allSatisfy { $0.undo(at: Date()) == nil })
        try inWindow.apply(to: target) { _ in }
        #expect(inWindow.changes.map(\.result) == [.conflict, .skipped])

        var late = try JSONDecoder().decode(ChangeSet.self, from: disk)
        try late.apply(to: target, clock: { Date().addingTimeInterval(301) }) { _ in }
        #expect(late.changes.map(\.result) == [.expired, .skipped])
        #expect(target.writes == [.extensions])
        #expect(target.values[.dock] == .flag(false))
    }
}
