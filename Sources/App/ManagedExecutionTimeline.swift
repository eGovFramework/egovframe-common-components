import SwiftUI

struct ManagedRun: Decodable, Identifiable, Equatable, Sendable {
    static var recordingEnabled: Bool {
        UserDefaults.standard.object(forKey: "workspaceTimelineEnabled") as? Bool ?? true
    }

    struct Step: Decodable, Equatable, Sendable {
        let sequence: Int
        let stage: String
        let at: Double
    }
    struct ModelSwitch: Decodable, Equatable, Sendable {
        let sequence: Int
        let previous, current, reason: String
        let at: Double
        var summary: String {
            let cause = ["acp429":"ACP HTTP 429", "network":"응답 지연·연결 오류",
                         "limit":"요청 제한", "unsupported":"모델 미지원"][reason] ?? "자동 전환"
            return "\(cause) · \(previous) → \(current)"
        }
    }
    struct Agent: Decodable, Identifiable, Equatable, Sendable {
        let assignment, role, model, status, stage: String
        let started, updated: Double
        let steps: [Step]
        let switches: [ModelSwitch]
        var id: String { assignment }
        var roleName: String {
            ["lead":"총괄", "worker":"작업", "review":"검토", "scout":"조사"][role] ?? "위임"
        }
        var state: String {
            ["waiting":"입력 대기", "reported":"결과 미확인", "running":"실행", "failed":"실패",
             "success":"성공 보고", "refused":"거절", "unverified":"미확인", "disconnected":"연결 끊김"][status] ?? "미확인"
        }
        var successful: Bool {
            (stage == "success" && status == "waiting") || (stage == "closed_success" && status == "success")
        }
    }
    let id, terminal: String
    let active, focusable: Bool
    let agents: [Agent]
    var proposal: Bool {
        guard let lead = agents.first, lead.id == id, lead.role == "lead" else { return false }
        return agents.allSatisfy(\.successful)
    }

    static func stageName(_ stage: String) -> String {
        ["approved":"실행 승인", "ready":"시작", "working":"응답 준비", "tool":"도구 사용", "question":"질문",
         "pending_network":"응답 지연 · 전환 대기", "pending_limit":"요청 제한 · 전환 대기",
         "pending_unsupported":"모델 미지원 · 전환 대기", "pending_acp429":"ACP HTTP 429 · 전환 대기",
         "delegating":"위임", "retry":"모델 전환", "answered":"응답 종료 · 결과 미확인", "reported":"종료 보고",
         "success":"성공 보고", "refused":"요청 거절", "unverified":"결과 미확인",
         "closed_success":"세션 종료", "closed_refused":"세션 종료", "closed_failed":"세션 종료",
         "closed_unverified":"세션 종료", "failed":"작업 실패", "disconnected":"중단됨"][stage] ?? "미확인"
    }

    // The CLI uses HOME, which can differ from the app's isolated preferences directory.
    private static let journal = (ProcessInfo.processInfo.environment["HOME"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser)
        .appendingPathComponent("Library/Application Support/MARU WorkBench/relay/sessions.sqlite3").path

    static func modification() -> timespec? {
        var info = stat()
        guard lstat(journal, &info) == 0 else { return nil }
        return info.st_mtimespec
    }

    static func load(_ project: String) async throws -> [ManagedRun] {
        try await Task.detached {
            let input = try JSONEncoder().encode(["project":project])
            let result = try queryData("sprint-guard", ["timeline"], input: String(decoding: input, as: UTF8.self))
            return try JSONDecoder().decode([ManagedRun].self, from: result)
        }.value
    }
}

struct RunCompletionReview {
    let run: ManagedRun
    let task: SprintTask
    let link: SprintWorkspaceLink
    let blocks: [SprintBlock]

    func approve(current: ManagedRun?, in data: inout SprintData) throws {
        guard current == run, run.proposal, link.kind == "run", link.key == run.id,
              data.tasks.contains(task), task.status != "완료", data.links(for: task).contains(link),
              data.blocks.filter({ $0.taskID == task.id }) == blocks,
              !blocks.contains(where: { $0.status == "승인 대기" }) else {
            throw SprintIssue("실행, 연결 또는 일정이 바뀌었습니다. 다시 검토하세요.")
        }
        if let block = blocks.first(where: { $0.status == "진행 중" }) {
            try SprintTransition.finish.apply(block, task: task, to: &data)
        } else if let index = data.tasks.firstIndex(of: task) {
            data.tasks[index].status = "완료"
            data.tasks[index].updated = Date()
            data.cancelRemainingBlocks(for: [task.id])
        }
    }
}

struct ManagedExecutionTimeline: View {
    @EnvironmentObject private var store: SprintStore
    let project: String
    let refresh: Int

