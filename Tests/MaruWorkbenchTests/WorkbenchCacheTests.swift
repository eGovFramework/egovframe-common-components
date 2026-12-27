import Foundation
import Testing
@testable import MaruWorkbench

struct WorkbenchCacheTests {
    @Test func lateInventoryCannotOverwriteRefresh() throws {
        let cache = WorkbenchCache()
        let old = Data("old".utf8), current = Data("current".utf8)
        let result = try cache.read("studio", ["inventory"]) {
            cache.invalidateInventory()
            _ = try cache.read("studio", ["inventory"]) { current }
            return old
        }
        #expect(result == old)
        let refreshed = try cache.read("studio", ["inventory"]) { old }
        #expect(refreshed == current)
    }

    @Test func endpointReadsStayLiveWithoutEvictingInventory() throws {
        let cache = WorkbenchCache()
        let old = Data("old".utf8), current = Data("current".utf8)
        _ = try cache.read("studio", ["inventory"]) { old }
        for args in [["environments"], ["inspect", "http://127.0.0.1:8080/v1"]] {
            _ = try cache.read("ai", args) { old }
            let live = try cache.read("ai", args) { current }
            #expect(live == current)
            let inventory = try cache.read("studio", ["inventory"]) { current }
            #expect(inventory == old)
        }
    }

    @Test func taskRecoveryPreviewIsLiveAndOnlyWritesEvictInventory() throws {
        let cache = WorkbenchCache()
        let old = Data("old".utf8), current = Data("current".utf8)
        for action in ["save", "recover"] {
            cache.invalidate()
            _ = try cache.read("studio", ["inventory"]) { old }
            for read in ["list", "preview-recovery"] {
                let args = [read, "/project"]
                _ = try cache.read("project-tasks", args) { old }
                #expect(try cache.read("project-tasks", args) { current } == current)
            }
            #expect(try cache.read("studio", ["inventory"]) { current } == old)
            _ = try cache.read("project-tasks", [action, "/project", "--approve"], eligible: false) { current }
            #expect(try cache.read("studio", ["inventory"]) { current } == current)
        }
    }

    @Test func catalogRecoveryReadsAgainAfterReportedFailure() throws {
        let cache = WorkbenchCache()
        let args = ["fleet", "status", "--catalog"]
        let failed = Data(#"{"models":[],"message":"조회 실패"}"#.utf8)
        let recovered = Data(#"{"models":[{"id":"one/shared","label":"Shared"}],"message":""}"#.utf8)
        _ = try cache.read("studio", args) { failed }
        let retry = try cache.read("studio", args) { recovered }
        #expect(retry == recovered)
        let next = try cache.read("studio", args) { failed }
        #expect(next == recovered)
    }

    @Test func failedProjectCommandStillInvalidatesInventory() throws {
        let cache = WorkbenchCache()
        let old = Data("old".utf8), current = Data("current".utf8)
        _ = try cache.read("studio", ["inventory"]) { old }
        #expect(throws: CocoaError.self) {
            _ = try cache.read("project-check", ["run"]) {
                _ = try cache.read("studio", ["inventory"]) { old }
                throw CocoaError(.fileWriteUnknown)
            }
        }
        let refreshed = try cache.read("studio", ["inventory"]) { current }
        #expect(refreshed == current)
    }

    // MARK: 만료·세대·늦은 응답

    private final class TestClock: @unchecked Sendable {
        private let lock = NSLock()
        private var seconds: TimeInterval = 0
        var now: TimeInterval {
            get { lock.withLock { seconds } }
            set { lock.withLock { seconds = newValue } }
        }
    }

    private func makeCache(_ clock: TestClock) -> WorkbenchCache {
        WorkbenchCache(clock: { clock.now })
    }

    @Test func entryExpiresAtItsLifetimeBoundary() throws {
        let clock = TestClock()
        let cache = makeCache(clock)
        var loads = 0
        func read(_ value: String) throws -> Data {
            try cache.read("studio", ["inventory"]) { loads += 1; return Data(value.utf8) }
        }
        #expect(try read("first") == Data("first".utf8))
        clock.now = 14.9
        #expect(try read("second") == Data("first".utf8))
        #expect(loads == 1)
        clock.now = 15
        #expect(try read("third") == Data("third".utf8))
        #expect(loads == 2)
    }

    @Test func expiredEntriesAreSweptWhenAnotherIsStored() throws {
        let clock = TestClock()
        let cache = makeCache(clock)
        _ = try cache.read("studio", ["inventory"]) { Data("inventory".utf8) }
        clock.now = 400
        let list = Data("list".utf8)
        _ = try cache.read("ssh", ["list"]) { list }
        let stats = cache.stats
        #expect(stats.entries == 1)
        #expect(stats.bytes == list.count)
    }

    @Test func failuresAndEmptyReadsAreNeverCached() throws {
        let cache = WorkbenchCache()
        #expect(throws: CocoaError.self) {
            _ = try cache.read("studio", ["inventory"]) { throw CocoaError(.fileReadUnknown) }
        }
        var loads = 0
        for _ in 0..<2 { _ = try cache.read("studio", ["inventory"]) { loads += 1; return Data() } }
        #expect(loads == 2)
        #expect(cache.stats.entries == 0)
        let data = Data("ok".utf8)
        _ = try cache.read("studio", ["inventory"]) { data }
        #expect(try cache.read("studio", ["inventory"]) { Data("late".utf8) } == data)
    }

