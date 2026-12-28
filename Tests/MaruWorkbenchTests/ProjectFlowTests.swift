import Foundation
import Testing
@testable import MaruWorkbench

struct ProjectFlowTests {
    @Test @MainActor func reopenOnlyInventoryProjectsAndRespectNewNavigation() throws {
        let name = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: name))
        defer { defaults.removePersistentDomain(forName: name) }
        let path = "/example/private"
        Model(defaults: defaults).navigate(ProjectSection.tests, path: path)
        let resumed = Model(defaults: defaults)
        resumed.resumeProject(["/other", path])
        #expect(resumed.tab == ProjectSection.tests)
        #expect(resumed.projectPath == path)
        let removed = Model(defaults: defaults)
        removed.resumeProject(["/other"])
        #expect(removed.projectPath == nil)
        resumed.navigate(0, path: path)
        let redirected = Model(defaults: defaults)
        redirected.navigate(7)
        redirected.resumeProject([path])
        #expect(redirected.tab == 7)
    }
    @Test @MainActor func runningProjectSurvivesNavigationAndRejectsDuplicateApproval() async throws {
        let model = Model(), runs = ProjectRuns()
        let path = "/example/a"
        model.navigate(ProjectSection.tests, path: path)
        let first = try #require(runs.start(path, command: "swift test") {
            ProjectCommandResult(status: "실패", command: "swift test", code: 1, seconds: 1)
        })
        model.navigate(18)
        let other = try #require(runs.start("/example/b", command: "make") { throw CocoaError(.fileReadNoPermission) })
        runs.clearCompleted()
        model.travel(back: true)
        let restored = try #require(model.projectPath)
        #expect(runs.latest(restored)?.running == true)
        let duplicate = runs.start(path, command: "swift build") { throw CocoaError(.fileReadUnknown) }
        #expect(duplicate == nil)
        await first.value
        await other.value
        #expect(runs.latest(path)?.status == "실패")
        #expect(runs.latest("/example/b")?.status == "실행 오류")
        let next = try #require(runs.start(path, command: "swift build") {
            ProjectCommandResult(status: "성공", command: "swift build", code: 0, seconds: 1)
        })
        runs.clearCompleted()
        #expect(runs.entries.map(\.path) == [path])
        await next.value
        #expect(runs.latest(path)?.status == "성공")
    }

    @Test func projectRunPreservesChildCodeAndDuration() throws {
        let cases: [(Int32, String, Int)] = [
            (0, "성공", 0), (2, "실패", 7), (2, "시간 초과 · 5분 후 중단", -9)
        ]
        for (exit, status, code) in cases {
            let data = Data(#"{"status":"\#(status)","command":"make test","code":\#(code),"seconds":1.25}"#.utf8)
            let output = try commandOutput(data, status:exit, detail:true, projectRun:true)
            let result = try JSONDecoder().decode(ProjectCommandResult.self, from:output)
            #expect(result.status == status)
            #expect(result.code == code)
            #expect(result.seconds == 1.25)
            #expect(result.succeeded == (exit == 0))
        }
    }

    @Test func projectRunDoesNotSwallowApprovalOrOtherCommandErrors() {
        let message = "다시 점검하고 승인하세요."
        for (status, projectRun, detail) in [(Int32(1), true, true), (2, false, true), (2, false, false)] {
            do {
                _ = try commandOutput(Data(message.utf8), status:status, detail:detail, projectRun:projectRun)
                Issue.record("명령 오류를 정상 결과로 처리했습니다.")
            } catch {
                let failure = error as NSError
                #expect(failure.domain == "MARU")
                #expect(failure.code == Int(status))
                #expect(failure.localizedDescription == (detail ? message : "명령 실행 실패"))
            }
        }
    }

    @Test func activityDoesNotExposeUnknownCommandsOrDoubleCountBuilds() {
        let monitor = PerformanceMonitor()
        monitor.started("private argument", projectRun: false)
        monitor.started("project-check", projectRun: true)
        monitor.started("project-check", projectRun: false)
        #expect(monitor.activeCommands == ["기타 명령": 1, "project-check": 1])
        monitor.finished("project-check", projectRun: true, seconds: 0)
        #expect(monitor.activeCommands["project-check"] == 1)
        monitor.finished("project-check", projectRun: false, seconds: 0)
        monitor.finished("private argument", projectRun: false, seconds: 0)
        #expect(monitor.activeCommands.isEmpty)
    }

    @Test @MainActor func paletteScopeDisambiguatesIdenticalScreenNames() {
        let model = Model()
        model.showPalette()
        model.command = "점검 기록"
        model.moveCursor(2)
        model.searchScope = "운영환경"
        #expect(model.cursor == 0)
        #expect(model.searchRoutes == [WorkPage.operationsLog.rawValue])
        model.searchScope = "LLM 환경"
        #expect(model.searchRoutes == [WorkPage.llmLog.rawValue])
        model.searchScope = "에이전트"
        #expect(model.searchRoutes.isEmpty)
        model.command = ""
        #expect(model.searchRoutes.contains(20) && !model.searchRoutes.contains(41))
        model.showPalette()
        #expect(model.searchScope.isEmpty && model.searchRoutes.contains(18))
    }

    @Test @MainActor func legacyManagementPinsAndSearchOpenTheSameDetails() throws {
        let suite = "ManagementPins-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        let old = [(10,"설치 및 복원"),(28,"서버 도구 복원"),(5,"필수 저장소"),(25,"조직 정책"),
                   (59,"초기 설정 마법사"),(60,"앱 관리"),(68,"이 Mac 설정")]
        defaults.set(old.map { $0.0 },forKey:"pinnedScreens")
        let pins = WorkbenchPins(defaults:defaults)
        let model = Model()
        let management = MenuGroup.owner(of: WorkPage.management.rawValue)
        model.navigate(management.id)
        #expect(model.tab == WorkPage.management.rawValue)
        #expect(management.routes.first == management.id)
        #expect(old.allSatisfy { route, _ in route == 25 || management.routes.contains(MenuGroup.parent(route)) })
        #expect(pins.routes == old.map { $0.0 })
        for (route,term) in old {
            model.showPalette()
            model.command = term
            #expect(model.searchRoutes.first == route)
            #expect(MenuGroup.scope(route) == (route == 25 ? "보안":"관리"))
            #expect(MenuGroup.parent(route) == (route == 59 ? 10:route))
        }
        #expect(MenuGroup.matches("개발 환경").first == 10)
        model.navigate(5,repository:"chezmoi-dotfiles")
        model.navigate(28)
        #expect(model.repository == nil)
        model.travel(back:true)
        #expect(model.tab == 5 && model.repository == "chezmoi-dotfiles")
        model.travel(back:true)
        #expect(model.tab == management.id && model.repository == nil)
        model.travel(back:false)
        #expect(model.repository == "chezmoi-dotfiles")
    }

    @Test @MainActor func legacyAgentDestinationsSurviveHistoryAndRelaunch() throws {
        let suite = "AgentRoutes-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName:suite))
        defer { defaults.removePersistentDomain(forName:suite) }
        let old = [7,63,64,20,61,62,26,27]
        defaults.set(old,forKey:"pinnedScreens")
        let pins = WorkbenchPins(defaults:defaults)
        #expect(pins.routes == old)
        #expect(Set(MenuGroup.matches("에이전트")).isSuperset(of:old))
        let model = Model(defaults:defaults)
        model.navigate(ProjectSection.tests,path:"/example/private")
        for route in pins.routes {
            model.navigate(route)
            #expect(model.projectPath == "/example/private")
            #expect(MenuGroup.owner(of:route).title == "LLM 환경")
            #expect(MenuGroup.sidebarID(route) == WorkPage.macLLM.rawValue)
            #expect(MenuGroup.context(route).hasPrefix("LLM 환경 → 로컬 LLM → 에이전트 → "))
            let restored = Model(defaults:defaults)
            #expect(restored.tab == route && restored.projectPath == nil)
            model.navigate(WorkPage.remoteLLM.rawValue)
            let home = Model(defaults:defaults)
            // 홈은 스프린트(오늘)가 기본이지만, 재시작 시 마지막 에이전트 라우트를 복원한다.
            #expect(home.tab == Model.home)
            home.selectEnvironment(.macLLM)
            home.navigateMenu(MenuGroup.agent.id)
            #expect(home.tab == route)
            model.travel(back:true)
            #expect(model.tab == route && model.projectPath == "/example/private")
        }
        model.navigate(7)
        #expect(model.tab == 7)
        model.travel(back:true)
        model.navigateMenu(MenuGroup.agent.id)
        #expect(model.tab == 27)
    }

    @Test @MainActor func menuShortcutsAndKnowledgeSearchReachDistinctDestinations() throws {
        let shortcuts = MenuGroup.shortcuts
        #expect(!MenuGroup.workspaces.contains { $0.id == MenuGroup.agent.id })
        let model = Model()
        for (key,id) in [("3",65),("4",7),("5",2),("6",8),("7",70),("8",WorkPage.knowledgeSearch.rawValue)] {
            let matches = shortcuts.filter { $0.shortcut == Character(key) }
            #expect(matches.count == 1)
            let item = try #require(matches.first)
            model.navigateMenu(item.id)
            #expect(model.tab == id)
        }
        // 지식관리시스템은 "지식·판단" 그룹으로 통합되었다. 검색 스코프는 그룹 이름이 아니라 경로로 찾는다.
        model.searchScope = "지식·판단"
        for (index,label) in ["통합 검색","자료 보관함","저장소","색인 작업"].enumerated() {
            model.command = label
            #expect(model.searchRoutes == [MenuGroup.knowledgeRoutes[index]])
        }
        model.searchScope = "LLM 환경"
        model.command = "최적화와 평가"
        #expect(model.searchRoutes == [26,27])
    }

    @Test @MainActor func environmentHistoryKeepsIndependentAgentPages() throws {
        let name = "Environment-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName:name))
        defer { defaults.removePersistentDomain(forName:name) }
        let model = Model(defaults:defaults)
        model.navigate(7,path:"/project")
        model.selectEnvironment(.remoteLLM)
        #expect(model.tab == 7 && model.remoteLLM)
        model.travel(back:true)
        #expect(model.tab == 7 && !model.remoteLLM)
        model.travel(back:false)
        #expect(model.remoteLLM && model.projectPath == "/project")
        model.navigate(61)
        model.selectEnvironment(.macLLM)
        #expect(model.tab == 7 && !model.remoteLLM)
        model.navigate(20)
        model.selectEnvironment(.remoteLLM)
        #expect(model.tab == 61 && model.projectPath == "/project")
        let restored = Model(defaults:defaults)
        #expect(restored.remoteLLM && restored.tab == 61 && restored.projectPath == nil)
        restored.selectEnvironment(.macLLM)
        #expect(restored.tab == 20)
        restored.navigate(WorkPage.llm.rawValue)
        restored.navigateMenu(MenuGroup.agent.id)
        #expect(restored.remoteLLM && restored.tab == 61)
    }

    @Test func registrationSeparatesLocalPortsFromRemoteTunnels() {
        #expect(!RegistrationScope.isRemote("localhost:11434"))
        #expect(!RegistrationScope.isRemote(" http://127.0.0.1:1234/v1 "))
        #expect(RegistrationScope.isRemote("127.0.0.1:18765"))
        #expect(RegistrationScope.isRemote("https://localhost:18765/v1"))
        #expect(RegistrationScope.isRemote("100.80.1.2:8080"))
    }

    @Test func llmNavigationKeepsRegistrationAndInspectionSeparate() throws {
        let local = WorkPage.macLLM.rawValue, remote = WorkPage.remoteLLM.rawValue
        #expect(MenuGroup.owner(of: remote).id == local)
        #expect(MenuGroup.owner(of: 20).id == local)
        #expect(MenuGroup.matches("에이전트 모델 관리").first == 20)
        #expect(MenuGroup.matches("Herdr").first == WorkPage.spaces.rawValue)
        #expect(MenuGroup.matches("OMP").contains(7))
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

    @Test @MainActor func projectFiltersUseOwnershipWithoutGrantingPersonalPermissions() {
        let model = Portfolio()
        let projects = ["public","si","personal"].map { group in
            Inventory.Project(worktrees: [],worktreeError:false,id:"personal/"+group,group:group,
                name:group,path:"/example/"+group,branch:"main",stack:[],notes:[],stackKey:nil,
                attention:false,storageGroup:group == "personal" ? "si" : "personal")
        }
        model.snapshot = Inventory(projects:projects,active:[:],watch:nil)
        for (item,title) in zip(projects,["기여","업무","개인"]) {
            model.scope = item.group
            #expect(model.matches == [item])
            #expect(item.scope == title)
            #expect(!item.personalAllowed)
        }
    }

    @Test @MainActor func sidebarKeepsFiveMostRecentProjects() {
        let items = (1...6).map { n in
            Inventory.Project(worktrees: [], worktreeError: false, id: "p\(n)", group: "personal", name: "p\(n)",
                              path: "/example/p\(n)", branch: "main", stack: [], notes: [], stackKey: nil, attention: false)
        }
        let model = Portfolio()
        model.favorites = []
        model.snapshot = Inventory(projects: items, active: [:], watch: nil)
        model.recent = items.reduce([]) { Portfolio.updated($0, $1.path) }
        #expect(model.recentProjects.map(\.id) == ["p6", "p5", "p4", "p3", "p2"])
        model.recent = Portfolio.updated(model.recent, items[2].path)
        #expect(model.recentProjects.map(\.id) == ["p3", "p6", "p5", "p4", "p2"])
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
        model.favorites = [c.path]
        #expect(model.starredProjects == [c])
        #expect(model.recentProjects == [a])
        #expect(model.matches == [c, a, b])
        model.search = "api"
        model.ordering = .attention
        #expect(model.matches == [b, a])
        model.ordering = .name
        #expect(model.matches == [a, b])
        model.favorites = [a.path]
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
