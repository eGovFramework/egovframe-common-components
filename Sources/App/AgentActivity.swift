import SwiftUI

struct AgentActivity: Decodable, Equatable, Sendable {
    struct Step: Decodable, Equatable, Sendable {
        let at: Double
        let label: String
    }

    struct Row: Decodable, Equatable, Identifiable, Sendable {
        let id, parent, run, role, kind, model, state, stage, title, file: String
        let started, updated: Double
        let active, conflict, focusable: Bool
        let input, output: Int?
        let cost: Double?
        let usageScope: String?
        let terminal: String?
        let steps: [Step]

        func name(number: Int) -> String {
            let tool = ["omp":"OMP", "claude":"Claude", "codex":"Codex", "copilot":"Copilot", "agy":"Antigravity"][kind] ?? kind
            let roleName = ["lead":"총괄", "worker":"작업", "scout":"조사", "review":"검토"][role] ?? "위임"
            // Claude assigns the ordinal when a child starts, not in display order.
            if kind == "claude", !parent.isEmpty, title.hasPrefix(roleName + " ") { return title }
            let heading = parent.isEmpty ? "\(tool) · \(roleName)" : "\(roleName) \(number)"
            return title.isEmpty || title == roleName ? heading : "\(heading) · \(title)"
        }

        var failedTurn: Bool {
            state == "waiting" && ["위임 거절", "승인 거부", "위임 실패", "작업 실패", "오류"].contains(stage)
        }

        var status: (String, String, Color) {
            switch state {
            case "running": ("작업 중", "play.fill", .teal)
            case "waiting" where failedTurn: ("실패 후 입력 대기", "exclamationmark.triangle.fill", .red)
            case "waiting": ("대기", "clock", .indigo)
            case "blocked": ("확인 필요", "exclamationmark.circle.fill", .orange)
            case "done": ("종료", "stop.circle", .secondary)
            case "failed": ("실패", "xmark.circle.fill", .red)
            case "interrupted": ("중단", "stop.circle", .orange)
            default: ("미확인", "questionmark.circle", .secondary)
            }
        }

        func elapsed(at date: Date) -> String {
            let end = active ? date.timeIntervalSince1970 : updated
            guard started > 0, end > 0 else { return "—" }
            let seconds = max(0, end - started)
            return Duration.seconds(seconds).formatted(.time(pattern: seconds < 3600 ? .minuteSecond : .hourMinuteSecond))
        }

        var usage: String {
            guard input != nil || output != nil || cost != nil else { return "사용량 미상" }
            let scope = switch usageScope {
            case "session": "세션 합계(하위 포함)"
            case "request": "최근 모델 요청"
            case "context": "최근 컨텍스트"
            default: "에이전트 합계"
            }
            func tokens(_ count: Int?) -> String { count.map { "\($0.formatted()) 토큰" } ?? "미상" }
            let costLabel = usageScope == "context" ? "세션 추정 비용(하위 포함)" : "추정 비용"
            let amount = cost.map {
                $0 > 0 && $0 < 0.000001 ? "US$0.000001 미만"
                    : $0.formatted(.currency(code: "USD").precision(.fractionLength(2...6)))
            } ?? "미상"
            return "\(scope) · 입력 \(tokens(input)) · 출력 \(tokens(output)) · \(costLabel) \(amount)"
        }
    }
    let rows: [Row]
    let issues: [String]
    let runs: [ManagedRun]
}

// A single reader owns the receipt list and the board. Opening the board replaces
// the receipt query; the CLI returns both observations from the same read.
@MainActor final class AgentActivityFeed: ObservableObject {
    @Published var expanded = false {
        didSet { if !expanded { board = nil } }
    }
    @Published var reload = 0
    @Published private(set) var runs: [ManagedRun] = []
    @Published private(set) var board: AgentActivity?
    @Published private(set) var checked: Date?
    @Published private(set) var issue = ""
    @Published private(set) var receiptIssue = ""

