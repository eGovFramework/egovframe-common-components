import SwiftUI
import Charts

struct RelaySettings: Codable, Equatable {
    var mode: String
    var enabled, automatic, localHelp, resetPriority, checkpoint, review, quiet: Bool
    var reserve, concurrency: Int
    var providers: [String]
    var roles: [String:String]
    var fees: [String:Int]

    func permits(_ account: RelayStatus.Account) -> Bool {
        guard !account.collaborationModels.isEmpty, mode == "manual" || account.catalogOnly != true,
              providers.contains(account.id) else { return false }
        return account.id == "local" ? mode == "local" || localHelp : mode != "local"
    }

    func availableForAssignment(_ account: RelayStatus.Account, model: String) -> Bool {
        guard permits(account), account.collaborationModels.contains(model) else { return false }
        if account.id == "antigravity" {
            guard account.ready, let meter = account.windows.first(where: { $0.model == model }) else { return false }
            return (meter.remaining ?? 0) > Double(reserve)
        }
        if account.id == "local" { return account.ready }
        if let remaining = account.remaining { return account.ready && remaining > Double(reserve) }
        return mode == "manual" && account.manual == true
    }

    func providerIssue(_ accounts: [RelayStatus.Account]) -> String? {
        if enabled && mode == "manual" {
            if roles["lead", default: "off"] == "off" { return "허용할 제공자를 켜고 작업 총괄 모델을 지정하세요." }
            for (key, label) in relayRoles {
                if let model = roles[key], model != "off",
                   !accounts.contains(where: { availableForAssignment($0, model: model) }) {
                    return "\(label) 모델을 사용할 수 없습니다. 모델 접근 권한·로그인·예비량과 제공자 허용 상태를 확인하세요."
                }
            }
            return nil
        }
        guard enabled, !accounts.contains(where: permits) else { return nil }
        if mode == "local" { return "원격 LLM 전용 모드에서는 원격 LLM을 허용하세요." }
        return "협업 가능한 구독 제공자를 선택하거나 원격 LLM을 허용하고 보조 기능을 켜세요."
    }

    var monthly: String {
        fees.values.reduce(Decimal.zero) { $0 + Decimal($1) }.formatted(.currency(code: "KRW").precision(.fractionLength(0)))
    }
}

struct RelayStatus: Decodable {
    struct Snapshot: Decodable {
        let accounts: [Account]
        let at: Double
    }
    struct Account: Identifiable, Decodable {
        struct Window: Decodable {
            let label, unit: String
            let model: String?
            let used, limit, remaining, reset: Double?
        }
        let id, name, plan, reason: String
        let ready: Bool
        let catalogOnly, manual: Bool?
        var rejected: [String]?
        let remaining, reset: Double?
        let windows: [Window]
        let models: [String]
        let collaborationModels: Set<String>
        let publicModels: [String]?
        struct LocalUsage: Decodable {
            let requests, priced: Int
            let answers, input, output, inputs, outputs: Int?
            let cost: Double?
        }
        let workbenchUsage, ompUsage: LocalUsage?
    }
    struct Candidate: Decodable { let id, model, reason: String }
    struct Metric: Decodable {
        struct Point: Decodable { let at: Double; let remaining: Double? }
        let id: String
        let runs, completed: Int
        let input, output, cacheRead, estimated: Double?
        let seconds, downtime: Double
        var cacheShare: Double? {
            guard let input, let cacheRead, input > 0, cacheRead > 0 else { return nil }
            return cacheRead / (input + cacheRead)
        }
        let transfers, retries, interruptions, recovered, reviewed: Int
        let history: [Point]
        struct Usage: Decodable {
            let model: String
            let runs, completed: Int
            let input, output, cacheRead: Double?
            let seconds: Double
            var tokensPerCompletion: Double? {
                guard completed > 0, let input, let output, let cacheRead else { return nil }
                let total = input + output + cacheRead
                return total > 0 ? total / Double(completed) : nil
            }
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
            case "completed": "세션 종료"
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
private let relayModes = [("balanced", "균형"), ("economy", "절약"), ("performance", "성능 우선"),
                          ("subscription", "구독 우선"), ("local", "원격 LLM 전용"),
                          ("custom", "사용자 지정"), ("manual", "모델 직접 지정")]

private extension RelayStatus.Account {
    var allModelsRestricted: Bool {
        collaborationModels.isEmpty && (!models.isEmpty || publicModels?.isEmpty == false)
    }

    func quotaWarning(reserve: Int) -> String? {
        if id == "antigravity" {
            let unknown = models.count - windows.count
            let low = windows.lazy.filter { ($0.remaining ?? .infinity) <= Double(reserve) }.count
            guard low > 0 || unknown > 0 else { return nil }
            return "잔여량 미확인 \(unknown)개 · 예비량 이하 \(low)개 · 해당 모델 배정 제외"
        }
        guard let remaining, remaining <= Double(reserve) else { return nil }
        return "예비량 이하 · 배정 제외"
    }
}

private let relayAccessNotice = "공개 자료 전용 모델은 프로젝트 협업에 배정하지 않습니다. 제한 협업은 지식관리시스템 → 모델 접근에서 설정하세요."

private func relayCost(_ value: Double?) -> String {
    guard let value, value > 0 else { return "미제공" }
    if value < 0.000001 { return "US$0.000001 미만" }
    return value.formatted(.currency(code: "USD").precision(.fractionLength(2...6)))
}

private struct RelayUsageLines: View {
    let account: RelayStatus.Account

