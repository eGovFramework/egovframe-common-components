import SwiftUI
import Charts

private struct RelaySettings: Codable, Equatable {
    var mode: String
    var enabled, automatic, localHelp, resetPriority, checkpoint, review, quiet: Bool
    var reserve, concurrency: Int
    var providers: [String]
    var roles: [String:String]
    var fees: [String:Int]

    var monthly: String {
        fees.values.reduce(Decimal.zero) { $0 + Decimal($1) }.formatted(.currency(code: "KRW").precision(.fractionLength(0)))
    }
}

private struct RelayStatus: Decodable {
    struct Snapshot: Decodable {
        let accounts: [Account]
        let at: Double
    }
    struct Account: Identifiable, Decodable {
        struct Window: Decodable {
            let label, unit: String
            let used, limit, remaining, reset: Double?
        }
        let id, name, plan, reason: String
        let ready: Bool
        let remaining, reset: Double?
        let windows: [Window]
        let models: [String]
    }
    struct Candidate: Decodable { let id, model, reason: String }
    struct Metric: Decodable {
        struct Point: Decodable { let at: Double; let remaining: Double? }
        let id: String
        let runs, completed: Int
        let input, output, cacheRead, seconds, downtime: Double
        let estimated: Double?
        let transfers, retries, interruptions, recovered, reviewed: Int
        let history: [Point]
        struct Usage: Decodable {
            let model: String
            let runs, completed: Int
            let input, output, cacheRead, seconds: Double
        }
        let models: [Usage]
    }
    struct Session: Identifiable, Decodable {
        let id, project, summary, state, provider: String
        let updated: Double
        var label: String {
            switch state {
            case "new": "시작 대기"
            case "running": "진행 중"
            case "interrupted": "중단됨"
            case "completed": "완료"
            default: state
            }
        }
    }
    let settings: RelaySettings
    let snapshot: Snapshot
    let routes: [String:[Candidate]]
    let metrics: [Metric]
    let sessions: [Session]
}

private let relayRoles = [("lead", "작업 총괄"), ("worker", "구현"), ("scout", "탐색"), ("review", "검토")]

private func relayDate(_ seconds: Double) -> String {
    Date(timeIntervalSince1970: seconds).formatted(date: .abbreviated, time: .shortened)
}

private func relayNumber(_ value: Double) -> String {
    value.formatted(.number.precision(.fractionLength(0...2)))
}

// Maru supplies the grouped Form for both routes.
struct RelayPanel: View {
    let route: Int
    let project: String?
    @ViewState private var status: RelayStatus?
    @ViewState private var busy = false
    @ViewState private var error = ""
    @ViewState private var notice = ""
    @ViewState private var revision = 0
    @ViewState private var confirmation: SessionAction?
    @AppStorage("workspaceTerminal") private var terminalName: String?
    @ViewState private var forceRefresh = false
    @ViewState private var visible = false
    @ViewState private var appearance = 0

    private struct Reply: Decodable {
        let message: String
        let token: String?
    }

    private enum SessionAction {
        case resume(id: String, terminal: String, message: String, token: String)
        case clear(RelayStatus.Session)

        var title: String {
            switch self {
            case .resume: "작업 내용을 전달하고 이어서 할까요?"
            case .clear: "체크포인트를 삭제할까요?"
            }
        }
    }

    var body: some View {
        Group {
            Section {
                if let status {
                    LabeledContent(status.settings.enabled ? "협업 켜짐" : "협업 꺼짐", value: "최근 확인: \(relayDate(status.snapshot.at))")
                }
                if busy || (status == nil && error.isEmpty) {
                    ProgressView("협업 상태 확인 중…").controlSize(.small)
                }
                if !notice.isEmpty { Label(notice, systemImage: "checkmark.circle") }
                if !error.isEmpty {
                    Label(error, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled)
                }
            }
            .task(id: route) {
                appearance += 1
                confirmation = nil
                visible = true
                await request("dashboard")
            }
            .onDisappear {
                visible = false
                confirmation = nil
            }
            .onChange(of: terminalName) { confirmation = nil }
            .onWorkbenchRefresh { Task { await request("status") } }
            if let status {
                if route == 61 {
                    usage(status)
                    checkpoints(status)
                } else {
                    RelayPolicyForm(saved: status.settings, accounts: status.snapshot.accounts) { settings in
                        Task { await request("save", settings: settings) }
                    }.id(revision)
                }
                RelayPreview(status: status)
            }
        }
        .disabled(busy)
    }

