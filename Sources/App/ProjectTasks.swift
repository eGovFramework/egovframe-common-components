import SwiftUI

struct ProjectTaskRow: Decodable, Identifiable, Equatable {
    let id, kind, source, title, status, detail: String
    let closed: Bool
    var fileRevision: String?
    var contextHash: String?

    func matches(_ query: String) -> Bool {
        query.isEmpty || source.localizedCaseInsensitiveContains(query) || title.localizedCaseInsensitiveContains(query)
            || status.localizedCaseInsensitiveContains(query) || detail.localizedCaseInsensitiveContains(query)
    }
}

struct ProjectTaskList: Decodable {
    let rows: [ProjectTaskRow]
    let notes: [String]
    let revision, repo: String
}

private struct ProjectTaskEdit: Encodable {
    var id = ""
    var title = ""
    var status = "대기"
    var revision: String
}

struct ProjectTasks: View {
    let project: Inventory.Project
    let navigate: (Int, String?) -> Void

    var body: some View {
        ProjectTaskPanel(project: project, navigate: navigate).id(project.path)
    }
}

private struct ProjectTaskPanel: View {
    @EnvironmentObject private var sprint: SprintStore
    let project: Inventory.Project
    let navigate: (Int, String?) -> Void
    @AppStorage("workspaceSourcesEnabled") private var sourcesEnabled = true
    @ViewState private var review: SprintSource?
    @ViewState private var local: ProjectTaskList?
    @ViewState private var remote: ProjectTaskList?
    @ViewState private var draft = ProjectTaskEdit(revision: "")
    @ViewState private var editing = false
    @ViewState private var approve = false
    @ViewState private var confirmGitHub = false
    @ViewState private var activity = ""
    private var busy: Bool { !activity.isEmpty }
    @FocusState private var editingTitle: Bool
    @ViewState private var error = ""
    @ViewState private var kind = "전체"
    @ViewState private var source = "모든 출처"
    @ViewState private var state = "모든 상태"
    @ViewState private var search = ""
    @ViewState private var page = 0
    @ViewState private var sortByTitle = false
    @EnvironmentObject private var memory: ProjectMemory
    private let pageSize = 12

    var body: some View {
        Section {
            actions
            WBNotice("작업 등록은 이 Mac에만 저장됩니다. 원격 기여는 별도 조회와 게시 승인이 필요합니다.", symbol:"lock")
            if !error.isEmpty && !editing {
                WBNotice(error,symbol:"exclamationmark.triangle",tint:.orange).textSelection(.enabled)
            }
            if let local {
                if !project.personalAllowed || local.repo.isEmpty {
                    WBNotice("GitHub 빠른 조회는 github.com origin이 있는 개인 프로젝트 전용입니다. 다른 원격은 기여 화면에서 선택하세요.", symbol:"lock")
                } else {
                    HStack {
                        Text(verbatim:local.repo).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Spacer()
                        WBBadge(remote == nil ? "GitHub 미조회" : "GitHub 조회 결과 \(remote?.rows.count ?? 0)건",
                                tint:remote == nil ? .secondary : .indigo)
                    }
                }
                let notes = local.notes + (remote?.notes ?? [])
                if !notes.isEmpty {
                    WBStateNotice(.partial(notes.joined(separator: " · ")))
                }
            }
        }
        .sheet(isPresented:$editing) { editor }
        .sheet(item: $review) { item in
            SprintSourceReview(store: sprint, source: item, baseline: sprint.data) { fresh in
                local = fresh
                if remote?.repo != fresh.repo { remote = nil }
            }
        }
        ForgePanel(project: project, navigate: navigate)
        if let local {
            Section {
                taskList(remote.map { local.rows + $0.rows } ?? local.rows)
            }
            Section {
                HStack {
                    WBSectionTitle("작업 후 검토", symbol: "checklist")
                    Spacer()
                    Button("프로젝트 테스트") { navigate(ProjectSection.tests, project.path) }
                    Button("산출물 검토") { navigate(24, project.path) }
                }
            }
        }
    }

