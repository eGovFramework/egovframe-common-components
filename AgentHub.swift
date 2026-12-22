import SwiftUI

private struct AgentInventory: Decodable {
    struct Project: Decodable { let path, label: String }
    struct Tool: Decodable, Identifiable {
        let id, label, path, version: String
        let running: Bool?
    }
    struct Choice: Decodable, Identifiable { let id, label: String }
    let projects: [Project]
    let tools: [Tool]
    let models: [Choice]
    let projectIssue, modelIssue, restriction: String
}

private struct AgentReply: Decodable {
    let message: String
    let token: String?
}

private enum AgentLaunch {
    case regular([String])
    case managed(project: String)

    func submit(token: String?) throws -> AgentReply {
        let text: String
        switch self {
        case .regular(let selection):
            let args = (token.map { ["apply", $0] } ?? ["plan"]) + selection
            text = try query("agent-hub",args)
        case .managed(let project):
            var payload = ["project":project]
            payload["token"] = token
            let input = try JSONEncoder().encode(payload)
            text = try query("relay",[token == nil ? "plan" : "launch"],input:String(decoding:input,as:UTF8.self))
        }
        return try JSONDecoder().decode(AgentReply.self,from:Data(text.utf8))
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
        loading = true
        error = ""
        defer { if !Task.isCancelled { loading = false } }
        do {
            let result = try await Task.detached {
                try JSONDecoder().decode(AgentInventory.self,from:Data(query("agent-hub",["status"]).utf8))
            }.value
            guard !Task.isCancelled else { return }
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

    func plan(_ tool: String, terminal: LaunchTerminal, w: Workspace) {
        run(.regular(terminal.arguments(for:tool) + [folder] + (tool == "omp" ? [model] : [])), w:w)
    }

    func run(_ launch: AgentLaunch, token: String? = nil, w: Workspace) {
        guard !w.busy else { return }
        notice = ""
        error = ""
        w.busy = true
        w.activity = token == nil ? "실행 설정 확인 중…" : "터미널에 실행 요청 중…"
        Task {
            defer { w.busy = false }
            do {
                let reply = try await Task.detached { try launch.submit(token:token) }.value
                if token == nil {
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
                case .managed(let project):
                    recentTool = "relay"
                    defaults.set(project,forKey:"agentProject")
                }
                defaults.set(recentTool,forKey:"agentTool")
                w.hubRefresh += 1
            } catch { self.error = error.localizedDescription }
        }
    }

}

struct AgentHub: View {
    @ObservedObject var w: Workspace
    @ObservedObject var assistants: AssistantModel
    let initialFolder: String?
    var relayPage: (Int) -> Void = { _ in }
    @AppStorage("workspaceTerminal") private var terminal = LaunchTerminal.ghostty
    @StateObject private var session = AgentSession()

    var body: some View {
        Section {
            if let inventory = session.inventory {
                Picker("프로젝트",selection:Binding(get:{ session.folder },set:session.selectProject)) {
                    Text("프로젝트 선택").tag("")
                    ForEach(inventory.projects,id:\.path) { Text($0.label).tag($0.path) }
                }
                if !session.folder.isEmpty {
                    Text(session.folder).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                } else if inventory.projects.isEmpty {
                    Text("프로젝트 모음에서 프로젝트를 추가하거나 agent-workbench 저장소를 연결하세요.")
                }
                if !inventory.projectIssue.isEmpty { Text(inventory.projectIssue).foregroundStyle(.orange) }
                if !inventory.restriction.isEmpty { Text("AI 도구 · " + inventory.restriction).foregroundStyle(.orange) }
            }
            if session.loading || w.busy { ProgressView(session.loading ? "도구와 모델 확인 중…" : w.activity).controlSize(.small) }
            if !session.error.isEmpty { Label(session.error,systemImage:"exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled) }
            if !session.notice.isEmpty { Label(session.notice,systemImage:"checkmark.circle").textSelection(.enabled) }
        }
        .disabled(session.loading || w.busy)
        .task(id:w.hubRefresh) { await session.refresh(initialFolder) }
        .onChange(of:initialFolder) { _, path in
            if let path { session.folder = session.inventory?.projects.contains { $0.path == path } == true ? path : "" }
        }
        .confirmationDialog("프로젝트에서 실행할까요?",isPresented:Binding(get:{ session.approval != nil },set:{ if !$0 { session.approval = nil } }),titleVisibility:.visible,presenting:session.approval) { reply in
            Button("실행") { session.run(reply.launch,token:reply.token,w:w) }
            Button("취소",role:.cancel) {}
        } message: { reply in Text(verbatim:reply.message) }
        if let inventory = session.inventory {
            Section("관리형 OMP") {
                HStack {
                    VStack(alignment:.leading,spacing:4) {
                        if session.recentTool == "relay" { Text("최근 실행").font(.caption).foregroundStyle(.secondary) }
                        Text("사용량과 협업 설정에 따라 모델을 선택하고 macOS 터미널에서 실행합니다.")
                            .foregroundStyle(.secondary)
                    }
                    Spacer()
                    Button("관리형 OMP 실행…") { session.run(.managed(project:session.folder),w:w) }
                        .buttonStyle(.borderedProminent)
                        .disabled(session.loading || w.busy || session.folder.isEmpty || !inventory.restriction.isEmpty || inventory.tools.first(where: { $0.id == "omp" })?.path.isEmpty != false)
                }
                HStack(spacing:16) {
                    Button { relayPage(61) } label: { Label("사용량",systemImage:"chart.bar") }
                    Button { relayPage(62) } label: { Label("협업 설정",systemImage:"slider.horizontal.3") }
                }.buttonStyle(.link).disabled(w.busy)
            }
            Section {
                HStack {
                    TerminalChoice(selection:$terminal)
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
                    Picker("OMP 모델",selection:Binding(get:{ session.model },set:session.selectModel)) {
                        Text("모델 선택").tag("")
                        ForEach(inventory.models) { Text($0.label).tag($0.id) }
                    }
                }
                if !inventory.modelIssue.isEmpty { Text(inventory.modelIssue).foregroundStyle(.orange) }
                ForEach(inventory.tools) { tool in
                    HStack {
                        VStack(alignment:.leading,spacing:3) {
                            HStack {
                                Text(tool.label).font(.headline)
                                if tool.id == session.recentTool { Text("최근").font(.caption).foregroundStyle(.secondary) }
                            }
                            Text(tool.path.isEmpty ? "미설치" : tool.version.isEmpty ? "설치됨 · 버전 미확인" : tool.version)
                                .font(.caption).foregroundStyle(.secondary).help(tool.path)
                        }
                        Spacer()
                        if !tool.path.isEmpty {
                            Text(tool.running.map { $0 ? "실행 중" : "미감지" } ?? "상태 미확인")
                                .font(.callout).foregroundStyle(.secondary)
                        }
                        Button("실행…") { session.plan(tool.id,terminal:terminal,w:w) }
                            .accessibilityLabel(tool.label+" 실행")
                            .disabled(session.folder.isEmpty || tool.path.isEmpty || (tool.id == "omp" && session.model.isEmpty) || (tool.id != "herdr" && !inventory.restriction.isEmpty))
                    }
                }
            } header: {
                Text("일반 실행")
            } footer: {
                Text("현재 사용자 프로세스 이름으로 확인하므로 스크립트로 실행한 도구는 감지되지 않을 수 있습니다.")
            }
            .disabled(session.loading || w.busy)
        }
        AssistantPanel(model:assistants)
    }
}
