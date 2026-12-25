import Testing
@testable import MaruWorkbench

struct ProjectFavoriteTests {
    @Test @MainActor func favoritesStayWithTheirOriginalFolderWhenTheRootChanges() {
        func project(_ root:String) -> Inventory.Project {
            Inventory.Project(worktrees: [], worktreeError: false, id: "personal/api", group: "personal",
                              name: "api", path: root + "/personal/api", branch: "main", stack: [], notes: [],
                              stackKey: nil, attention: false)
        }
        let original = project("/one"), replacement = project("/two")
        let model = Portfolio()
        model.favorites = Portfolio.favoritePaths([original.id, original.path])
        #expect(model.favorites == [original.path])
        model.recent = [replacement.path, original.path]
        model.scope = "star"
        model.snapshot = Inventory(projects: [original], active: [:], watch: nil)
        #expect(model.matches == [original])
        #expect(model.recentProjects.isEmpty)
        model.snapshot = Inventory(projects: [replacement], active: [:], watch: nil)
        #expect(model.starredProjects.isEmpty)
        #expect(model.matches.isEmpty)
        #expect(model.recentProjects == [replacement])
        model.snapshot = Inventory(projects: [original], active: [:], watch: nil)
        #expect(model.starredProjects == [original])
    }
}