    @MainActor private func request(_ action: String, settings: RelaySettings? = nil, id: String? = nil,
                                    terminal: String? = nil, token: String? = nil) async {
        guard !busy else {
            if action == "status" { forceRefresh = true }
            return
        }
        guard visible, terminal == nil || terminal == terminalName else { return }
        let started = appearance
        busy = true
        confirmation = nil
        error = ""
        notice = ""
        defer {
            busy = false
            if forceRefresh {
                forceRefresh = false
                Task { await request("status") }
            }
        }
        do {
            if action != "status" && action != "dashboard" {
                var payload = [String:String]()
                payload["id"] = id
                payload["terminal"] = terminal
                payload["token"] = token
                let data = try settings.map { try JSONEncoder().encode($0) } ?? JSONEncoder().encode(payload)
                let reply = try await Task.detached {
                    let data = try queryData("relay", [action], input: String(decoding: data, as: UTF8.self))
                    return try JSONDecoder().decode(Reply.self, from: data)
                }.value
                if action == "resume-plan" {
                    guard visible, started == appearance, !forceRefresh, let terminal, terminal == terminalName, let id else { return }
                    guard let key = reply.token, !key.isEmpty else {
                        error = "이어서 하기 승인을 확인할 수 없습니다."
                        return
                    }
                    confirmation = .resume(id:id, terminal:terminal, message:reply.message, token:key)
                    return
                }
                notice = reply.message
            }
            let fresh = try await Task.detached {
                let data = try queryData("relay", [action == "status" ? "status" : "dashboard"])
                return try JSONDecoder().decode(RelayStatus.self, from: data)
            }.value
            guard visible, !forceRefresh else { return }
            if fresh.settings != status?.settings || action == "save" { revision += 1 }
            status = fresh
        } catch {
            if action == "status" || action == "dashboard" || !notice.isEmpty { status = nil }
            self.error = error.localizedDescription
        }
    }

    @ViewBuilder private func usage(_ status: RelayStatus) -> some View {
        Section {
            ForEach(status.snapshot.accounts) { account in
                RelayAccountSection(account: account, settings: status.settings, metric: status.metrics.first { $0.id == account.id })
            }
            LabeledContent("입력한 월 비용 합계", value: status.settings.monthly)
        } header: {
            Text("구독과 사용량")
        } footer: {
            Text("대화 한도 중 가장 낮은 잔여율입니다. 초기화 시각은 이 Mac 기준이며 결제 갱신일과 다릅니다.")
        }
    }

    @ViewBuilder private func checkpoints(_ status: RelayStatus) -> some View {
        Section("작업 이어서 하기") {
            if status.sessions.isEmpty { Text("저장된 체크포인트가 없습니다.").foregroundStyle(.secondary) }
            else { ManagedTerminalChoice(selection: $terminalName) }
            ForEach(status.sessions) { item in
                VStack(alignment: .leading, spacing: 6) {
                    Text(item.project).font(.headline).textSelection(.enabled)
                    let name = status.snapshot.accounts.first { $0.id == item.provider }?.name ?? item.provider
                    Text([item.label, name, relayDate(item.updated)].joined(separator: " · ")).foregroundStyle(.secondary)
                    if project == item.project { Label("선택한 프로젝트", systemImage: "folder") }
                    if !item.summary.isEmpty { Text(item.summary).textSelection(.enabled) }
                    if item.state == "interrupted" { Label("이어서 하기 전에 완료 여부가 불분명한 작업을 확인하세요.", systemImage: "exclamationmark.triangle") }
                    HStack {
                        Button("터미널에서 이어서 하기…", systemImage: "terminal") {
                            if let terminalName {
                                Task { await request("resume-plan", id:item.id, terminal:terminalName) }
                            }
                        }
                            .disabled(!status.settings.enabled || terminalName.flatMap(LaunchTerminal.init(rawValue:)) == nil ||
                                      (item.state != "interrupted" && item.state != "completed"))
                            .accessibilityLabel("\(item.project) 터미널에서 이어서 하기")
                        Button("삭제…", role: .destructive) { confirmation = .clear(item) }
                            .accessibilityLabel("\(item.project) 체크포인트 삭제")
                    }.buttonStyle(.bordered)
                }.padding(.vertical, 4)
            }
            if !status.settings.enabled && !status.sessions.isEmpty {
                Text("이어서 하려면 협업 설정에서 OMP 협업을 켜세요.").foregroundStyle(.secondary)
            }
        }
        .confirmationDialog(confirmation?.title ?? "", isPresented: Binding(
            get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }
        ), titleVisibility: .visible, presenting: confirmation) { action in
            switch action {
            case .resume(let id, let terminal, _, let token):
                Button("동의하고 이어서 하기") {
                    Task { await request("resume", id:id, terminal:terminal, token:token) }
                }
            case .clear(let item):
                Button("체크포인트 삭제", role: .destructive) { Task { await request("clear", id: item.id) } }
            }
            Button("취소", role: .cancel) {}
        } message: { action in
            switch action {
            case .resume(_, _, let message, _):
                Text(verbatim: message)
            case .clear(let item):
                Text("\(item.project)\n\(relayDate(item.updated))에 저장한 로컬 기록은 복원할 수 없습니다. 프로젝트 파일은 유지됩니다.")
            }
        }
    }
}