    // The CLI uses HOME, which can differ from the app's isolated preferences directory.
    private static let support = (ProcessInfo.processInfo.environment["HOME"].map { URL(fileURLWithPath: $0) }
        ?? FileManager.default.homeDirectoryForCurrentUser)
        .appendingPathComponent("Library/Application Support/MARU WorkBench")
    private static let receipts = support.appendingPathComponent("relay/sessions.sqlite3").path
    private static let activity = support.appendingPathComponent("activity/agents.sqlite3").path

    private static func modification(_ path: String) -> timespec? {
        var info = stat()
        guard lstat(path, &info) == 0 else { return nil }
        return info.st_mtimespec
    }

    private static func changed(_ path: String, since before: timespec?) -> Bool {
        let now = modification(path)
        return now?.tv_sec != before?.tv_sec || now?.tv_nsec != before?.tv_nsec
    }

    // These are private, read-only processes, never shared with a write or focus request.
    nonisolated static func read<T: Decodable & Sendable>(_ command: String, _ args: [String], input: String? = nil) async throws -> T {
        let process = Process()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let value = try await Task.detached(priority: .utility) {
                let data = try runCommand(process, command, args, input: input, progress: nil)
                return try JSONDecoder().decode(T.self, from: data)
            }.value
            try Task.checkCancellation()
            return value
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }

    static func watchJournals(onChange: () -> Void) async {
        var receiptTime = modification(receipts)
        var activityTime = modification(activity)
        while !Task.isCancelled {
            do { try await Task.sleep(for: .milliseconds(350)) }
            catch { return }
            if changed(receipts, since: receiptTime) || changed(activity, since: activityTime) {
                receiptTime = modification(receipts)
                activityTime = modification(activity)
                onChange()
            }
        }
    }

    func observe(_ project: String) async {
        let monitor = expanded
        while !Task.isCancelled {
            // Sample before the query so a write during it is not lost.
            let receiptTime = Self.modification(Self.receipts)
            let activityTime = monitor ? Self.modification(Self.activity) : nil
            do {
                let updated: [ManagedRun]?
                if monitor {
                    let result: AgentActivity = try await Self.read("agents", ["list", project])
                    try Task.checkCancellation()
                    guard expanded else { return }
                    if result != board { board = result }
                    // A partial read must not turn a linked receipt into a missing run.
                    updated = result.runs.isEmpty && !result.issues.isEmpty ? nil : result.runs
                } else {
                    updated = try await ManagedRun.load(project)
                    try Task.checkCancellation()
                    guard !expanded else { return }
                }
                if let updated {
                    if updated != runs { runs = updated }
                    if !receiptIssue.isEmpty { receiptIssue = "" }
                } else {
                    receiptIssue = "관리형 실행 기록을 모두 확인하지 못했습니다."
                }
                checked = Date()
                if !issue.isEmpty { issue = "" }
            } catch {
                guard !Task.isCancelled else { return }
                issue = monitor ? "에이전트 활동을 읽지 못했습니다. 프로젝트와 세션을 확인하세요." : error.localizedDescription
            }
            let live = !issue.isEmpty || runs.contains(where: \.active) || (monitor && board?.rows.contains(where: \.active) == true)
            let deadline = ContinuousClock.now.advanced(by: .seconds(live ? 5 : 10))
            repeat {
                do { try await Task.sleep(for: .milliseconds(live ? 350 : 750)) }
                catch { return }
                if Self.changed(Self.receipts, since: receiptTime) || (monitor && Self.changed(Self.activity, since: activityTime)) { break }
                // Lost locks and external Herdr panes need not write either journal.
            } while !(live || monitor) || ContinuousClock.now < deadline
        }
    }
}

struct AgentActivityMonitor: View {
    let project: String
    @Binding var expanded: Bool
    let board: AgentActivity?
    let checked: Date?
    let issue: String
    let refresh: () -> Void
    @EnvironmentObject private var sprint: SprintStore
    @ObservedObject private var herdr = HerdrModel.shared
    @Environment(\.scenePhase) private var phase
    @AppStorage("workspaceSpacesEnabled") private var spaces = true
    @ViewState private var moving = false
    @ViewState private var focusIssue = ""

