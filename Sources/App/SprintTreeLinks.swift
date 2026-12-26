import SwiftUI
import AppKit

struct SprintTreeCode: Decodable, Equatable, Sendable {
    let path, key, revision, branch: String
    let count, conflicts: Int
    let remote: String

    func concerns(_ link: SprintWorkspaceLink) -> Bool {
        link.kind == "tree" && (link.key == key || link.path == path)
    }

    var review: String? {
        if branch.isEmpty { return "분리된 HEAD · 브랜치로 전환하고 다시 확인하세요." }
        if revision.isEmpty { return "첫 커밋 뒤 다시 확인하세요." }
        return nil
    }

    func review(_ link: SprintWorkspaceLink) -> String? {
        if link.key != key { return "경로 재사용 · 기존 연결을 검토하세요." }
        if link.path != path { return "워크트리 이동 · 이전 위치: \(link.path)" }
        return review
    }

    static func read(_ project: String, paths: [String]) async throws -> [Self] {
        try await Task.detached {
            let data = try queryData("project-trees", ["related", project] + paths)
            return try JSONDecoder().decode([Self].self, from:data)
        }.value
    }

    func verify(_ project: String) async throws {
        let current = try await Self.read(project, paths:[path]).first
        guard review == nil, current?.key == key, current?.path == path,
              current?.branch == branch, current?.revision == revision else {
            throw SprintIssue("워크트리 상태가 바뀌었습니다. 새로고침한 뒤 다시 확인하세요.")
        }
    }

    func attach(_ task: SprintTask, creating: Bool, to data: inout SprintData) throws {
        if let review { throw SprintIssue(review) }
        if creating {
            if let id = task.sprintID, !data.sprints.contains(where: { $0.id == id }) {
                throw SprintIssue("대상 스프린트를 다시 선택하세요.")
            }
            data.tasks.append(task)
        } else if !data.tasks.contains(task) {
            throw SprintIssue("선택한 작업이 변경되었습니다. 다시 확인하세요.")
        }
        try data.linkWorkspace(SprintWorkspaceLink(taskID:task.id, project:task.project, kind:"tree",
                                                  key:key, revision:revision, label:branch, path:path))
    }
}

struct TreeSprintEditor: View {
    @ObservedObject var store: SprintStore
    let project: String
    let code: SprintTreeCode
    @ViewState private var sprintID: UUID?
    @ViewState private var title = ""
    @ViewState private var criteria = ""
    @ViewState private var busy = false
    @ViewState private var issue = ""

    private func label(_ task: SprintTask) -> String {
        let sprint = store.data.sprints.first { $0.id == task.sprintID }?.title ?? "미배정"
        return "\(sprint) · \(task.title) · \(task.status)"
    }

    var body: some View {
        let tasks = store.data.tasks.filter { $0.project == project }
        let linked = (store.data.workspaceLinks ?? []).filter { $0.project == project && code.concerns($0) }
        let available = tasks.filter { task in !linked.contains { $0.taskID == task.id } }
        Group {
            ForEach(linked) { link in
                let task = tasks.first { $0.id == link.taskID }
                HStack {
                    Text(verbatim:task.map(label) ?? "연결 작업 확인 필요")
                    Spacer()
                    if let task, code.key == link.key, code.review == nil,
                       code.path != link.path || code.revision != link.revision || code.branch != link.label {
                        Button("현재 위치·버전으로 갱신") { attach(task) }
                    }
                    Button("연결 해제") { store.update { $0.unlinkWorkspace(link.id) } }
                }
                if let warning = code.review(link) { WBNotice(warning,tint:.orange) }
            }
            if let warning = code.review {
                if linked.isEmpty { WBNotice(warning,tint:.orange) }
            } else {
                Menu("기존 작업에 연결") {
                    ForEach(available) { task in Button(label(task)) { attach(task) } }
                }.disabled(available.isEmpty)
                DisclosureGroup("새 작업을 만들어 연결") {
                    Picker("대상 스프린트",selection:$sprintID) {
                        Text("미배정").tag(nil as UUID?)
                        ForEach(store.data.sprints) { sprint in Text(sprint.title).tag(Optional(sprint.id)) }
                    }
                    TextField("작업 제목",text:$title)
                    TextField("완료 조건",text:$criteria)
                    let name = title.trimmingCharacters(in:.whitespacesAndNewlines)
                    Button("작업 생성 및 연결") {
                        attach(SprintTask(sprintID:sprintID,project:project,title:name,criteria:criteria), creating:true)
                    }.disabled(name.isEmpty)
                }
            }
            if busy { ProgressView("연결 확인 중…") }
            if !issue.isEmpty { WBNotice(issue,tint:.orange) }
            if !store.error.isEmpty { WBNotice(store.error,tint:.orange) }
        }.disabled(busy)
    }

