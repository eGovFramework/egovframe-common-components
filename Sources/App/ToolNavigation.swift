import SwiftUI

// App-only routes follow the CLI and project routes; keep existing saved project IDs stable.
enum WorkPage: Int, CaseIterable {
    case remote = 46, services, jars, developmentLog, execution, executionLog, operations, monitor, notify, backup, operationsLog, llm, llmLog, setup, app
    case usage, cooperation, spaces, permissions
    case macLLM, remoteLLM
    case sprint, macPreferences, connectors
    case management, peers
    case knowledgeSearch, knowledgeLibrary, knowledgeSources, knowledgeJobs
    case expert, expertHistory, expertRules
    case serviceHealth, protection, incidentLog, accessPolicy, volumeDesk, deviceDesk
    case teamRun, circuitLab, visualReview, bookPress
    var title: String {
        switch self {
        case .remote: return "원격 저장소"
        case .services: return "서비스"
        case .jars: return "eGovFrame JAR"
        case .developmentLog,.executionLog,.operationsLog,.llmLog: return "점검 기록"
        case .execution,.operations,.llm: return "환경 점검"
        case .monitor: return "모니터링"
        case .notify: return "운영 소통"
        case .backup: return "백업 및 복구"
        case .setup: return "초기 설정 마법사"
        case .app: return "앱 업데이트·복구"
        case .management: return "환경 개요"
        case .peers: return "WorkBench 기기"
        case .usage: return "구독 및 사용량"
        case .cooperation: return "협업 및 자동 전환"
        case .spaces: return "Herdr 공간"
        case .permissions: return "세션 권한"
        case .macLLM: return "로컬 LLM"
        case .remoteLLM: return "원격 LLM"
        case .sprint: return "스프린트"
        case .macPreferences: return "이 Mac 설정"
        case .connectors: return "외부 서비스"
        case .knowledgeSearch: return "통합 검색"
        case .knowledgeLibrary: return "자료 보관함"
        case .knowledgeSources: return "저장소"
        case .knowledgeJobs: return "색인 작업"
        case .expert: return "진단"
        case .expertHistory: return "판정 기록"
        case .expertRules: return "규칙"
        case .serviceHealth: return "서비스 상태"
        case .protection: return "보안공지·패치"
        case .incidentLog: return "로그·사건함"
        case .accessPolicy: return "접근 정책"
        case .volumeDesk: return "스토리지 관리"
        case .deviceDesk: return "기기·공유"
        case .teamRun: return "OMP 팀·봇"
        case .circuitLab: return "회로·PCB"
        case .visualReview: return "디자인"
        case .bookPress: return "책 만들기"
        }
    }
    var icon: String {
        switch self {
        case .remote: return "cloud"
        case .services: return "server.rack"
        case .jars: return "doc.zipper"
        case .developmentLog,.executionLog,.operationsLog,.llmLog: return "clock.arrow.circlepath"
        case .monitor: return "waveform.path.ecg"
        case .notify: return "bell"
        case .backup: return "externaldrive"
        case .setup: return "wand.and.stars"
        case .app: return "app.badge"
        case .management: return "rectangle.grid.2x2"
        case .peers: return "laptopcomputer.and.iphone"
        case .usage: return "chart.bar"
        case .cooperation: return "arrow.triangle.swap"
        case .spaces: return "rectangle.3.group"
        case .permissions: return "hand.raised"
        case .macLLM: return "desktopcomputer"
        case .remoteLLM: return "server.rack"
        case .sprint: return "calendar.badge.clock"
        case .macPreferences: return "switch.2"
        case .connectors: return "point.3.connected.trianglepath.dotted"
        case .knowledgeSearch: return "magnifyingglass"
        case .knowledgeLibrary: return "books.vertical"
        case .knowledgeSources: return "externaldrive"
        case .knowledgeJobs: return "list.bullet.clipboard"
        case .expert: return "checkmark.seal"
        case .expertHistory: return "clock.arrow.circlepath"
        case .expertRules: return "slider.horizontal.3"
        case .serviceHealth: return "waveform.path.ecg"
        case .protection: return "shield.lefthalf.filled"
        case .incidentLog: return "bell.badge"
        case .accessPolicy: return "network"
        case .volumeDesk: return "externaldrive.connected.to.line.below"
        case .deviceDesk: return "laptopcomputer.and.iphone"
        case .teamRun: return "person.3"
        case .circuitLab: return "cpu"
        case .visualReview: return "paintpalette"
        case .bookPress: return "book.closed"
        default: return "checklist"
        }
    }
}

