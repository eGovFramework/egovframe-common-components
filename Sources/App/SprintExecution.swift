import SwiftUI

struct SprintCheckpoint: Identifiable, Decodable {
    let id, goal, summary, model: String
    let files: [String]
    let updated: Double
}

// Every transition consumes a specific occurrence revision, not just the task ID.
enum SprintTransition {
    case snooze, skip, claim, start, pause, endOccurrence, finish, release

    func apply(_ block: SprintBlock, task: SprintTask, to data: inout SprintData,
               now: Date = Date(), next: String? = nil, checkpoint: String? = nil) throws {
        guard let b = data.blocks.firstIndex(of: block), let t = data.tasks.firstIndex(of: task),
              block.taskID == task.id else { throw SprintIssue("일정이나 작업이 바뀌었습니다. 다시 확인하세요.") }
        let ready = block.status == "예약" || block.status == "일시 중지"
        var status: String
        switch self {
        case .snooze where block.status == "예약" && now.addingTimeInterval(600) < block.end:
            data.blocks[b].reminder = now.addingTimeInterval(600)
            status = block.status
        case .skip where ready:
            status = "건너뜀"
        case .claim where ready, .start where ready:
            guard task.status != "완료", !data.blocks.contains(where: {
                $0.taskID == task.id && ["승인 대기", "진행 중"].contains($0.status)
            }) else { throw SprintIssue("이미 시작했거나 완료한 작업입니다.") }
            status = self == .claim ? "승인 대기" : "진행 중"
        case .start where block.status == "승인 대기":
            status = "진행 중"
        case .release where block.status == "승인 대기":
            status = task.status == "일시 중지" ? "일시 중지" : "예약"
        case .pause where block.status == "진행 중":
            status = "일시 중지"
        case .finish where block.status == "진행 중", .endOccurrence where block.status == "진행 중":
            status = "완료"
        default: throw SprintIssue("현재 상태에서 이 작업을 할 수 없습니다.")
        }
        data.blocks[b].status = status
        data.blocks[b].version += 1
        if self == .finish { data.cancelRemainingBlocks(for: [task.id]) }
        if self == .start || self == .pause || self == .finish || self == .endOccurrence {
            data.tasks[t].status = self == .endOccurrence ? "일시 중지" : status
            data.tasks[t].updated = now
            if let next { data.tasks[t].next = next }
            if self == .start { data.tasks[t].checkpoint = checkpoint }
        }
    }
}

private struct SprintSessionRequest: Encodable {
    let project: String
    var terminal: String?
    var id: String?
    var token: String?
    var timeline = ManagedRun.recordingEnabled

    func send<T: Decodable>(_ action: String) async throws -> T {
        try await Task.detached {
            let input = String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
            return try JSONDecoder().decode(T.self, from: queryData("sprint-guard", [action], input: input))
        }.value
    }
}

private struct SprintSessionReply: Decodable {
    let message: String
    let token, checkpoint, execution: String?
}

@MainActor
private final class SprintApprovals: ObservableObject {
    static let shared = SprintApprovals()
    @Published var pending = Set<UUID>()

    func launch(store: SprintStore, block: SprintBlock, task: SprintTask, request: SprintSessionRequest, next: String) {
        guard !pending.contains(block.id), store.update({ try SprintTransition.claim.apply(block, task: task, to: &$0) }),
              let claimed = store.data.blocks.first(where: { $0.id == block.id }) else { return }
        pending.insert(block.id)
        Task {
            defer { pending.remove(block.id) }
            do {
                let reply: SprintSessionReply = try await request.send(request.id == nil ? "launch" : "resume")
                store.update { data in
                    try SprintTransition.start.apply(claimed, task: task, to: &data, next: next, checkpoint: reply.checkpoint)
                    if request.timeline, let execution = reply.execution {
                        try data.linkWorkspace(SprintWorkspaceLink(taskID: task.id, project: task.project, kind: "run",
                            key: execution, revision: execution, label: "관리형 OMP"))
                    }
                }
            } catch {
                if store.update({ try SprintTransition.release.apply(claimed, task: task, to: &$0) }) {
                    store.error = error.localizedDescription + "\n터미널을 확인한 뒤 다시 승인하세요. 기존 기록은 유지됩니다."
                }
            }
        }
    }
}

struct SprintBlockActions: View {
    @ObservedObject var store: SprintStore
    let block: SprintBlock
    @ObservedObject private var approvals = SprintApprovals.shared
    private struct Selection: Identifiable {
        let block: SprintBlock
        let task: SprintTask
        var id: UUID { block.id }
    }
    @ViewState private var editing: Selection?

    var body: some View {
        if let task = store.data.tasks.first(where: { $0.id == block.taskID }) {
            HStack {
                switch block.status {
                case "예약", "일시 중지":
                    let resuming = task.status == "일시 중지" || block.status == "일시 중지" || task.checkpoint != nil
                    Button(resuming ? "이어하기" : block.end <= Date() ? "지금 시작" : "시작") {
                        editing = Selection(block: block, task: task)
                    }.disabled(task.status == "완료")
                    if block.status == "예약" && block.reminder <= Date() && Date().addingTimeInterval(600) < block.end {
                        Button("10분 미루기") { change(.snooze, task) }
                    }
                    Button("건너뛰기") { change(.skip, task) }
                case "승인 대기":
                    if approvals.pending.contains(block.id) {
                        ProgressView("승인 확인 중…").controlSize(.small)
                    } else {
                        Button("터미널 확인 후 승인 대기 해제") { change(.release, task) }
                    }
                case "진행 중":
                    Button("일시 중지·회차 종료") { editing = Selection(block: block, task: task) }
                    let remaining = store.data.blocks.contains { $0.taskID == task.id && SprintSchedule.editable($0) }
                    Button(remaining ? "작업 완료 및 남은 예약 취소" : "작업 완료") { change(.finish, task) }
                default: EmptyView()
                }
            }
            .buttonStyle(.bordered).controlSize(.small)
            .sheet(item: $editing) { selection in
                SprintExecutionSheet(store: store, block: selection.block, task: selection.task)
            }
        }
    }