    private var actions: some View {
        HStack {
            if let local {
                Button("작업 등록", systemImage: "plus") {
                    error = ""
                    draft = ProjectTaskEdit(revision: local.revision)
                    editing = true
                }.buttonStyle(.borderedProminent)
                if project.personalAllowed && !local.repo.isEmpty {
                    Button("GitHub 조회…") { confirmGitHub = true }
                        .confirmationDialog("github.com/\(local.repo) 조회", isPresented: $confirmGitHub, titleVisibility: .visible) {
                            Button("Issue·PR 조회") { request("github", [local.repo]) }
                        } message: {
                            Text("gh 로그인 계정으로 최근 변경한 이슈와 PR을 각각 최대 50건 조회합니다. 소스·로컬 작업은 전송하지 않습니다.")
                        }
                }
            }
            Spacer()
            if busy && local == nil { WBLoading(activity) }
            else if busy { ProgressView(activity).controlSize(.small) }
            Button("로컬 새로고침", systemImage: "arrow.clockwise") { request("list") }
                .labelStyle(.iconOnly).keyboardShortcut("r").help("로컬 작업 새로고침 (⌘R) · GitHub는 별도로 조회하세요.")
        }
        .disabled(busy || editing)
        .onAppear {
            guard local == nil, !busy else { return }
            if let last = memory.saved {
                kind = last.taskKind
                source = last.taskSource
                state = last.taskState
                page = last.page
                sortByTitle = last.sortByTitle
            }
            request("list")
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 12) {
            WBSectionTitle(draft.id.isEmpty ? "로컬 작업 등록" : "로컬 작업 수정",symbol:"checklist")
            Text(project.name).foregroundStyle(.secondary)
            TextField("작업 제목 (1~300자)", text: $draft.title).textFieldStyle(.roundedBorder)
                .focused($editingTitle).onAppear { editingTitle = true }
            if draft.title.unicodeScalars.count > 300 {
                WBNotice("제목을 300자 이내로 줄이세요.",symbol:"exclamationmark.triangle",tint:.orange)
            }
            if !error.isEmpty { WBNotice(error,symbol:"exclamationmark.triangle",tint:.orange).textSelection(.enabled) }
            HStack {
                Picker("작업 상태", selection: $draft.status) {
                    ForEach(["대기", "진행 중", "보류", "완료"], id: \.self) { Text($0) }
                }.fixedSize()
                Spacer()
                if busy { ProgressView().controlSize(.small).accessibilityLabel(activity) }
                Button("취소") { editing = false; error = "" }.keyboardShortcut(.cancelAction)
                Button("저장 검토…") { approve = true }
                    .buttonStyle(.borderedProminent).keyboardShortcut(.return, modifiers: .command)
                    .help("저장할 내용 검토 (⌘↩)")
                    .disabled(draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.title.unicodeScalars.count > 300)
                    .confirmationDialog("\(project.name) · 로컬 작업 \(draft.id.isEmpty ? "등록" : "수정")", isPresented: $approve, titleVisibility: .visible) {
                        Button("저장 승인") { request("save", ["--approve"], edit: draft) }
                    } message: { Text("\(draft.title)\n상태: \(draft.status)\nMARU의 로컬 작업 기록만 변경합니다.") }
            }
        }.padding(20).frame(width:460).disabled(busy).interactiveDismissDisabled()
    }

