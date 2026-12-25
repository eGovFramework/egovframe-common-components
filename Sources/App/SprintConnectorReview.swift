import SwiftUI
import AppKit

struct SprintGitHubReview: View {
    @ObservedObject var store: SprintStore
    let scope: SprintConnection
    @ViewState var number: String
    @Environment(\.dismiss) var dismiss
    @ViewState private var selected: UUID?
    @ViewState private var comment = false
    @ViewState private var pending: SprintPublication?
    @ViewState private var before: SprintGitHubItem?
    @ViewState private var busy = false
    @ViewState private var error = ""

    private var notes: [SprintNote] {
        store.data.notes.filter { $0.project == scope.project && $0.accessible && !$0.localOnly && $0.externalID == nil }
    }

    var body: some View {
        Form {
            Section("GitHub · 발행 대상") {
                Text(verbatim: scope.github?.label ?? scope.workspace)
                Picker("작업", selection: $comment) {
                    Text("새 이슈").tag(false)
                    Text("이슈·PR 댓글").tag(true)
                }.pickerStyle(.segmented)
                if comment { TextField("이슈·PR 번호", text: $number) }
                Picker("반출 허용 노트", selection: $selected) {
                    Text("선택").tag(UUID?.none)
                    ForEach(notes) { Text(verbatim: $0.latest.title).tag(Optional($0.id)) }
                }
                Button(busy ? "조회 중…" : "버전 확인 및 미리보기") { preview() }
                    .disabled(busy || selected == nil || (comment && (Int(number) ?? 0) < 1))
            }.disabled(busy)
            if let pending, let revision = try? pending.source(in: store.data) {
                Section("발행 전 → 발행 후") {
                    if let conflict = store.data.publications.first(where: { $0.state == "충돌" && $0.matches(pending) }) {
                        Text(verbatim: "충돌 · 이전 승인 기준 \(conflict.base) → 현재 \(pending.base)").foregroundStyle(.orange)
                    }
                    if let before {
                        Text(verbatim: before.label)
                        Text(verbatim: before.updatedAt)
                        Text("기존 내용은 유지하고 아래 댓글을 추가합니다.")
                    } else { Text(verbatim: "새 이슈 · " + revision.title) }
                    Text(verbatim: revision.body + "\n\n<!-- maru:\(pending.id) -->").textSelection(.enabled)
                    Text(verbatim: "기준 \(pending.base) · 승인 \(pending.approvalID)").font(.caption)
                    Text("구독자와 멘션 대상에게 알림이 갈 수 있습니다. 이미 전송된 알림과 내용은 여기서 회수할 수 없습니다.")
                    Button("이 내용 승인 · 15분간 대기열에 보관") {
                        if store.update({ try $0.enqueueGitHub(pending) }) { dismiss() }
                    }.buttonStyle(.borderedProminent)
                    Text("발행 기록에서 직접 발행해야 전송됩니다.").font(.caption)
                }
            } else if pending != nil { Text("버전·권한·기한이 달라졌습니다. 다시 검토하세요.") }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            if !store.error.isEmpty { Text(store.error).foregroundStyle(.red) }
            Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
        }
        .formStyle(.grouped).frame(width: 570, height: 610)
        .onChange(of: selected) { pending = nil }
        .onChange(of: comment) { pending = nil }
        .onChange(of: number) { pending = nil }
    }

    private func preview() {
        guard !busy, let note = notes.first(where: { $0.id == selected }), let identity = scope.github,
              let current = store.data.connections.first(where: { $0.id == scope.id }), current.github == identity,
              current.active, current.allowWrite, (current.retryAfter ?? .distantPast) <= Date() else {
            error = "연결 권한과 재개 시각을 확인하세요."; return
        }
        let n = comment ? Int(number) : nil
        pending = nil; busy = true; error = ""
        Task { @MainActor in
            defer { busy = false }
            let response = await SprintGitHubService.run("preview", .init(project: current.project, identity: identity, number: n))
            guard store.update({ data in
                guard data.connections.contains(current) else { throw SprintIssue("연결이 변경되었습니다.") }
                data.applyGitHubScope(response.applying(to: current))
            }) else { return }
            if let message = response.message { error = message; return }
            if let n, response.item?.number != n { error = "원본 번호가 다릅니다."; return }
            before = response.item
            let item = SprintPublication(connectionID: current.id, noteID: note.id, revisionID: note.latest.id,
                target: current.workspace + (n.map { " #\($0)" } ?? ""), operation: comment ? "댓글" : "이슈 생성",
                base: before?.base ?? identity.repositoryID, github: identity, number: n, project: current.project)
            do {
                _ = try item.source(in: store.data)
                pending = item
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct SprintMarkdownExport: View {
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]
    @Environment(\.dismiss) var dismiss
    @ViewState private var selected: UUID?
    @ViewState private var error = ""

    private var notes: [SprintNote] {
        store.data.notes.filter { note in
            !note.localOnly && note.accessible && note.externalID == nil && projects.contains { $0.path == note.project }
        }
    }

    var body: some View {
        Form {
            Section("Markdown 내보내기") {
                Text("반출을 허용한 프로젝트 노트의 최신 제목과 본문만 저장합니다. 출처·경로·이전 버전은 포함하지 않습니다.")
                Picker("노트", selection: $selected) {
                    Text("선택").tag(UUID?.none)
                    ForEach(notes) { note in
                        Text(verbatim: URL(fileURLWithPath: note.project).lastPathComponent + " · " + note.latest.title).tag(Optional(note.id))
                    }
                }
                if let note = notes.first(where: { $0.id == selected }) {
                    if let revision = try? note.exportRevision() {
                        let markdown = "# " + revision.title + "\n\n" + revision.body + "\n"
                        Text(verbatim: markdown).textSelection(.enabled)
                        Button("저장 위치 선택…") { save(note, markdown) }
                    } else { Text("민감한 정보가 포함되어 내보낼 수 없습니다.") }
                }
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
            }
            Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
        }.formStyle(.grouped).frame(width: 540, height: 460)
    }

    private func save(_ note: SprintNote, _ markdown: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "스프린트 노트.md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        guard store.data.notes.contains(note) else { error = "노트가 변경되었습니다. 다시 검토하세요."; return }
        do { try markdown.write(to: url, atomically: true, encoding: .utf8); dismiss() }
        catch { self.error = "저장 위치와 쓰기 권한을 확인하세요." }
    }
}