    private func change(_ transition: SprintTransition, _ task: SprintTask) {
        store.update { try transition.apply(block, task: task, to: &$0) }
    }
}

private struct SprintExecutionSheet: View {
    @ObservedObject var store: SprintStore
    let block: SprintBlock
    let task: SprintTask
    @Environment(\.dismiss) private var dismiss
    @AppStorage("workspaceTerminal") private var preferredTerminal: String?
    @ViewState private var terminal = "terminal"
    @ViewState private var next = ""
    @ViewState private var selected: String?
    @ViewState private var records: [SprintCheckpoint] = []
    @ViewState private var loading = false
    @ViewState private var issue = ""
    @ViewState private var preview: SprintSessionReply?
    private var pausing: Bool { block.status == "진행 중" }

    var body: some View {
        VStack(spacing: 0) {
            Form {
                Section(task.title) {
                    if !task.criteria.isEmpty { LabeledContent("완료 조건", value: task.criteria) }
                    TextField("다음 행동", text: $next, axis: .vertical).lineLimit(2...5)
                    Text("작업 내용과 다음 행동은 이 Mac에만 저장하며 명령으로 보내지 않습니다.")
                        .font(.caption).foregroundStyle(.secondary)
                    if pausing {
                        Text("일시 중지하면 이번 회차에서, 회차를 마치면 다음 예약에서 이어갑니다. 실행 중인 터미널은 직접 종료하세요.")
                    }
                }
                if !pausing && !task.project.isEmpty { relay }
                if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
            }.formStyle(.grouped)
            Divider()
            HStack {
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button(pausing ? "일시 중지" : "터미널 없이 시작") {
                    if store.update({
                        try (pausing ? SprintTransition.pause : .start).apply(block, task: task, to: &$0,
                                                                            next: next, checkpoint: selected)
                    }) { dismiss() } else { issue = store.error }
                }
                if pausing {
                    Button("이번 회차 마침") {
                        if store.update({ try SprintTransition.endOccurrence.apply(block, task: task, to: &$0, next: next) }) {
                            dismiss()
                        } else { issue = store.error }
                    }
                }
                if let token = preview?.token, !token.isEmpty {
                    Button(selected == nil ? "새 세션 승인" : "이어하기 승인") {
                        let request = SprintSessionRequest(project: task.project, terminal: terminal, id: selected, token: token)
                        SprintApprovals.shared.launch(store: store, block: block, task: task, request: request, next: next)
                        dismiss()
                    }.buttonStyle(.borderedProminent)
                }
            }.padding()
        }
        .frame(width: 540, height: 510)
        .task {
            next = task.next
            selected = task.checkpoint
            terminal = preferredTerminal == "ghostty" ? "ghostty" : "terminal"
            guard !pausing, !task.project.isEmpty else { return }
            loading = true
            defer { loading = false }
            do {
                records = try await SprintSessionRequest(project: task.project).send("checkpoints")
                if let id = selected, !records.contains(where: { $0.id == id }) {
                    selected = nil
                    issue = "기록이 삭제됐거나 아직 종료되지 않았습니다. 다음 행동을 적고 일반 작업으로 열 수 있습니다."
                }
            } catch { issue = error.localizedDescription }
        }
    }

    @ViewBuilder private var relay: some View {
        Section("관리형 OMP · 선택 사항") {
            Picker("체크포인트", selection: $selected) {
                Text("새 세션").tag(String?.none)
                ForEach(records) { row in
                    Text(Date(timeIntervalSince1970: row.updated).formatted() + " · " + row.model).tag(Optional(row.id))
                }
                if let selected, !records.contains(where: { $0.id == selected }) {
                    Text("기존 기록").tag(Optional(selected))
                }
            }.onChange(of: selected) { preview = nil }
            if let record = records.first(where: { $0.id == selected }) {
                LabeledContent("목표", value: record.goal.isEmpty ? "기록 없음" : record.goal)
                LabeledContent("진행 요약", value: record.summary.isEmpty ? "기록 없음" : record.summary)
                if !record.files.isEmpty { Text(record.files.joined(separator: "\n")).font(.caption.monospaced()) }
                Text("전체 대화가 아닌 요약과 변경 경로로 이어갑니다.").font(.caption)
            }
            Picker("터미널", selection: $terminal) {
                Text("터미널").tag("terminal")
                Text("Ghostty").tag("ghostty")
            }.onChange(of: terminal) { preview = nil }
            if loading { ProgressView("확인 중…").controlSize(.small) }
            Button("프로젝트·권한·모델·예비량 확인") { Task { await plan() } }
            if let preview { Text(preview.message).textSelection(.enabled) }
        }.disabled(loading)
    }

    @MainActor private func plan() async {
        guard !loading else { return }
        preview = nil
        issue = ""
        loading = true
        defer { loading = false }
        do {
            let request = SprintSessionRequest(project: task.project, terminal: terminal, id: selected)
            let reply: SprintSessionReply = try await request.send(selected == nil ? "plan" : "resume-plan")
            guard reply.token?.isEmpty == false else { throw SprintIssue("실행 승인을 확인할 수 없습니다.") }
            preview = reply
        } catch {
            issue = error.localizedDescription + (selected == nil ? "" : "\n기록을 유지하고 ‘새 세션’을 선택할 수 있습니다.")
        }
    }
}
