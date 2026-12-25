import SwiftUI

struct SprintNotebookPanel: View {
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]
    @ViewState private var query = ""
    @ViewState private var kind = ""
    @ViewState private var project: String?
    @ViewState private var source = ""
    @ViewState private var tag = ""
    @ViewState private var days = 0
    @ViewState private var editor: SprintNoteDraft?
    @ViewState private var deleting: SprintNote?
    @ViewState private var discarding: SprintNoteDraft?
    @ViewState private var importing = false
    @ViewState private var history: SprintNote?

    private var filtered: [SprintNote] {
        let since = days == 0 ? nil : Calendar.current.date(byAdding: .day, value: -days, to: Date())
        return store.data.notes.filter { note in
            (project == nil || project == note.project) && (kind.isEmpty || kind == note.kind)
                && SprintNotebook.matches(note, query: query, source: source, tag: tag, since: since)
        }.sorted { $0.latest.created > $1.latest.created }
    }

    var body: some View {
        Section("자료함") {
            ViewThatFits(in: .horizontal) {
                HStack { create; Spacer(); review }
                VStack(alignment: .leading, spacing: 8) { create; review }
            }
            TextField("제목·본문·태그 검색", text: $query)
            DisclosureGroup("상세 필터") { filters }
        }
        .sheet(item: $editor) { NotebookEditor(store: store, projects: projects, seed: $0) }
        .sheet(isPresented: $importing) { NotebookImport(store: store, projects: projects) }
        .sheet(item: $history) { NotebookHistory(store: store, snapshot: $0) }
        if !store.data.drafts.isEmpty {
            Section {
                DisclosureGroup("임시 저장 \(store.data.drafts.count)개") {
                    ForEach(store.data.drafts.sorted { $0.updated > $1.updated }) { draft in
                        HStack {
                            if draft.base == nil || store.data.notes.contains(where: { $0.id == draft.noteID && $0.accessible }) {
                                Button(draft.label) { editor = draft }.lineLimit(1)
                                if draft.base != nil && !store.data.notes.contains(where: { $0.id == draft.noteID && $0.latest.id == draft.base }) {
                                    Text("충돌").bold()
                                }
                            } else { Text("원본 확인 불가") }
                            Spacer()
                            Text(draft.updated, style: .relative).font(.caption)
                            Button("폐기", role: .destructive) { discarding = draft }
                        }
                    }
                }
            }.confirmationDialog("임시 저장본을 폐기할까요?", isPresented: presented($discarding), titleVisibility: .visible, presenting: discarding) { draft in
                Button("임시 저장본 폐기", role: .destructive) { store.update { try SprintNotebook.discard(draft, in: &$0) } }
            }
        }
        Section {
            let rows = filtered
            ViewThatFits(in: .horizontal) {
                HStack(alignment: .top, spacing: 16) {
                    collection(rows).frame(width: 270)
                    Divider()
                    detail.frame(minWidth: 420, maxWidth: .infinity, alignment: .leading)
                }
                VStack(alignment: .leading, spacing: 12) {
                    collection(rows)
                    Divider()
                    detail
                }
            }
        }.confirmationDialog("자료와 모든 버전을 삭제할까요?", isPresented: presented($deleting), titleVisibility: .visible, presenting: deleting) { note in
            Button("자료 삭제", role: .destructive) {
                if store.update({ data in
                    guard data.notes.contains(note) else { throw SprintIssue("자료가 변경되었습니다. 다시 확인하세요.") }
                    data.removeNote(note.id)
                }) {
                    store.evidenceIDs.remove(note.id)
                    if store.selectedNote == note.id { store.selectedNote = nil }
                }
            }
        } message: { _ in
            Text("임시 저장본·파생 발췌·관련 제안과 작업 연결도 제거합니다. 작업 자체와 별도 문서에 반영한 내용, 외부 원본·게시물 및 기존 백업은 삭제되지 않습니다. 되돌릴 수 없습니다.")
        }
    }

    private func presented<T>(_ item: Binding<T?>) -> Binding<Bool> {
        Binding(get: { item.wrappedValue != nil }, set: { if !$0 { item.wrappedValue = nil } })
    }

    @ViewBuilder private var create: some View {
        Button("새 노트") { editor = SprintNoteDraft(sprintID: store.selectedSprint) }
        Button("새 계획서") { editor = SprintNoteDraft(sprintID: store.selectedSprint, plan: true) }
        Button("가져오기…") { importing = true }
    }

    private var eligible: Bool {
        let selected = store.data.notes.filter { store.evidenceIDs.contains($0.id) }
        return !selected.isEmpty && selected.count == store.evidenceIDs.count && selected.allSatisfy { canUse($0) }
            && Set(selected.map(\.project)).count == 1
    }

    private func canUse(_ note: SprintNote) -> Bool {
        guard note.accessible else { return false }
        if let prefix = note.externalID?.split(separator: ":").first, UUID(uuidString: String(prefix)) != nil {
            return store.data.connections.contains { $0.owns(note) && $0.active && $0.allowModel }
        }
        return true
    }

    @ViewBuilder private var review: some View {
        if !store.evidenceIDs.isEmpty { Button("선택 해제") { store.evidenceIDs.removeAll() } }
        Button("개선안 만들기 · \(store.evidenceIDs.count)") { store.section = .review }
            .buttonStyle(.borderedProminent).disabled(!eligible)
            .help("같은 프로젝트의 허용된 자료만 선택하세요. 다음 화면에서 발췌와 처리 위치를 확인합니다.")
    }

    @ViewBuilder private var filters: some View {
        Picker("소속", selection: $project) {
            Text("전체").tag(nil as String?)
            Text("개인 수신함").tag(Optional(""))
            ForEach(projects) { Text($0.name).tag(Optional($0.path)) }
        }
        Picker("종류", selection: $kind) {
            Text("전체").tag("")
            ForEach(Set(store.data.notes.map(\.kind)).union(SprintNotebook.kinds).sorted(), id: \.self) { Text($0) }
        }
        Picker("수정일", selection: $days) {
            Text("전체 기간").tag(0)
            ForEach([1, 7, 30, 90], id: \.self) { Text("최근 \($0)일").tag($0) }
        }
        TextField("원본 주소·출처", text: $source)
        TextField("태그", text: $tag)
        Button("검색 조건 초기화") { query = ""; kind = ""; project = nil; source = ""; tag = ""; days = 0 }
    }

    private func collection(_ rows: [SprintNote]) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("자료 \(rows.count)개 · 개선안 근거 선택").font(.headline)
            if rows.isEmpty { Text("표시할 자료가 없습니다.").foregroundStyle(.secondary) }
            else {
                ScrollViewReader { reader in
                    ScrollView {
                        LazyVStack(spacing: 2) {
                            ForEach(rows) { note in
                                HStack {
                                    Toggle("근거 선택", isOn: Binding(get: { store.evidenceIDs.contains(note.id) }, set: { value in
                                        if value { store.evidenceIDs.insert(note.id) } else { store.evidenceIDs.remove(note.id) }
                                    })).toggleStyle(.checkbox).labelsHidden().disabled(!canUse(note))
                                    Button { store.selectedNote = note.id } label: {
                                        VStack(alignment: .leading, spacing: 3) {
                                            Text(verbatim: note.accessible ? SprintNotebook.label(note.latest.title, note.latest.body) : "원본 확인 불가").lineLimit(2)
                                            Text("\(note.kind) · \(note.latest.created.formatted(date: .abbreviated, time: .omitted))").font(.caption).foregroundStyle(.secondary)
                                        }.frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
                                    }.buttonStyle(.plain)
                                }.padding(7).background(store.selectedNote == note.id ? Color.accentColor.opacity(0.13) : .clear, in: RoundedRectangle(cornerRadius: 7)).id(note.id)
                            }
                        }
                    }.frame(height: min(340, CGFloat(rows.count) * 66))
                    .onChange(of: store.selectedNote, initial: true) { _, id in if let id { reader.scrollTo(id) } }
                }
            }
            if !eligible && !store.evidenceIDs.isEmpty { Text("같은 소속의 접근 가능한 자료만 선택하세요.").font(.caption) }
        }
    }

    @ViewBuilder private var detail: some View {
        if let note = store.data.notes.first(where: { $0.id == store.selectedNote }) {
            VStack(alignment: .leading, spacing: 10) {
                if note.accessible {
                    Text(verbatim: SprintNotebook.label(note.latest.title, note.latest.body)).font(.title3.bold()).textSelection(.enabled)
                    metadata(note)
                    ScrollView {
                        Text(verbatim: note.latest.body).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 280).id(note.latest.id)
                    links(note)
                } else { Text("접근 권한이 없어 원본을 확인할 수 없습니다.") }
                HStack {
                    if note.accessible {
                        if note.externalID == nil { Button("편집") { editor = SprintNoteDraft(note) } }
                        Button("버전 \(note.revisions.count)개") { history = note }
                    }
                    Spacer()
                    Button("삭제…", role: .destructive) { deleting = note }
                }
            }
        } else { Text("자료를 열어 본문과 연결 작업을 확인하세요.").foregroundStyle(.secondary) }
    }

    @ViewBuilder private func metadata(_ note: SprintNote) -> some View {
        let name = projects.first { $0.path == note.project }?.name ?? (note.project.isEmpty ? "개인 수신함" : "등록 해제된 프로젝트")
        VStack(alignment: .leading, spacing: 4) {
            Text("\(note.kind) · \(name) · \(note.localOnly ? "이 Mac 전용" : "원격 처리 확인 필요")")
            if let sprint = store.data.sprints.first(where: { $0.id == note.sprintID }) { Text(verbatim: sprint.title) }
            if !note.tags.isEmpty { Text(verbatim: note.tags.map { "#" + $0 }.joined(separator: " ")) }
            Text("작성 \(note.revisions[0].created.formatted()) · 수정 \(note.latest.created.formatted())")
            Text("v\(note.revisions.count) · \(note.latest.author) · \(note.externalID == nil ? "로컬" : "가져온 사본")")
            if let scope = store.data.connections.first(where: { $0.owns(note) }) {
                Text("\(scope.workspace) · \(scope.active ? "연결됨" : "연결 중지") · 모델 처리 \(scope.allowModel ? "허용" : "차단")")
            }
            if let origin = note.origin {
                if let url = SprintNotebook.link(origin) { Link(destination: url) { Text(verbatim: origin) } }
                else { Text(verbatim: origin).textSelection(.enabled) }
            }
        }.font(.caption).foregroundStyle(.secondary)
    }

    @ViewBuilder private func links(_ note: SprintNote) -> some View {
        let tasks = store.data.tasks.filter { $0.project == note.project }
        let linked = tasks.filter { $0.sourceIDs.contains(note.id) }
        DisclosureGroup("연결 작업 \(linked.count)개") {
            if tasks.isEmpty { Text("같은 소속의 작업이 없습니다.").foregroundStyle(.secondary) }
            ForEach(tasks) { task in
                HStack {
                    Toggle(isOn: Binding(get: { task.sourceIDs.contains(note.id) }, set: { value in
                        store.update { try SprintNotebook.link(note, taskID: task.id, connected: value, in: &$0) }
                    })) { Text(verbatim: task.title) }.toggleStyle(.checkbox)
                    Spacer()
                    Button("\(task.status) · 열기") { store.selectedSprint = task.sprintID; store.selectedTask = task.id; store.section = .schedule }
                }
            }
        }.id(note.id)
    }
}