    var body: some View {
        if account.catalogOnly == true {
            Text("잔여량 미제공 · 예비량 적용 불가 · 자동 배정 제외 · 호출별 과금 가능")
                .font(.caption).foregroundStyle(.secondary)
            if let usage = account.workbenchUsage {
                reading("MARU 추론", usage)
            } else {
                Text("이 Mac의 MARU 추론 기록 없음 또는 확인 불가").font(.caption).foregroundStyle(.secondary)
            }
        }
        if let usage = account.ompUsage {
            reading("OMP 전체", usage)
        }
    }

    private func reading(_ label: String, _ usage: RelayStatus.Account.LocalUsage) -> some View {
        let answers = usage.answers.map { " · 완료 답변 \($0.formatted())개" } ?? ""
        let cost = relayCost(usage.cost) + coverage(usage.priced, usage)
        let input = (usage.input?.formatted() ?? "미제공") + coverage(usage.inputs, usage)
        let output = (usage.output?.formatted() ?? "미제공") + coverage(usage.outputs, usage)
        return VStack(alignment: .leading, spacing: 2) {
            Text("\(label) · 요청 \(usage.requests.formatted())회\(answers)")
                .fontWeight(.medium)
            Text("보고 토큰 · 입력 \(input) · 출력 \(output) · 추정액 \(cost)")
                .foregroundStyle(.secondary)
        }.font(.caption).monospacedDigit().accessibilityElement(children: .combine)
    }

    private func coverage(_ count: Int?, _ usage: RelayStatus.Account.LocalUsage) -> String {
        guard let count, count > 0, count < usage.requests else { return "" }
        return " (\(count.formatted())회분)"
    }
}

private struct RelayModelAccess: View {
    let account: RelayStatus.Account
    let settings: RelaySettings

    var body: some View {
        let allowed = account.collaborationModels.count
        let restricted = account.models.count - allowed
        let publicCount = account.publicModels?.count ?? 0
        if !account.models.isEmpty || publicCount > 0 {
            DisclosureGroup {
                ForEach(account.models, id: \.self) { model in
                    let accessible = account.collaborationModels.contains(model)
                    let available = settings.availableForAssignment(account, model: model)
                    let status = accessible ? (available ? "배정 가능" : "현재 배정 제외") : "모델 접근에서 협업 제외"
                    let quota = account.id == "antigravity"
                        ? (account.windows.first { $0.model == model }?.remaining.map { "잔여율 \(relayNumber($0))% · " } ?? "잔여량 미확인 · ")
                        : ""
                    Text(verbatim: "\(model) · \(quota)\(status)").textSelection(.enabled)
                }
                ForEach(account.publicModels ?? [], id: \.self) { model in
                    Text(verbatim: "\(model) · 공개 자료 전용").textSelection(.enabled)
                }
            } label: {
                Text("협업 권한 \(allowed)개 · 권한 제외 \(restricted)개 · 공개 자료 전용 \(publicCount)개")
            }
            .font(.caption)
        }
    }
}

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
    let navigate: (Int) -> Void
    @ViewState private var status: RelayStatus?
    @ViewState private var activity: String?
    private var busy: Bool { activity != nil }
    @ViewState private var error = ""
    @ViewState private var readIssue = ""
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

    private var links: some View {
        Group {
            Button("새로고침", systemImage: "arrow.clockwise") { Task { await request("status") } }
            Button(route == 61 ? "협업 설정" : "구독 및 사용량",
                   systemImage: route == 61 ? "slider.horizontal.3" : "chart.bar") { navigate(route == 61 ? 62 : 61) }
            Button("에이전트 실행", systemImage: "terminal") { navigate(7) }
            Button("모델 관리", systemImage: "cpu") { navigate(20) }
        }
    }