private struct RelayAccountSection: View {
    let account: RelayStatus.Account
    let settings: RelaySettings
    let metric: RelayStatus.Metric?

    var body: some View {
        DisclosureGroup {
            LabeledContent("협업 허용", value: settings.providers.contains(account.id) ? "예" : "아니요")
            LabeledContent("월 비용", value: "\(settings.fees[account.id, default: 0].formatted())원")
            if let remaining = account.remaining, remaining <= Double(settings.reserve) {
                Label("예비량 이하 · 배정 제외", systemImage: "exclamationmark.circle")
            }
            ForEach(account.windows.indices, id: \.self) { index in
                window(account.windows[index])
            }
            if !account.models.isEmpty {
                DisclosureGroup("등록 모델") {
                    ForEach(account.models, id: \.self) { Text($0).font(.callout.monospaced()).textSelection(.enabled) }
                }
            }
            if let metric { RelayMetricView(metric: metric) }
        } label: {
            HStack(spacing: 14) {
                Image(systemName: account.ready ? "checkmark.circle.fill" : "exclamationmark.triangle")
                    .foregroundStyle(account.ready ? Color.accentColor : Color.orange)
                    .accessibilityLabel(account.ready ? "연결 가능" : "연결 확인 필요")
                VStack(alignment: .leading, spacing: 3) {
                    Text(account.name + " · " + account.plan).font(.headline)
                    Text(account.reset.map { relayDate($0) + " 초기화" } ?? account.reason)
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                if let left = account.remaining {
                    ProgressView(value: left, total: 100).frame(maxWidth: 128)
                        .tint(left <= Double(settings.reserve) ? .orange : .accentColor)
                        .accessibilityHidden(true)
                    Text("\(relayNumber(left))% 남음").monospacedDigit().fixedSize()
                } else if account.ready && account.id == "local" {
                    Text("장비 자원 사용").foregroundStyle(.secondary)
                }
            }.padding(.vertical, 4)
        }
    }

    private func window(_ limit: RelayStatus.Account.Window) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(limit.label).font(.headline)
            let used = limit.used.map(relayNumber) ?? "—"
            let maximum = limit.limit.map(relayNumber) ?? "—"
            let left = limit.remaining.map(relayNumber) ?? "—"
            let unit = ["percent": "%", "credits": "크레딧", "requests": "건", "tokens": "토큰", "messages": "개"][limit.unit] ?? limit.unit
            Text("사용 \(used) / \(maximum) \(unit) · 남음 \(left) \(unit)").monospacedDigit()
            Text("초기화: \(limit.reset.map(relayDate) ?? "확인 불가")").foregroundStyle(.secondary)
        }.accessibilityElement(children: .combine)
    }
}

private struct RelayMetricView: View {
    let metric: RelayStatus.Metric