    @Test func ineligibleReadsAlwaysGoLive() throws {
        let cache = WorkbenchCache()
        let old = Data("old".utf8), current = Data("current".utf8)
        _ = try cache.read("studio", ["inventory"]) { old }
        let live = try cache.read("studio", ["inventory"], eligible: false) { current }
        #expect(live == current)
        // 우회 읽기는 저장된 표시 자료를 바꾸지 않는다.
        #expect(try cache.read("studio", ["inventory"]) { current } == old)
    }

    @Test func busyOperationPlansAreNotCached() throws {
        let cache = WorkbenchCache()
        let changing = Data(#"{"changing":true}"#.utf8), idle = Data(#"{"changing":false}"#.utf8)
        _ = try cache.read("ops", ["plan", "personal"]) { changing }
        #expect(try cache.read("ops", ["plan", "personal"]) { idle } == idle)
        #expect(try cache.read("ops", ["plan", "personal"]) { changing } == idle)
    }

    @Test func invalidationAdvancesEpochSoCallersCanDropLateResults() throws {
        let cache = WorkbenchCache()
        let token = cache.epoch
        #expect(cache.isCurrent(token))
        cache.invalidate()
        #expect(!cache.isCurrent(token))
        #expect(cache.isCurrent(cache.epoch))
        #expect(cache.diagnostics.invalidations == 1)
    }

    @Test func lateResponseAfterInvalidationIsDiscardedAndCounted() throws {
        let cache = WorkbenchCache()
        let old = Data("old".utf8), current = Data("current".utf8)
        let late = try cache.read("studio", ["inventory"]) {
            cache.invalidateInventory()
            _ = try cache.read("studio", ["inventory"]) { current }
            return old
        }
        #expect(late == old)
        #expect(cache.diagnostics.discarded == 1)
        #expect(try cache.read("studio", ["inventory"]) { old } == current)
    }

    @Test func fullInvalidationDuringReadStoresNothing() throws {
        let cache = WorkbenchCache()
        _ = try cache.read("studio", ["inventory"]) {
            cache.invalidate()
            return Data("revoked".utf8)
        }
        #expect(cache.stats.entries == 0)
        #expect(cache.diagnostics.discarded == 1)
        #expect(try cache.read("studio", ["inventory"]) { Data("fresh".utf8) } == Data("fresh".utf8))
    }

    @Test func commandInvalidationKeepsOtherCommands() throws {
        let cache = WorkbenchCache()
        let inventory = Data("inventory".utf8), hosts = Data("hosts".utf8), refreshed = Data("refreshed".utf8)
        _ = try cache.read("studio", ["inventory"]) { inventory }
        _ = try cache.read("ssh", ["list"]) { hosts }
        let token = cache.epoch
        cache.invalidate(command: "ssh")
        #expect(!cache.isCurrent(token))
        #expect(try cache.read("ssh", ["list"]) { refreshed } == refreshed)
        #expect(try cache.read("studio", ["inventory"]) { refreshed } == inventory)
    }

    @Test func commandInvalidationDropsItsInFlightRead() throws {
        let cache = WorkbenchCache()
        let hosts = Data("hosts".utf8)
        _ = try cache.read("ssh", ["list"]) {
            cache.invalidate(command: "ssh")
            return hosts
        }
        #expect(cache.stats.entries == 0)
        #expect(cache.diagnostics.discarded == 1)
    }

    @Test func jarPreparationRefreshesBothLibraryAndExecutionChecks() throws {
        let cache = WorkbenchCache()
        let missing = Data("missing".utf8), ready = Data("ready".utf8)
        for args in [["si"],["si","jars"]] { _ = try cache.read("baseline", args) { missing } }
        _ = try cache.read("baseline", ["si","mybatis","apply","approval"]) { ready }
        for args in [["si"],["si","jars"]] {
            #expect(try cache.read("baseline", args) { ready } == ready)
        }
    }

    @Test func stateChangingCommandClearsBeforeAndAfter() throws {
        let cache = WorkbenchCache()
        let old = Data("old".utf8), current = Data("current".utf8)
        _ = try cache.read("studio", ["inventory"]) { old }
        let token = cache.epoch
        _ = try cache.read("network", ["profile", "office"]) {
            // 실행 중에 읽은 자료도 실행이 끝나면 버려진다.
            _ = try cache.read("studio", ["inventory"]) { old }
            return Data()
        }
        #expect(!cache.isCurrent(token))
        #expect(try cache.read("studio", ["inventory"]) { current } == current)
    }
}