    @ViewBuilder private func overview(_ status: RelayStatus) -> some View {
        let saved = status.settings
        let accounts = status.snapshot.accounts
        let mode = relayModes.first { $0.0 == saved.mode }?.1 ?? saved.mode
        HStack(spacing: 12) {
            WBIcon(route == 61 ? "chart.bar.fill" : "person.2.fill", tint: saved.enabled ? .teal : .secondary)
            VStack(alignment: .leading, spacing: 4) {
                Text(saved.enabled ? "OMP 협업 켜짐 · \(mode)" : "OMP 협업 꺼짐 · \(mode)").font(.headline)
                Text("저장된 설정 기준 · \(relayDate(status.snapshot.at)) 확인").font(.caption).foregroundStyle(.secondary)
            }
        }
        HStack(spacing: 12) {
            GatewayAccessButton()
            if route == 61 {
                let measured = accounts.lazy.filter { $0.remaining != nil }.count
                WBMetric("잔여율 확인", value: "\(measured)곳", symbol: "chart.bar")
                WBMetric("입력한 월 비용", value: saved.monthly, symbol: "creditcard")
            } else {
                WBMetric("허용 제공자", value: "\(accounts.lazy.filter(saved.permits).count)곳", symbol: "checkmark.circle")
                WBMetric("자동 인계", value: saved.automatic ? "허용" : "꺼짐", symbol: "arrow.triangle.swap")
            }
            WBMetric("예비량", value: "\(saved.reserve)%", symbol: "gauge.with.dots.needle.50percent")
        }
        if let issue = saved.providerIssue(accounts) {
            WBNotice("저장된 설정으로는 협업을 시작할 수 없습니다. " + issue, symbol: "exclamationmark.triangle", tint: .orange)
        } else if let lead = status.routes["lead"]?.first {
            WBNotice("작업 총괄 1순위 · \(lead.model) · \(lead.reason)", symbol: "person.crop.circle")
        } else if saved.enabled {
            WBNotice("작업 총괄 후보가 없습니다. 제공자 허용 상태와 로그인, 예비량을 확인한 뒤 새로고침하세요.",
                     symbol: "exclamationmark.triangle", tint: .orange)
        }
        if saved.mode == "local" {
            WBNotice("원격 LLM 전용에서는 구독을 조회하지 않습니다. 다른 방식으로 저장하면 구독 모델을 조회할 수 있습니다.")
        }
    }

