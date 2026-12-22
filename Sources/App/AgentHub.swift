import SwiftUI

private struct AgentInventory: Decodable {
    struct Project: Decodable { let path, label: String }
    struct Tool: Decodable, Identifiable {
        let id, label, path, version: String
        let running: Bool?
        var isIDE: Bool { id == "antigravity-ide" }
    }
    struct Choice: Decodable, Identifiable { let id, label: String }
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
            var payload = ["project":project, "terminal":terminal.rawValue]
            payload["token"] = token
            let input = try JSONEncoder().encode(payload)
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
    @Published var model = ""
    @Published var inventory: AgentInventory?
    @Published var loading = false
    @Published var error = ""
    @Published var notice = ""
    @Published var approval: AgentApproval?
    private let defaults = UserDefaults.standard
    @Published private(set) var recentTool = UserDefaults.standard.string(forKey:"agentTool") ?? ""

    func selectProject(_ path: String) {
        folder = path
        defaults.set(path,forKey:"agentProject")
    }

    func selectModel(_ id: String) {
        model = id
        defaults.set(id,forKey:"agentModel")
    }

    func refresh(_ initialFolder: String?) async {
        approval = nil
        loading = true
        error = ""
        defer { if !Task.isCancelled { loading = false } }
        do {
            var result = try await Task.detached {
                try JSONDecoder().decode(AgentInventory.self,from:queryData("agent-hub",["inventory"]))
            }.value
            try Task.checkCancellation()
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
            let recentProject = defaults.string(forKey:"agentProject") ?? ""
            let recentModel = defaults.string(forKey:"agentModel") ?? ""
            let path = folder.isEmpty ? initialFolder ?? recentProject : folder
            folder = result.projects.contains { $0.path == path } ? path : ""
            model = result.models.contains { $0.id == recentModel } ? recentModel : ""
        } catch {
            guard !Task.isCancelled else { return }
            inventory = nil
            self.error = error.localizedDescription
        }
    }

    func plan(_ tool: AgentInventory.Tool, terminal: LaunchTerminal?, w: Workspace) {
        if tool.isIDE {
            run(.regular([tool.id, "app", folder]), w:w)
        } else if let terminal {
            run(.regular(terminal.arguments(for:tool.id) + [folder] + (tool.id == "omp" ? [model] : [])), w:w)
        }
    }

