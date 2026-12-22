import Testing
@testable import MaruWorkbench

struct ProjectFlowTests {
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
