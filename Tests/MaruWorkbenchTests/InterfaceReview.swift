import AppKit
import SwiftUI
import Testing
@testable import MaruWorkbench

// Render app views, not the desktop. Only the explicit review target writes images.
@MainActor struct InterfaceReview {
    private func capture<V: View>(_ name: String, size: CGSize, dark: Bool, _ content: V) async throws {
        let view = NSHostingView(rootView: content.tint(.indigo).frame(width: size.width, height: size.height)
            .background(Color(nsColor: .windowBackgroundColor)))
        let window = NSWindow(contentRect: CGRect(origin: .zero, size: size), styleMask: [.borderless], backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        defer { window.close() }
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        window.contentView = view
        window.setFrameOrigin(NSPoint(x: -5000, y: -5000))
        window.orderFrontRegardless()
        // Let AppKit materialize list cells and SwiftUI preferences before capturing the backing store.
        await Task.yield()
        if name == "renewal-preview" { try await Task.sleep(for: .milliseconds(350)) }
        view.layoutSubtreeIfNeeded()
        window.displayIfNeeded()
        let rep = try #require(view.bitmapImageRepForCachingDisplay(in: view.bounds))
        view.cacheDisplay(in: view.bounds, to: rep)
        let png = try #require(rep.representation(using: .png, properties: [:]))
        let folder = URL(fileURLWithPath: "build/ui-review", isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try png.write(to: folder.appendingPathComponent(name + ".png"), options: .atomic)
    }

    @Test func incompleteUsageKeepsValidCountersWithoutInventingAverages() throws {
        let metric = try JSONDecoder().decode(RelayStatus.Metric.self, from: Data("""
        {"id":"local","runs":3,"completed":3,"input":null,"output":10,"cacheRead":2,"seconds":12,
         "downtime":0,"transfers":0,"retries":0,"interruptions":0,"recovered":0,"reviewed":0,"history":[],
         "models":[{"model":"a","runs":1,"completed":1,"input":null,"output":4,"cacheRead":2,"seconds":2},
                   {"model":"b","runs":2,"completed":2,"input":2,"output":6,"cacheRead":0,"seconds":10}]}
        """.utf8))
        #expect(metric.cacheShare == nil)
        #expect(metric.output == 10)
        #expect(metric.models.first?.tokensPerCompletion == nil)
        #expect(metric.models.last?.tokensPerCompletion == 4)
    }

    @Test func collaborationRequiresModelAccessEvenWithReportedUsage() throws {
        let account = try JSONDecoder().decode(RelayStatus.Account.self, from: Data("""
        {"id":"meta","name":"Meta Model API","plan":"","reason":"","manual":true,"ready":false,
         "catalogOnly":true,"models":["meta/muse-ember-1.1","meta/muse-wonder-1.0"],"windows":[],
         "collaborationModels":["meta/muse-ember-1.1"],"publicModels":["meta/muse-spark-1.3-contributor"],
         "workbenchUsage":{"answers":1,"requests":2,"input":10,"output":8,"cost":null,"priced":0}}
        """.utf8))
        var settings = RelaySettings(mode:"manual", enabled:true, automatic:false, localHelp:false, resetPriority:false,
            checkpoint:true, review:false, quiet:true, reserve:10, concurrency:3, providers:["meta"],
            roles:["lead":account.models[1]], fees:[:])
        #expect(settings.availableForAssignment(account, model: account.models[0]))
        #expect(!settings.availableForAssignment(account, model: account.models[1]))
        #expect(!settings.availableForAssignment(account, model: "meta/muse-spark-1.3-contributor"))
        #expect(settings.providerIssue([account]) != nil)
        settings.mode = "balanced"
        #expect(!settings.permits(account))
    }

    @Test(.enabled(if: ProcessInfo.processInfo.environment["MARU_UI_REVIEW"] == "1"))
    func review() async throws {
        _ = NSApplication.shared
        let suite = "WorkbenchReview-" + UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: suite))
        defer { defaults.removePersistentDomain(forName: suite) }
        let model = Model(), portfolio = Portfolio(), pins = WorkbenchPins(defaults: defaults)
        pins.toggle(WorkPage.operations.rawValue)
        pins.toggle(WorkPage.permissions.rawValue)
        let root = "/Example/개발 프로젝트"
        let projects = ["maru-workbench", "order-service", "egovframe-contribution-example", "design-system", "gateway-api", "payments"].enumerated().map { index, name in
            Inventory.Project(worktrees: [], worktreeError: false, id: name, group: ["personal", "si", "public"][index % 3],
                              name: name, path: root + "/" + name, branch: index == 2 ? "feature/quarterly-report-and-handover" : "main",
                              stack: [["Swift", "Python"], ["Java 21", "Spring Boot"], ["Java 17"]][index % 3],
                              notes: index == 2 ? ["Java 버전 확인 필요"] : [], stackKey: nil, attention: index == 2)
        }
        portfolio.snapshot = Inventory(projects: projects, active: [:], watch: nil)
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(suite)
        defer { try? FileManager.default.removeItem(at: directory) }
        let workspace = SprintStore(directory: directory)
        let operations = Operations()
        operations.plan = try ManagementTests.sample()
        let desk = CGSize(width: 1020, height: 740)
        let notice = OperationItem(id: "example", title: "예시 제품 보안 공지", status: "검토 후보", detail: "합성 자료 · 설치 빌드와 공급사 조건을 대조하세요.",
                                   warning: true, url: nil, revision: "1", count: nil,
                                   patch: .init(verdict: "영향 확인", product: "시험 Mac", version: "1.1", response: "검증 완료", note: "공급사 예시"))
        try await capture("renewal-patch", size: CGSize(width: 650, height: 860), dark: false,
                          NoticeEditor(item: notice, sprint: workspace) { _ in Issue.record("검토 중 저장 요청") })
        try await capture("renewal-monitor", size: CGSize(width: 620, height: 360), dark: true,
                          Form { IncidentMonitorSettings(heartbeat: "수집기 마지막 확인 · 09:00", deferred: 2) { Issue.record("검토 중 발송 요청") } }.formStyle(.grouped).defaultAppStorage(defaults))
        try await capture("renewal-storage", size: desk, dark: false, VolumeDeskView().environmentObject(workspace))
        try await capture("renewal-team", size: desk, dark: true, TeamRunView().environmentObject(workspace))
        try await capture("renewal-circuit", size: desk, dark: false, CircuitLabView())
        try await capture("renewal-book", size: desk, dark: false, BookPressView())
        try await capture("renewal-design", size: desk, dark: false, VisualWorkshop(project: directory.path))
        let device = DeviceDeskModel()
        device.mobile = DeskMobile(rows: [.init(id: "sample", device: "demo01", platform: "Android", route: "USB", title: "시험 기기", status: "연결됨", ready: true, disconnectable: false)], warnings: [], adb: true, scrcpy: true)
        try await capture("renewal-mobile", size: desk, dark: true, DeviceDeskMobile(model: device).padding())
        try await capture("renewal-skills", size: CGSize(width: 760, height: 520), dark: false, CapabilityPanel(project: nil, remoteModel: false))
        try await capture("renewal-remote-skills", size: desk, dark: true, CapabilityPanel(project: nil, remoteModel: true))
        try await capture("renewal-bookmarks", size: CGSize(width: 1060, height: 780), dark: true, BookmarkWorkspace())
        try await capture("renewal-cloud", size: CGSize(width: 560, height: 540), dark: true, CloudConnections())
        var pendingRelease = AgencyRelease(id: UUID(), draft: AgencyDraft(), files: [], date: Date())
        try pendingRelease.record(.uncertain, note: "응답 유실")
        defaults.set(90, forKey: "passwordReview.days")
        try await capture("renewal-security-review", size: CGSize(width: 600, height: 510), dark: false,
                          Form {
                              PasswordReviewSection()
                              Section("제출함") { ManualDispatchStatus(release: pendingRelease) }
                          }.formStyle(.grouped).defaultAppStorage(defaults))
        let source = ForgeInfo.Repository(id: 1, level: 30, name: "example/review", branch: "main", visibility: "public", readOnly: false)
        let info = ForgeInfo(host: "github.com", account: "review", base: "", revision: "", url: "https://github.com/example/review",
                             protected: nil, user: 1, source: source, target: source, tree: .init(key: "", branch: "review", sha: "", path: "/tmp"))
        let submission = ForgeSubmission(request: ForgeRequest(operation: "issue"), info: info, project: "/tmp", item: nil, intent: "기능 제안")
        try await capture("renewal-composer", size: CGSize(width: 700, height: 680), dark: false,
                          ForgeComposer(submission: submission, store: workspace, published: { _ in }))
        try await capture("renewal-folder", size: CGSize(width: 560, height: 230), dark: false,
                          Form { FolderViewSection(directory: FileManager.default.temporaryDirectory) }.formStyle(.grouped))
        try await capture("renewal-setup", size: CGSize(width: 850, height: 720), dark: false,
                          Form { GettingStarted(ops: Operations(), navigate: { _ in }, install: { _, _ in }) }.formStyle(.grouped))
        try await capture("renewal-agency", size: CGSize(width: 980, height: 820), dark: false, AgencyDocuments(project: projects[0]))
        let preview = try ArtifactFile(URL(fileURLWithPath: "specs/007-renewal/design/projects.png"))
        try await capture("renewal-preview", size: CGSize(width: 800, height: 600), dark: true, ArtifactPreview(file: preview))
        let management = MenuGroup.owner(of: WorkPage.management.rawValue)
        for compact in [false, true] {
            let navigation = VStack(alignment:.leading,spacing:12) {
                AgentNavigation(selection:.constant(WorkPage.cooperation.rawValue))
                Divider()
                let knowledge = MenuGroup.owner(of:WorkPage.knowledgeSources.rawValue)
                WorkbenchPicker(title:knowledge.title,routes:knowledge.routes,labels:knowledge.labels,
                                selection:.constant(WorkPage.knowledgeSources.rawValue))
            }.padding().dynamicTypeSize(compact ? .accessibility2 : .large)
            try await capture(compact ? "navigation-compact" : "navigation",
                              size:CGSize(width:compact ? 470 : 1100,height:260),dark:compact,navigation)
            let panel = VStack(spacing: 0) {
                WorkbenchPicker(title: management.title, routes: management.routes, labels: management.labels, selection: .constant(management.id))
                    .padding(12)
                Divider()
                Form {
                    ManagementOverview(ops: operations, store: workspace, office: OfficeModel(), navigate: { model.navigate($0) })
                        .environmentObject(model)
                }.formStyle(.grouped)
            }.dynamicTypeSize(compact ? .accessibility2 : .large)
            try await capture(compact ? "management-compact" : "management", size: CGSize(width: compact ? 470 : 930, height: 825), dark: compact, panel)
        }
        let now = Date()
        let sprint = Sprint(title: "로그인 경험 개선", goal: "오류 재현부터 복구까지", start: now, end: now.addingTimeInterval(604800))
        let task = SprintTask(sprintID: sprint.id, project: projects[0].path, title: "인증 오류 재현", next: "만료된 인증으로 복구 화면 확인")
        let block = SprintBlock(taskID: task.id, start: now.addingTimeInterval(1800), end: now.addingTimeInterval(3600), reminder: now.addingTimeInterval(1200))
        let note = SprintNote(project: task.project, sprintID: sprint.id, kind: "계획서", revisions: [SprintRevision(title: "점검 계획", body: "재로그인 전후의 상태와 오류 안내를 비교한다.")])
        try #require(workspace.update { data in
            data.sprints = [sprint]; data.tasks = [task]; data.blocks = [block]; data.notes = [note]
        })
        workspace.selectedSprint = sprint.id; workspace.selectedTask = task.id; workspace.selectedNote = note.id
        workspace.evidenceIDs = [note.id]
        let panel = CGSize(width: 760, height: 740)
        for part in SprintSection.allCases {
            workspace.section = part
            try await capture("sprint-\(part)", size: panel, dark: part == .notes,
                Form { SprintDashboard(store: workspace, projects: projects, navigate: { _ in }) }
                    .formStyle(.grouped).environmentObject(model).environmentObject(workspace))
        }
        try await capture("mac-preferences", size: panel, dark: false,
                          Form { MacPreferencesPanel(navigate: { _ in }) }.formStyle(.grouped).environmentObject(model))
        try await capture("sprint-services", size: panel, dark: true,
                          Form { SprintServices(store: workspace, projects: projects) }.formStyle(.grouped))
        try await capture("sprint-calendar", size: panel, dark: false,
                          Form { SprintCalendarPanel(store: workspace) }.formStyle(.grouped))
        portfolio.favorites = [projects[0].path, projects[2].path]
        portfolio.recent = []; portfolio.landing = [:]
        model.report = "# 이 Mac\n\n09:30\n| 항목 | 상태 |\n| --- | --- |\n| SIP | 활성 |\n| FileVault | 조회 불가 |\n| Gatekeeper | 활성 |\n| macOS 수신 방화벽 | 비활성 |"
        let artwork = try #require(NSImage(contentsOfFile: "Resources/AppIcon.icns"))
        for compact in [false, true] {
            let size = compact ? CGSize(width: 810, height: 540) : CGSize(width: 1120, height: 740)
            let group = MenuGroup.owner(of: 18)
            let browser = NavigationSplitView {
                WorkbenchSidebar(model: model, portfolio: portfolio, pins: pins, artwork: artwork, open: { model.navigate($0, path: $1) })
            } detail: {
                VStack(alignment: .leading, spacing: 0) {
                    WorkbenchPicker(title: group.title, routes: group.routes, labels: group.labels, selection: .constant(18))
                        .padding(.horizontal, 20).padding(.vertical, 12)
                    Divider()
                    PortfolioBrowser(model: portfolio, root: root, selectionRoute: 18, navigate: { model.navigate($0, path: $1) }, create: { model.navigate(15) })
                }
            }
            try await capture(compact ? "compact" : "projects", size: size, dark: compact, browser)
        }
        let metrics = LLMRuntimeMetrics(loaded:true,parameters:"8B",quantization:"Q4_K_M",context:8192,
            memory:5_368_709_120,input:6249,output:1802,tps:38.4,active:0,source:"테스트 서버")
        let benchmark = LLMBenchmark(samples:[
            .init(input:16,output:64,seconds:2.5,tps:25.6,decodeTPS:32),
            .init(input:16,output:64,seconds:2,tps:32,decodeTPS:nil),
            .init(input:16,output:64,seconds:2,tps:32,decodeTPS:36)],
            usage: LLMTokenUsage(requests:3,input:48,output:192))
        #expect(benchmark.average(\.decodeTPS) == 34)
        try await capture("llm", size: CGSize(width: 510,height: 530), dark: true, Form {
            Section("벤치마크 표시 예시") { LLMModelReport(metrics:metrics,usage:benchmark.usage,benchmark:benchmark) }
        }.formStyle(.grouped))
        try await capture("agents", size: CGSize(width: 470,height: 360), dark:false, Form {
            Section("관리형 OMP") { ManagedLaunchCard(recent:false,ready:true) {} }
            Section("Herdr 공간") {
                HerdrLaunchControls(space:"개인 · maru-workbench", working:1, personal:true, ready:true,
                                    openShell:{}, openOMP:{})
            }
        }.formStyle(.grouped))
        let assignments = ["lead":"openai-codex/gpt-6.3-astra", "worker":"github-copilot/gpt-5",
                           "review":"anthropic/claude-sonnet-4", "scout":"off"]
        let config = RelaySettings(mode:"manual", enabled:true, automatic:false, localHelp:false, resetPriority:false,
            checkpoint:true, review:false, quiet:true, reserve:10, concurrency:3, providers:["codex","copilot","claude"],
            roles:assignments, fees:[:])
        let accounts = try [("codex","Codex","lead"),("copilot","GitHub Copilot","worker"),("claude","Claude","review")].map { id,name,role in
            let data = try JSONSerialization.data(withJSONObject:["id":id,"name":name,"plan":"", "reason":"한도 미제공",
                "ready":false,"manual":true,"windows":[],"models":[try #require(assignments[role])],
                "collaborationModels":[try #require(assignments[role])]] as [String:Any])
            return try JSONDecoder().decode(RelayStatus.Account.self,from:data)
        }
        let quota = try JSONDecoder().decode(RelayStatus.Account.self, from: Data("""
        {"id":"antigravity","name":"Antigravity CLI","plan":"Google AI Pro","ready":true,
         "reason":"모델별 구독 잔여량 확인","remaining":80,"reset":1800000000,
         "models":["antigravity-cli/gemini-3.8-flash","antigravity-cli/claude-opus-5-5","antigravity-cli/claude-sonnet-5-5"],
         "collaborationModels":["antigravity-cli/gemini-3.8-flash","antigravity-cli/claude-opus-5-5","antigravity-cli/claude-sonnet-5-5"],
         "windows":[{"model":"antigravity-cli/gemini-3.8-flash","label":"Gemini","unit":"percent","remaining":80},
                    {"model":"antigravity-cli/claude-opus-5-5","label":"Claude","unit":"percent","remaining":10}]}
        """.utf8))
        var enabled = config
        enabled.providers.append(quota.id)
        #expect(enabled.availableForAssignment(quota, model: quota.models[0]))
        #expect(!enabled.availableForAssignment(quota, model: quota.models[1]))
        #expect(!enabled.availableForAssignment(quota, model: quota.models[2]))
        try await capture("antigravity-quota",size:CGSize(width:480,height:230),dark:true,Form {
            Section("구독과 사용량") { RelayAccountSection(account:quota,settings:enabled,metric:nil) }
        }.formStyle(.grouped))
        var limited = accounts[1]
        limited.rejected = ["github-copilot/gpt-6-luna-1m"]
        try await capture("model-rejection",size:CGSize(width:480,height:240),dark:true,Form {
            Section("구독과 사용량") { RelayAccountSection(account:limited,settings:config,metric:nil) }
        }.formStyle(.grouped))
        try await capture("collaboration",size:CGSize(width:550,height:740),dark:true,Form {
            RelayPolicyForm(saved:config,accounts:accounts) { _ in }
        }.formStyle(.grouped))
        let project = projects[2]
        let summary = ProjectSummary(tasks: 3, todos: 2, ready: 3, required: 4, commands: 2, pending: nil, warnings: [])
        let detail = VStack(spacing: 0) {
            ProjectHeader(project: project, route: 0, favorite: true, toggleFavorite: { portfolio.star(project) }, navigate: { model.navigate($0, path: $1) })
            Divider()
            Form { ProjectPulse(summary: summary, open: { model.navigate($0, path: project.path) }) }.formStyle(.grouped)
        }
        try await capture("detail", size: CGSize(width: 560, height: 420), dark: false, detail)
        try await capture("security", size: CGSize(width: 560, height: 500), dark: false, Form { SystemProtection(model: model) }.formStyle(.grouped))
        model.command = "환경 점검"
        try await capture("search", size: CGSize(width: 560, height: 490), dark: true,
                          WorkbenchPalette(model: model, pins: pins).environmentObject(workspace).environmentObject(model))
        try await capture("network-review", size: CGSize(width: 530, height: 420), dark: false,
                          ActionRehearsal(route: 2, query: "네트워크가 느려요").environmentObject(model))
        try await capture("change-review", size: CGSize(width: 530, height: 450), dark: true,
                          ActionRehearsal(route: WorkPage.macPreferences.rawValue, query: "autohide").environmentObject(model))
    }
}