private struct NotebookHistory: View {
    @ObservedObject var store: SprintStore
    let snapshot: SprintNote
    @Environment(\.dismiss) private var dismiss
    @ViewState private var selection: UUID?
    @ViewState private var restoring = false

    var body: some View {
        VStack {
            Form {
                if snapshot.accessible && store.data.notes.contains(snapshot) {
                    let chosen = snapshot.revisions.first { $0.id == selection } ?? snapshot.revisions[0]
                    Picker("비교할 버전", selection: Binding(get: { chosen.id }, set: { selection = $0 })) {
                        ForEach(snapshot.revisions.indices, id: \.self) { index in
                            let revision = snapshot.revisions[index]
                            Text("v\(index + 1) · \(revision.created.formatted()) · \(revision.author)").tag(revision.id)
                        }
                    }
                    version("선택한 버전", chosen)
                    version("현재 버전", snapshot.latest)
                    if chosen.id != snapshot.latest.id {
                        Section("선택한 버전 → 현재 버전") {
                            Text(verbatim: changes(chosen, snapshot.latest)).textSelection(.enabled)
                            if snapshot.externalID == nil {
                                Button("제목과 본문을 새 버전으로 복원…") { restoring = true }
                                    .confirmationDialog("현재 작업은 유지합니다. 연결도 유지할까요?", isPresented: $restoring, titleVisibility: .visible) {
                                        Button("연결 유지하고 복원") { restore(chosen, unlink: false) }
                                        if store.data.tasks.contains(where: { $0.sourceIDs.contains(snapshot.id) }) {
                                            Button("연결 해제하고 복원", role: .destructive) { restore(chosen, unlink: true) }
                                        }
                                    }
                            }
                        }
                    }
                } else { Text("원본 또는 권한이 변경되었습니다. 다시 여세요.") }
            }.formStyle(.grouped)
            HStack { Text(verbatim: store.error); Spacer(); Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction) }.padding()
        }.frame(minWidth: 550, idealWidth: 680, minHeight: 480, idealHeight: 620)
    }

    private func version(_ label: String, _ revision: SprintRevision) -> some View {
        Section(label) {
            Text(verbatim: revision.title).bold()
            Text(verbatim: revision.body).textSelection(.enabled)
        }
    }

    private func changes(_ before: SprintRevision, _ after: SprintRevision) -> String {
        let a = before.title + "\n" + before.body, b = after.title + "\n" + after.body
        if a == b { return "제목·본문 변경 없음" }
        let start = a.commonPrefix(with: b).count
        let old = a.dropFirst(start), new = b.dropFirst(start)
        var end = 0
        for (left, right) in zip(old.reversed(), new.reversed()) {
            if left != right { break }
            end += 1
        }
        return "삭제: \(old.dropLast(end))\n추가: \(new.dropLast(end))"
    }

    private func restore(_ revision: SprintRevision, unlink: Bool) {
        if store.update({ try SprintNotebook.restore(revision, of: snapshot, unlink: unlink, in: &$0) }) { dismiss() }
    }
}
