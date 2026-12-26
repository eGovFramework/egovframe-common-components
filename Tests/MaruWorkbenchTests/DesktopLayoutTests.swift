import Foundation
import Testing
@testable import MaruWorkbench

struct DesktopLayoutTests {
    @Test(arguments: ["left", "right", "bottom"])
    func isolatedPreferenceRoundTrip(edge: String) throws {
        let store = DesktopPreferences(dock: "test.dock." + UUID().uuidString, finder: "test.finder." + UUID().uuidString)
        func write(_ domain: String, _ name: String, _ value: Any?) {
            CFPreferencesSetValue(name as CFString, value as CFPropertyList?, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
        defer {
            for key in ["orientation", "persistent-apps", "persistent-others"] { write(store.dock, key, nil) }
            write(store.finder, "ShowPathbar", nil)
        }
        let apps: [[String:Any]] = [1, 2, 3].map { ["GUID": $0, "tile-type": "file-tile", "tile-data": ["file-label":"동일 이름"]] }
        write(store.dock, "persistent-apps", apps)
        write(store.dock, "persistent-others", [])
        let snapshot = try store.snapshot("before")
        write(store.dock, "orientation", edge)
        write(store.finder, "ShowPathbar", true)
        let modified = try store.snapshot("after")
        #expect(modified.values["orientation"] == edge)
        #expect(throws: MacChangeResult.failed) { try store.restore(.orientation, original: modified, desired: snapshot) { _ in throw MacChangeResult.failed } }
        var backup: DesktopLayout?
        try store.restore(.orientation, original: modified, desired: snapshot) { backup = $0 }
        #expect(backup?.values["orientation"] == edge)
        #expect(try store.snapshot("verify").values["orientation"] == "default")
        #expect(try store.snapshot("verify").values["ShowPathbar"] == "true")
        #expect(throws: MacChangeResult.conflict) { try store.restore(.orientation, original: modified, desired: snapshot) { _ in Issue.record("stale change") } }
        try store.restore(.path, original: modified, desired: snapshot) { backup = $0 }
        #expect(try store.snapshot("verify").values["ShowPathbar"] == "default")
        let a = snapshot.apps
        var moved = snapshot
        moved.apps = try DesktopLayout.merged(a, from: [a[2],a[0]], selected: [a[2].id])
        try store.restore(nil, original: snapshot, desired: moved) { backup = $0 }
        #expect(try store.snapshot("verify").apps == [a[2],a[0],a[1]])
        try store.restore(nil, original: moved, desired: #require(backup)) { _ in }
        #expect(try store.snapshot("undo").apps == a)
        #expect(throws: MacChangeResult.conflict) { try DesktopLayout.merged(a, from: a.reversed(), selected: [a[1].id]) }
    }
}
