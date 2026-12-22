import Foundation
import Testing
@testable import MaruWorkbench

struct ProjectFlowTests {
    @Test @MainActor func pinsSurviveRelaunchWithoutProjectPathsOrInvalidDestinations() throws {
        let suite = "WorkbenchPins-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        defaults.set([19, 19, 15, -1, 9999, WorkPage.operations.rawValue], forKey: "pinnedScreens")
        let pins = WorkbenchPins(defaults: defaults)
        #expect(pins.routes == [19, WorkPage.operations.rawValue])
        #expect(MenuGroup.context(19) != MenuGroup.context(WorkPage.operations.rawValue))
        pins.toggle(19)
        pins.toggle(15)
        pins.toggle(ProjectSection.tasks)
        let restored = WorkbenchPins(defaults: defaults)
        #expect(restored.routes == [WorkPage.operations.rawValue, ProjectSection.tasks])
        let model = Model()
        model.navigate(restored.routes[1])
        #expect(model.projectPath == nil && !model.creating)
        model.navigate(0, path: "/example/a")
        model.navigate(restored.routes[1])
        #expect(model.projectPath == "/example/a")
    }

    @Test @MainActor func paletteDoesNotOpenStaleSelection() {
        let model = Model()
        model.navigate(12, path: "/example/비공개 프로젝트")
        model.navigate(18)
        model.showPalette()
        #expect(model.searchRoutes.first == 12)
        model.moveCursor(4)
        model.command = "운영환경 백업"
        // A service mentioning backups is still discoverable, but Return must open the backup screen.
        #expect(model.searchRoutes.first == WorkPage.backup.rawValue)
        #expect(model.searchRoutes.contains(35))
        #expect(model.cursor == 0)
        model.command = "비공개 프로젝트"
        #expect(model.searchRoutes.isEmpty)
        model.command = "  "
        model.navigate(model.searchRoutes[0])
        #expect(model.projectPath == nil && !model.palette)
    }
    @Test @MainActor func projectSurvivesContextualToolsButNotGlobalNavigation() {
        let model = Model()
        model.navigate(12, path: "/example/a")
        model.navigate(11)
        model.navigate(WorkPage.permissions.rawValue)
        model.navigate(WorkPage.spaces.rawValue)
        #expect(model.projectPath == "/example/a")
        model.navigate(ProjectSection.tests, path: "/example/b")
        model.travel(back: true)
        #expect(model.projectPath == "/example/a")
        model.travel(back: false)
        #expect(model.projectPath == "/example/b")
        model.navigate(18)
        model.navigate(7)
        #expect(model.projectPath == nil)
    }

    @Test func nextActionDoesNotMistakeMissingResultsForSuccess() {
        func route(_ ready: Int?, _ tasks: Int?, _ commands: Int) -> Int {
            ProjectSummary(tasks: tasks, todos: 0, ready: ready, required: 2, commands: commands,
                           pending: nil, warnings: []).next.route
        }
        #expect(route(nil, 0, 2) == 12)
        #expect(route(1, 1, 2) == 12)
        #expect(route(2, nil, 2) == ProjectSection.tasks)
        #expect(route(2, 1, 2) == ProjectSection.tasks)
        #expect(route(2, 0, 2) == ProjectSection.tests)
        #expect(route(2, 0, 0) == 16)
    }
}