    private func attach(_ task: SprintTask, creating: Bool = false) {
        busy = true
        issue = ""
        Task { @MainActor in
            defer { busy = false }
            do {
                try await code.verify(project)
                if store.update({ try code.attach(task,creating:creating,to:&$0) }), creating {
                    title = ""
                    criteria = ""
                }
            } catch { issue = error.localizedDescription }
        }
    }
}

struct SprintTreeLinks: View {
    @ObservedObject var store: SprintStore
    let task: SprintTask
    @ViewState private var codes: [SprintTreeCode] = []
    @ViewState private var issue = ""
    @ViewState private var loading = false
    @ViewState private var refresh = 0

    var body: some View {
        Group {
            let links = store.data.links(for:task).filter { $0.kind == "tree" }
            if !links.isEmpty {
                VStack(alignment:.leading,spacing:8) {
                    HStack {
                        Text("관련 코드").font(.headline)
                        Button("새로고침",systemImage:"arrow.clockwise") { refresh += 1 }.labelStyle(.iconOnly)
                        if loading { ProgressView().controlSize(.small) }
                        Spacer()
                        WorkspaceFocusButton(project:task.project,terminal:nil)
                    }
                    if !issue.isEmpty { WBNotice(issue,tint:.orange) }
                    ForEach(links) { link in
                        let code = codes.first { $0.path == link.path }
                        HStack {
                            Text(verbatim:link.path).textSelection(.enabled)
                            Spacer()
                            Button("연결 해제") { store.update { $0.unlinkWorkspace(link.id) } }
                        }
                        if let code {
                            if let warning = code.review(link) { WBNotice(warning,tint:.orange) }
                            if code.key == link.key {
                                let branch = code.branch.isEmpty ? "분리된 HEAD" : code.branch
                                Text(verbatim:"\(branch) · \(code.revision.prefix(8)) · 변경 \(code.count)개 · 충돌 \(code.conflicts)개")
                                Text(verbatim:code.remote).foregroundStyle(.secondary)
                                if link.revision != code.revision || link.label != code.branch {
                                    Text("연결 당시: \(link.label) · \(link.revision.prefix(8))").font(.caption)
                                }
                                if code.review == nil {
                                    Button("Finder에서 열기") { open(code) }
                                }
                            }
                        } else if !loading {
                            WBNotice("이동·삭제 또는 등록 상태 확인 필요 · \(link.label)",tint:.orange)
                        }
                    }
                }
                .task(id:links) { await load(links) }
                .id(refresh)
            }
        }
    }

    private func load(_ links: [SprintWorkspaceLink]) async {
        loading = true
        codes = []
        issue = ""
        do {
            let result = try await SprintTreeCode.read(task.project,paths:links.map(\.path))
            guard !Task.isCancelled else { return }
            codes = result
        } catch {
            guard !Task.isCancelled else { return }
            issue = error.localizedDescription
        }
        loading = false
    }

    private func open(_ code: SprintTreeCode) {
        Task { @MainActor in
            do {
                try await code.verify(task.project)
                NSWorkspace.shared.open(URL(fileURLWithPath:code.path,isDirectory:true))
            } catch { issue = error.localizedDescription }
        }
    }
}