    var body: some View {
        DisclosureGroup(isExpanded: $expanded) {
            VStack(alignment: .leading, spacing: 8) {
                HStack {
                    if phase != .active { Text("일시 정지") }
                    else if let checked, board != nil {
                        Text("\(issue.isEmpty ? "마지막 확인" : "이전 정보") · \(checked.formatted(date: .omitted, time: .standard))")
                    } else if issue.isEmpty { WBInlineProgress("활동 확인 중…") }
                    Spacer()
                    Button("새로고침", systemImage: "arrow.clockwise", action: refresh).controlSize(.small)
                }.font(.caption).foregroundStyle(.secondary)
                if !issue.isEmpty { WBNotice(issue, symbol: "exclamationmark.triangle", tint: .orange) }
                if !focusIssue.isEmpty { WBNotice(focusIssue, symbol: "exclamationmark.triangle", tint: .orange) }
                if let board, let checked {
                    if !board.issues.isEmpty {
                        WBNotice(board.issues.joined(separator: " · "), symbol: "exclamationmark.triangle", tint: .orange)
                    }
                    AgentActivityBoard(rows: board.rows, links: titles(board), asOf: checked,
                        canFocus: phase == .active && issue.isEmpty && !moving,
                        allowHerdr: spaces && !herdr.readError, focus: focus)
                }
                Text("‘종료’는 세션이 끝났다는 뜻이며 성공 여부나 스프린트 상태와는 별개입니다. Herdr 셸에서 `maru agents split`으로 옆에 열고 `q`로 닫습니다.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
        } label: {
            Label("병렬 에이전트 · 작업과 하위 활동", systemImage: "point.3.connected.trianglepath.dotted").font(.headline)
        }.disclosureGroupStyle(WBDisclosureStyle())
        .onChange(of: expanded) { focusIssue = "" }
    }

    private func titles(_ board: AgentActivity) -> [String: String] {
        let links = sprint.data.workspaceLinks ?? []
        guard !links.isEmpty || !herdr.displayedTasks.isEmpty else { return [:] }
        var tasks = [UUID: String]()
        for task in sprint.data.tasks where task.project == project {
            tasks[task.id] = "\(task.title) · \(task.status)"
        }
        var result = [String: String]()
        for link in links where link.project == project && link.kind == "run" { result[link.key] = tasks[link.taskID] }
        guard spaces, !herdr.readError, !herdr.displayedTasks.isEmpty, let list = herdr.list,
              let owner = list.projects.first(where: { $0.path == project }) else { return result }
        var windows = [String: String]()
        for space in list.spaces where space.available && space.project == owner.id {
            for agent in space.agents {
                if let id = herdr.displayedTasks[HerdrModel.Window(space, agent)] { windows[agent.id] = tasks[id] }
            }
        }
        for row in board.rows where row.parent.isEmpty && result[row.run] == nil {
            if let terminal = row.terminal { result[row.run] = windows[terminal] }
        }
        return result
    }

    private func focus(_ id: String) {
        struct Response: Decodable { let ok: Bool }
        guard !moving else { return }
        moving = true
        focusIssue = ""
        let path = project
        Task {
            defer { moving = false }
            do {
                let moved = try await Task.detached(priority: .userInitiated) {
                    let data = try queryData("agents", ["focus", path, id])
                    return try JSONDecoder().decode(Response.self, from: data).ok
                }.value
                if !moved { focusIssue = "기존 창을 확인할 수 없습니다." }
            } catch { focusIssue = "창으로 이동하지 못했습니다. 실행 상태와 터미널 자동화 권한을 확인하세요." }
        }
    }
}

struct AgentActivityOutline {
    struct Member: Identifiable {
        let row: AgentActivity.Row
        let depth, number: Int
        let completedLeaf: Bool
        var id: String { row.id }
    }
    struct Group: Identifiable {
        let root: AgentActivity.Row
        var id: String { root.id }
        var members = [Member]()
        var liveChildren = 0
        var completedLeaves = 0
    }
    var live = [Group](), history = [Group]()
    var running = 0, waiting = 0, blocked = 0, unknown = 0, failed = 0, interrupted = 0, conflicts = 0
    var active: Int { running + waiting + blocked + unknown }

    init(_ rows: [AgentActivity.Row]) {
        let children = Dictionary(grouping: rows, by: \.parent)
        for row in rows {
            if row.active {
                switch row.state {
                case "running": running += 1
                case "waiting": waiting += 1
                case "blocked": blocked += 1
                default: unknown += 1
                }
                if row.conflict { conflicts += 1 }
            } else if row.state == "failed" { failed += 1 }
            else if row.state == "interrupted" { interrupted += 1 }
        }
        // A finished parent can still have live descendants. Keep its whole branch
        // together, hiding only completed leaves until the user requests history.
        func appendChildren(_ id: String, depth: Int, to group: inout Group) {
            guard let items = children[id] else { return }
            for row in items {
                let completed = !row.active && row.state == "done" && children[row.id] == nil
                group.members.append(Member(row: row, depth: depth, number: group.members.count + 1, completedLeaf: completed))
                if completed { group.completedLeaves += 1 }
                if row.active { group.liveChildren += 1 }
                appendChildren(row.id, depth: depth + 1, to: &group)
            }
        }
        for root in children[""] ?? [] {
            var group = Group(root: root)
            appendChildren(root.id, depth: 1, to: &group)
            if root.active || group.liveChildren > 0 { live.append(group) }
            else { history.append(group) }
        }
    }
}

struct AgentActivityBoard: View {
    let rows: [AgentActivity.Row]
    var links: [String: String] = [:]
    var asOf = Date()
    var canFocus = true
    var allowHerdr = true
    let focus: (String) -> Void

    var body: some View {
        let outline = AgentActivityOutline(rows)
        VStack(alignment: .leading, spacing: 8) {
            if rows.isEmpty {
                WBNotice("아직 확인된 활동이 없습니다. 이 프로젝트에서 실행하면 여기에 표시됩니다.", symbol: "person.2")
            } else {
                HStack(spacing: 10) {
                    WBBadge("활성 \(outline.active)명", symbol: "person.2.fill", tint: .teal).fixedSize()
                    Text("작업 중 \(outline.running) · 대기 \(outline.waiting) · 확인 필요 \(outline.blocked) · 미확인 \(outline.unknown)")
                        .font(.callout.weight(.medium)).monospacedDigit().fixedSize(horizontal: false, vertical: true)
                }
                if outline.conflicts > 0 {
                    WBNotice("\(outline.conflicts)명이 같은 파일을 동시에 편집 중입니다. 변경이 겹치지 않는지 확인하세요.",
                        symbol: "exclamationmark.triangle.fill", tint: .orange)
                }
                if outline.failed + outline.interrupted > 0 {
                    WBNotice("최근 실패 \(outline.failed)건 · 중단 \(outline.interrupted)건", symbol: "exclamationmark.circle", tint: .orange)
                }
                ForEach(outline.live) { group in groupView(group, history: false) }
                if !outline.history.isEmpty {
                    DisclosureGroup("종료·미확인 실행 \(outline.history.count)개") {
                        LazyVStack(alignment: .leading, spacing: 8) {
                            ForEach(outline.history) { group in groupView(group, history: true) }
                        }
                    }.disclosureGroupStyle(WBDisclosureStyle())
                }
            }
        }.frame(maxWidth: .infinity, alignment: .leading)
    }

    private func groupView(_ group: AgentActivityOutline.Group, history: Bool) -> some View {
        ActivityGroup(group: group, link: links[group.id], history: history, asOf: asOf,
            canFocus: canFocus && (allowHerdr || group.root.terminal?.isEmpty != false), focus: focus)
    }
}

private struct ActivityGroup: View {
    let group: AgentActivityOutline.Group
    let link: String?
    let history: Bool
    let asOf: Date
    let canFocus: Bool
    let focus: (String) -> Void
    @ViewState private var showCompleted = false

    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            if let link {
                Label("스프린트 · \(link)", systemImage: "checklist").font(.callout.weight(.medium)).lineLimit(2).help(link)
            }
            member(group.root, depth: 0, number: 0)
            if !group.members.isEmpty {
                HStack {
                    Text("하위 활동 \(group.liveChildren)명 / 전체 \(group.members.count)명").font(.caption).foregroundStyle(.secondary)
                    Spacer()
                    if !history && group.completedLeaves > 0 {
                        Button(showCompleted ? "종료 접기" : "종료 \(group.completedLeaves)건 보기") { showCompleted.toggle() }
                            .controlSize(.small)
                    }
                }.padding(.leading, 22)
                ForEach(group.members) { item in
                    if history || showCompleted || !item.completedLeaf {
                        member(item.row, depth: item.depth, number: item.number)
                    }
                }
            }
        }.padding(9).background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 9))
    }

    private func member(_ row: AgentActivity.Row, depth: Int, number: Int) -> some View {
        let name = row.name(number: number)
        let status = row.status
        let heading = Text(verbatim: name).font(.headline).lineLimit(2).help(name)
        let badge = WBBadge(status.0, symbol: status.1, tint: status.2).fixedSize()
        let elapsed = Text(verbatim: row.elapsed(at: asOf)).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
            .help("경과 시간").fixedSize()
        return HStack(alignment: .top, spacing: 6) {
            if depth > 0 {
                Image(systemName: "arrow.turn.down.right").foregroundStyle(.secondary).padding(.top, 6)
                    .accessibilityLabel("하위 \(depth)단계")
            }
            DisclosureGroup {
                VStack(alignment: .leading, spacing: 4) {
                    if row.started > 0 { Text("시작 \(Date(timeIntervalSince1970: row.started).formatted())") }
                    if row.updated > 0 { Text("최근 활동 \(Date(timeIntervalSince1970: row.updated).formatted())") }
                    if row.started == 0 && row.updated == 0 { Text("이 창은 상태만 확인할 수 있습니다.") }
                    ForEach(row.steps.indices, id: \.self) { index in
                        let step = row.steps[index]
                        Text("\(Date(timeIntervalSince1970: step.at).formatted(date: .omitted, time: .standard))  \(step.label)")
                    }
                }.font(.caption).monospacedDigit().frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 22)
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    ViewThatFits(in: .horizontal) {
                        HStack(spacing: 6) { heading.fixedSize(); badge; Spacer(minLength: 0); elapsed }
                        VStack(alignment: .leading, spacing: 3) {
                            heading
                            HStack(spacing: 6) { badge; Spacer(minLength: 0); elapsed }
                        }
                    }
                    Text(verbatim: row.model.isEmpty ? row.stage : "\(row.stage) · \(row.model)")
                        .font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                    if !row.file.isEmpty {
                        Label(row.conflict ? "동시 편집 · \(row.file)" : row.file,
                              systemImage: row.conflict ? "exclamationmark.triangle.fill" : "doc")
                            .font(.caption.monospaced()).foregroundStyle(row.conflict ? Color.orange : Color.secondary)
                            .lineLimit(1).truncationMode(.middle).help(row.file)
                    }
                    Text(verbatim: row.usage).font(.caption).foregroundStyle(.secondary).monospacedDigit()
                        .fixedSize(horizontal: false, vertical: true)
                }.padding(.vertical, 3)
            }.disclosureGroupStyle(WBDisclosureStyle())
            if row.focusable {
                Button(depth == 0 ? "창 이동" : "부모 창 이동") { focus(row.run) }
                    .disabled(!canFocus).controlSize(.small).fixedSize().padding(.top, 4)
                    .accessibilityLabel("\(name) · \(depth == 0 ? "창 이동" : "부모 창 이동")")
            }
        }.padding(.leading, CGFloat(min(depth, 3)) * 12)
    }
}