struct ToolArea: Identifiable {
    let id, title: String
    let routes: [Int]
    var overview:Int { routes[0] }
    static let development = ToolArea(id:"personal",title:"개발환경",routes:[19,3,11,WorkPage.services.rawValue,13,14,16,WorkPage.jars.rawValue,WorkPage.developmentLog.rawValue])
    static let execution = ToolArea(id:"si",title:"실행환경",routes:[WorkPage.execution.rawValue,30,31,29,33,34,32,WorkPage.executionLog.rawValue])
    static let operations = ToolArea(id:"public",title:"운영환경",routes:[WorkPage.operations.rawValue,36,37,35,38,39,WorkPage.monitor.rawValue,WorkPage.notify.rawValue,WorkPage.backup.rawValue,WorkPage.operationsLog.rawValue])
    static let llm = ToolArea(id:"llm",title:"원격 SSH",routes:[WorkPage.llm.rawValue,40,41,42,WorkPage.llmLog.rawValue])
    static let tools = [development,execution,operations]
    private static func kind(_ route: Int) -> EnvironmentTab.Kind? {
        switch route {
        case 3: .packages
        case 11: .runtime
        case 13: .database
        case 14: .containers
        case WorkPage.services.rawValue: .services
        case WorkPage.jars.rawValue: .jars
        default: EnvironmentTab.at(route)?.kind
        }
    }

    func destination(from current: Int) -> Int {
        if routes.contains(current) { return current }
        // Every environment ends with its own inspection history.
        if Self.tools.contains(where: { $0.routes.last == current }) { return routes.last ?? overview }
        guard let kind = Self.kind(current) else { return overview }
        return routes.first { Self.kind($0) == kind } ?? overview
    }
    static func containing(_ route:Int) -> ToolArea? { (tools + [llm]).first{$0.routes.contains(route)} }
}

// Refresh the current content without changing its identity or clearing draft fields.
private struct WorkbenchRefresh: EnvironmentKey {
    static let defaultValue = 0
}

extension EnvironmentValues {
    var workbenchRefresh: Int {
        get { self[WorkbenchRefresh.self] }
        set { self[WorkbenchRefresh.self] = newValue }
    }
}

private struct RefreshObserver: ViewModifier {
    @Environment(\.workbenchRefresh) private var revision
    let action: () -> Void

    func body(content: Content) -> some View {
        content.onChange(of: revision) { _, _ in action() }
    }
}

extension View {
    func onWorkbenchRefresh(_ action: @escaping () -> Void) -> some View {
        modifier(RefreshObserver(action: action))
    }
}

struct WorkbenchPicker: View {
    let title: String
    let routes: [Int]
    let labels: [String]
    @Binding var selection: Int

    private func tab(_ i: Int, showIcon: Bool) -> some View {
        let route = routes[i]
        let current = selection == route
        return Button { selection = route } label: {
            HStack(spacing: 6) {
                if showIcon { Image(systemName: icons[route]).accessibilityHidden(true) }
                Text(labels[i]).fontWeight(current ? .semibold : .regular)
            }.fixedSize().padding(.horizontal, 10).frame(height: 32)
                .foregroundStyle(current ? Color.primary : Color.secondary)
                .background {
                    if current {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .fill(Color(nsColor: .controlBackgroundColor))
                            .shadow(color: .black.opacity(0.10), radius: 2, y: 1)
                            .overlay(RoundedRectangle(cornerRadius: 8).strokeBorder(Color.accentColor.opacity(0.55)))
                    }
                }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(current ? .isSelected : [])
    }

    private func row(_ range: Range<Int>, icons: Bool = false) -> some View {
        HStack(spacing: 2) {
            ForEach(range, id: \.self) { i in tab(i, showIcon: icons) }
        }.fixedSize().padding(3).background(.quaternary.opacity(0.55), in: RoundedRectangle(cornerRadius: 11))
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            row(routes.indices, icons: true)
            row(routes.indices)
            if routes.count > 3 && routes.first != WorkPage.management.rawValue {
                let split = (routes.count + 1) / 2
                VStack(alignment: .leading, spacing: 2) {
                    row(0..<split)
                    row(split..<routes.count)
                }.fixedSize()
            }
            Picker(title, selection: $selection) {
                ForEach(routes.indices, id: \.self) { i in
                    Label(labels[i], systemImage: icons[routes[i]]).tag(routes[i])
                }
            }.pickerStyle(.menu)
        }.accessibilityElement(children: .contain).accessibilityLabel(title)
    }
}