    func run(_ launch: AgentLaunch, token: String? = nil, w: Workspace) {
        guard !w.busy, !loading else { return }
        let refresh = w.hubRefresh
        notice = ""
        error = ""
        w.busy = true
        w.activity = token == nil ? "실행 설정 확인 중…" : "실행 요청 중…"
        Task {
            defer { w.busy = false }
            do {
                let reply = try await Task.detached { try launch.submit(token:token) }.value
                if token == nil {
                    guard refresh == w.hubRefresh, !loading else { return }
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

struct AgentHub: View {
    @ObservedObject var w: Workspace
    @ObservedObject var assistants: AssistantModel
    let initialFolder: String?
    let openSpaces: (String) -> Void
    @AppStorage("workspaceTerminal") private var terminalName: String?
    private var terminal: LaunchTerminal? { terminalName.flatMap(LaunchTerminal.init(rawValue:)) }
    @StateObject private var session = AgentSession()
    @ViewState private var modelSearch = ""

    var body: some View {
        Section {
            if let inventory = session.inventory {
                HStack(spacing: 12) {
                    WBIcon("folder.fill")
                    VStack(alignment: .leading, spacing: 4) {
                        Picker("프로젝트",selection:Binding(get:{ session.folder },set:session.selectProject)) {
                            Text("프로젝트 선택").tag("")
                            ForEach(inventory.projects,id:\.path) { Text($0.label).tag($0.path) }
                        }.font(.headline).frame(maxWidth: .infinity, alignment: .leading)
                        if !session.folder.isEmpty {
                            Text(verbatim: session.folder).font(.caption.monospaced()).foregroundStyle(.secondary)
                                .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        } else {
                            WBNotice(inventory.projects.isEmpty
                                     ? "프로젝트 모음에서 프로젝트를 추가하거나 agent-workbench 저장소를 연결하세요."
                                     : "실행할 프로젝트를 먼저 선택하세요.", tint: .orange)
                        }
                    }
                }
                ManagedTerminalChoice(selection:$terminalName)
                if !inventory.projectIssue.isEmpty { WBNotice(inventory.projectIssue, symbol: "exclamationmark.triangle", tint: .orange) }
                if !inventory.restriction.isEmpty { WBNotice("AI 도구 · " + inventory.restriction, symbol: "lock", tint: .orange) }
            }
            if session.loading { WBLoading("도구와 모델 확인 중…") }
            else if w.busy { ProgressView(w.activity).controlSize(.small) }
            if !session.error.isEmpty { Label(session.error,systemImage:"exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled) }
            if !session.notice.isEmpty { WBNotice(session.notice, symbol: "checkmark.circle", tint: .teal).textSelection(.enabled) }
        } header: {
            WBSectionTitle("실행 위치", symbol: "folder")
        } footer: {
            Text("기본 터미널은 관리형 실행, 일반 실행, 작업 이어서 하기에 함께 사용합니다.")
        }
        .disabled(session.loading || w.busy)
        .task(id:w.hubRefresh) { await session.refresh(initialFolder) }
        .onChange(of:terminalName) { session.approval = nil }
        .onChange(of:session.folder) { session.approval = nil }
        .onChange(of:session.model) { session.approval = nil }
        .onChange(of:initialFolder) { _, path in
            if let path { session.folder = session.inventory?.projects.contains { $0.path == path } == true ? path : "" }
        }
        .confirmationDialog("프로젝트에서 실행할까요?",isPresented:Binding(get:{ session.approval != nil },set:{ if !$0 { session.approval = nil } }),titleVisibility:.visible,presenting:session.approval) { reply in
            Button("실행") { session.run(reply.launch,token:reply.token,w:w) }
            Button("취소",role:.cancel) {}
        } message: { reply in Text(verbatim:reply.message) }
        if let inventory = session.inventory {
            Section {
                let installed = inventory.tools.contains { $0.id == "omp" && !$0.path.isEmpty }
                HStack(spacing: 12) {
                    WBIcon("person.2.fill", tint: .teal)
                    VStack(alignment: .leading, spacing: 4) {
                        Text(session.recentTool == "relay" ? "자동 모델 선택 · 최근 실행" : "자동 모델 선택").font(.headline)
                        Text("구독 잔여량과 협업 설정에 따라 모델을 선택합니다.")
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                    Spacer(minLength: 0)
                    Button("관리형 OMP 실행…", systemImage: "play.fill") {
                        if let terminal { session.run(.managed(project:session.folder, terminal:terminal),w:w) }
                    }
                    .buttonStyle(.borderedProminent).fixedSize()
                    .disabled(terminal == nil || session.loading || w.busy || session.folder.isEmpty || !inventory.restriction.isEmpty || !installed)
                }
                if !installed && inventory.restriction.isEmpty {
                    WBNotice("관리형 실행에는 OMP 설치가 필요합니다.", symbol: "arrow.down.circle", tint: .orange)
                }
            } header: {
                WBSectionTitle("관리형 OMP", symbol: "point.3.connected.trianglepath.dotted")
            }
            ManagedHerdr(path:session.folder,terminal:terminal?.rawValue,openSpaces:openSpaces)
                .disabled(session.loading || w.busy)
            Section {
                HStack {
                    Text(terminal?.label ?? "위에서 기본 터미널을 선택하세요.")
                    Spacer()
                    Button("공통 테마 적용") {
                        session.error = ""; session.notice = ""
                        do {
                            try MaruTheme.apply()
                            session.notice = "두 터미널의 새 창에 Maru 색상과 Menlo 14pt를 적용합니다."
                        } catch { session.error = error.localizedDescription }
                    }.help("터미널 선택과 테마는 패키지 관리와 공유합니다.")
                }
                if !inventory.models.isEmpty {
                    TextField("OMP 모델 또는 제공자 검색", text:$modelSearch)
                    Picker("OMP 모델",selection:Binding(get:{ session.model },set:session.selectModel)) {
                        Text("모델 선택").tag("")
                        ForEach(inventory.models) { model in
                            if modelSearch.isEmpty || model.id == session.model ||
                                model.label.localizedCaseInsensitiveContains(modelSearch) ||
                                model.id.localizedCaseInsensitiveContains(modelSearch) {
                                Text(model.label).tag(model.id)
                            }
                        }
                    }
                }
                if !inventory.modelIssue.isEmpty { WBNotice(inventory.modelIssue, symbol: "exclamationmark.triangle", tint: .orange) }
                ForEach(inventory.tools) { tool in
                    HStack(spacing: 12) {
                        WBIcon(tool.isIDE ? "macwindow" : tool.id == "herdr" ? "rectangle.3.group" : "terminal", tint: tool.path.isEmpty ? .secondary : .indigo, size: 28)
                        VStack(alignment:.leading,spacing:4) {
                            HStack {
                                Text(tool.label).font(.headline)
                                if tool.id == session.recentTool { Text("최근 실행").font(.caption).foregroundStyle(.secondary) }
                            }
                            Text(tool.path.isEmpty ? "미설치" : tool.version.isEmpty ? "설치됨 · 버전 미확인" : tool.version)
                                .font(.caption).foregroundStyle(.secondary).lineLimit(2).help(tool.path)
                            if tool.id == "omp" && !tool.path.isEmpty && inventory.restriction.isEmpty && session.model.isEmpty {
                                WBNotice(inventory.models.isEmpty ? "선택할 모델이 없습니다." : "일반 실행용 모델을 선택하세요.", tint: .orange)
                            }
                        }
                        Spacer(minLength: 0)
                        if !tool.path.isEmpty {
                            WBBadge(tool.running.map { $0 ? "실행 중" : "미감지" } ?? "상태 미확인",
                                    symbol: tool.running == true ? "play.fill" : nil,
                                    tint: tool.running == true ? .teal : .secondary).fixedSize()
                        }
                        Button(tool.isIDE ? "열기…" : "실행…", systemImage: tool.isIDE ? "folder" : "play") {
                            session.plan(tool,terminal:terminal,w:w)
                        }
                            .accessibilityLabel(tool.label+" 실행")
                            .disabled((!tool.isIDE && terminal == nil) || session.folder.isEmpty || tool.path.isEmpty || (tool.id == "omp" && session.model.isEmpty) || (tool.id != "herdr" && !inventory.restriction.isEmpty))
                    }
                }
            } header: {
                WBSectionTitle("일반 실행", symbol: "terminal")
            } footer: {
                Text("현재 사용자 프로세스 이름으로 확인하므로 스크립트로 실행한 도구는 감지되지 않을 수 있습니다.")
            }
            .disabled(session.loading || w.busy)
        }
        AssistantPanel(model:assistants)
    }
}
