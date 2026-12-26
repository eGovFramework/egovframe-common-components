import SwiftUI

struct SprintSourceBadge: View {
    @ObservedObject var store: SprintStore
    let source: SprintSource
    let review: () -> Void

    var body: some View {
        HStack {
            Button("스프린트에 연결…", action: review)
            if let link = source.linked(in: store.data),
               let task = store.data.tasks.first(where: { $0.id == link.taskID }),
               let note = store.data.notes.first(where: { $0.id == link.noteID && $0.accessible }) {
                let sprint = store.data.sprints.first { $0.id == task.sprintID }
                WBBadge("\(sprint?.title ?? "백로그") · \(task.status)", tint: .indigo)
                    .help(task.title)
                if !source.matches(note.latest) || link.revision != note.latest.id.uuidString {
                    WBBadge("출처 변경 검토", tint: .orange)
                }
                if source.row.closed != (task.status == "완료") {
                    WBBadge("완료 상태 다름", tint: .orange)
                }
            }
        }.controlSize(.small)
    }
}

struct SprintSourceLinks: View {
    @ObservedObject var store: SprintStore
    let task: SprintTask
    @ViewState private var removing: SprintWorkspaceLink?

    var body: some View {
        let links = store.data.links(for: task).filter { $0.kind == "source" }
        if !links.isEmpty {
            VStack(alignment: .leading) {
                ForEach(links) { link in sourceRow(link) }
            }
            .confirmationDialog("출처와 작업의 연결만 해제할까요?", isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }
            ), presenting: removing) { link in
                Button("연결 해제", role: .destructive) {
                    store.update { try SprintSource.unlink(link, task: task, in: &$0) }
                }
            } message: { link in
                Text("\(link.label) · 작업, 예약, 자료함 기록과 원본은 유지됩니다.")
            }
        }
    }

    @ViewBuilder private func sourceRow(_ link: SprintWorkspaceLink) -> some View {
        if let note = store.data.notes.first(where: { $0.id == link.noteID && $0.accessible }) {
            HStack {
                VStack(alignment: .leading) {
                    Text("출처 · \(note.latest.author) · \(note.latest.title)")
                    Text("자료함: \(note.latest.body) · 스프린트: \(task.status)").font(.caption)
                    if link.revision != note.latest.id.uuidString {
                        Text("마지막 승인 이후 자료 변경 · 프로젝트 작업 목록에서 다시 비교하세요.").foregroundStyle(.orange)
                    }
                    Text(link.updated, style: .relative).font(.caption).foregroundStyle(.secondary)
                }.textSelection(.enabled)
                Spacer()
                Button("출처 연결 해제…") { removing = link }
            }
        }
    }
}

