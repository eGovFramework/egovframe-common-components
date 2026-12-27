import SwiftUI

private struct WorkspaceObservation: ViewModifier {
    @Environment(\.scenePhase) private var phase
    func body(content:Content) -> some View {
        content.task(id:phase) {
            if phase == .active { await HerdrModel.shared.observe() }
        }
    }
}

extension SpaceList.Agent {
    var observationOnly: Bool { ticket?.isEmpty != false }

    var workspaceStatus: String {
        switch state {
        case "unknown", "": "Herdr에 작업 상태 정보 없음"
        case "done": "완료 보고"
        default: status
        }
    }

    func focusTicket(in space: SpaceList.Space) -> String? {
        guard space.available, !space.project.isEmpty, !observationOnly else { return nil }
        return ticket
    }
}

extension SpaceList.Space {
    var observationTitle: String {
        let source = session.contains("/") || session.isEmpty ? "Herdr 세션" : "세션 \(session)"
        guard label != workspace, !label.isEmpty, !label.contains("/") else { return source }
        return "\(source) · 공간 \(label)"
    }

    var observationGuide: String? {
        guard agents.contains(where: \.observationOnly) else { return nil }
        return "관측 전용 창은 Herdr에서 직접 확인하세요. 에이전트로 이동하려면 전용 세션에서 실행 기록과 현재 프로세스가 일치해야 합니다."
    }
}

struct WorkspaceFocusButton:View {
    let project:String
    let terminal:String?
    @AppStorage("workspaceSpacesEnabled") private var enabled = true
    @ObservedObject private var model = HerdrModel.shared

    private var choices:[SpaceList.Space] {
        guard let list = model.list else { return [] }
        let owner = list.projects.first { $0.path == project }?.id
        return list.spaces.filter { space in
            guard space.available, !space.project.isEmpty,
                  owner.map({ $0 == space.project }) ?? space.registered.contains(project) else { return false }
            guard let terminal else { return true }
            return space.agents.contains { $0.id == terminal && $0.focusTicket(in: space) != nil }
        }
    }
    private func move(_ space:SpaceList.Space) {
        if let terminal {
            if let ticket = space.agents.first(where:{$0.id == terminal})?.focusTicket(in: space) {
                model.update(["focus-agent",space.project,space.id,ticket])
            }
        } else { model.update(["focus",space.project,space.id,space.ticket]) }
    }
    var body:some View {
        if enabled {
            let matches = choices
            VStack(alignment:.leading) {
                Group {
                    if matches.count > 1 {
                        Menu("기존 창으로 이동") {
                            ForEach(matches) { space in Button(space.title) { move(space) } }
                        }
                    } else {
                        Button("기존 창으로 이동",systemImage:"arrow.up.right.square") {
                            if let space = matches.first { move(space) }
                        }.disabled(matches.isEmpty)
                            .help(matches.first?.title ?? "이 Mac에 확인된 전용 세션 창이 없습니다.")
                    }
                }.disabled(model.readError || !model.activity.isEmpty)
                WorkspaceFeedback(model:model)
            }.modifier(WorkspaceObservation())
        }
    }
}

