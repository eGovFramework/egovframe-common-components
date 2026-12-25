import SwiftUI

struct SprintQuickNote: View {
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]

    var body: some View {
        NotebookEditor(store: store, projects: projects, seed: SprintNoteDraft(sprintID: store.selectedSprint), quick: true)
    }
}

struct NotebookProjectPicker: View {
    let projects: [Inventory.Project]
    @Binding var project: String

    var body: some View {
        Picker("소속", selection: $project) {
            Text("개인 수신함").tag("")
            ForEach(projects) { item in Text("\(item.name) · \(item.scope)").tag(item.path) }
            if !project.isEmpty && !projects.contains(where: { $0.path == project }) {
                Text("등록 해제된 프로젝트").tag(project)
            }
        }
    }
}

struct NotebookEditor: View {
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]
    let quick: Bool
    @Environment(\.dismiss) private var dismiss
    @ViewState private var draft: SprintNoteDraft
    @ViewState private var saved: SprintNoteDraft?
    @ViewState private var message = ""
    @ViewState private var closed = false
    @ViewState private var forked = false

    init(store: SprintStore, projects: [Inventory.Project], seed: SprintNoteDraft, quick: Bool = false) {
        self.store = store
        self.projects = projects
        self.quick = quick
        _draft = ViewState(initialValue: seed)
        _initial = ViewState(initialValue: seed)
        _saved = ViewState(initialValue: store.data.drafts.contains { $0.id == seed.id } ? seed : nil)
    }

    private var original: SprintNote? { store.data.notes.first { $0.id == draft.noteID } }
    private var blocked: Bool { draft.base != nil && original?.accessible != true }
    private var conflicting: Bool { original?.latest.id != draft.base }

    var body: some View {
        Group {
            if quick {
                Section("빠른 메모") {
                    NotebookProjectPicker(projects: projects, project: $draft.project)
                    TextField("아이디어나 다음 행동을 적으세요", text: $draft.body, axis: .vertical).lineLimit(2...5)
                    HStack {
                        Label("이 Mac에만 저장", systemImage: "lock").foregroundStyle(.secondary)
                        Spacer()
                        Button("메모 저장") { commit() }.disabled(draft.body.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                    }
                    status
                }
            } else {
                VStack(spacing: 0) {
                    Form {
                        if blocked { Text("원본 삭제 또는 접근 권한 변경으로 편집할 수 없습니다.") }
                        else { fields }
                    }.formStyle(.grouped)
                    Divider()
                    HStack {
                        status
                        Spacer()
                        Button("닫기") { if flush() { closed = true; dismiss() } }.keyboardShortcut(.cancelAction)
                        Button("버전 저장") { commit() }.keyboardShortcut("s", modifiers: .command).disabled(conflicting || blocked)
                    }.padding()
                }.frame(minWidth: 560, idealWidth: 700, minHeight: 540, idealHeight: 680)
                    .interactiveDismissDisabled()
            }
        }
        .onChange(of: draft.project) { _, _ in draft.localOnly = true }
        .onChange(of: store.selectedSprint) { _, id in if quick && draft.body.isEmpty { draft.sprintID = id } }
        .task(id: draft) {
            guard dirty else { return }
            do { try await Task.sleep(for: .milliseconds(350)) } catch { return }
            if !closed { _ = flush() }
        }
        .onDisappear { if !closed && dirty { _ = flush() } }
    }

    @ViewBuilder private var fields: some View {
        Section {
            TextField("제목 (선택)", text: $draft.title)
            Picker("종류", selection: $draft.kind) { ForEach(SprintNotebook.kinds, id: \.self) { Text($0) } }
            NotebookProjectPicker(projects: projects, project: $draft.project).disabled(original?.project.isEmpty == false)
            Picker("스프린트", selection: $draft.sprintID) {
                Text("미지정").tag(nil as UUID?)
                ForEach(store.data.sprints) { Text($0.title).tag(Optional($0.id)) }
            }
            TextField("태그 · 쉼표로 구분", text: $draft.tags)
            TextField("원본 링크 · https://", text: $draft.origin)
            Toggle("이 Mac에서만 처리", isOn: $draft.localOnly).disabled(draft.project.isEmpty)
            Text("저장만으로 전송하지 않습니다. 원격 모델 사용은 개선안에서 별도 확인합니다.").font(.caption).foregroundStyle(.secondary)
        }
        Section("Markdown") {
            TextEditor(text: $draft.body).font(.system(.body, design: .monospaced)).frame(minHeight: 180)
        }
        if conflicting, let original {
            Section("충돌 · 최신 확정본과 내 초안을 비교하세요") {
                Text(verbatim: SprintNotebook.label(original.latest.title, original.latest.body)).bold()
                Text(verbatim: original.latest.body).textSelection(.enabled)
                Text("두 버전은 보존됩니다. 내 초안의 제목·태그·본문·공개 범위를 확인한 후 새 버전으로 저장하세요.")
                Button("최신 버전을 기준으로 편집 계속") {
                    draft.base = original.latest.id
                    draft.localOnly = true
                    if !original.project.isEmpty { draft.project = original.project }
                }
            }
        }
    }

    @ViewBuilder private var status: some View {
        VStack(alignment: .leading, spacing: 3) {
            if forked { Text("다른 창의 변경과 별도로 임시 저장했습니다.") }
            if !message.isEmpty { Text(verbatim: message) }
            if dirty { Text("임시 저장 대기") }
            else if saved != nil { Text("자료함에 임시 저장됨") }
            else if message.isEmpty { Text("작성 중인 메모도 자료함에 임시 저장합니다.") }
        }.font(.caption).foregroundStyle(.secondary)
    }

    // The initial editor value is not itself an edit. A fresh quick note is reset
    // after committing, leaving the chosen project in place for the next entry.
    @ViewState private var initial: SprintNoteDraft
    private var dirty: Bool {
        if let saved { return draft != saved }
        if quick { return !draft.body.isEmpty }
        return initial != draft
    }

    private func flush(force: Bool = false) -> Bool {
        guard !blocked, force || dirty else { return true }
        var result = draft
        guard store.update({ result = try SprintNotebook.save(draft, expected: saved?.stamp, in: &$0) }) else {
            message = store.error
            return false
        }
        if result.id != draft.id { forked = true }
        saved = result
        draft = result
        message = ""
        return true
    }

    private func commit() {
        guard flush(force: true) else { return }
        guard store.update({ try SprintNotebook.commit(draft, in: &$0) }) else { message = store.error; return }
        store.selectedNote = draft.noteID
        if quick {
            let project = draft.project
            draft = SprintNoteDraft(sprintID: store.selectedSprint)
            draft.project = project
            saved = nil
            message = "자료함에 저장했습니다."
        } else { closed = true; dismiss() }
    }
}