    var body: some View {
        Group {
            Section {
                if let status, !busy { overview(status) }
                ViewThatFits(in: .horizontal) {
                    HStack { links }.fixedSize()
                    VStack(alignment: .leading, spacing: 8) { links }
                }
                if status == nil && (busy || readIssue.isEmpty) {
                    WBLoading("협업 상태 확인 중…")
                } else if let activity {
                    WBInlineProgress(activity)
                }
                if !busy && !notice.isEmpty { WBNotice(notice, symbol: "checkmark.circle", tint: .teal) }
                if !readIssue.isEmpty {
                    WBRecovery(title: status == nil ? "협업 상태를 확인할 수 없습니다" : "새로고침 실패 · 이전 정보입니다",
                               detail: readIssue) { Task { await request("status") } }
                }
                if !error.isEmpty { SecurityWarning(error) }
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
            .onReceive(NotificationCenter.default.publisher(for: .modelAccessChanged)) { _ in
                Task { await request("status") }
            }
            if let status {
                if route == 61 {
                    usage(status)
                    checkpoints(status).disabled(!readIssue.isEmpty)
                } else {
                    RelayPolicyForm(saved: status.settings, accounts: status.snapshot.accounts, activity: activity) { settings in
                        Task { await request("save", settings: settings) }
                    }.id(revision).disabled(!readIssue.isEmpty)
                }
                if !busy { RelayPreview(status: status) }
            }
        }
        .disabled(busy)
    }

    @MainActor private func request(_ action: String, settings: RelaySettings? = nil, id: String? = nil,
                                    terminal: String? = nil, token: String? = nil) async {
        guard !busy else {
            if action == "status" || action == "dashboard" { forceRefresh = true }
            return
        }
        guard visible, terminal == nil || terminal == terminalName else { return }
        let started = appearance
        activity = action == "save" ? "협업 설정 저장 중…" : "협업 상태 확인 중…"
        confirmation = nil
        error = ""
        readIssue = ""
        notice = ""
        defer {
            activity = nil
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
            guard visible, started == appearance, !forceRefresh else { return }
            if fresh.settings != status?.settings || action == "save" { revision += 1 }
            status = fresh
        } catch {
            guard visible, started == appearance else { return }
            if action == "status" || action == "dashboard" || !notice.isEmpty {
                readIssue = error.localizedDescription
            } else {
                self.error = error.localizedDescription
            }
        }
    }

    @ViewBuilder private func usage(_ status: RelayStatus) -> some View {
        Section {
            WBNotice("제공자를 펼쳐 한도와 모델, 이 Mac의 사용 기록을 확인하세요. 허용 여부와 월 비용은 협업 설정에서 변경합니다.")
            WBNotice(relayAccessNotice)
            if status.snapshot.accounts.isEmpty {
                WBNotice("조회된 제공자가 없습니다. 새로고침으로 다시 확인하세요.", symbol: "exclamationmark.triangle", tint: .orange)
            }
        } header: {
            WBSectionTitle("구독과 사용량 · 읽기 전용", symbol: "chart.bar")
        } footer: {
            Text("대화 한도 중 최저 잔여율을 표시합니다. Antigravity는 모델별 최댓값입니다. 초기화는 이 Mac 시각 기준이며 결제 갱신일과 다릅니다. 모델 등록만으로 로그인이나 잔여량을 확인할 수 없습니다.")
            Text("이 Mac의 OMP 전체 통계, MARU 추론(완료 답변의 도구 왕복 포함), 협업 기록은 서로 겹칠 수 있어 합산하지 않습니다. 입력은 캐시를 포함하며 보고된 토큰과 추정액은 계정 전체 사용량이나 청구액이 아닙니다.")
        }
        ForEach([true, false], id: \.self) { allowed in
            let accounts = status.snapshot.accounts.filter { status.settings.permits($0) == allowed }
            if !accounts.isEmpty {
                Section {
                    ForEach(accounts) { account in
                        RelayAccountSection(account: account, settings: status.settings, metric: status.metrics.first { $0.id == account.id })
                    }
                } header: {
                    WBSectionTitle((allowed ? "협업 허용" : "현재 설정에서 제외") + " · \(accounts.count)곳",
                                   symbol: allowed ? "checkmark.circle" : "minus.circle")
                }
            }
        }
    }

    @ViewBuilder private func checkpoints(_ status: RelayStatus) -> some View {
        Section {
            if status.sessions.isEmpty {
                WBNotice(status.settings.checkpoint ? "저장된 체크포인트가 없습니다." : "체크포인트 저장이 꺼져 있습니다. 협업 설정에서 켤 수 있습니다.", symbol: "clock.arrow.circlepath")
            } else {
                ManagedTerminalChoice(selection: $terminalName)
                if terminalName.flatMap(LaunchTerminal.init(rawValue:)) == nil {
                    WBNotice("이어서 할 터미널을 선택하세요.", symbol: "terminal", tint: .orange)
                }
                if !status.settings.enabled {
                    WBNotice("이어서 하려면 협업 설정에서 OMP 협업을 켜세요.", symbol: "power", tint: .orange)
                }
            }
            ForEach(status.sessions) { item in
                VStack(alignment: .leading, spacing: 8) {
                    HStack(alignment: .top, spacing: 8) {
                        VStack(alignment: .leading, spacing: 4) {
                            if project == item.project {
                                Label("선택한 프로젝트", systemImage: "folder.fill").font(.caption.bold()).foregroundStyle(.indigo)
                            }
                            Text(verbatim: item.project).font(.headline).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                            let name = status.snapshot.accounts.first { $0.id == item.provider }?.name ?? item.provider
                            Text("\(name) · \(relayDate(item.updated))").font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer(minLength: 0)
                        WBBadge(item.label, tint: item.state == "interrupted" ? .orange : item.state == "running" ? .teal : .secondary)
                    }
                    if !item.summary.isEmpty { Text(verbatim: item.summary).textSelection(.enabled) }
                    if item.state == "interrupted" {
                        WBNotice("이어서 하기 전에 완료 여부가 불분명한 작업을 확인하세요.", symbol: "exclamationmark.triangle", tint: .orange)
                    }
                    if item.state != "interrupted" && item.state != "completed" {
                        Text("중단되거나 완료된 작업만 이어서 할 수 있습니다.").font(.caption).foregroundStyle(.secondary)
                    }
                    HStack {
                        Button("터미널에서 이어서 하기…", systemImage: "terminal") {
                            if let terminalName {
                                Task { await request("resume-plan", id:item.id, terminal:terminalName) }
                            }
                        }
                            .disabled(!status.settings.enabled || status.settings.providerIssue(status.snapshot.accounts) != nil ||
                                      terminalName.flatMap(LaunchTerminal.init(rawValue:)) == nil ||
                                      (item.state != "interrupted" && item.state != "completed"))
                            .accessibilityLabel("\(item.project) 터미널에서 이어서 하기")
                        Button("삭제…", role: .destructive) { confirmation = .clear(item) }
                            .accessibilityLabel("\(item.project) 체크포인트 삭제")
                    }.buttonStyle(.bordered)
                }.padding(.vertical, 4)
            }
        } header: {
            WBSectionTitle("작업 이어서 하기", symbol: "clock.arrow.circlepath")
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

struct RelayAccountSection: View {
    let account: RelayStatus.Account
    let settings: RelaySettings
    let metric: RelayStatus.Metric?

    var body: some View {
        DisclosureGroup {
            LabeledContent("협업 대상", value: settings.permits(account) ? "허용" : "제외")
            LabeledContent("월 비용 직접 입력값", value: settings.fees[account.id].map { "\($0.formatted())원" } ?? "미입력")
            ForEach(account.windows.indices, id: \.self) { index in
                window(account.windows[index])
            }
            RelayModelAccess(account: account, settings: settings)
            if let metric { RelayMetricView(metric: metric) }
        } label: {
            HStack(alignment: .top, spacing: 12) {
                let manual = account.manual == true && !account.collaborationModels.isEmpty
                let ready = account.ready && !account.collaborationModels.isEmpty
                WBIcon(ready ? "checkmark.circle.fill" : manual ? "person.crop.circle.badge.checkmark" : "exclamationmark.triangle",
                       tint: ready ? .teal : manual ? .blue : .orange, size: 28)
                    .accessibilityLabel(ready ? "연결 가능" : manual ? "직접 지정 가능" : "협업 조건 확인 필요")
                VStack(alignment: .leading, spacing: 4) {
                    Text(account.plan.isEmpty ? account.name : account.name + " · " + account.plan).font(.headline)
                    if !account.reason.isEmpty {
                        Text(account.reason).font(.callout).foregroundStyle(.secondary)
                    }
                    if account.id == "antigravity", !account.windows.isEmpty {
                        Text("모델별 한도 확인 \(account.windows.count)개 · 최대 잔여율 기준")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    if let reset = account.reset {
                        Text("\(relayDate(reset)) 초기화").font(.caption).foregroundStyle(.secondary)
                    }
                    RelayUsageLines(account: account)
                    if account.allModelsRestricted {
                        Text("프로젝트 협업 권한이 있는 모델 없음").font(.caption).foregroundStyle(.orange)
                    }
                    if manual {
                        Text("자동 배정 제외 · 모델 직접 지정에서만 선택 가능").font(.caption).foregroundStyle(.secondary)
                    }
                    if let warning = account.quotaWarning(reserve: settings.reserve) {
                        Text(warning).font(.caption).foregroundStyle(.orange)
                    }
                }.fixedSize(horizontal: false, vertical: true)
                Spacer(minLength: 0)
                if let left = account.remaining {
                    let low = left <= Double(settings.reserve)
                    VStack(alignment: .trailing, spacing: 4) {
                        Text("\(relayNumber(left))% 남음").monospacedDigit().fixedSize()
                        ProgressView(value: left, total: 100).frame(minWidth: 72, maxWidth: 120)
                            .tint(low ? .orange : .teal).accessibilityHidden(true)
                    }
                } else if account.ready {
                    Text(account.id == "local" ? "장비 자원 사용" : "잔여량 미확인")
                        .font(.callout).foregroundStyle(.secondary).fixedSize()
                }
            }.padding(.vertical, 4)
        }
        if let rejected = account.rejected, !rejected.isEmpty {
            WBNotice("모델 거절·사용 한도·연결 지연으로 일시 제외 · " + rejected.joined(separator:", "), symbol:"clock", tint:.orange)
                .textSelection(.enabled)
        }
    }

    private func window(_ limit: RelayStatus.Account.Window) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(limit.label).font(.headline)
            if let model = limit.model {
                Text(verbatim: model).font(.callout.monospaced()).textSelection(.enabled)
                if let remaining = limit.remaining, remaining <= Double(settings.reserve) {
                    Text("예비량 이하 · 배정 제외").font(.caption).foregroundStyle(.orange)
                }
            }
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

    private func tokens(_ count: Double?) -> String {
        guard let count, count > 0 else { return "미제공" }
        return count.formatted()
    }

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
                    Text(verbatim: row.model).font(.callout.monospaced()).textSelection(.enabled)
                    Text("완료 \(row.completed) / \(row.runs)회 · \(relayNumber(row.seconds))초")
                    if let mean = row.tokensPerCompletion {
                        Text("완료당 \(relayNumber(mean))토큰 · 캐시 읽기 포함")
                    }
                }.monospacedDigit()
            }
            if let share = metric.cacheShare {
                LabeledContent("입력 중 캐시 읽기", value: share.formatted(.percent.precision(.fractionLength(1))))
            }
            LabeledContent("입력 토큰", value: tokens(metric.input))
            LabeledContent("출력 토큰", value: tokens(metric.output))
            LabeledContent("캐시 읽기 토큰", value: tokens(metric.cacheRead))
            LabeledContent("작업 시간", value: "\(relayNumber(metric.seconds))초")
            LabeledContent("인계 / 재시도", value: "\(metric.transfers) / \(metric.retries)")
            LabeledContent("중단 / 복구", value: "\(metric.interruptions) / \(metric.recovered)")
            if metric.interruptions > 0 {
                LabeledContent("복구율", value: (Double(metric.recovered) / Double(metric.interruptions)).formatted(.percent))
            }
            LabeledContent("복구까지 누적 시간", value: "\(relayNumber(metric.downtime))초")
            LabeledContent("검토", value: "\(metric.reviewed)회")
            LabeledContent("API 환산 추정액", value: relayCost(metric.estimated))
            Text("환산액은 실제 청구액이나 절감액이 아닙니다.").font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct RelayPolicyForm: View {
    let saved: RelaySettings
    let accounts: [RelayStatus.Account]
    let activity: String?
    let save: (RelaySettings) -> Void
    @ViewState private var draft: RelaySettings
    @ViewState private var otherPolicy: RelaySettings?
    @ViewState private var feeInputs = [String: String]()
    @ViewState private var confirm = false

    init(saved: RelaySettings, accounts: [RelayStatus.Account], activity: String? = nil, save: @escaping (RelaySettings) -> Void) {
        self.activity = activity
        self.saved = saved
        self.accounts = accounts
        self.save = save
        _draft = ViewState(initialValue: saved)
    }

    private var providerIssue: String? { draft.providerIssue(accounts) }
    private var invalidFees: Bool { feeInputs.values.contains { relayFee($0) == nil } }

    private var modeSummary: String {
        switch draft.mode {
        case "economy": "원격 LLM과 경량 모델을 먼저 사용합니다."
        case "performance": "구독 모델 중 성능이 높은 모델을 우선합니다."
        case "subscription": "구독 모델을 우선하며, 초기화 우선 사용을 켜면 다음 초기화 시각을 반영합니다."
        case "local": "원격 LLM만 사용합니다. 연결할 수 없어도 구독 모델로 전환하지 않습니다."
        case "custom": "역할별로 우선 제공자를 지정합니다. 배정할 수 없으면 다른 후보를 찾습니다."
        case "manual": "역할마다 지정한 OMP 모델만 사용합니다. 자동 인계·자동 검토·다음 요청 자동 완성은 꺼집니다."
        default: "남은 한도와 역할, 모델 성능을 함께 고려합니다."
        }
    }

    var body: some View {
        Section {
            Toggle("MARU에서 OMP 협업 실행", isOn: $draft.enabled)
            VStack(alignment: .leading, spacing: 8) {
                Text("운영 방식").font(.headline)
                // A menu picker can commit after the next Save action on macOS.
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 144))], spacing: 6) {
                    ForEach(relayModes, id: \.0) { mode in
                        let selected = draft.mode == mode.0
                        Button { changeMode(mode.0) } label: {
                            Label(mode.1, systemImage: selected ? "checkmark.circle.fill" : "circle")
                                .frame(maxWidth: .infinity, alignment: .leading)
                        }
                        .buttonStyle(.bordered)
                        .tint(selected ? Color.accentColor : Color.secondary)
                        .accessibilityLabel(mode.1)
                        .accessibilityAddTraits(selected ? .isSelected : [])
                    }
                }
            }
            WBNotice(modeSummary, symbol: "arrow.triangle.branch")
            if let providerIssue {
                WBNotice(providerIssue, symbol: "exclamationmark.triangle", tint: .orange)
            }
        } header: {
            WBSectionTitle("협업 설정 편집", symbol: "slider.horizontal.3")
        } footer: {
            Text("MARU에서 관리하는 OMP에만 적용합니다. 다른 터미널의 기본 설정은 바꾸지 않습니다.")
        }
        providerSection
        if draft.mode == "manual" { manualSection }
        if draft.mode == "custom" { roleSection }
        Section {
            Stepper("동시 작업 최대 \(draft.concurrency)개", value: $draft.concurrency, in: 1...4)
            Text("관리형 OMP에서 /maru-team 과제 A | 과제 B 로 독립된 조사를 요청하세요. 각 과제에 대상과 검증 기준을 적으세요. 실제 위임이 없으면 완료 검토가 열리지 않습니다.")
                .font(.caption).foregroundStyle(.secondary)
            Toggle("작업 체크포인트를 이 Mac에 저장", isOn: $draft.checkpoint)
            if draft.mode != "manual" {
                Toggle("한도 부족 시 자동 인계", isOn: $draft.automatic)
                Toggle("초기화가 가까운 한도 우선 사용", isOn: $draft.resetPriority)
                Toggle("중요 변경 검토", isOn: $draft.review)
            }
            Toggle("일반 인계 알림 줄이기", isOn: $draft.quiet)
        } header: {
            WBSectionTitle("작업 기록과 자동 전환", symbol: "arrow.triangle.swap")
        }
        feeSection
        saveSection
    }

    private var providerSection: some View {
        Section {
            Stepper("예비량 \(draft.reserve)%", value: $draft.reserve, in: 5...50)
            if draft.mode != "manual" && draft.mode != "local" {
                Toggle("원격 LLM 보조 허용", isOn: $draft.localHelp)
                WBNotice("잔여량이 \(draft.reserve)% 이하이거나 확인되지 않은 구독은 자동 배정에서 제외합니다.", symbol: "gauge.with.dots.needle.50percent")
            }
            ForEach(accounts) { account in
                VStack(alignment: .leading, spacing: 4) {
                    Toggle(account.name, isOn: allowed(account.id)).toggleStyle(.checkbox)
                        .accessibilityLabel("\(account.name) 협업 허용")
                        .disabled(!draft.providers.contains(account.id) &&
                                  (account.allModelsRestricted ||
                                   (draft.mode != "manual" && account.catalogOnly == true)))
                    RelayUsageLines(account: account)
                    RelayModelAccess(account: account, settings: draft)
                    if let remaining = account.remaining {
                        Text("\(account.id == "antigravity" ? "최대 " : "")잔여율 \(relayNumber(remaining))% · 예비량 \(draft.reserve)%")
                            .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                    }
                    if draft.mode == "local" && account.id != "local" {
                        Text("원격 LLM 전용에서는 배정 제외").font(.caption).foregroundStyle(.secondary)
                    } else if account.id == "local" && draft.mode != "local" && !draft.localHelp {
                        Text(draft.mode == "manual" ? "다시 허용하면 직접 지정할 수 있습니다." : "보조 허용이 꺼져 있어 배정 제외")
                            .font(.caption).foregroundStyle(.secondary)
                    } else if account.allModelsRestricted {
                        Text("프로젝트 협업 권한이 있는 모델 없음 · 모델 접근 확인").font(.caption).foregroundStyle(.orange)
                    } else if draft.mode != "manual" && (account.catalogOnly == true || account.manual == true) {
                        Text("모델 직접 지정 전용 · 자동 배정 제외").font(.caption).foregroundStyle(.secondary)
                    }
                    if !account.ready && !account.reason.isEmpty {
                        Text(account.reason).font(.caption).foregroundStyle(.secondary)
                    }
                    if let warning = account.quotaWarning(reserve: draft.reserve) {
                        Text(warning).font(.caption).foregroundStyle(.orange)
                    }
                    if let rejected = account.rejected, !rejected.isEmpty {
                        Text("일시 제외 · " + rejected.joined(separator: ", ")).font(.caption).foregroundStyle(.orange).textSelection(.enabled)
                    }
                }.fixedSize(horizontal: false, vertical: true)
            }
        } header: {
            HStack {
                WBSectionTitle("허용할 제공자와 예비량", symbol: "checkmark.circle")
                Spacer()
                ModelAccessButton()
            }
        } footer: {
            Text("허용을 해제하면 해당 제공자의 역할 지정도 해제됩니다. 실제 배정은 연결과 한도에 따라 달라집니다.")
            Text(relayAccessNotice)
            Text("이 Mac의 OMP 전체와 MARU 완료 답변 통계는 중복될 수 있습니다. 입력은 캐시 포함이며 토큰과 추정액은 보고된 값만 표시합니다. 한도나 청구액이 아닙니다.")
        }
    }

    private var feeSection: some View {
        Section {
            DisclosureGroup {
                ForEach(accounts) { account in
                    LabeledContent(account.name) {
                        RelayFeeField(name: account.name, text: Binding(
                            get: { feeInputs[account.id] ?? String(draft.fees[account.id, default: 0]) },
                            set: { text in
                                feeInputs[account.id] = text
                                if let amount = relayFee(text) { draft.fees[account.id] = amount }
                            }
                        )).frame(minWidth: 88, idealWidth: 120, maxWidth: 160)
                    }
                }
            } label: {
                LabeledContent("월 비용 입력", value: invalidFees ? "입력 오류 확인" : draft.monthly).monospacedDigit()
            }
        } header: {
            WBSectionTitle("비용 비교", symbol: "creditcard")
        } footer: {
            Text("월 비용은 비교용 입력값입니다. 제공자의 결제 설정이나 사용 한도를 바꾸지 않습니다.")
        }
    }

    private func changeMode(_ mode: String) {
        guard mode != draft.mode else { return }
        let crossingManual = (mode == "manual") != (draft.mode == "manual")
        let previous = draft
        if crossingManual, let otherPolicy {
            // Restore each mode's own permissions. Never promote manual consent to automatic access.
            draft.providers = otherPolicy.providers
            draft.roles = otherPolicy.roles
            draft.localHelp = otherPolicy.localHelp
            draft.automatic = otherPolicy.automatic
            draft.review = otherPolicy.review
        } else if mode == "manual" {
            draft.automatic = false
            draft.review = false
            draft.roles = draft.roles.mapValues { _ in "off" }
            draft.providers = accounts.filter(draft.permits).map(\.id)
            draft.localHelp = true
        } else if draft.mode == "manual" {
            draft.providers = ["local"]
            draft.roles = draft.roles.mapValues { _ in "auto" }
            draft.localHelp = true
        }
        if crossingManual { otherPolicy = previous }
        draft.mode = mode
    }

    private var manualSection: some View {
        Section("역할별 OMP 모델") {
            let eligible = accounts.filter { account in
                account.models.contains { draft.availableForAssignment(account, model: $0) }
            }
            Text("위에서 허용한 제공자의 모델만 선택할 수 있습니다. 작업 총괄은 필수이며 배정하지 않은 역할은 위임할 수 없습니다.")
                .foregroundStyle(.secondary)
            ForEach(relayRoles, id: \.0) { role in
                let selected = draft.roles[role.0, default: "off"]
                Picker(role.1, selection: Binding(get: { draft.roles[role.0, default: "off"] },
                                                 set: { draft.roles[role.0] = $0 })) {
                    Text("배정 안 함").tag("off")
                    if selected != "off" && !eligible.contains(where: { draft.availableForAssignment($0, model: selected) }) {
                        Text("사용 불가 · \(selected)").tag(selected).disabled(true)
                    }
                    ForEach(eligible) { account in
                        Section(account.name) {
                            ForEach(account.models.filter { draft.availableForAssignment(account, model: $0) }, id: \.self) { model in
                                Text(verbatim: model).tag(model)
                            }
                        }
                    }
                }.pickerStyle(.menu)
            }
            WBNotice("잔여량을 확인할 수 없는 모델은 예비량을 보장하지 못합니다. Meta Model API와 NVIDIA NIM은 위임을 포함해 요청마다 과금될 수 있습니다.",
                     symbol: "exclamationmark.triangle", tint: .orange)
        }
    }

    private var roleSection:some View {
        Section("역할별 우선 제공자") {
            Text("연결이 끊기거나 예비량 이하이면 다른 후보를 찾습니다.").foregroundStyle(.secondary)
            let eligible = accounts.filter(draft.permits)
            ForEach(relayRoles, id: \.0) { role in
                let selected = draft.roles[role.0, default: "auto"]
                Picker(role.1, selection: Binding(
                    get: { draft.roles[role.0, default: "auto"] },
                    set: { draft.roles[role.0] = $0 }
                )) {
                    Text("자동").tag("auto")
                    if selected != "auto" && !eligible.contains(where: { $0.id == selected }) {
                        let name = accounts.first { $0.id == selected }?.name ?? selected
                        Text("현재 제외 · \(name)").tag(selected).disabled(true)
                    }
                    ForEach(eligible) { account in
                        Text(account.name).tag(account.id)
                    }
                }
            }
        }
    }

    private var saveSection:some View {
        Section {
            if let providerIssue { WBNotice(providerIssue, symbol: "exclamationmark.triangle", tint: .orange) }
            let cloud = accounts.contains { $0.id != "local" && draft.permits($0) }
            if cloud && draft.mode != "manual" {
                WBNotice("구독 한도 안에서만 사용하세요. MARU는 제공자의 초과 결제 설정을 확인하거나 변경할 수 없습니다.", symbol: "creditcard", tint: .orange)
            }
            HStack {
                if let activity {
                    WBInlineProgress(activity)
                } else if invalidFees {
                    WBNotice("월 비용을 확인하세요.", tint: .orange)
                } else if draft != saved {
                    let mode = relayModes.first { $0.0 == draft.mode }?.1 ?? draft.mode
                    WBNotice("저장 전 · \(mode)", symbol: "pencil", tint: .orange)
                } else {
                    WBNotice("저장된 설정", symbol: "checkmark.circle", tint: .teal)
                }
                Spacer()
                Button(cloud ? "설정 저장…" : "설정 저장") {
                    if cloud { confirm = true }
                    else { save(draft) }
                }
                .buttonStyle(.borderedProminent).keyboardShortcut("s", modifiers: .command)
                .disabled(draft == saved || invalidFees || providerIssue != nil)
            }
            .confirmationDialog(draft.mode == "manual" ? "직접 지정한 모델과 비용을 확인했나요?" : "추가 결제를 껐나요?", isPresented: $confirm, titleVisibility: .visible) {
                Button(draft.mode == "manual" ? "비용을 확인하고 저장" : "확인했습니다. 구독 범위로 저장") { save(draft) }
                Button("취소", role: .cancel) {}
            } message: {
                if draft.mode == "manual" {
                    Text("구독의 초과 과금을 끄고 잔여량을 직접 확인하세요. Meta Model API와 NVIDIA NIM은 별도로 과금될 수 있습니다. 저장만으로 모델을 호출하지 않으며 실행할 때 다시 승인합니다.")
                } else {
                    Text("선택한 모든 클라우드 제공자의 결제 페이지에서 추가 사용량 및 초과 과금을 끄고, 유료 API가 아닌 구독 계정인지 확인하세요. 확인할 수 없다면 취소하세요.")
                }
            }
        }
    }

    private func allowed(_ id: String) -> Binding<Bool> {
        Binding(get: { draft.providers.contains(id) }, set: { enabled in
            if enabled {
                draft.providers.append(id)
                if draft.mode == "manual" && id == "local" { draft.localHelp = true }
            } else {
                draft.providers.removeAll { $0 == id }
                let account = accounts.first { $0.id == id }
                for (role, _) in relayRoles {
                    if draft.mode == "manual", let model = draft.roles[role],
                       account?.models.contains(model) == true || account?.rejected?.contains(model) == true {
                        draft.roles[role] = "off"
                    } else if draft.roles[role] == id { draft.roles[role] = "auto" }
                }
            }
        })
    }
}

private func relayFee(_ text: String) -> Int? {
    text.allSatisfy(\.isNumber) ? Int(text) : nil
}

private struct RelayFeeField: View {
    let name: String
    @Binding var text: String