private struct WorkspaceFeedback: View {
    @ObservedObject var model: HerdrModel
    var body: some View {
        if !model.activity.isEmpty {
            WBInlineProgress(model.activity)
        } else if !model.issue.isEmpty {
            HerdrIssue(model:model)
        } else if let message = model.list?.message, !message.isEmpty,
                  model.list?.failed.isEmpty == true, model.list?.online == true {
            Text(verbatim:message).font(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct ObservedSpace:View {
    let space:SpaceList.Space
    var showPaths = true
    @EnvironmentObject private var sprint: SprintStore
    @ObservedObject private var model = HerdrModel.shared
    var body:some View {
        VStack(alignment:.leading,spacing:6) {
            HStack {
                Text(verbatim: space.agents.isEmpty ? space.title : space.observationTitle).font(.headline).textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true).accessibilityAddTraits(.isHeader)
                WBBadge(space.reason)
                Spacer()
                if space.available && !space.project.isEmpty {
                    Button("기존 창으로 이동") { model.update(["focus",space.project,space.id,space.ticket]) }
                } else { Text("읽기 전용").foregroundStyle(.secondary) }
            }
            if let date = space.stale ?? (model.readError ? model.lastRead : nil) {
                Text("오래된 정보 · \(date.formatted()) · 새로고침해 현재 상태를 확인하세요.").foregroundStyle(.orange)
            }
            if showPaths {
                ForEach(space.paths,id:\.self) { path in
                    Text(verbatim:path).font(.caption.monospaced()).textSelection(.enabled).foregroundStyle(.secondary)
                }
            }
            if !space.agents.isEmpty {
                if let guide = space.observationGuide {
                    Text(verbatim: guide).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
                let path = model.list?.projects.first { $0.id == space.project }?.path
                let tasks = sprint.data.tasks.filter { !$0.project.isEmpty && $0.project == path }
                ForEach(space.agents) { agent in
                    let index = space.agents.firstIndex { $0.id == agent.id } ?? 0
                    agentRow(agent, number: index + 1, tasks: tasks)
                }
            }
        }.disabled(model.readError || !model.activity.isEmpty)
    }

    private func agentRow(_ agent: SpaceList.Agent, number: Int, tasks: [SprintTask]) -> some View {
        let key = HerdrModel.Window(space, agent)
        let selected = tasks.first { $0.id == model.displayedTasks[key] }
        let name = agent.name.contains("/") ? agent.kind : agent.displayName
        let details = HStack {
            VStack(alignment:.leading) {
                Text(verbatim: selected?.title ?? name).font(.headline).lineLimit(2)
                Text("\(selected == nil ? "" : name + " · ")\(agent.observationOnly ? "관측 전용 · 이동 불가" : "관리형") · 창 \(number)")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if let model = agent.model, !model.isEmpty { Text(verbatim:model).font(.caption) }
            }
            Spacer(minLength: 0)
            WBBadge(agent.workspaceStatus, tint: agent.state == "blocked" ? .orange : .secondary).fixedSize()
        }.accessibilityElement(children: .combine)
        let controls = HStack {
            if space.available && !tasks.isEmpty {
                Menu(selected == nil ? "작업명 표시" : "작업명 변경") {
                    ForEach(tasks) { task in
                        Button("\(task.title) · \(task.status)") { model.displayedTasks[key] = task.id }
                    }
                    if selected != nil {
                        Button("표시 해제") { model.displayedTasks[key] = nil }
                    }
                }.fixedSize().help("현재 창의 표시만 변경합니다. 작업 내용은 전송하지 않습니다.")
            }
            if let ticket = agent.focusTicket(in: space) {
                Button("에이전트로 이동") { model.update(["focus-agent",space.project,space.id,ticket]) }
                    .fixedSize().accessibilityLabel("창 \(number) 에이전트로 이동")
                    .help("전용 세션에서 실행 기록과 현재 프로세스가 일치하는 창으로만 이동합니다.")
            }
        }
        return ViewThatFits(in: .horizontal) {
            HStack { details; controls }
            VStack(alignment: .leading) { details; controls }
        }
    }
}

struct WorkspacePanel:View {
    let project:SpaceList.Project
    @ObservedObject private var model = HerdrModel.shared
    @ViewState private var creating = false
    @ViewState private var candidate:SpaceList.Space?
    @ViewState private var expandedProject: String?
    var body:some View {
        let spaces = model.list?.spaces ?? []
        let linked = spaces.filter { $0.project == project.id || $0.manual == project.id }
        let blocked = linked.reduce(0) { total,space in
            total + space.agents.filter { $0.state == "blocked" }.count
        }
        Text("연결된 공간 \(linked.filter { !$0.project.isEmpty }.count)개 · 작업 중 \(project.working)개 · 승인·확인 대기 \(blocked)개")
        ForEach(linked) { space in
            ObservedSpace(space:space)
            if space.manual == project.id {
                Button("수동 연결 해제") { model.update(["unlink",project.id,space.id,space.ticket]) }
                    .disabled(space.stale != nil).help("공간은 유지하고 자동 연결 기준으로 돌아갑니다.")
            }
        }
        let expanded = expandedProject == project.id
        Button {
            expandedProject = expanded ? nil : project.id
        } label: {
            HStack(spacing: 8) {
                Image(systemName: expanded ? "chevron.down" : "chevron.right").frame(width: 14)
                Text("다른 공간 보기 및 연결")
                Spacer(minLength: 0)
            }.frame(maxWidth: .infinity, minHeight: 32).contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel("다른 공간 보기 및 연결")
        .accessibilityValue(expanded ? "펼쳐짐" : "접힘")
        .accessibilityHint(expanded ? "다른 공간 목록을 접습니다." : "연결 가능한 공간 목록을 펼칩니다.")
        .confirmationDialog("이 Mac에서 수동으로 연결할까요?",isPresented:Binding(
            get:{candidate != nil},set:{if !$0 {candidate = nil}}),titleVisibility:.visible,presenting:candidate) { space in
                Button("연결") { model.update(["link",project.id,space.id,space.ticket]) }
            } message:{ space in
                Text("\(space.title) → \(project.path)\n자동 연결보다 우선합니다. 채팅·실행 권한은 부여하지 않습니다.")
            }
        if expanded {
            ForEach(spaces.filter { $0.project != project.id && $0.manual != project.id }) { space in
                Text(model.list?.projects.first { $0.id == space.project }?.label ?? "연결된 프로젝트 없음")
                    .font(.caption).foregroundStyle(.secondary)
                ObservedSpace(space:space)
                if space.available && space.manual.isEmpty {
                    Button("이 프로젝트에 연결…") { candidate = space }
                }
            }
            WBNotice("전용 세션만 수동 연결할 수 있습니다. 다른 세션은 읽기 전용입니다.")
        }
        Button("새 공간 만들기…",systemImage:"plus.rectangle") { creating = true }
            .confirmationDialog("새 공간과 셸을 만들까요?",isPresented:$creating,titleVisibility:.visible) {
                Button("새 공간 만들기") { model.update(["create",project.id]) }
            } message:{ Text("\(project.path)\n전용 세션이 없으면 시작합니다. 에이전트는 실행하지 않습니다.") }
    }
}

struct ProjectWorkspaceSummary:View {
    @EnvironmentObject private var sprint: SprintStore
    let project:Inventory.Project
    let open:()->Void
    @AppStorage("workspaceSpacesEnabled") private var enabled = true
    @ObservedObject private var model = HerdrModel.shared
    var body:some View {
        if enabled {
            Section {
                if let row = model.list?.projects.first(where:{$0.path == project.path}) {
                    let tasks = sprint.data.tasks.filter { $0.project == project.path }
                    let pending = Set(sprint.data.blocks.lazy.filter { $0.status == "승인 대기" }.map(\.taskID))
                    Text("워크트리 \(project.linkedCount)개 · 스프린트 진행 중 \(tasks.filter { $0.status == "진행 중" }.count)개 · 승인 대기 \(tasks.filter { pending.contains($0.id) }.count)개")
                    WorkspacePanel(project:row).disabled(model.readError || !model.activity.isEmpty)
                } else if model.list == nil && model.issue.isEmpty { WBLoading("공간 확인 중…") }
                if let list = model.list, !list.online || !list.failed.isEmpty { WBNotice(list.message) }
                WorkspaceFeedback(model:model)
                Button("공간 및 에이전트 관리",action:open)
            } header:{
                HStack {
                    WBSectionTitle("작업 공간",symbol:"rectangle.3.group")
                    Spacer()
                    Button("새로고침") { model.update() }
                }
            }.modifier(WorkspaceObservation())
        }
    }
}

struct WorkspaceObservedAgents:View {
    @AppStorage("workspaceSpacesEnabled") private var enabled = true
    @ObservedObject private var model = HerdrModel.shared
    var body:some View {
        if enabled {
            Section {
                if let list = model.list {
                    let observed = list.spaces.filter { !$0.agents.isEmpty }
                    if observed.isEmpty { WBNotice("감지된 에이전트가 없습니다.") }
                    ForEach(observed) { space in
                        Text(list.projects.first { $0.id == space.project }?.label ?? "연결된 프로젝트 없음").font(.headline)
                        ObservedSpace(space:space, showPaths:false)
                    }
                    if !list.failed.isEmpty { WBNotice(list.message) }
                }
                WorkspaceFeedback(model:model)
                Button("Herdr 새로고침") { model.update() }
            } header:{ WBSectionTitle("Herdr 에이전트",symbol:"terminal") }.modifier(WorkspaceObservation())
        }
    }
}
