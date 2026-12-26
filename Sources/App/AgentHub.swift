import SwiftUI

private struct AgentInventory: Decodable {
    struct Project: Decodable {
        let path, label: String
        let managed: Bool
    }
    struct Tool: Decodable, Identifiable {
        let id, label, path, version: String
        let running: Bool?
        var isIDE: Bool { id == "antigravity-ide" }
    }
    struct Choice: Decodable, Identifiable {
        enum Environment: String, Decodable { case local, remote, unknown }
        let id, label: String
        let environment: Environment

        // A change of provenance must not restore a previously approved selection.
        var key: String { environment.rawValue + ":" + id }
    }
    let projects: [Project]
    let tools: [Tool]
    var models: [Choice]
    var modelIssue: String
    let projectIssue, restriction: String

    struct Catalog: Decodable {
        let models: [Choice]
        let message: String
    }
}

private struct AgentReply: Decodable {
    let message: String
    let token: String?
}

private enum AgentLaunch {
    case regular([String])
    case managed(project: String, terminal: LaunchTerminal)

    func submit(token: String?) throws -> AgentReply {
        let data: Data
        switch self {
        case .regular(let selection):
            let args = (token.map { ["apply", $0] } ?? ["plan"]) + selection
            data = try queryData("agent-hub",args)
        case .managed(let project, let terminal):
            var payload: [String:Any] = ["project":project, "terminal":terminal.rawValue,
                                         "timeline":ManagedRun.recordingEnabled]
            if let token { payload["token"] = token }
            let input = try JSONSerialization.data(withJSONObject: payload)
            data = try queryData("relay",[token == nil ? "plan" : "launch"],input:String(decoding:input,as:UTF8.self))
        }
        return try JSONDecoder().decode(AgentReply.self,from:data)
    }
}

private struct AgentApproval {
    let launch: AgentLaunch
    let message, token: String
}

@MainActor private final class AgentSession: ObservableObject {
    @Published var folder = ""
    private var selectionRevision = 0
    @Published var inventory: AgentInventory?
    @Published var loading = false
    @Published var inventoryIssue = ""
    var unavailable: Bool { loading || !inventoryIssue.isEmpty }
    @Published var error = ""
    @Published var notice = ""
    @Published var approval: AgentApproval?
    @Published private(set) var pendingTool: String?
    private let defaults = UserDefaults.standard
    @Published private(set) var recentTool = UserDefaults.standard.string(forKey:"agentTool") ?? ""

    func selectProject(_ path: String) {
        folder = path
        defaults.set(path,forKey:"agentProject")
    }

    func invalidateApproval() {
        selectionRevision += 1
        approval = nil
    }

    func refresh(_ initialFolder: String?) async {
        invalidateApproval()
        loading = true
        inventoryIssue = ""
        error = ""
        defer { if !Task.isCancelled { loading = false } }
        do {
            var result = try await Task.detached {
                try JSONDecoder().decode(AgentInventory.self,from:queryData("agent-hub",["inventory"]))
            }.value
            try Task.checkCancellation()
            let recentProject = defaults.string(forKey:"agentProject") ?? ""
            let path = folder.isEmpty ? initialFolder ?? recentProject : folder
            folder = result.projects.contains { $0.path == path } ? path : ""
            if inventory == nil { inventory = result }
            if result.restriction.isEmpty && result.tools.contains(where: { $0.id == "omp" && !$0.path.isEmpty }) {
                do {
                    let catalog = try await Task.detached {
                        try JSONDecoder().decode(AgentInventory.Catalog.self,from:queryData("studio",["fleet","status","--catalog"]))
                    }.value
                    result.models = catalog.models
                    result.modelIssue = catalog.message
                } catch { result.modelIssue = error.localizedDescription }
                try Task.checkCancellation()
            }
            inventory = result
        } catch {
            guard !Task.isCancelled else { return }
            inventoryIssue = error.localizedDescription
        }
    }

    func plan(_ tool: AgentInventory.Tool, terminal: LaunchTerminal?, model: AgentInventory.Choice?, w: Workspace) {
        if tool.isIDE {
            run(.regular([tool.id, "app", folder]), w:w)
        } else if let terminal {
            var args = terminal.arguments(for:tool.id) + [folder]
            if tool.id == "omp" {
                guard let model else { return }
                args += [model.id, model.environment.rawValue]
            }
            run(.regular(args), w:w)
        }
    }

