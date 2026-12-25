import SwiftUI
import UniformTypeIdentifiers

struct NotebookImport: View {
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]
    @Environment(\.dismiss) private var dismiss
    @ViewState private var kind = "붙여넣기"
    @ViewState private var project = ""
    @ViewState private var file: URL?
    @ViewState private var text = ""
    @ViewState private var selection = NSRange(location: 0, length: 0)
    @ViewState private var title = ""
    @ViewState private var tasks: ProjectTaskList?
    @ViewState private var query = ""
    @ViewState private var checkpoints: [SprintCheckpoint] = []
    @ViewState private var selected = ""
    @ViewState private var busy = false
    @ViewState private var message = ""

    private var checkpoint: SprintCheckpoint? { checkpoints.first { $0.id == selected } }
    private var personal: Bool { projects.contains { $0.path == project && $0.personalAllowed } }
    private var source: String { kind == "체크포인트" ? checkpoint?.summary ?? "" : text }
    private var excerpt: String {
        guard kind != "붙여넣기" else { return text }
        guard selection.length > 0, let range = Range(selection, in: source) else { return "" }
        return String(source[range])
    }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section("자료 가져오기") {
                    Picker("출처", selection: $kind) {
                        ForEach(["붙여넣기", "Markdown", "프로젝트 작업", "체크포인트"], id: \.self) { Text($0) }
                    }.pickerStyle(.segmented)
                    NotebookProjectPicker(projects: projects, project: $project)
                    Text("가져온 내용은 이 Mac에서만 처리합니다. 원본 파일과 작업 기록은 변경하지 않습니다.").font(.caption).foregroundStyle(.secondary)
                }
                if kind == "프로젝트 작업" { projectTasks }
                else {
                    if kind == "체크포인트" { checkpointPicker }
                    else if kind == "Markdown" {
                        Button("Markdown 파일 선택…") { chooseFile() }
                        if let file { Text(verbatim: file.path).textSelection(.enabled) }
                    }
                    if kind == "붙여넣기" {
                        TextField("제목 (선택)", text: $title)
                        Section("가져올 부분만 직접 붙여넣으세요") { TextEditor(text: $text).frame(minHeight: 180) }
                    } else if !source.isEmpty {
                        Section("원문에서 가져올 구간을 선택하세요") {
                            ExcerptSelector(text: source, selection: $selection).frame(height: 180).id(source)
                            Text("선택 \(excerpt.count)자").font(.caption)
                            TextField("제목 (선택)", text: $title)
                        }
                    }
                }
            }.formStyle(.grouped).disabled(busy)
            Divider()
            HStack {
                if busy { ProgressView().controlSize(.small) }
                Text(verbatim: message).font(.caption)
                Spacer()
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button("가져오기") { add() }.keyboardShortcut(.defaultAction).disabled(!ready || busy)
            }.padding()
        }.frame(minWidth: 560, idealWidth: 680, minHeight: 470, idealHeight: 600)
        .onChange(of: kind) { _, _ in clear() }
        .onChange(of: project) { _, _ in if kind == "체크포인트" || kind == "프로젝트 작업" { clear() } }
        .onChange(of: selected) { _, _ in selection = NSRange(location: 0, length: 0); title = "" }
    }

    private var ready: Bool {
        if kind == "프로젝트 작업" { return !project.isEmpty && tasks?.rows.contains(where: { $0.id == selected && $0.matches(query) }) == true }
        if kind == "체크포인트" && !personal { return false }
        return !excerpt.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
    }

    @ViewBuilder private var projectTasks: some View {
        Button("프로젝트 작업·TODO 읽기") { load() }.disabled(project.isEmpty)
        Text("GitHub 이슈·PR은 프로젝트 작업 화면에서 조회 후 가져오세요. 최근 변경된 항목별 최대 50건입니다.").font(.caption).foregroundStyle(.secondary)
        if let tasks {
            if !tasks.notes.isEmpty { Text(verbatim: tasks.notes.joined(separator: "\n")).font(.caption) }
            TextField("작업 검색", text: $query)
            let rows = tasks.rows.filter { $0.matches(query) }
            if rows.isEmpty { Text("표시할 작업이 없습니다.") }
            else {
                ScrollView {
                    LazyVStack(alignment: .leading, spacing: 8) {
                        ForEach(rows) { row in
                            Button { selected = row.id } label: {
                                HStack {
                                    Image(systemName: row.id == selected ? "checkmark.circle.fill" : "circle")
                                    VStack(alignment: .leading) {
                                        Text(verbatim: row.title)
                                        Text(verbatim: "\(row.source) · \(row.status) · \(row.detail)").font(.caption).foregroundStyle(.secondary)
                                    }
                                }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                            }.buttonStyle(.plain)
                        }
                    }
                }.frame(height: 230)
            }
        }
    }

    @ViewBuilder private var checkpointPicker: some View {
        Button("개인 프로젝트의 체크포인트 읽기") { load() }.disabled(!personal)
        if !checkpoints.isEmpty {
            Picker("체크포인트", selection: $selected) {
                Text("선택").tag("")
                ForEach(checkpoints, id: \.id) { item in
                    Text("\(Date(timeIntervalSince1970: item.updated).formatted()) · \(item.goal)").tag(item.id)
                }
            }
            if let checkpoint, checkpoint.summary.isEmpty { Text("저장된 요약이 없습니다.") }
        }
    }

    private func clear() {
        selected = ""; title = ""; text = ""; message = ""; query = ""
        tasks = nil; checkpoints = []; file = nil; selection = NSRange(location: 0, length: 0)
    }

    private func load() {
        clear()
        busy = true
        let path = project
        Task { @MainActor in
            defer { busy = false }
            do {
                if kind == "체크포인트" {
                    checkpoints = try await Task.detached {
                        let input = try JSONEncoder().encode(["project": path])
                        let data = try queryData("sprint-guard", ["checkpoints"], input: String(decoding: input, as: UTF8.self))
                        return try JSONDecoder().decode([SprintCheckpoint].self, from: data)
                    }.value
                    if checkpoints.isEmpty { message = "저장된 체크포인트가 없습니다." }
                } else {
                    tasks = try await Task.detached {
                        let data = try queryData("project-tasks", ["list", path])
                        return try JSONDecoder().decode(ProjectTaskList.self, from: data)
                    }.value
                }
            } catch { message = error.localizedDescription }
        }
    }

    private func chooseFile() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText, UTType(filenameExtension: "markdown") ?? .plainText]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        clear()
        do {
            let values = try url.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey])
            guard values.isRegularFile == true, let size = values.fileSize, size <= 2_000_000 else { throw SprintIssue("2 MB 이하의 Markdown 파일을 선택하세요.") }
            text = try String(contentsOf: url, encoding: .utf8)
            file = url
            title = url.deletingPathExtension().lastPathComponent
            if text.isEmpty { message = "빈 파일입니다." }
        } catch { message = error.localizedDescription }
    }

    private func add() {
        var id: UUID?
        let ok = store.update { data in
            if let tasks, let row = tasks.rows.first(where: { $0.id == selected }) {
                id = try SprintNotebook.importTask(row, project: project, list: tasks, into: &data)
            } else if let checkpoint {
                let revision = SprintRevision(title: title, body: excerpt, author: "체크포인트 · \(Date(timeIntervalSince1970: checkpoint.updated).formatted())")
                id = try SprintNotebook.snapshot(key: "checkpoint:" + checkpoint.id, project: project, origin: "체크포인트 · \(checkpoint.id)", kind: kind, revision: revision, into: &data)
            } else if let file {
                let origin = "\(file.path) · UTF-16 \(selection.location)..<\(NSMaxRange(selection))"
                id = try SprintNotebook.snapshot(key: "excerpt:\(UUID())", project: project, origin: origin, kind: "발췌", revision: SprintRevision(title: title, body: excerpt, author: "Markdown"), into: &data)
            } else {
                let note = SprintNote(project: project, sprintID: store.selectedSprint, kind: "발췌", revisions: [SprintRevision(title: title, body: text, author: "붙여넣기")])
                data.notes.append(note)
                id = note.id
            }
        }
        if ok { store.selectedNote = id; dismiss() } else { message = store.error }
    }
}

private struct ExcerptSelector: NSViewRepresentable {
    let text: String
    @Binding var selection: NSRange

    final class Coordinator: NSObject, NSTextViewDelegate {
        var selection: Binding<NSRange>
        init(_ selection: Binding<NSRange>) { self.selection = selection }
        func textViewDidChangeSelection(_ notification: Notification) {
            if let view = notification.object as? NSTextView { selection.wrappedValue = view.selectedRange() }
        }
    }

    func makeCoordinator() -> Coordinator { Coordinator($selection) }
    func makeNSView(context: Context) -> NSScrollView {
        let scroll = NSTextView.scrollableTextView()
        if let view = scroll.documentView as? NSTextView {
            view.isEditable = false
            view.isRichText = false
            view.string = text
            view.delegate = context.coordinator
        }
        return scroll
    }
    func updateNSView(_ scroll: NSScrollView, context: Context) {
        if let view = scroll.documentView as? NSTextView, view.selectedRange() != selection { view.setSelectedRange(selection) }
    }
}
