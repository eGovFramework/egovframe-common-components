import Foundation
import Testing
@testable import MaruWorkbench

struct DesktopLayoutTests {
    @Test func replacingFolderAtSamePathInvalidatesItsViewHistory() throws {
        let root = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appending(path: UUID().uuidString)
        let folder = root.appending(path: "내 폴더"), history = root.appending(path: "history")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let line = "10\tlist\t0\tname column\tnormal\tname column,1,true,300\t\(folder.path)/"
        let original = try FolderViewState(line)
        try original.save(in: history)
        #expect(try FolderViewState.history(in: history, matching: original) == [original])
        try FileManager.default.moveItem(at: folder, to: root.appending(path: "old"))
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        #expect(try FolderViewState.history(in: history, matching: FolderViewState(line)).isEmpty)
    }
    @Test func selectedWidthsRespectSparseFinderColumnIndices() throws {
        let live = try FolderViewState.Options.Layout("name column,1,true,300;kind column,4,true,140")
        let saved = try FolderViewState.Options.Layout("name column,1,true,200;kind column,4,false,110")
        #expect(try live.restoring(saved, selected: ["kind column"]) == "name column,1,true,300;kind column,4,false,110")
    }
    @Test func guidlessAppRequiresStableLocationAndRejectsAmbiguousRestore() throws {
        func app(_ path: String) throws -> DesktopLayout.Tile {
            try DesktopLayout.Tile(["tile-type": "file-tile", "tile-data": [
                "bundle-identifier": "sample.editor", "file-label": "편집기", "file-data": ["_CFURLString": path]
            ]])
        }
        let a = try app("file:///Applications/Editor.app")
        let b = try app("file:///Applications/Other/Editor.app")
        #expect(a.id != b.id)
        #expect(throws: MacChangeResult.unsupported) { try app("") }
        #expect(throws: MacChangeResult.conflict) { try DesktopLayout.merged([a, a], from: [a], selected: [a.id]) }
    }

    @Test func twentyPreferenceTransitionsMatchThePreviewAndBackup() throws {
        let store = DesktopPreferences(dock: "test.dock." + UUID().uuidString, finder: "test.finder." + UUID().uuidString)
        func write(_ domain: String, _ name: String, _ value: Any?) {
            CFPreferencesSetValue(name as CFString, value as CFPropertyList?, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
            CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        }
        for name in ["persistent-apps", "persistent-others"] { write(store.dock, name, []) }
        defer {
            for name in ["persistent-apps", "persistent-others"] { write(store.dock, name, nil) }
            for key in DesktopLayout.Key.allCases { write(key.dock ? store.dock : store.finder, key.id, nil) }
        }
        for _ in 0..<5 {
            for key in DesktopLayout.Key.allCases {
                let values = key == .orientation ? ["left", "default"] : ["true", "false", "default"]
                for next in values {
                    let base = try store.snapshot("현재")
                    var preview = base
                    preview.values[key.id] = next
                    #expect(try store.snapshot("승인 전").values == base.values)
                    var protected: DesktopLayout?
                    try store.restore(key, original: base, desired: preview) { protected = $0 }
                    #expect(protected?.values == base.values)
                    #expect(try store.snapshot("적용 후").values == preview.values)
                }
            }
        }
    }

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