struct AgentNavigation: View {
    @Binding var selection: Int

    var body: some View {
        if let area = MenuGroup.agentAreas.first(where: { $0.routes.contains(selection) }) {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 12) {
                    areaMenu(area)
                    Divider().frame(height: 18)
                    WorkbenchPicker(title: area.title, routes: area.routes, labels: area.labels, selection: $selection)
                }.fixedSize()
                HStack {
                    areaMenu(area)
                    Picker("화면",selection:$selection) {
                        ForEach(area.routes.indices,id:\.self) { i in
                            Text(area.labels[i]).tag(area.routes[i])
                        }
                    }.labelsHidden().accessibilityLabel(area.title + " 화면")
                }
            }
        }
    }

    private func areaMenu(_ area:MenuGroup) -> some View {
        Menu {
            ForEach(MenuGroup.agentAreas) { group in
                Section(group.title) {
                    ForEach(group.routes.indices,id:\.self) { i in
                        let route = group.routes[i]
                        Button(group.labels[i],systemImage:selection == route ? "checkmark" : icons[route]) {
                            selection = route
                        }
                    }
                }
            }
        } label: { Label(area.title,systemImage:area.symbol) }
            .fixedSize().accessibilityLabel("에이전트 영역 · " + area.title)
    }
}

private struct LLMNavigation: View {
    @ObservedObject var model: Model
    let selection: Int
    private var agents: Bool { MenuGroup.agent.routes.contains(selection) }
    @ViewState private var capabilities = false

