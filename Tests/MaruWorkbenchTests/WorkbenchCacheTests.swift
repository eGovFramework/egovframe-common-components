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
}
