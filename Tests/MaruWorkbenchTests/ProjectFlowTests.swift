import Foundation
import Testing
@testable import MaruWorkbench

struct ProjectFlowTests {
    @Test func llmNavigationKeepsRegistrationAndInspectionSeparate() throws {
        let local = WorkPage.macLLM.rawValue, remote = WorkPage.remoteLLM.rawValue
        #expect(MenuGroup.owner(of: remote).id == local)
        #expect(MenuGroup.owner(of: 20).title == "에이전트")
        #expect(MenuGroup.matches("원격 LLM").first == remote)
        #expect(MenuGroup.matches("로컬 LLM 환경").first == local)
        #expect(ToolArea.containing(local) == nil && ToolArea.containing(remote) == nil)
        let json = #"[{"base":"http://127.0.0.1:8080/v1","transport":"loopback","models":["a"]},{"base":"http://127.0.0.1:18765/v1","transport":"tunnel","models":["b"]},{"base":"http://100.80.1.2:8080/v1","transport":"tailscale","models":["c"]}]"#
        let endpoints = try JSONDecoder().decode([LLMEndpoint].self, from: Data(json.utf8))
        #expect(endpoints.filter(\.remote).flatMap(\.models) == ["b","c"])
        #expect(endpoints.filter { !$0.remote }.flatMap(\.models) == ["a"])
    }

    @Test func environmentChangesPreserveCommonToolsAndFallBackForMissingOnes() {
        for group in [[3,30,36],[11,31,37],[47,29,35],[13,33,38],[14,34,39],[49,51,56]] {
            for source in group {
                for (area, expected) in zip(ToolArea.tools, group) {
                    #expect(area.destination(from: source) == expected)
                }
            }
        }
        #expect(ToolArea.execution.destination(from: 48) == 32)
        #expect(ToolArea.development.destination(from: 32) == 48)
        #expect(ToolArea.operations.destination(from: 32) == ToolArea.operations.overview)
        #expect(ToolArea.execution.destination(from: 55) == ToolArea.execution.overview)
        #expect(ToolArea.development.destination(from: 50) == ToolArea.development.overview)
    }

    @Test @MainActor func sidebarAndSortFollowInventoryChangesWithoutLosingFilters() {
        func project(_ name: String, attention: Bool = false) -> Inventory.Project {
            Inventory.Project(worktrees: [], worktreeError: false, id: name, group: "personal", name: name,
                              path: "/example/" + name, branch: "main", stack: [], notes: [], stackKey: nil, attention: attention)
        }
        let a = project("api-2"), b = project("api-10", attention: true), c = project("web")
        let model = Portfolio()
        model.snapshot = Inventory(projects: [a, b, c], active: [:], watch: nil)
        model.recent = [c.path, "/missing", a.path]
        model.favorites = [c.id]
        #expect(model.starredProjects == [c])
        #expect(model.recentProjects == [a])
        #expect(model.matches == [c, a, b])
        model.search = "api"
        model.ordering = .attention
        #expect(model.matches == [b, a])
        model.ordering = .name
        #expect(model.matches == [a, b])
        model.favorites = [a.id]
        #expect(model.recentProjects == [c])
        model.snapshot = Inventory(projects: [b], active: [:], watch: nil)
        #expect(model.starredProjects.isEmpty && model.recentProjects.isEmpty)
        #expect(model.matches == [b])
    }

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