    func run(_ launch: AgentLaunch, token: String? = nil, w: Workspace) {
        guard !w.busy, !unavailable else { return }
        let refresh = w.hubRefresh
        let revision = selectionRevision
        notice = ""
        error = ""
        w.busy = true
        w.activity = token == nil ? "실행 승인 준비 중…" : "실행 요청 중…"
        switch launch {
        case .regular(let selection): pendingTool = selection[0]
        case .managed: pendingTool = "relay"
        }
        Task {
            defer { pendingTool = nil; w.busy = false }
            do {
                let reply = try await Task.detached { try launch.submit(token:token) }.value
                if token == nil {
                    guard revision == selectionRevision, refresh == w.hubRefresh, !loading else { return }
                    if case .managed(let project, let terminal) = launch {
                        guard project == folder, terminal.rawValue == defaults.string(forKey:"workspaceTerminal") else { return }
                    }
                    guard let key = reply.token, !key.isEmpty else {
                        error = reply.message
                        return
                    }
                    approval = AgentApproval(launch:launch,message:reply.message,token:key)
                    return
                }
                notice = reply.message
                switch launch {
                case .regular(let selection):
                    recentTool = selection[0]
                    defaults.set(selection[2],forKey:"agentProject")
                case .managed(let project, _):
                    recentTool = "relay"
                    defaults.set(project,forKey:"agentProject")
                }
                defaults.set(recentTool,forKey:"agentTool")
                w.hubRefresh += 1
            } catch { self.error = error.localizedDescription }
        }
    }

}

struct ManagedTerminalChoice: View {
    @Binding var selection: String?

    var body: some View {
        if let selection, let current = LaunchTerminal(rawValue: selection) {
            TerminalChoice(selection: Binding(get: { current }, set: { self.selection = $0.rawValue }))
        } else {
            VStack(alignment: .leading, spacing: 8) {
                WBNotice("기본 실행 터미널을 선택하세요.", symbol: "terminal", tint: .orange)
                HStack {
                    ForEach(LaunchTerminal.allCases, id: \.self) { option in
                        Button(option.label) { selection = option.rawValue }
                            .accessibilityLabel("\(option.label)을 기본 실행 터미널로 선택")
                    }
                }.buttonStyle(.bordered)
            }
        }
    }
}

struct ManagedLaunchCard: View {
    let recent: Bool
    let ready: Bool
    let start: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            WBIcon("person.2.fill", tint: .teal)
            VStack(alignment: .leading, spacing: 4) {
                Text(recent ? "역할별 협업 · 최근 실행" : "역할별 협업").font(.headline)
                Text("로컬·원격 공통 협업 설정으로 시작합니다. 역할별 모델과 자동 전환을 확인하세요.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Spacer(minLength: 0)
            Button("관리형 OMP 실행…", systemImage: "play.fill", action:start)
                .buttonStyle(.borderedProminent).fixedSize().disabled(!ready)
        }
    }
}

struct AgentHub: View {
    @ObservedObject var w: Workspace
    @ObservedObject var assistants: AssistantModel
    let initialFolder: String?
    let navigate: (Int, String?) -> Void
    let remote: Bool
    @AppStorage("workspaceTimelineEnabled") private var timeline = true
    @AppStorage("workspaceSpacesEnabled") private var spaces = true
    @AppStorage("agentModel.local") private var localSelection = ""
    @AppStorage("agentModel.remote") private var remoteSelection = ""
    @AppStorage("workspaceTerminal") private var terminalName: String?
    private var terminal: LaunchTerminal? { terminalName.flatMap(LaunchTerminal.init(rawValue:)) }
    @StateObject private var session = AgentSession()
    @ViewState private var modelSearch = ""
    private enum Mode: String, CaseIterable {
        case managed = "관리형 협업", direct = "직접 실행", assistant = "AI 비서"
    }
    @ViewState private var mode: Mode = .managed
    @ViewState private var installedOnly = false
    private var project: String? { session.folder.isEmpty ? nil : session.folder }

    private var selection: Binding<String> { remote ? $remoteSelection : $localSelection }
    private var environment: AgentInventory.Choice.Environment { remote ? .remote : .local }
    private var environmentLabel: String { remote ? "원격" : "로컬" }

    var body: some View {
        Section {
            Picker("실행 방식", selection: $mode) {
                ForEach(Mode.allCases, id: \.self) { option in Text(option.rawValue).tag(option) }
            }.pickerStyle(.segmented).labelsHidden().disabled(w.busy)
        }.onAppear {
            if assistants.openOnArrival {
                mode = .assistant
                assistants.openOnArrival = false
            }
        }
        if mode == .assistant {
            AssistantPanel(model:assistants)
        } else {
            launchContext
            if let inventory = session.inventory {
                if mode == .managed { managedLaunch(inventory) }
                else { directLaunch(inventory) }
            }
        }
    }

