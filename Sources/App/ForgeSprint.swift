import SwiftUI

enum ForgeMatch {
    static func source(_ item: ForgeItem, project: String, info: ForgeInfo, section: String) -> SprintSource {
        let service = info.github ? "GitHub" : "GitLab"
        let kind = section == "issues" || section == "issueDetail" ? "Issue" : info.github ? "PR" : "MR"
        let row = ProjectTaskRow(id: item.id, kind: kind, source: service + " · " + kind, title: item.title,
                                 status: item.state, detail: item.url + "\n" + item.detail,
                                 closed: ["closed", "merged"].contains(item.state))
        let list = ProjectTaskList(rows: [row], notes: [], revision: info.revision, repo: info.target.name)
        return SprintSource(project: project, row: row, list: list)
    }

    // A historical slug/number may have been reassigned. Offer it, never auto-link it.
    static func historical(_ item: ForgeItem, source: SprintSource, in data: SprintData) -> [SprintTask] {
        guard source.row.source.hasPrefix("GitHub") else { return [] }
        let key = "project-task:\(source.list.repo):\(source.row.kind)\(item.number)".lowercased()
        let ids = Set(data.notes.filter { $0.project == source.project && $0.externalID?.lowercased() == key }.map(\.id))
        return data.tasks.filter { task in
            task.project == source.project && (task.externalID?.lowercased() == key || !ids.isDisjoint(with: task.sourceIDs))
        }
    }
}

/// The saved URL supplies only a display number. The CLI reconstructs the route
/// from the selected remote and checks account, repository and object IDs.
struct ForgeResume: Identifiable {
    let id: UUID
    let host, section, object: String
    let number: Int
    let task: SprintTask
    let source: SprintWorkspaceLink

    init?(_ link: SprintWorkspaceLink, task: SprintTask, note: SprintNote) {
        guard link.kind == "source", link.taskID == task.id, task.project == link.project,
              note.project == link.project, note.accessible, note.localOnly, note.id == link.noteID,
              task.sourceIDs.contains(note.id), note.externalID == link.key,
              note.latest.id.uuidString == link.revision else { return nil }
        let parts = link.key.split(separator: ":", omittingEmptySubsequences: false)
        guard parts.count == 7, parts[0] == "project-task", parts[1] == "forge",
              parts[5] == "issues" || parts[5] == "requests",
              let first = link.path.split(whereSeparator: \.isNewline).first,
              let url = URL(string: String(first)), url.scheme == "https", url.host == String(parts[2]),
              let number = Int(url.lastPathComponent), number > 0 else { return nil }
        id = link.id
        self.task = task
        source = link
        host = String(parts[2])
        section = String(parts[5])
        object = String(link.key.dropFirst("project-task:".count))
        self.number = number
    }

    static func active(in data: SprintData) -> [Self] {
        guard let links = data.workspaceLinks, links.contains(where: { $0.key.hasPrefix("project-task:forge:") }) else { return [] }
        let tasks = Dictionary(uniqueKeysWithValues: data.tasks.map { ($0.id, $0) })
        let notes = Dictionary(uniqueKeysWithValues: data.notes.map { ($0.id, $0) })
        return links.compactMap { link -> Self? in
            guard let task = tasks[link.taskID], task.status != "완료",
                  let id = link.noteID, let note = notes[id] else { return nil }
            return Self(link, task: task, note: note)
        }.sorted { $0.source.updated > $1.source.updated }
    }
}

