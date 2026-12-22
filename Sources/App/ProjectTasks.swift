import SwiftUI

private struct ProjectTaskRow: Decodable, Identifiable {
    let id, kind, source, title, status, detail: String
    let closed: Bool

    func matches(_ query: String) -> Bool {
        query.isEmpty || source.localizedCaseInsensitiveContains(query) || title.localizedCaseInsensitiveContains(query)
            || status.localizedCaseInsensitiveContains(query) || detail.localizedCaseInsensitiveContains(query)
    }
}

private struct ProjectTaskList: Decodable {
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
        Section("작업 및 TODO") {
            ProjectTaskPanel(project: project).id(project.path)
        }
    }
}

private struct ProjectTaskPanel: View {
    let project: Inventory.Project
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
    private let pageSize = 12

    var body: some View {
        HStack {
            if let local {
                Button("작업 등록", systemImage: "plus") {
                    draft = ProjectTaskEdit(revision: local.revision)
                    editing = true
                }.buttonStyle(.borderedProminent)
                if project.group == "personal" && !local.repo.isEmpty {
                    Button("GitHub 조회…") { confirmGitHub = true }
                        .confirmationDialog("github.com/\(local.repo) 조회", isPresented: $confirmGitHub, titleVisibility: .visible) {
                            Button("Issue·PR 조회") { request("github", [local.repo]) }
                        } message: {
                            Text("gh 로그인 계정으로 최근 변경한 이슈와 PR을 각각 최대 50건 조회합니다. 소스·로컬 작업은 전송하지 않습니다.")
                        }
                }
            }
            Spacer()
            if busy { ProgressView(activity).controlSize(.small) }
            Button("로컬 새로고침", systemImage: "arrow.clockwise") { request("list") }
                .keyboardShortcut("r").help("로컬 작업 새로고침 (⌘R)")
        }
        .disabled(busy || editing)
        .onAppear { if local == nil && !busy { request("list") } }
        Text("원본과 GitHub는 읽기 전용입니다. 등록한 작업은 이 Mac의 MARU에만 저장됩니다.")
            .font(.caption).foregroundStyle(.secondary)
        if !error.isEmpty { Text(error).foregroundStyle(.red).textSelection(.enabled) }
        if editing { editor }
        if let local {
            if project.group != "personal" || local.repo.isEmpty {
                Text("GitHub 조회는 github.com origin이 있는 개인 프로젝트에서만 가능합니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            let notes = local.notes + (remote?.notes ?? [])
            if !notes.isEmpty {
                Text(notes.joined(separator: " · "))
                    .font(.caption).foregroundStyle(.secondary)
            }
            taskList(remote.map { local.rows + $0.rows } ?? local.rows)
        }
    }

    private var editor: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("작업 제목 (1~300자)", text: $draft.title).textFieldStyle(.roundedBorder)
                .focused($editingTitle).onAppear { editingTitle = true }
            HStack {
                Picker("작업 상태", selection: $draft.status) {
                    ForEach(["대기", "진행 중", "보류", "완료"], id: \.self) { Text($0) }
                }.fixedSize()
                Spacer()
                Button("취소") { editing = false }.keyboardShortcut(.cancelAction)
                Button("저장 검토…") { approve = true }
                    .keyboardShortcut(.return, modifiers: .command)
                    .help("저장할 내용 검토 (⌘↩)")
                    .disabled(draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || draft.title.unicodeScalars.count > 300)
                    .confirmationDialog("\(project.name) · 로컬 작업 \(draft.id.isEmpty ? "등록" : "수정")", isPresented: $approve, titleVisibility: .visible) {
                        Button("저장 승인") { request("save", ["--approve"], edit: draft) }
                    } message: { Text("\(draft.title)\n상태: \(draft.status)\nMARU의 로컬 작업 기록만 변경합니다.") }
            }
        }.disabled(busy)
    }

    private func taskList(_ rows: [ProjectTaskRow]) -> some View {
        let query = search.trimmingCharacters(in: .whitespacesAndNewlines)
        let unfiltered = kind == "전체" && source == "모든 출처" && state == "모든 상태" && query.isEmpty
        let result = unfiltered ? rows : rows.filter { row in
            (kind == "전체" || kind == row.kind)
                && (source == "모든 출처" || source == row.source || (source == "GitHub" && ["Issue", "PR"].contains(row.source)))
                && (state == "모든 상태" || row.closed == (state == "종료")) && row.matches(query)
        }
        let last = max(0, result.count - 1) / pageSize
        let current = min(page, last)
        return VStack(alignment: .leading, spacing: 10) {
            Picker("구분", selection: $kind) {
                ForEach(["전체", "작업", "TODO"], id: \.self) { Text($0) }
            }.pickerStyle(.segmented).labelsHidden()
            HStack {
                Picker("출처", selection: $source) {
                    ForEach(["모든 출처", "MARU", "Spec Kit", "agent-workbench", "체크리스트", "TODO", "FIXME", "HACK", "GitHub", "Issue", "PR"], id: \.self) { Text($0) }
                }.labelsHidden().fixedSize()
                Picker("상태", selection: $state) {
                    ForEach(["모든 상태", "미종료", "종료"], id: \.self) { Text($0) }
                }.labelsHidden().fixedSize()
                ProjectSearchField(prompt: "제목·상태·경로 검색", text: $search)
            }
            HStack {
                Text("\(result.count)건 / 전체 \(rows.count)건").monospacedDigit().foregroundStyle(.secondary)
                Spacer()
                if last > 0 {
                    Button("이전") { page = current - 1 }.disabled(current == 0)
                    Text("\(current + 1) / \(last + 1)").monospacedDigit()
                    Button("다음") { page = current + 1 }.disabled(current == last)
                }
            }
            if result.isEmpty && !busy {
                if !unfiltered {
                    HStack {
                        Text("조건에 맞는 작업이나 TODO가 없습니다.").foregroundStyle(.secondary)
                        Spacer()
                        Button("검색 및 필터 초기화") {
                            kind = "전체"
                            source = "모든 출처"
                            state = "모든 상태"
                            search = ""
                        }
                    }
                } else {
                    Label("표시할 작업이나 TODO가 없습니다.", systemImage: "checklist").foregroundStyle(.secondary)
                }
            }
            ForEach(result.dropFirst(current * pageSize).prefix(pageSize)) { row in
                Divider()
                HStack {
                    Image(systemName: row.closed ? "checkmark.circle" : "circle")
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 3) {
                        Text("\(row.kind) · \(row.source) · \(row.status)").font(.caption).foregroundStyle(.secondary)
                        Text(row.title)
                        if !row.detail.isEmpty { Text(row.detail).font(.caption).foregroundStyle(.secondary) }
                    }.textSelection(.enabled)
                    Spacer()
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
        .onChange(of: [kind, source, state, search]) { page = 0 }
    }

    private func begin(_ row: ProjectTaskRow, status: String) {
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