    var body: some View {
        Section("진행 중 · 관리형 OMP") {
            if project.isEmpty { Text("프로젝트를 선택하면 승인한 실행을 볼 수 있습니다.") }
            else { RunList(store: store, project: project, refresh: refresh).id(project) }
        }
    }
}

struct SprintRunLinks: View {
    @ObservedObject var store: SprintStore
    let task: SprintTask

    var body: some View {
        if !task.project.isEmpty {
            DisclosureGroup("협업 실행 · 완료 검토") {
                RunList(store: store, project: task.project, refresh: 0, selected: task).id(task.project)
            }
        }
    }
}

private struct RunList: View {
    @ObservedObject var store: SprintStore
    let project: String
    let refresh: Int
    var selected: SprintTask?
    @Environment(\.scenePhase) private var phase
    @ViewState private var runs: [ManagedRun] = []
    @ViewState private var checked: Date?
    @ViewState private var issue = ""
    @ViewState private var actionIssue = ""
    @ViewState private var reload = 0
    @ViewState private var review: RunCompletionReview?
    private struct Poll: Equatable {
        let active: Bool
        let refresh, reload, linkCount: Int
        let project: String
    }

    private var tasks: [SprintTask] {
        if let selected { return [selected] }
        return store.data.tasks.filter { $0.project == project }.sorted { sprint($0) < sprint($1) }
    }

    private func sprint(_ task: SprintTask) -> String {
        store.data.sprints.first { $0.id == task.sprintID }?.title ?? "스프린트 미지정"
    }