struct ForgeToday: View {
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]
    let navigate: (Int) -> Void
    @AppStorage("workspaceSourcesEnabled") private var sources = true
    @ViewState private var inspecting: ForgeResume?

    var body: some View {
        if sources {
            let links = ForgeResume.active(in: store.data)
            if !links.isEmpty {
                Section("기여 작업 · 마지막으로 연결한 판본") {
                    ForEach(links) { link in
                        VStack(alignment: .leading, spacing: 6) {
                            Text(verbatim: link.task.title + " · " + link.task.status).fontWeight(.medium)
                            Text(verbatim: link.host + " · " + link.source.label).lineLimit(2)
                            Text("연결 \(link.source.updated.formatted()) · 자동 조회 안 함").font(.caption)
                            if !link.task.next.isEmpty { Text(verbatim: "다음 작업 · " + link.task.next).lineLimit(2) }
                            if let summary = link.source.path.split(whereSeparator: \.isNewline).dropFirst(2).first {
                                Text(verbatim: String(summary)).fontWeight(.medium)
                            }
                            DisclosureGroup("저장한 원격 상태·리뷰·검사") {
                                Text(verbatim: link.source.path).textSelection(.enabled)
                            }
                            HStack {
                                Button("작업 이어가기") {
                                    store.selectedSprint = link.task.sprintID
                                    store.selectedTask = link.task.id
                                    store.section = .schedule
                                }
                                Button("원격 판본 비교…") { inspecting = link }
                                    .disabled(!projects.contains { $0.path == link.task.project })
                            }
                        }
                    }
                }.sheet(item: $inspecting) { item in
                    VStack(alignment: .leading) {
                        HStack {
                            Text(verbatim: item.source.label).font(.headline)
                            Spacer()
                            Button("닫기") { inspecting = nil }.keyboardShortcut(.cancelAction)
                        }
                        if let current = links.first(where: { $0.id == item.id }),
                           let project = projects.first(where: { $0.path == current.task.project }) {
                            Form {
                                ForgePanel(project: project, navigate: { route, _ in
                                    inspecting = nil
                                    if route != WorkPage.sprint.rawValue { navigate(route) }
                                }, resume: current).environmentObject(store)
                            }.formStyle(.grouped)
                        } else { WBNotice("작업 연결·프로젝트 또는 자료 접근 권한을 다시 확인하세요.") }
                    }.padding().frame(minWidth: 780, minHeight: 620)
                }
            }
        }
    }
}

struct ForgeSprintReview: View {
    @ObservedObject var store: SprintStore
    @ViewState var baseline: SprintData
    let project: String
    let info: ForgeInfo
    let remote: String
    let item: ForgeItem
    let section: String
    let navigate: (Int, String?) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("workspaceTreesEnabled") private var trees = true
    @AppStorage("workspaceSpacesEnabled") private var spaces = true
    @AppStorage("workspaceSourcesEnabled") private var sources = true
    @ViewState private var original: SprintTask?
    @ViewState private var draft = SprintTask(project: "", title: "")
    @ViewState private var linkTree = false
    @ViewState private var independent = false
    @ViewState private var busy = false
    @ViewState private var issue = ""

    private var source: SprintSource { ForgeMatch.source(item, project: project, info: info, section: section) }