    var body: some View {
        let points = metric.history
        if points.lazy.filter({ $0.remaining != nil }).prefix(2).count == 2 {
            DisclosureGroup("잔여율 추이") {
                Chart(points.indices, id: \.self) { i in
                    if let value = points[i].remaining {
                        LineMark(x: .value("측정 시각", Date(timeIntervalSince1970: points[i].at)), y: .value("잔여율 (%)", value))
                            .symbol(.circle)
                    }
                }.chartYScale(domain: 0...100).frame(height: 140).accessibilityLabel("측정 시각별 잔여율, 퍼센트")
            }
        }
        DisclosureGroup("이 Mac의 협업 기록") {
            LabeledContent("모델 응답 / 완료 응답", value: "\(metric.runs.formatted()) / \(metric.completed.formatted())")
            ForEach(metric.models, id: \.model) { row in
                VStack(alignment: .leading, spacing: 4) {
                    Text(row.model.split(separator: "/").last.map(String.init) ?? row.model).font(.headline)
                    Text("완료 \(row.completed) / \(row.runs)회 · \(relayNumber(row.seconds))초")
                    if row.completed > 0 {
                        let mean = (row.input + row.output + row.cacheRead) / Double(row.completed)
                        Text("완료당 \(relayNumber(mean))토큰 · 캐시 읽기 포함")
                    }
                }.monospacedDigit()
            }
            if metric.input + metric.cacheRead > 0 {
                LabeledContent("입력 중 캐시 읽기", value: (metric.cacheRead / (metric.input + metric.cacheRead)).formatted(.percent.precision(.fractionLength(1))))
            }
            LabeledContent("입력 토큰", value: metric.input.formatted())
            LabeledContent("출력 토큰", value: metric.output.formatted())
            LabeledContent("캐시 읽기 토큰", value: metric.cacheRead.formatted())
            LabeledContent("작업 시간", value: "\(relayNumber(metric.seconds))초")
            LabeledContent("인계 / 재시도", value: "\(metric.transfers) / \(metric.retries)")
            LabeledContent("중단 / 복구", value: "\(metric.interruptions) / \(metric.recovered)")
            if metric.interruptions > 0 {
                LabeledContent("복구율", value: (Double(metric.recovered) / Double(metric.interruptions)).formatted(.percent))
            }
            LabeledContent("복구까지 누적 시간", value: "\(relayNumber(metric.downtime))초")
            LabeledContent("검토", value: "\(metric.reviewed)회")
            LabeledContent("API 환산 추정액", value: metric.estimated.map { $0.formatted(.currency(code: "USD").precision(.fractionLength(2...4))) } ?? "미제공")
            Text("환산액은 실제 청구액이나 절감액이 아닙니다.").font(.caption).foregroundStyle(.secondary)
        }
    }
}

private struct RelayPolicyForm: View {
    let saved: RelaySettings
    let accounts: [RelayStatus.Account]
    let save: (RelaySettings) -> Void
    @ViewState private var draft: RelaySettings
    @ViewState private var invalidFees = Set<String>()
    @ViewState private var confirm = false

    init(saved: RelaySettings, accounts: [RelayStatus.Account], save: @escaping (RelaySettings) -> Void) {
        self.saved = saved
        self.accounts = accounts
        self.save = save
        _draft = ViewState(initialValue: saved)
    }

    var body: some View {
        Section("OMP 협업") {
            Toggle("MARU에서 OMP 협업 실행", isOn: $draft.enabled)
            Text("MARU에서 관리하는 OMP에만 적용합니다. 다른 터미널의 기본 설정은 바꾸지 않습니다.").foregroundStyle(.secondary)
            Picker("운영 방식", selection: $draft.mode) {
                Text("균형").tag("balanced")
                Text("절약").tag("economy")
                Text("성능 우선").tag("performance")
                Text("구독 우선").tag("subscription")
                Text("로컬 전용").tag("local")
                Text("사용자 지정").tag("custom")
            }
            Toggle("한도 부족 시 자동 인계", isOn: $draft.automatic)
            Toggle("Qwen4 로컬 보조 허용", isOn: $draft.localHelp)
            Toggle("초기화가 가까운 한도 우선 사용", isOn: $draft.resetPriority)
            Stepper("예비량 \(draft.reserve)%", value: $draft.reserve, in: 5...50)
            Stepper("동시 작업 최대 \(draft.concurrency)개", value: $draft.concurrency, in: 1...4)
            Toggle("작업 체크포인트를 이 Mac에 저장", isOn: $draft.checkpoint)
            Toggle("중요 변경 검토", isOn: $draft.review)
            Toggle("일반 인계 알림 줄이기", isOn: $draft.quiet)
        }
        Section("허용할 제공자와 월 비용") {
            ForEach(accounts) { account in
                Toggle(account.name, isOn: allowed(account.id))
                RelayFeeField(name: account.name, initial: saved.fees[account.id, default: 0]) { amount in
                    if let amount {
                        draft.fees[account.id] = amount
                        invalidFees.remove(account.id)
                    } else { invalidFees.insert(account.id) }
                }
            }
            if invalidFees.isEmpty { LabeledContent("월 비용 합계", value: draft.monthly) }
            Text("월 비용은 비교용 입력값입니다. 제공자의 결제 설정이나 사용 한도를 바꾸지 않습니다.").foregroundStyle(.secondary)
        }
        if draft.mode == "custom" { roleSection }
        saveSection
    }