    var body: some View {
        let links = (store.data.workspaceLinks ?? []).filter { $0.project == project && $0.kind == "run" }
        let associated = Dictionary(grouping: links, by: \.taskID)
        let linkedIDs = Set(links.map(\.key))
        let unlinked = runs.filter { !linkedIDs.contains($0.id) }
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text("실행 영수증 · \(project)").font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let checked { Text(checked, style: .time).font(.caption) }
                Button("새로고침", systemImage: "arrow.clockwise") { reload += 1 }.controlSize(.small)
            }
            if !issue.isEmpty { Text("이전 기록 · \(issue)").foregroundStyle(.orange) }
            if !actionIssue.isEmpty { Text(actionIssue).foregroundStyle(.orange) }
            if checked != nil && runs.isEmpty { Text("확인된 관리형 실행이 없습니다.") }
            if selected == nil { HerdrHandoffRoster(project: project) }
            ForEach(tasks) { task in
                if let rows = associated[task.id] {
                    Text("\(sprint(task)) → \(task.title) · \(task.status)").font(.headline)
                    ForEach(rows) { link in
                        if let run = runs.first(where: { $0.id == link.key }) {
                            runRow(run, task: task, link: link)
                        } else if checked != nil {
                            HStack {
                                Text("\(link.label) · 실행 기록 없음 · \(link.updated.formatted())")
                                unlink(link)
                            }
                        }
                    }
                }
            }
            if !unlinked.isEmpty {
                Text("연결된 작업 없음").font(.headline)
                ForEach(unlinked) { run in runRow(run, task: nil, link: nil) }
            }
        }
        .task(id: Poll(active: phase == .active, refresh: refresh, reload: reload, linkCount: links.count, project: project)) {
            guard phase == .active else { return }
            repeat {
                // Sample before the query so a write during it is not lost.
                let before = ManagedRun.modification()
                do {
                    let updated = try await ManagedRun.load(project)
                    try Task.checkCancellation()
                    if updated != runs { runs = updated }
                    checked = Date()
                    issue = ""
                } catch {
                    guard !Task.isCancelled else { return }
                    issue = error.localizedDescription
                }
                let live = runs.contains(where: \.active) || !issue.isEmpty
                let deadline = ContinuousClock.now.advanced(by: .seconds(5))
                repeat {
                    do { try await Task.sleep(for: .milliseconds(live ? 250 : 750)) }
                    catch { return }
                    let now = ManagedRun.modification()
                    if now?.tv_sec != before?.tv_sec || now?.tv_nsec != before?.tv_nsec { break }
                    // Lock loss can change liveness without writing to the journal.
                } while !live || ContinuousClock.now < deadline
            } while !Task.isCancelled
        }
        .confirmationDialog("작업 완료 및 남은 예약 취소", isPresented: Binding(
            get: { review != nil }, set: { if !$0 { review = nil } }), titleVisibility: .visible, presenting: review) { item in
            Button("검토 후 완료 승인") { approve(item) }
            Button("취소", role: .cancel) {}
        } message: { item in
            Text("\(item.task.title)\n완료 조건: \(item.task.criteria.isEmpty ? "없음" : item.task.criteria)\n응답·종료 보고는 완료 보장이 아닙니다. 결과를 직접 확인하세요. 터미널은 종료되지 않습니다.")
        }
    }

    private func unlink(_ link: SprintWorkspaceLink) -> some View {
        Button("연결 해제") { store.update { $0.unlinkWorkspace(link.id) } }.controlSize(.small)
    }

    private func runRow(_ run: ManagedRun, task: SprintTask?, link: SprintWorkspaceLink?) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("\(run.terminal) · \(run.agents.count)명").font(.caption)
                    .help("실행 ID · \(run.id)")
                Spacer()
                if let task, let link {
                    if run.proposal && task.status != "완료" {
                        Button("완료 검토") {
                            review = RunCompletionReview(run: run, task: task, link: link,
                                blocks: store.data.blocks.filter { $0.taskID == task.id })
                        }.disabled(!issue.isEmpty)
                    }
                    unlink(link)
                } else {
                    Menu("작업에 연결") {
                        ForEach(tasks) { candidate in
                            Button("\(sprint(candidate)) · \(candidate.title)") {
                                linkRun(run.id, to: candidate)
                            }
                        }
                    }.disabled(tasks.isEmpty || !issue.isEmpty)
                }
            }.controlSize(.small)
            if !run.proposal, let lead = run.agents.first, lead.status != "running", lead.stage != "ready" {
                Text("총괄과 위임 작업 모두 성공 보고가 있어야 완료를 검토할 수 있습니다. 거절되거나 확인되지 않은 요청은 터미널에서 확인하세요.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(run.agents) { agent in
                let lead = agent.id == run.id
                let position = run.agents.firstIndex { $0.id == agent.id } ?? 0
                let role = lead ? agent.roleName : "\(agent.roleName) \(position)"
                DisclosureGroup {
                    ForEach(agent.switches.dropFirst(), id: \.sequence) { change in
                        Text("\(Date(timeIntervalSince1970: change.at).formatted()) · \(change.summary)")
                            .font(.caption)
                    }
                    Text("최근 24개 단계 · 실행 영수증").font(.caption).foregroundStyle(.secondary)
                    ForEach(agent.steps, id: \.sequence) { step in
                        Text("\(Date(timeIntervalSince1970: step.at).formatted()) · \(ManagedRun.stageName(step.stage))")
                            .font(.caption)
                    }
                } label: {
                    VStack(alignment: .leading) {
                        HStack {
                            Text("\(role) · \(task?.title ?? "연결된 작업 없음") · \(ManagedRun.stageName(agent.stage)) · \(agent.state)")
                            Spacer()
                            Button(lead ? "창 이동" : "부모 창 이동") { focus(run.id) }
                                .disabled(!run.focusable || !issue.isEmpty).controlSize(.small)
                        }
                        if let change = agent.switches.first {
                            Text("전환 \(Date(timeIntervalSince1970: change.at).formatted(date: .omitted, time: .standard)) · \(change.summary)")
                                .font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                        }
                        Text("\(agent.model) · 시작 \(Date(timeIntervalSince1970: agent.started).formatted()) · 마지막 활동 \(Date(timeIntervalSince1970: agent.updated).formatted(date: .omitted, time: .standard))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }.padding(.leading, lead ? 0 : 18)
            }
            ExecutionHandoff(project: project, taskID: run.id) { reload += 1 }
                .id(run.id)
        }.padding(.vertical, 4)
    }

    private func linkRun(_ id: String, to task: SprintTask) {
        actionIssue = ""
        Task {
            do {
                guard try await ManagedRun.load(project).contains(where: { $0.id == id }) else {
                    throw SprintIssue("실행 기록이 변경됐습니다. 다시 확인하세요.")
                }
                if !store.update({ data in
                    guard data.tasks.contains(task), data.workspaceLinks?.contains(where: {
                        $0.kind == "run" && $0.key == id && $0.project == project
                    }) != true else { throw SprintIssue("작업 또는 연결이 변경됐습니다. 다시 확인하세요.") }
                    try data.linkWorkspace(SprintWorkspaceLink(taskID: task.id, project: project,
                        kind: "run", key: id, revision: id, label: "관리형 OMP"))
                }) { actionIssue = store.error }
            } catch { actionIssue = error.localizedDescription }
            reload += 1
        }
    }

    private func approve(_ item: RunCompletionReview) {
        actionIssue = ""
        Task {
            do {
                let current = try await ManagedRun.load(project).first { $0.id == item.run.id }
                if !store.update({ try item.approve(current: current, in: &$0) }) { actionIssue = store.error }
            } catch { actionIssue = error.localizedDescription }
            reload += 1
        }
    }

    private func focus(_ id: String) {
        actionIssue = ""
        Task {
            do {
                let request = ["project":project, "execution":id]
                _ = try await Task.detached {
                    let input = try JSONEncoder().encode(request)
                    return try queryData("sprint-guard", ["focus-run"], input: String(decoding: input, as: UTF8.self))
                }.value
            } catch { actionIssue = error.localizedDescription }
        }
    }
}