    var body: some View {
        VStack(alignment: .trailing, spacing: 4) {
            HStack {
                TextField("월 비용", text: $text).labelsHidden().multilineTextAlignment(.trailing)
                    .textFieldStyle(.roundedBorder)
                    .accessibilityLabel("\(name) 월 비용, 원")
                Text("원").foregroundStyle(.secondary)
            }
            if relayFee(text) == nil { Text("0 이상의 정수를 입력하세요.").foregroundStyle(.orange) }
        }
    }
}

private struct RelayPreview: View {
    let status: RelayStatus

    var body: some View {
        Section {
            WBNotice(status.settings.enabled ? "저장 전 변경은 반영되지 않습니다. 실행 시 한도와 모델에 따라 순서가 달라질 수 있습니다." : "협업이 꺼져 있습니다. 아래는 저장된 설정의 예상 순서입니다.")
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
                        HStack(spacing: 12) {
                            Text(role.1).font(.headline).frame(width: 64, alignment: .leading)
                            VStack(alignment: .leading, spacing: 4) {
                                Text(verbatim: first.model).font(.callout.monospaced()).fixedSize(horizontal: false, vertical: true)
                                Text(status.settings.mode == "manual" ? first.reason : (choices.count > 1 ? "대체 후보 \(choices.count - 1)개" : "대체 후보 없음"))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                        }
                    }
                } else if status.settings.mode == "manual" && status.settings.roles[role.0] == "off" && role.0 != "lead" {
                    LabeledContent(role.1, value: "배정 안 함")
                } else {
                    LabeledContent(role.1) {
                        WBNotice("사용 가능한 후보 없음", symbol: "exclamationmark.circle", tint: .orange)
                    }
                }
            }
        } header: {
            WBSectionTitle("저장된 설정의 역할별 후보", symbol: "list.number")
        }
    }
}