    private var roleSection:some View {
        Section("역할별 우선 제공자") {
            Text("연결이 끊기거나 예비량 이하이면 다른 후보를 찾습니다.").foregroundStyle(.secondary)
            ForEach(relayRoles, id: \.0) { role in
                Picker(role.1, selection: Binding(
                    get: { draft.roles[role.0, default: "auto"] },
                    set: { draft.roles[role.0] = $0 }
                )) {
                    Text("자동").tag("auto")
                    ForEach(accounts.filter { draft.providers.contains($0.id) }) { account in
                        Text(account.name).tag(account.id)
                    }
                }
            }
        }
    }

    private var saveSection:some View {
        Section {
            if draft.enabled && draft.providers.isEmpty { Text("제공자를 하나 이상 선택하세요.").foregroundStyle(.orange) }
            if draft.providers.contains(where: { $0 != "local" }) {
                Text("구독 한도 안에서만 사용하세요. MARU는 제공자의 초과 결제 설정을 확인하거나 변경할 수 없습니다.")
            }
            Button("설정 저장") {
                if draft.providers.contains(where: { $0 != "local" }) { confirm = true }
                else { save(draft) }
            }
            .buttonStyle(.borderedProminent)
            .disabled(draft == saved || !invalidFees.isEmpty || (draft.enabled && draft.providers.isEmpty))
            .confirmationDialog("추가 결제를 껐나요?", isPresented: $confirm, titleVisibility: .visible) {
                Button("확인했습니다. 구독 범위로 저장") { save(draft) }
                Button("취소", role: .cancel) {}
            } message: {
                Text("선택한 모든 클라우드 제공자의 결제 페이지에서 추가 사용량 및 초과 과금을 끄고, 유료 API가 아닌 구독 계정인지 확인하세요. 확인할 수 없다면 취소하세요.")
            }
        }
    }

    private func allowed(_ id: String) -> Binding<Bool> {
        Binding(get: { draft.providers.contains(id) }, set: { enabled in
            if enabled { draft.providers.append(id) }
            else {
                draft.providers.removeAll { $0 == id }
                for (role, _) in relayRoles where draft.roles[role] == id { draft.roles[role] = "auto" }
            }
        })
    }
}

private struct RelayFeeField: View {
    let name: String
    let change: (Int?) -> Void
    @ViewState private var text: String

    init(name: String, initial: Int, change: @escaping (Int?) -> Void) {
        self.name = name
        self.change = change
        _text = ViewState(initialValue: String(initial))
    }

    private var amount: Int? { text.allSatisfy(\.isNumber) ? Int(text) : nil }

    var body: some View {
        TextField("월 비용(원)", text: $text).multilineTextAlignment(.trailing)
            .accessibilityLabel("\(name) 월 비용, 원")
            .onChange(of: text) { _, _ in change(amount) }
        if amount == nil { Text("0 이상의 정수를 입력하세요.").foregroundStyle(.orange) }
    }
}

private struct RelayPreview: View {
    let status: RelayStatus

    var body: some View {
        Section("저장된 설정의 역할별 후보") {
            Text(status.settings.enabled ? "최근 확인한 한도와 모델 기준입니다. 실제 실행 시 달라질 수 있습니다." : "협업이 꺼져 있습니다. 아래는 실행 전 예상 순서입니다.")
                .foregroundStyle(.secondary)
            ForEach(relayRoles, id: \.0) { role in
                let choices = status.routes[role.0, default: []]
                if let first = choices.first {
                    DisclosureGroup {
                        ForEach(choices.indices, id: \.self) { index in
                            VStack(alignment: .leading) {
                                Text("\(index + 1). \(choices[index].model)").font(.callout.monospaced()).textSelection(.enabled)
                                Text(choices[index].reason).foregroundStyle(.secondary)
                            }
                        }
                    } label: {
                        LabeledContent(role.1, value: first.model)
                    }
                } else { LabeledContent(role.1, value: "사용 가능한 후보 없음") }
            }
        }
    }
}
