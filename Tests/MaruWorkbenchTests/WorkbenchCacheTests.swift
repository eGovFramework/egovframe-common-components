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