    var body: some View {
        ViewThatFits(in:.horizontal) {
            HStack(spacing:12) { controls }.fixedSize()
            VStack(alignment:.leading,spacing:6) { controls }
        }
        if agents {
            AgentNavigation(selection:Binding(get:{selection},set:{ model.navigate($0) }))
            if selection != 7 && selection != 20 {
                Label("이 Mac 공통 · 두 환경에 같은 설정과 기록을 사용합니다.",systemImage:"link")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    @ViewBuilder private var controls: some View {
        Picker("LLM 환경",selection:Binding(get:{model.llmPage},set:model.selectEnvironment)) {
            ForEach([WorkPage.macLLM,.remoteLLM],id:\.self) { page in
                Label(page.title,systemImage:page.icon).tag(page)
            }
        }.labelsHidden().pickerStyle(.segmented).accessibilityLabel("LLM 환경")
        Picker("관리 화면",selection:Binding(get:{agents},set:{ enabled in
            if enabled { model.navigateMenu(MenuGroup.agent.id) }
            else { model.navigate(model.llmPage.rawValue) }
        })) {
            Label("환경 현황",systemImage:"gauge.with.dots.needle.50percent").tag(false)
            Label("에이전트",systemImage:"person.2").tag(true)
        }.labelsHidden().pickerStyle(.segmented).accessibilityLabel(model.llmPage.title + " 관리 화면")
        Button("도구와 스킬", systemImage: "puzzlepiece.extension") { capabilities = true }
            .sheet(isPresented: $capabilities) { CapabilityPanel(project: model.projectPath, remoteModel: model.remoteLLM) }
    }
}

extension Board {
    func checks(_ area:ToolArea) -> Standards {
        switch area.id {
        case "si": return execution
        case "public": return production
        case "llm": return inference
        default: return standards
        }
    }
    func installSelection(_ profile:String,_ ids:[String]) {
        guard !ops.busy else {jump(10); return}
        ops.prepare(profile,ids)
        jump(10)
    }
    @ViewBuilder func toolContent(_ area:ToolArea) -> some View {
        let model = checks(area)
        let profile = area.id
        if selected == area.overview {
            StandardsPanel(model:model,navigate:manage,install:installSelection)
        } else if selected == area.routes.last {
            StandardsHistory(model:model)
        } else if let tab = EnvironmentTab.at(selected) {
            EnvironmentPanel(tab:tab,model:model,refresh:m.studioRefresh,navigate:manage)
            switch tab.kind {
            case .packages: PackageCatalog(profile:profile)
            case .services: ServiceCenter(profile:profile,category:"services")
            case .database: ServiceCenter(profile:profile,category:"database")
            case .containers: ServiceCenter(profile:profile,category:"containers")
            default: EmptyView()
            }
        } else {
            switch WorkPage(rawValue:selected) {
            case .services: ServiceCenter(profile:profile,category:"services")
            case .jars: JarPanel(refresh:m.studioRefresh) { execution.load("si",force:true) }
            case .monitor: OperationsCategory(model:model,id:"monitor",navigate:manage)
            case .notify: OperationsCategory(model:model,id:"notify",navigate:manage)
            case .backup:
                OperationsCategory(model:model,id:"backup",navigate:manage)
                ServiceCenter(profile:profile,category:"backup",navigate:manage)
            default: EmptyView()
            }
        }
    }
    @ViewBuilder var header:some View {
        if let path=m.projectPath {
            Button {
                openProject(m.previous.last{$0.path==path && ProjectSection.contains($0.route)}?.route ?? 0,path)
            } label: {
                HStack(spacing:8) {
                    Image(systemName:"arrow.turn.up.left")
                    Text("프로젝트로 돌아가기").font(.callout)
                    Text(verbatim:URL(fileURLWithPath:path).lastPathComponent).fontWeight(.semibold)
                        .lineLimit(1).truncationMode(.middle)
                }.contentShape(Rectangle())
            }.buttonStyle(.link).help(path)
        }
        if group.id == WorkPage.macLLM.rawValue {
            LLMNavigation(model:m,selection:selected)
            if ToolArea.llm.routes.contains(selected) {
                HStack {
                    Button("등록 서버 목록",systemImage:"chevron.left") { jump(WorkPage.remoteLLM.rawValue) }
                    Text("원격 SSH").font(.headline)
                }
            }
        }
        if let area = ToolArea.containing(selected) {
            if area.id != "llm" {
                HStack(spacing:12) {
                    WBSectionTitle("기준 환경",symbol:"slider.horizontal.3")
                    Picker("기준 환경",selection:Binding(get:{area.overview},set:{ target in
                        guard target != area.overview, let next = ToolArea.containing(target) else { return }
                        jump(next.destination(from:selected))
                    })) {
                        ForEach(ToolArea.tools) { item in Text(item.title).tag(item.overview) }
                    }.labelsHidden().pickerStyle(.segmented).fixedSize()
                }
            }
            WorkbenchPicker(title:"도구",routes:area.routes,labels:area.routes.map { pages[$0] },
                            selection:Binding(get:{selected},set:jump))
        } else if group.id != WorkPage.macLLM.rawValue {
            WorkbenchPicker(title:group.title,routes:group.routes,labels:group.labels,
                            selection:Binding(get:{MenuGroup.parent(selected)},set:jump))
            if MenuGroup.parent(selected) == 10 {
                Picker(pages[10],selection:Binding(get:{selected},set:jump)) {
                    Text("이 Mac").tag(10)
                    Text(WorkPage.setup.title).tag(WorkPage.setup.rawValue)
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth:440).padding(.top,4)
            }
        }
    }
    var essentials:some View {
        EssentialPanel(repositoryName:m.repository,openProject:{openProject(0,$0)},
                       accounts:{jump(6)},ssh:{jump(17)},install:{jump(10)})
    }
}

private struct PolicyRegistration: View {
    let connect: () -> Void
    var body: some View {
        Section("조직 정책 및 감사") {
            Text("조직에 등록한 Mac에서만 사용합니다. 개인 환경에는 계정이 필요하지 않습니다.")
            Text("관리자에게 개별 토큰을 받아 ~/.config/maru/control.token에 저장한 뒤 조회하세요.")
                .textSelection(.enabled)
            Button("정책 서버 조회",systemImage:"network",action:connect)
        }
    }
}

struct OrganizationPolicy: View {
    let refresh: Int
    @ViewState private var connected = false

    var body: some View {
        if connected {
            StudioPanel(page:StudioPage.at(25)!,refresh:refresh,initialFolder:nil)
        } else {
            PolicyRegistration { connected = true }
        }
    }
}