    var body: some View {
        let owners = source.owners(in: baseline)
        let old = ForgeMatch.historical(item, source: source, in: baseline)
        let matchingTree = Set((baseline.workspaceLinks ?? []).lazy.filter {
            $0.project == project && $0.kind == "tree" && $0.key == info.tree.key && $0.path == info.tree.path
        }.map(\.taskID))
        VStack(alignment: .leading, spacing: 12) {
            WBSectionTitle("스프린트 작업과 연결", symbol: "link")
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    Text(verbatim: item.title + "\n" + source.body).textSelection(.enabled)
                    if let previous = source.notebook(in: baseline), previous.accessible, !source.matches(previous.latest) {
                        Text(verbatim: "이전 자료 · " + previous.latest.title + "\n" + previous.latest.body)
                    }
                    Picker("작업", selection: Binding<UUID?>(get: { original?.id }, set: select)) {
                        if owners.isEmpty { Text("새 작업").tag(UUID?.none) }
                        ForEach(owners.isEmpty ? baseline.tasks.filter { $0.project == project } : owners) { task in
                            let marker = old.contains(task) ? "이전 주소 일치 · " : matchingTree.contains(task.id) ? "같은 워크트리 · " : ""
                            Text(verbatim: marker + task.title + " · " + task.status + " · " + String(task.id.uuidString.prefix(6))).tag(Optional(task.id))
                        }
                    }.disabled(source.linked(in: baseline) != nil)
                    if original == nil, !old.isEmpty || !matchingTree.isEmpty {
                        Toggle("이전 주소·같은 워크트리의 작업을 확인했으며 별개로 생성합니다", isOn: $independent)
                    }
                    Picker("스프린트", selection: $draft.sprintID) {
                        Text("선택하세요").tag(UUID?.none)
                        ForEach(baseline.sprints) { Text($0.title).tag(Optional($0.id)) }
                    }
                    TextField("공유 가능한 제목", text: $draft.title)
                    TextField("담당자", text: Binding(get: { draft.assignee ?? "" }, set: { draft.assignee = $0 }))
                    TextField("완료 조건", text: $draft.criteria, axis: .vertical)
                    TextField("다음 작업", text: $draft.next, axis: .vertical)
                    Text(verbatim: "작업 상태 유지 · " + draft.status)
                    if trees {
                        Toggle("선택한 워크트리도 연결 · \(info.tree.branch)", isOn: $linkTree)
                        Text(verbatim: info.tree.path).font(.caption)
                        Button("워크트리 선택·생성 화면으로") { open(21) }
                    }
                    if let original {
                        if spaces { ForgeWindows(task: original) }
                        Button("작업과 검사·결과 기록 열기") {
                            store.selectedTask = original.id; store.selectedSprint = original.sprintID; store.section = .schedule
                            open(WorkPage.sprint.rawValue)
                        }
                    }
                    if spaces { Button("Herdr 공간 관리") { open(WorkPage.spaces.rawValue) } }
                    WBNotice("선택한 판본의 요약만 이 Mac에 연결합니다. 작업 제목·완료 조건·다음 작업은 공유 설정을 따릅니다. 창이나 작업을 자동 생성하거나 완료하지 않습니다.")
                }.padding(3)
            }
            if !issue.isEmpty { WBNotice(issue, tint: .orange) }
            HStack {
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button(original == nil ? "새 작업 생성 및 연결 승인" : "작업 갱신 및 연결 승인", action: save)
                    .buttonStyle(.borderedProminent)
                    .disabled(!sources || draft.sprintID == nil || (original == nil && (!old.isEmpty || !matchingTree.isEmpty) && !independent))
            }
        }.padding(20).frame(width: 630, height: 640).disabled(busy).interactiveDismissDisabled(busy)
        .onAppear { select(source.linked(in: baseline)?.taskID ?? owners.first?.id) }
    }

    private func select(_ id: UUID?) {
        original = baseline.tasks.first { $0.id == id }
        draft = original ?? SprintTask(project: project, title: "")
        independent = false
    }

    private func open(_ route: Int) { dismiss(); navigate(route, project) }

    private func save() {
        busy = true; issue = ""
        Task { @MainActor in
            defer { busy = false }
            do {
                struct Local: Decodable { let remotes: [ForgeRemote] }
                let current: Local = try await ForgeRequest().call("local", project: project)
                guard current.remotes.contains(where: { $0.id == remote }) else { throw SprintIssue("원격 주소를 다시 확인하세요.") }
                var tree: SprintTreeCode?
                if linkTree && trees {
                    guard let code = try await SprintTreeCode.read(project, paths: [info.tree.path]).first,
                          code.key == info.tree.key, code.branch == info.tree.branch, code.revision == info.tree.sha else {
                        throw SprintIssue("워크트리 또는 커밋이 변경됐습니다. 다시 조회하세요.")
                    }
                    tree = code
                }
                guard sources else { return }
                let snapshot = source
                if store.update({ data in
                    try snapshot.approve(draft, replacing: original, previous: snapshot.linked(in: baseline),
                                         baseline: baseline, fresh: snapshot.list, in: &data)
                    if let tree, let saved = data.tasks.first(where: { $0.id == draft.id }) {
                        try tree.attach(saved, creating: false, to: &data)
                    }
                }) { dismiss() } else { issue = store.error }
            } catch { issue = error.localizedDescription }
        }
    }
}

private struct ForgeWindows: View {
    let task: SprintTask
    @ObservedObject private var model = HerdrModel.shared

    var body: some View {
        WorkspaceFocusButton(project: task.project, terminal: nil)
        if let list = model.list, let owner = list.projects.first(where: { $0.path == task.project }) {
            ForEach(list.spaces.filter { $0.available && $0.project == owner.id }) { space in
                ForEach(space.agents.filter { $0.ticket?.isEmpty == false }) { agent in
                    let key = HerdrModel.Window(space, agent)
                    HStack {
                        Text(verbatim: space.title + " · " + agent.displayName + " · " + agent.status)
                        if model.displayedTasks[key] == task.id { WBBadge("이 작업") }
                        else if model.displayedTasks[key] == nil {
                            Button("작업명 표시") { model.displayedTasks[key] = task.id }
                        }
                        Button("기존 창으로 복귀") {
                            if let ticket = agent.ticket { model.update(["focus-agent", space.project, space.id, ticket]) }
                        }
                    }.disabled(model.readError || !model.activity.isEmpty)
                }
            }
        }
    }
}