struct SprintSourceReview: View {
    @ObservedObject var store: SprintStore
    let source: SprintSource
    // Freeze the versions the user actually saw, even when another window publishes.
    @ViewState var baseline: SprintData
    let refreshed: (ProjectTaskList) -> Void
    @Environment(\.dismiss) private var dismiss
    @AppStorage("workspaceSourcesEnabled") private var enabled = true
    @ViewState private var candidates: [SprintWorkspaceLink] = []
    @ViewState private var previous: SprintWorkspaceLink?
    @ViewState private var independent = false
    @ViewState private var original: SprintTask?
    @ViewState private var draft = SprintTask(project: "", title: "")
    @ViewState private var error = ""
    @ViewState private var busy = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            WBSectionTitle("스프린트에 연결", symbol: "link")
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    comparison
                    if !candidates.isEmpty { movement }
                    Divider()
                    destination
                    WBNotice("출처·자료·담당자는 이 Mac에만 저장됩니다. 작업 제목·완료 조건·상태는 기기 공유 설정에 따라 동기화됩니다. 원본과 작업 상태는 바꾸지 않으며 예약이나 실행은 별도입니다.", symbol: "lock")
                }.padding(2)
            }
            if !error.isEmpty { WBNotice(error, symbol: "exclamationmark.triangle", tint: .orange) }
            HStack {
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(original == nil ? "새 작업 생성 및 연결 승인" : "작업 수정 및 연결 승인") { approve() }
                    .buttonStyle(.borderedProminent)
                    .disabled(!enabled || draft.sprintID == nil || (!candidates.isEmpty && previous == nil && !independent)
                              || [draft.title, draft.criteria, draft.assignee ?? ""].contains { $0.allSatisfy(\.isWhitespace) })
            }
        }.padding(20).frame(width: 600, height: 600).disabled(busy).interactiveDismissDisabled(busy)
        .onAppear {
            candidates = source.candidates(in: baseline)
            previous = source.linked(in: baseline)
            select(previous?.taskID ?? source.owners(in: baseline).first?.id)
        }
    }

    private var comparison: some View {
        VStack(alignment: .leading, spacing: 6) {
            if let note = baseline.notes.first(where: { $0.id == previous?.noteID }) ?? source.notebook(in: baseline), note.accessible {
                if let prior = note.revisions.first(where: { $0.id.uuidString == previous?.revision }), prior != note.latest {
                    Text("이전 승인 · \(prior.title)\n\(prior.body)")
                }
                Text("현재 자료 · \(note.latest.title)\n\(note.latest.body)")
            }
            Text("출처 갱신 제안 · \(source.row.source) · \(source.row.title)\n\(source.body)").fontWeight(.medium)
            if source.row.isGitHub {
                Text("\(source.list.repo) · 마지막 명시적 조회 결과만 사용합니다. 승인 시 GitHub에 접속하지 않습니다.")
            }
            if let revision = source.row.fileRevision {
                Text("파일 판본 \(revision.prefix(12)) · 문맥 \((source.row.contextHash ?? "").prefix(12))")
            }
            if let original {
                Text("현재 작업 · \(original.title) · \(original.status) · \(original.assignee ?? "담당자 없음")\n완료 조건: \(original.criteria)")
            }
            Text("상태 비교 · 출처 \(source.row.status) / 작업 \(draft.status) (유지)").foregroundStyle(.indigo)
        }.textSelection(.enabled)
    }

    private var movement: some View {
        VStack(alignment: .leading) {
            Text("이동·수정되었거나 목록에서 누락된 발췌가 있습니다. 기존 발췌를 갱신할지 선택하세요.")
            Picker("기존 발췌", selection: Binding<UUID?>(get: { previous?.id }, set: { id in
                let selected = candidates.first { $0.id == id }
                previous = selected
                independent = false
                select(selected?.taskID)
            })) {
                Text("선택 안 함").tag(UUID?.none)
                ForEach(candidates) { link in
                    Text("\(link.path) · \(link.label)").tag(Optional(link.id))
                }
            }
            if previous == nil { Toggle("다른 항목으로 확인 · 독립 발췌 만들기", isOn: $independent) }
        }
    }

    private var destination: some View {
        VStack(alignment: .leading, spacing: 10) {
            let owners = source.owners(in: baseline)
            Picker("작업", selection: Binding<UUID?>(get: { original?.id }, set: select)) {
                if owners.isEmpty { Text("새 작업").tag(UUID?.none) }
                ForEach(owners.isEmpty ? baseline.tasks.filter { $0.project == source.project } : owners) { task in
                    Text("\(task.title) · \(task.status) · \(task.id.uuidString.prefix(6))").tag(Optional(task.id))
                }
            }.disabled(previous != nil)
            Picker("대상 스프린트", selection: $draft.sprintID) {
                Text("선택하세요").tag(UUID?.none)
                ForEach(baseline.sprints) { sprint in Text(sprint.title).tag(Optional(sprint.id)) }
            }
            if baseline.sprints.isEmpty { Text("먼저 스프린트를 등록하세요.").foregroundStyle(.orange) }
            TextField("공유 가능한 작업 제목", text: $draft.title)
            TextField("담당자 (이 Mac 전용)", text: Binding(get: { draft.assignee ?? "" }, set: { draft.assignee = $0 }))
            TextField("완료 조건", text: $draft.criteria, axis: .vertical).lineLimit(2...5)
        }.textFieldStyle(.roundedBorder)
    }

    private func select(_ id: UUID?) {
        let selected = baseline.tasks.first { $0.id == id }
        original = selected
        draft = selected ?? SprintTask(project: source.project, title: "")
    }

    private func approve() {
        busy = true
        error = ""
        let project = source.project
        Task { @MainActor in
            defer { busy = false }
            do {
                let fresh = try await Task.detached {
                    try JSONDecoder().decode(ProjectTaskList.self, from: queryData("project-tasks", ["list", project], input: nil))
                }.value
                refreshed(fresh)
                guard enabled else { dismiss(); return }
                if store.update({ data in
                    try source.approve(draft, replacing: original, previous: previous, baseline: baseline, fresh: fresh, in: &data)
                }) { dismiss() } else { error = store.error }
            } catch { self.error = error.localizedDescription }
        }
    }
}