    private var launchContext: some View {
        Section {
            if let inventory = session.inventory {
                VStack(alignment: .leading, spacing: 6) {
                    HStack(spacing: 12) {
                        Picker("프로젝트",selection:Binding(get:{ session.folder },set:session.selectProject)) {
                            Text("프로젝트 선택").tag("")
                            ForEach(inventory.projects,id:\.path) { Text($0.label).tag($0.path) }
                        }.frame(maxWidth: .infinity, alignment: .leading)
                        if project != nil {
                            Button("세션 권한", systemImage: "hand.raised") {
                                navigate(WorkPage.permissions.rawValue, project)
                            }.fixedSize()
                        } else {
                            Button("프로젝트 모음", systemImage: "folder") { navigate(18, nil) }.fixedSize()
                        }
                    }
                    if let project {
                        Text(verbatim: project).font(.caption.monospaced()).foregroundStyle(.secondary)
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    } else {
                        WBNotice(inventory.projects.isEmpty
                                 ? "프로젝트 모음에서 프로젝트를 추가하거나 agent-workbench 저장소를 연결하세요."
                                 : "실행할 프로젝트를 먼저 선택하세요.", tint: .orange)
                    }
                }
                HStack {
                    ManagedTerminalChoice(selection:$terminalName)
                    if mode == .direct && terminal != nil {
                        Spacer()
                        Button("공통 테마 적용", systemImage: "paintpalette") {
                            session.error = ""; session.notice = ""
                            do {
                                try MaruTheme.apply()
                                session.notice = "두 터미널의 새 창에 Maru 색상과 Menlo 14pt를 적용합니다."
                            } catch { session.error = error.localizedDescription }
                        }.help("터미널 선택과 테마는 패키지 관리와 공유합니다.")
                    }
                }
                if !inventory.projectIssue.isEmpty {
                    WBRecovery(title: "일부 프로젝트를 읽지 못했습니다", detail: inventory.projectIssue) { w.hubRefresh += 1 }
                }
                if !inventory.restriction.isEmpty { WBNotice("AI 도구 · " + inventory.restriction, symbol: "lock", tint: .orange) }
            }
            if !session.inventoryIssue.isEmpty {
                WBRecovery(title: session.inventory == nil ? "도구 목록을 읽을 수 없습니다" : "새로고침 실패 · 이전 목록입니다",
                           detail: session.inventoryIssue) { w.hubRefresh += 1 }
            } else if session.inventory == nil {
                WBLoading("프로젝트와 도구 확인 중…")
            } else if session.loading {
                ProgressView("도구와 OMP 모델 확인 중…").controlSize(.small)
            } else if w.busy && session.pendingTool == nil { ProgressView(w.activity).controlSize(.small) }
            if !session.error.isEmpty { Label(session.error,systemImage:"exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled) }
            if !session.notice.isEmpty { WBNotice(session.notice, symbol: "checkmark.circle", tint: .teal).textSelection(.enabled) }
        } header: {
            WBSectionTitle("프로젝트와 터미널 · 공통", symbol: "folder")
        }
        .disabled(session.loading || w.busy)
        .task(id:w.hubRefresh) { await session.refresh(initialFolder) }
        .onChange(of:terminalName) { session.invalidateApproval() }
        .onChange(of:session.folder) { session.invalidateApproval() }
        .onChange(of:selection.wrappedValue) { session.invalidateApproval() }
        .onChange(of:remote) {
            modelSearch = ""
            session.invalidateApproval()
        }
        .onDisappear { session.invalidateApproval() }
        .onChange(of:initialFolder) { _, path in
            if let path { session.folder = session.inventory?.projects.contains { $0.path == path } == true ? path : "" }
        }
        .confirmationDialog("프로젝트에서 실행할까요?",isPresented:Binding(get:{ session.approval != nil },set:{ if !$0 { session.approval = nil } }),titleVisibility:.visible,presenting:session.approval) { reply in
            Button("실행") { session.run(reply.launch,token:reply.token,w:w) }
            Button("취소",role:.cancel) {}
        } message: { reply in Text(verbatim:reply.message) }
    }

    @ViewBuilder private func managedLaunch(_ inventory: AgentInventory) -> some View {
            let installed = inventory.tools.contains { $0.id == "omp" && !$0.path.isEmpty }
            let managed = inventory.projects.first { $0.path == session.folder }?.managed == true
            Section {
                ManagedLaunchCard(recent:session.recentTool == "relay", ready:terminal != nil && !session.unavailable
                    && !w.busy && managed && inventory.restriction.isEmpty && installed) {
                    if let terminal { session.run(.managed(project:session.folder, terminal:terminal),w:w) }
                }
                if session.pendingTool == "relay" { WBInlineProgress(w.activity) }
                HStack {
                    Button("협업 설정", systemImage: "slider.horizontal.3") { navigate(62, project) }
                    Button("구독 및 사용량", systemImage: "chart.bar") { navigate(61, project) }
                }
                if !session.folder.isEmpty && !managed {
                    WBNotice("관리형 협업은 개인 폴더의 개인 프로젝트만 지원합니다.", symbol:"lock")
                    Button("직접 실행으로 전환", systemImage: "terminal") { mode = .direct }
                }
                if !installed && inventory.restriction.isEmpty {
                    WBNotice("관리형 실행에는 OMP 설치가 필요합니다.", symbol: "arrow.down.circle", tint: .orange)
                }
            } header: {
                WBSectionTitle("관리형 OMP", symbol: "point.3.connected.trianglepath.dotted")
            }
            if timeline {
                ManagedExecutionTimeline(project: session.folder, refresh: w.hubRefresh)
            }
            if spaces { WorkspaceObservedAgents() }
            ManagedHerdr(path:session.folder,terminal:terminal?.rawValue) { navigate(WorkPage.spaces.rawValue, $0) }
                .disabled(session.unavailable || w.busy)
    }

    @ViewBuilder private func directLaunch(_ inventory: AgentInventory) -> some View {
        let omp = inventory.tools.first { $0.id == "omp" }
        let tools = inventory.tools.filter { $0.id != "omp" }
        let installed = tools.filter { !$0.path.isEmpty }
        if let omp, !omp.path.isEmpty || !installedOnly {
            Section {
                if !omp.path.isEmpty && inventory.restriction.isEmpty {
                    ompSelection(inventory, tool: omp)
                } else {
                    toolRow(omp, inventory: inventory)
                }
            } header: {
                HStack {
                    WBSectionTitle("OMP 직접 실행 · \(environmentLabel)", symbol: remote ? "server.rack" : "desktopcomputer")
                    Spacer()
                    Button("모델 관리", systemImage: "slider.horizontal.3") { navigate(20, project) }
                        .textCase(nil)
                }
            } footer: {
                Text("직접 실행할 모델만 환경별로 기억합니다. OMP 기본 설정은 로컬·원격 공통이며 변경하지 않습니다.")
            }
            .disabled(session.loading || w.busy)
        }
        Section {
            Toggle("설치된 도구만 표시", isOn: $installedOnly).toggleStyle(.switch)
            if installedOnly && installed.isEmpty {
                WBNotice("설치된 다른 도구가 없습니다. 필터를 끄면 지원하는 도구를 확인할 수 있습니다.")
            }
            ForEach(installedOnly ? installed : tools) { tool in
                toolRow(tool, inventory: inventory)
            }
        } header: {
            WBSectionTitle("다른 도구 · \(installed.count)/\(tools.count)개 설치됨", symbol: "terminal")
        } footer: {
            Text("각 도구의 자체 설정으로 실행합니다. 스크립트로 시작한 도구는 프로세스 이름으로 감지되지 않을 수 있습니다.")
        }
        .disabled(session.loading || w.busy)
    }

    @ViewBuilder private func ompSelection(_ inventory: AgentInventory, tool: AgentInventory.Tool) -> some View {
        let scoped = inventory.models.filter { $0.environment == environment }
        let unknown = inventory.models.filter { $0.environment == .unknown }
        let saved = selection.wrappedValue
        let savedID = saved.drop(while: { $0 != ":" }).dropFirst()
        let current = inventory.models.first {
            $0.id == savedID && ($0.environment == environment || $0.environment == .unknown) && $0.key == saved
        }
        if !inventory.modelIssue.isEmpty {
            WBRecovery(title: "OMP 모델 목록 확인 필요", detail: inventory.modelIssue) { w.hubRefresh += 1 }
        } else if scoped.isEmpty && !session.loading {
            WBNotice("등록된 \(environmentLabel) 모델이 없습니다. 모델 관리에서 연결과 등록 상태를 확인하세요.", symbol: "tray")
        }
        if !scoped.isEmpty || !unknown.isEmpty {
            modelPicker(scoped, unknown: unknown, current: current)
        }
        if let current {
            Text(verbatim: current.id).font(.caption.monospaced()).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if current.environment == .unknown {
                WBNotice("연결 환경을 확인할 수 없습니다. 외부 서비스로 전송될 수 있으니 실행 전에 제공자 설정을 확인하세요.",
                         symbol: "exclamationmark.triangle", tint: .orange)
            }
        } else if !saved.isEmpty && !session.loading {
            WBNotice("저장한 모델의 환경 또는 사용 가능 여부를 확인할 수 없습니다. 다른 모델로 자동 전환하지 않습니다.\n\(savedID)", tint: .orange)
            Button("저장한 선택 지우기") { selection.wrappedValue = "" }
        }
        if remote {
            Text("Meta Model API와 NVIDIA NIM은 OMP에 API 키를 등록한 후 선택하세요. 요청마다 과금될 수 있습니다.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        toolRow(tool, inventory: inventory, model: current)
    }

    @ViewBuilder private func modelPicker(_ scoped: [AgentInventory.Choice], unknown: [AgentInventory.Choice],
                                          current: AgentInventory.Choice?) -> some View {
        let matches = matching(scoped)
        let other = matching(unknown)
        HStack {
            Image(systemName: "magnifyingglass").foregroundStyle(.secondary)
            TextField("OMP 모델 또는 제공자 검색", text:$modelSearch)
            if !modelSearch.isEmpty {
                Button("검색 지우기", systemImage: "xmark.circle.fill") { modelSearch = "" }
                    .labelStyle(.iconOnly).buttonStyle(.plain)
            }
        }
        if matches.isEmpty && other.isEmpty {
            WBNotice("일치하는 모델이 없습니다. 검색어를 바꿔 보세요.", symbol: "magnifyingglass")
        }
        Picker("OMP 모델", selection: Binding(get: { current?.key ?? "" }, set: { selection.wrappedValue = $0 })) {
            Text("모델 선택").tag("")
            if !modelSearch.isEmpty, let current,
               !matches.contains(where: { $0.id == current.id }), !other.contains(where: { $0.id == current.id }) {
                Text("현재 선택 · \(current.label)").tag(current.key)
            }
            ForEach(matches) { model in Text(model.label).tag(model.key) }
            if !other.isEmpty {
                Divider()
                ForEach(other) { model in Text("환경 미확인 · \(model.label)").tag(model.key) }
            }
        }
    }

    private func matching(_ models: [AgentInventory.Choice]) -> [AgentInventory.Choice] {
        guard !modelSearch.isEmpty else { return models }
        return models.filter {
            $0.label.localizedCaseInsensitiveContains(modelSearch) || $0.id.localizedCaseInsensitiveContains(modelSearch)
        }
    }

    private func toolRow(_ tool: AgentInventory.Tool, inventory: AgentInventory,
                         model: AgentInventory.Choice? = nil) -> some View {
        HStack(spacing: 12) {
            WBIcon(tool.isIDE ? "macwindow" : tool.id == "herdr" ? "rectangle.3.group" : "terminal",
                   tint: tool.path.isEmpty ? .secondary : .indigo, size: 28)
            VStack(alignment:.leading,spacing:4) {
                Text(tool.label).font(.headline).fixedSize(horizontal: false, vertical: true)
                if tool.id == session.recentTool { Text("최근 실행").font(.caption).foregroundStyle(.secondary) }
                Text(tool.path.isEmpty ? "미설치" : tool.version.isEmpty ? "설치됨 · 버전 미확인" : tool.version)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2).help(tool.path)
            }
            Spacer(minLength: 0)
            if !tool.path.isEmpty {
                WBBadge(tool.running.map { $0 ? "실행 중" : "미감지" } ?? "상태 미확인",
                        symbol: tool.running == true ? "play.fill" : nil,
                        tint: tool.running == true ? .teal : .secondary).fixedSize()
            }
            if session.pendingTool == tool.id {
                ProgressView(w.activity).controlSize(.small)
            } else {
                Button(tool.isIDE ? "열기…" : "실행…", systemImage: tool.isIDE ? "folder" : "play") {
                    session.plan(tool,terminal:terminal,model:model,w:w)
                }
                .fixedSize()
                .accessibilityLabel(tool.label+" 실행")
                .disabled(session.unavailable || (!tool.isIDE && terminal == nil) || session.folder.isEmpty
                          || tool.path.isEmpty || (tool.id == "omp" && model == nil)
                          || (tool.id != "herdr" && !inventory.restriction.isEmpty))
            }
        }
    }
}
