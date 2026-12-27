import Foundation
import Testing
@testable import MaruWorkbench

@MainActor struct ProjectSheetTests {
    private struct Timeout: Error {}

    private func wait(_ model: ProjectSheetModel, _ predicate: () -> Bool) async throws {
        let deadline = ContinuousClock.now.advanced(by: .seconds(10))
        while !predicate() {
            if ContinuousClock.now > deadline {
                if case .error(let error) = model.step { Issue.record("작업표: \(error)") }
                if let error = model.statusError { Issue.record("상태: \(error)") }
                throw Timeout()
            }
            try await Task.sleep(for: .milliseconds(25))
        }
    }

    private func fixture(_ body: (ProjectSheetModel, URL, () -> ProjectSheetModel) async throws -> Void) async throws {
        let url = FileManager.default.temporaryDirectory.resolvingSymlinksInPath().appendingPathComponent(UUID().uuidString)
        let folder = url.appendingPathComponent("주문 프로젝트")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        let key = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: key))
        defer {
            defaults.removePersistentDomain(forName: key)
            try? FileManager.default.removeItem(at: url)
        }
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .deletingLastPathComponent().appendingPathComponent("Sources/CLI/sheet.py")
        let make = { ProjectSheetModel(defaults: defaults) { SheetClient(scriptURL: script, home: url) } }
        let model = make()
        model.appear()
        defer { model.disappear() }
        try await body(model, folder, make)
    }

    private func select(_ model: ProjectSheetModel, _ folder: URL) async throws {
        model.inventory(folder.path)
        try await wait(model) { !model.scanning && !model.reconciling }
        let item = try #require(model.choices?.candidates.first)
        model.choose(item)
    }

    private func review(_ model: ProjectSheetModel) async throws -> String {
        model.prepare()
        try await wait(model) { if case .checking = model.step { return false }; return true }
        guard case .checked(let report) = model.step else { throw Timeout() }
        try #require(report.readiness == "ready")
        model.review()
        try await wait(model) { if case .planning = model.step { return false }; return true }
        guard case .review(let plan) = model.step else { throw Timeout() }
        return plan.planId
    }

    @Test func inspectionAndCancelledOrStalePlanCannotImportProject() async throws {
        try await fixture { model, folder, make in
            let marker = folder.appendingPathComponent("imported")
            let test = folder.appendingPathComponent("test_orders.py")
            try "from pathlib import Path\nPath('imported').touch()\n".write(to: test, atomically: true, encoding: .utf8)
            try await select(model, folder)
            let cancelled = try await review(model)
            model.discardReview()
            model.approve(cancelled)
            #expect(!model.submitting && model.run == nil)
            let stale = try await review(model)
            try "from pathlib import Path\nPath('imported').touch()\n# changed\n".write(to: test, atomically: true, encoding: .utf8)
            model.approve(stale)
            try await wait(model) { !model.submitting && !model.reconciling }
            guard case .error = model.step else { Issue.record("변경된 계획을 거절하지 않았습니다."); return }
            #expect(!FileManager.default.fileExists(atPath: marker.path))
            #expect(model.run == nil)
            #expect(make().bookmarks.isEmpty)
            let selected = try #require(model.selection)
            model.remember(selected)
            let restored = make()
            let recent = try #require(restored.bookmarks.first)
            try FileManager.default.moveItem(at: folder, to: folder.appendingPathExtension("old"))
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
            try "pass".write(to: test, atomically: true, encoding: .utf8)
            restored.inventory(recent.projectPath, reopening: recent)
            try await wait(restored) { !restored.scanning }
            #expect(restored.selection == nil)
            restored.forget(recent)
            #expect(make().bookmarks.isEmpty)
            #expect(FileManager.default.fileExists(atPath: test.path))
        }
    }

    @Test func oneApprovalSurvivesClosingWindowAndReopeningDoesNotExecuteAgain() async throws {
        try await fixture { model, folder, make in
            let test = folder.appendingPathComponent("test_orders.py")
            try """
            import unittest, time
            class Orders(unittest.TestCase):
                def test_one(self):
                    with open('calls', 'a') as marker: marker.write('1')
                    time.sleep(0.45)
                @unittest.skip('unavailable')
                def test_two(self): pass
            """.write(to: test, atomically: true, encoding: .utf8)
            try await select(model, folder)
            let plan = try await review(model)
            model.approve(plan)
            model.approve(plan)
            try await wait(model) { !model.submitting }
            let id = try #require(model.run?.runId)
            model.disappear()
            let restored = make()
            restored.appear()
            defer { restored.disappear() }
            try await wait(restored) { restored.run?.terminationConfirmed == true }
            #expect(restored.run?.runId == id)
            #expect(restored.run?.outcome == "passed")
            #expect(restored.run?.counts?.passed == 1)
            #expect(restored.run?.counts?.skipped == 1)
            #expect(restored.currentRun == nil)
            try await select(restored, folder)
            #expect(restored.previous?.runId == id)
            #expect(try String(contentsOf: folder.appendingPathComponent("calls"), encoding: .utf8) == "1")
        }
    }
}