    private func taskList(_ rows: [ProjectTaskRow]) -> some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let unfiltered = kind == "전체" && source == "모든 출처" && state == "모든 상태" && query.isEmpty
        let matching = unfiltered ? rows : rows.filter { row in
            (kind == "전체" || kind == row.kind)
                && (source == "모든 출처" || source == row.source || (source == "GitHub" && ["Issue", "PR"].contains(row.source)))
                && (state == "모든 상태" || row.closed == (state == "종료")) && row.matches(query)
        }
        let result = sortByTitle ? matching.sorted { $0.title.localizedStandardCompare($1.title) == .orderedAscending } : matching
        let last = max(0, result.count - 1) / pageSize
        let current = min(page, last)
        let closed = result.lazy.filter(\.closed).count
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing:16) {
                WBMetric("조회 결과",value:"\(result.count) / \(rows.count)",symbol:"list.bullet")
                WBMetric("미종료",value:"\(result.count - closed)건",symbol:"circle.dashed",tint:.indigo)
                WBMetric("종료",value:"\(closed)건",symbol:"checkmark.circle",tint:.teal)
            }
            if !result.isEmpty {
                ProgressView(value:Double(closed),total:Double(result.count)).tint(.teal)
                    .accessibilityLabel("조회 결과 중 종료 비율")
                    .accessibilityValue("\(result.count)건 중 \(closed)건")
            }
            Picker("구분", selection: $kind) {
                ForEach(ProjectViewState.kinds, id: \.self) { Text($0) }
            }.pickerStyle(.segmented).labelsHidden()
            HStack {
                Picker("출처", selection: $source) {
                    ForEach(ProjectViewState.sources, id: \.self) { Text($0) }
                }.labelsHidden().fixedSize()
                Picker("상태", selection: $state) {
                    ForEach(ProjectViewState.states, id: \.self) { Text($0) }
                }.labelsHidden().fixedSize()
                ProjectSearchField(prompt: "제목·상태·경로 검색", text: $search)
                Toggle("제목순", isOn: $sortByTitle).toggleStyle(.button).fixedSize()
            }
            if !unfiltered || last > 0 {
                HStack {
                    if !unfiltered {
                        Button("검색 및 필터 초기화") {
                            kind = "전체"
                            source = "모든 출처"
                            state = "모든 상태"
                            search = ""
                        }
                    }
                    Spacer()
                    if last > 0 {
                        Button("이전") { page = current - 1 }.disabled(current == 0).accessibilityLabel("이전 페이지")
                        Text("\(current + 1) / \(last + 1)").monospacedDigit()
                        Button("다음") { page = current + 1 }.disabled(current == last).accessibilityLabel("다음 페이지")
                    }
                }
            }
            if result.isEmpty && !busy {
                WBStateNotice(.empty(unfiltered ? "표시할 작업이나 TODO가 없습니다." : "조건에 맞는 작업이나 TODO가 없습니다."))
            }
            ForEach(result.dropFirst(current * pageSize).prefix(pageSize)) { row in
                Divider()
                HStack(alignment:.top,spacing:12) {
                    Image(systemName: row.closed ? "checkmark.circle.fill" : "circle")
                        .foregroundStyle(row.closed ? Color.teal : .indigo)
                        .accessibilityLabel(row.closed ? "종료" : "미종료")
                    VStack(alignment: .leading, spacing: 4) {
                        Text(verbatim:row.title).fontWeight(.medium)
                        HStack {
                            Text("\(row.kind) · \(row.source)").foregroundStyle(.secondary)
                            Text(verbatim:row.status).foregroundStyle(row.closed ? Color.teal : .indigo)
                        }.font(.caption)
                        if !row.detail.isEmpty { Text(verbatim:row.detail).font(.caption).foregroundStyle(.secondary) }
                        if sourcesEnabled, let list = row.isGitHub ? remote : local {
                            let item = SprintSource(project: project.path, row: row, list: list)
                            SprintSourceBadge(store: sprint, source: item) { review = item }
                        }
                    }.textSelection(.enabled)
                    Spacer()
                    Button("자료함에 추가", systemImage:"tray.and.arrow.down") {
                        guard let list = ["Issue","PR"].contains(row.source) ? remote : local else { return }
                        var imported: UUID?
                        if sprint.update({ data in
                            imported = try SprintNotebook.importTask(row, project:project.path, list:list, into:&data)
                        }) {
                            sprint.selectedNote = imported
                            sprint.section = .notes
                            navigate(WorkPage.sprint.rawValue, project.path)
                        } else { error = sprint.error }
                    }.labelStyle(.iconOnly).help("스프린트 자료함에 추가")
                    if row.source == "MARU" {
                        Button("수정") { begin(row, status: row.status) }
                            .accessibilityLabel(row.title + " 수정")
                        if !row.closed {
                            Button("완료…") { begin(row, status: "완료") }
                                .accessibilityLabel(row.title + " 완료 검토")
                        }
                    }
                }.disabled(busy || editing)
            }
        }
        .onChange(of: [kind, source, state, search, String(sortByTitle)]) {
            page = 0
            memory.update {
                $0.taskKind = kind; $0.taskSource = source; $0.taskState = state
                $0.sortByTitle = sortByTitle; $0.page = 0
            }
        }
        .onChange(of: page) { _, value in
            if search.isEmpty { memory.update { $0.page = value } }
        }
    }

    private func begin(_ row: ProjectTaskRow, status: String) {
        error = ""
        draft = ProjectTaskEdit(id: row.id, title: row.title, status: status, revision: local?.revision ?? "")
        editing = true
    }

    private func request(_ action: String, _ extra: [String] = [], edit: ProjectTaskEdit? = nil) {
        guard !busy else { return }
        let args = [action, project.path] + extra
        activity = action == "save" ? "저장 중" : action == "github" ? "GitHub 조회 중" : "작업 불러오는 중"
        error = ""
        Task { @MainActor in
            defer { activity = "" }
            do {
                let response = try await Task.detached {
                    let input = try edit.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
                    let data = try queryData("project-tasks", args, input: input)
                    return try JSONDecoder().decode(ProjectTaskList.self, from: data)
                }.value
                if action == "github" {
                    remote = response
                } else {
                    local = response
                    if remote?.repo != response.repo { remote = nil }
                    editing = false
                }
                if action != "list" {
                    page = 0
                    kind = "전체"
                    source = action == "save" ? "MARU" : "GitHub"
                    state = "모든 상태"
                    search = ""
                }
            } catch { self.error = error.localizedDescription }
        }
    }
}
