import SwiftUI
import AppKit
import UniformTypeIdentifiers

// R38 O01/O02 · 사건함의 원인 대조와 승인된 복구.
// OperationResult/OperationsEvent는 쓰지 않는다. operations-feed CLI의 새 동작만 독립적으로 부른다.
// 복구 대상은 "전달 보류 해제(기존 retry 동작)" 하나이며, 서비스·보호·방화벽·외부는 진단과 내보내기만 한다.

// MARK: - 응답 형식

struct IncidentRecoveryOffer: Decodable, Equatable {
    let kind: String
    let route: String?
    let available: Bool
    let reasons: [String]
}

struct IncidentCause: Decodable, Identifiable, Equatable {
    let id: String
    let category: String
    let label: String
    let observedAt: Int
    let observedText: String
    let evidence: [String]
    let basis: String
    let related: [String]
    let recovery: IncidentRecoveryOffer?
    let diagnosisOnly: Bool
    let reason: String
}

struct RecoveryCheck: Decodable, Equatable, Identifiable {
    let name: String
    let ok: Bool
    let text: String
    var id: String { name }
}

struct RecoveryReceipt: Decodable, Equatable, Identifiable {
    let ticket: String
    let kind: String
    let state: String
    let stateText: String
    let scopeHash: String
    let createdText: String
    let updatedText: String
    let expiresText: String
    let count: Int
    let route: String
    let message: String
    let checks: [RecoveryCheck]
    var id: String { ticket }
}

struct IncidentCollectorStatus: Decodable, Equatable {
    let lastCheck: Int
    let lastCheckText: String
    let worker: String
    let stale: Bool
}

struct IncidentReport: Decodable, Equatable {
    let observedAt: Int
    let observedText: String
    let collector: IncidentCollectorStatus
    let causes: [IncidentCause]
    let receipts: [RecoveryReceipt]
    let notes: [String]
}

struct RecoveryDiffRow: Decodable, Equatable, Identifiable {
    let event: String
    let title: String
    let route: String
    let routeText: String
    let before: String
    let after: String
    var id: String { event + "/" + route }
}

struct RecoveryBlocker: Decodable, Equatable {
    let code: String
    let message: String
}

struct RecoveryRehearsal: Decodable, Equatable {
    let target: String
    let change: String
    let before: String
    let after: String
    let recovery: String
}

struct RecoveryPlan: Decodable, Equatable {
    let status: String
    let message: String
    let kind: String
    let route: String
    let role: String
    let ticket: String
    let revision: String
    let scopeHash: String
    let expiresAt: Int
    let expiresText: String
    let observedText: String
    let count: Int
    let diff: [RecoveryDiffRow]
    let omitted: Int
    let blockers: [RecoveryBlocker]
    let rehearsal: RecoveryRehearsal
}

struct RecoveryOutcome: Decodable, Equatable {
    let status: String
    let message: String
    let receipt: RecoveryReceipt?
    let plan: RecoveryPlan?
    let blockers: [RecoveryBlocker]?
    let checks: [RecoveryCheck]?
}

struct IncidentExport: Decodable, Equatable {
    let status: String
    let message: String
    let filename: String
    let text: String
}

// MARK: - 표시 규칙(색에만 의존하지 않는다)

enum IncidentCategory {
    static func title(_ category: String) -> String {
        switch category {
        case "quiet": return "조용함"
        case "collector": return "수집기 중단"
        case "delivery": return "알림 전달 실패"
        case "service": return "서비스 이상"
        case "protection": return "보호 설정"
        case "external": return "외부 서비스"
        default: return "기타"
        }
    }

    static func symbol(_ category: String) -> String {
        switch category {
        case "quiet": return "moon.zzz"
        case "collector": return "stop.circle"
        case "delivery": return "bell.slash"
        case "service": return "gearshape.2"
        case "protection": return "lock.shield"
        case "external": return "network"
        default: return "questionmark.circle"
        }
    }
}

enum RecoveryStateStyle {
    static func symbol(_ state: String) -> String {
        switch state {
        case "resolved": return "checkmark.seal"
        case "applied", "started": return "hourglass"
        case "failed": return "xmark.octagon"
        case "rolled_back", "not_applied": return "arrow.uturn.backward.circle"
        case "cancelled", "closed": return "slash.circle"
        default: return "info.circle"
        }
    }
}

// MARK: - 전송

enum IncidentRecoveryError: LocalizedError {
    case badInput
    case badResponse

    var errorDescription: String? {
        switch self {
        case .badInput: return "요청을 만들지 못했습니다."
        case .badResponse: return "응답 형식을 확인하지 못했습니다."
        }
    }
}

enum IncidentRecoveryCodec {
    static func body(_ input: [String: Any]) throws -> String {
        guard JSONSerialization.isValidJSONObject(input),
              let data = try? JSONSerialization.data(withJSONObject: input, options: [.sortedKeys]),
              let text = String(data: data, encoding: .utf8) else { throw IncidentRecoveryError.badInput }
        return text
    }

    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        do { return try JSONDecoder().decode(type, from: data) }
        catch { throw IncidentRecoveryError.badResponse }
    }
}

@MainActor
protocol IncidentRecoveryTransport {
    func call(_ action: String, _ input: [String: Any]) async throws -> Data
}

/// 기존 operations-feed CLI 하나만 부른다. 이 구조체가 queryData와 만나는 유일한 곳이다.
struct OperationsFeedTransport: IncidentRecoveryTransport {
    func call(_ action: String, _ input: [String: Any]) async throws -> Data {
        let text = try IncidentRecoveryCodec.body(input)
        return try await Task.detached(priority: .userInitiated) {
            try queryData("operations-feed", [action], input: text)
        }.value
    }
}

// MARK: - 상태 모델

@MainActor
final class IncidentRecoveryModel: ObservableObject {
    enum Phase: Equatable {
        case idle
        case loading
        case reviewing(RecoveryPlan)
        case blocked(RecoveryPlan)
        case applying(RecoveryPlan)
        /// 적용 응답을 받지 못했다. 같은 요청을 다시 보내지 않고 조회만 한다.
        case unconfirmed(RecoveryPlan)
        case finished(RecoveryOutcome)
    }

    @Published private(set) var phase: Phase = .idle
    @Published private(set) var report: IncidentReport?
    @Published private(set) var reportError = ""
    @Published private(set) var loadingReport = false
    @Published private(set) var notice = ""
    @Published private(set) var unresolved: RecoveryPlan?

    private let transport: IncidentRecoveryTransport
    private var reportGeneration = 0
    private var busy = false

    convenience init() { self.init(transport: OperationsFeedTransport()) }

    init(transport: IncidentRecoveryTransport) {
        self.transport = transport
    }

    func announce(_ text: String) { notice = text }

    /// 오류는 빈 목록이나 이전 결과로 바꾸지 않는다. 늦게 도착한 이전 응답은 버린다.
    func refreshReport() async {
        reportGeneration += 1
        let mine = reportGeneration
        loadingReport = true
        defer { if mine == reportGeneration { loadingReport = false } }
        do {
            let data = try await transport.call("incident-report", [:])
            let decoded = try IncidentRecoveryCodec.decode(IncidentReport.self, from: data)
            guard mine == reportGeneration else { return }
            report = decoded
            reportError = ""
        } catch {
            guard mine == reportGeneration else { return }
            report = nil
            reportError = "원인 대조를 읽지 못했습니다 · " + error.localizedDescription
        }
    }

    func review(_ offer: IncidentRecoveryOffer) async {
        guard unresolved == nil else {
            notice = "결과를 확인하지 못한 요청이 있습니다. 먼저 조회하세요."
            return
        }
        guard !busy, offer.available else { return }
        switch phase {
        case .idle, .finished, .blocked: break
        default: return
        }
        busy = true
        defer { busy = false }
        phase = .loading
        notice = ""
        do {
            let data = try await transport.call("recovery-plan", ["kind": offer.kind, "route": offer.route ?? "", "role": "local"])
            let plan = try IncidentRecoveryCodec.decode(RecoveryPlan.self, from: data)
            phase = plan.status == "ready" ? .reviewing(plan) : .blocked(plan)
        } catch {
            phase = .idle
            notice = "검토 정보를 읽지 못했습니다 · " + error.localizedDescription
        }
    }

    /// 별도 승인(confirmed)이 없으면 아무것도 보내지 않는다. 한 번 보낸 요청은 응답이 없어도 다시 보내지 않는다.
    func approve(confirmed: Bool) async {
        guard confirmed, !busy, case .reviewing(let plan) = phase else { return }
        busy = true
        defer { busy = false }
        phase = .applying(plan)
        notice = ""
        let input: [String: Any] = [
            "kind": plan.kind, "route": plan.route, "role": plan.role, "ticket": plan.ticket,
            "revision": plan.revision, "scopeHash": plan.scopeHash, "expiresAt": plan.expiresAt,
            "approval": ["confirmed": true, "scope": plan.scopeHash] as [String: Any],
        ]
        let outcome: RecoveryOutcome
        do {
            let data = try await transport.call("recovery-apply", input)
            outcome = try IncidentRecoveryCodec.decode(RecoveryOutcome.self, from: data)
        } catch {
            enterUnconfirmed(plan, "적용 결과를 받지 못했습니다. 같은 요청을 다시 실행하지 않습니다. 영수증을 조회하세요.")
            return
        }
        switch outcome.status {
        case "unknown":
            enterUnconfirmed(plan, outcome.message)
        case "stale", "expired":
            notice = outcome.message
            if let fresh = outcome.plan { phase = fresh.status == "ready" ? .reviewing(fresh) : .blocked(fresh) }
            else { phase = .idle }
        case "blocked":
            notice = outcome.message
            if let fresh = outcome.plan { phase = .blocked(fresh) } else { phase = .idle }
        case "needs-approval":
            notice = outcome.message
            phase = .reviewing(plan)
        case "invalid":
            notice = outcome.message
            phase = .idle
        default:
            unresolved = nil
            phase = .finished(outcome)
            await refreshReport()
        }
    }

    /// 결과 불명 요청 조회. fence로 늦게 도착하는 같은 요청까지 막는다.
    func lookup() async {
        guard !busy, case .unconfirmed(let plan) = phase else { return }
        busy = true
        defer { busy = false }
        let input: [String: Any] = [
            "ticket": plan.ticket, "revision": plan.revision, "scopeHash": plan.scopeHash,
            "expiresAt": plan.expiresAt, "fence": true,
        ]
        do {
            let data = try await transport.call("recovery-lookup", input)
            let outcome = try IncidentRecoveryCodec.decode(RecoveryOutcome.self, from: data)
            if outcome.status == "unknown" || outcome.status == "none" {
                notice = outcome.message
                return
            }
            unresolved = nil
            notice = ""
            phase = .finished(outcome)
            await refreshReport()
        } catch {
            notice = "조회하지 못했습니다. 재실행은 하지 않았습니다 · " + error.localizedDescription
        }
    }

    func resumeLookup() async {
        guard !busy, phase == .idle, let plan = unresolved else { return }
        phase = .unconfirmed(plan)
        await lookup()
    }

    /// 기존 영수증을 다시 조회한다. 해결 표시는 서버가 전달 접수를 확인했을 때만 나온다.
    func recheck(_ ticket: String) async {
        guard !busy else { return }
        switch phase {
        case .idle, .finished, .blocked: break
        default: return
        }
        busy = true
        defer { busy = false }
        do {
            let data = try await transport.call("recovery-lookup", ["ticket": ticket])
            let outcome = try IncidentRecoveryCodec.decode(RecoveryOutcome.self, from: data)
            phase = .finished(outcome)
            notice = ""
            await refreshReport()
        } catch {
            notice = "영수증을 조회하지 못했습니다 · " + error.localizedDescription
        }
    }

    func rollback(confirmed: Bool) async {
        guard confirmed, !busy, case .finished(let current) = phase,
              let receipt = current.receipt, receipt.state == "applied" else { return }
        busy = true
        defer { busy = false }
        do {
            let input: [String: Any] = ["ticket": receipt.ticket,
                                        "approval": ["confirmed": true, "scope": receipt.scopeHash] as [String: Any]]
            let data = try await transport.call("recovery-rollback", input)
            phase = .finished(try IncidentRecoveryCodec.decode(RecoveryOutcome.self, from: data))
            notice = ""
            await refreshReport()
        } catch {
            notice = "원복 결과를 확인하지 못했습니다. 다시 실행하지 말고 영수증을 조회하세요."
        }
    }

    func exportReport() async -> IncidentExport? {
        do {
            let data = try await transport.call("recovery-export", [:])
            return try IncidentRecoveryCodec.decode(IncidentExport.self, from: data)
        } catch {
            notice = "내보내기를 준비하지 못했습니다 · " + error.localizedDescription
            return nil
        }
    }

    /// 닫기. 진행 중에는 닫지 않고, 결과 불명 요청은 잊지 않고 남긴다.
    func dismiss() {
        switch phase {
        case .applying, .loading: return
        default: phase = .idle
        }
        notice = ""
    }

    private func enterUnconfirmed(_ plan: RecoveryPlan, _ message: String) {
        unresolved = plan
        phase = .unconfirmed(plan)
        notice = message
    }
}

// MARK: - 사건함 패널

@MainActor
struct IncidentRecoveryPanel: View {
    @StateObject private var model: IncidentRecoveryModel
    let onChange: () -> Void

    init(onChange: @escaping () -> Void = {}) {
        _model = StateObject(wrappedValue: IncidentRecoveryModel())
        self.onChange = onChange
    }

    private var sheetPresented: Binding<Bool> {
        Binding(get: { model.phase != .idle }, set: { if !$0 { model.dismiss() } })
    }

    var body: some View {
        Group {
            Section("원인 대조 · 관측 시각") {
                HStack {
                    Button("다시 조회", systemImage: "arrow.clockwise") { Task { await model.refreshReport() } }
                        .disabled(model.loadingReport)
                    Button("내보내기…", systemImage: "square.and.arrow.up") { Task { await export() } }
                    if model.loadingReport { ProgressView().controlSize(.small) }
                }
                if let report = model.report {
                    Text("조회 \(report.observedText) · 수집기 확인 \(report.collector.lastCheckText)\(report.collector.stale ? " · 지연" : "")")
                        .font(.callout).foregroundStyle(.secondary)
                    if report.causes.isEmpty {
                        Text("구분할 원인 후보가 없습니다. 저장된 관측 기준이며 문제가 없다는 뜻은 아닙니다.").foregroundStyle(.secondary)
                    }
                    ForEach(report.causes) { cause in causeRow(cause) }
                    ForEach(report.notes, id: \.self) { Text($0).font(.caption).foregroundStyle(.secondary) }
                } else if !model.reportError.isEmpty {
                    Label(model.reportError, systemImage: "exclamationmark.triangle").foregroundStyle(.red).textSelection(.enabled)
                } else {
                    Text("아직 조회하지 않았습니다.").foregroundStyle(.secondary)
                }
                if let waiting = model.unresolved, model.phase == .idle {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("결과를 확인하지 못한 복구 요청 · \(waiting.rehearsal.target)", systemImage: "hourglass")
                        Text("다시 실행하지 않고 조회만 합니다.").font(.caption).foregroundStyle(.secondary)
                        Button("결과 조회") { Task { await model.resumeLookup(); onChange() } }
                    }
                }
                if !model.notice.isEmpty && model.phase == .idle {
                    Text(model.notice).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
                }
            }
            if let receipts = model.report?.receipts, !receipts.isEmpty {
                Section("복구 영수증") {
                    ForEach(receipts) { receipt in
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Label(receipt.stateText, systemImage: RecoveryStateStyle.symbol(receipt.state)).fontWeight(.medium)
                                Text("\(receipt.updatedText) · \(receipt.count)건 · \(receipt.message)")
                                    .font(.caption).foregroundStyle(.secondary).lineLimit(3)
                            }
                            .accessibilityElement(children: .combine)
                            Spacer()
                            Button("조회") { Task { await model.recheck(receipt.ticket) } }
                        }
                    }
                }
            }
        }
        .task { await model.refreshReport() }
        .sheet(isPresented: sheetPresented) { IncidentRecoverySheet(model: model, onChange: onChange) }
    }

    private func causeRow(_ cause: IncidentCause) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(cause.label, systemImage: IncidentCategory.symbol(cause.category)).fontWeight(.medium)
            Text("\(IncidentCategory.title(cause.category)) · 관측 시각 \(cause.observedText)")
                .font(.caption).foregroundStyle(.secondary)
            if !cause.related.isEmpty {
                DisclosureGroup("관련 사건·검사 ID") {
                    ForEach(cause.related, id: \.self) { Text(verbatim: $0).textSelection(.enabled) }
                }
            }
            ForEach(cause.evidence, id: \.self) { Text("· " + $0).font(.caption).textSelection(.enabled) }
            DisclosureGroup("반증 가능한 확인 방법") { Text(cause.basis).font(.caption).textSelection(.enabled) }
            if cause.diagnosisOnly {
                Label("진단·내보내기만 제공 · \(cause.reason)", systemImage: "eye").font(.caption).foregroundStyle(.secondary)
            } else if let offer = cause.recovery {
                if offer.available {
                    Button("복구 검토…", systemImage: "wrench.and.screwdriver") { Task { await model.review(offer); onChange() } }
                } else {
                    Label("복구 불가 · " + offer.reasons.joined(separator: " "), systemImage: "nosign")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        }
        .accessibilityElement(children: .contain)
    }

    private func export() async {
        guard let file = await model.exportReport() else { return }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = file.filename
        panel.message = "경로와 로그 원문은 포함되지 않습니다."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            try Data(file.text.utf8).write(to: url, options: .atomic)
            model.announce("내보냈습니다.")
        } catch {
            model.announce("내보내지 못했습니다 · " + error.localizedDescription)
        }
    }
}

// MARK: - 검토·승인·결과 시트

@MainActor
struct IncidentRecoverySheet: View {
    @ObservedObject var model: IncidentRecoveryModel
    let onChange: () -> Void
    @ViewState private var confirmed = false
    @ViewState private var rollbackConfirmed = false

    private var reviewTicket: String {
        if case .reviewing(let plan) = model.phase { return plan.ticket }
        return ""
    }

    private var locked: Bool {
        switch model.phase {
        case .applying, .loading: return true
        default: return false
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("복구 검토 · 알림 전달 재시도").font(.headline)
            if !model.notice.isEmpty {
                Label(model.notice, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled)
            }
            ScrollView { content.frame(maxWidth: .infinity, alignment: .leading) }
            Divider()
            footer
        }
        .padding(20)
        .frame(minWidth: 520, idealWidth: 600, minHeight: 420, idealHeight: 520)
        .interactiveDismissDisabled(locked)
        .onChange(of: reviewTicket) { confirmed = false }
    }

    @ViewBuilder private var content: some View {
        switch model.phase {
        case .idle:
            EmptyView()
        case .loading:
            ProgressView("현재 상태를 다시 조회하는 중…")
        case .reviewing(let plan):
            VStack(alignment: .leading, spacing: 10) {
                RehearsalSummary(target: plan.rehearsal.target, change: plan.rehearsal.change, before: plan.rehearsal.before,
                                 after: plan.rehearsal.after, recovery: plan.rehearsal.recovery)
                diff(plan)
                Text("이 승인은 \(plan.expiresText)까지 유효합니다. 실행 직전에 대상을 다시 조회하며 달라진 점이 있으면 적용하지 않습니다.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("위 변경 \(plan.count)건과 되돌리는 방법을 확인했고, 이 범위만 승인합니다.", isOn: $confirmed)
            }
        case .blocked(let plan):
            VStack(alignment: .leading, spacing: 10) {
                Label(plan.message, systemImage: "nosign").fontWeight(.medium)
                ForEach(plan.blockers, id: \.code) { Text("· " + $0.message).textSelection(.enabled) }
                if !plan.blockers.isEmpty {
                    Text("관찰과 내보내기만 할 수 있습니다. 변경은 하지 않았습니다.").font(.caption).foregroundStyle(.secondary)
                }
                diff(plan)
            }
        case .applying:
            ProgressView("적용하고 검증하는 중입니다. 앱을 종료하지 마세요.")
        case .unconfirmed(let plan):
            VStack(alignment: .leading, spacing: 8) {
                Label("결과 미확인", systemImage: "hourglass").fontWeight(.medium)
                Text("\(plan.rehearsal.target) · 적용 응답을 받지 못했습니다. 같은 요청을 다시 보내지 않습니다. 조회하면 이 요청이 나중에 도착해도 실행되지 않도록 차단합니다.")
            }
        case .finished(let outcome):
            finished(outcome)
        }
    }

    private func diff(_ plan: RecoveryPlan) -> some View {
        DisclosureGroup("변경 대상 \(plan.count)건") {
            ForEach(plan.diff) { row in
                VStack(alignment: .leading, spacing: 2) {
                    Text(verbatim: row.title).fontWeight(.medium)
                    Text("\(row.routeText) · \(row.before) → \(row.after)").font(.caption).foregroundStyle(.secondary)
                }
                .accessibilityElement(children: .combine)
            }
            if plan.omitted > 0 { Text("외 \(plan.omitted)건").font(.caption) }
        }
    }

    @ViewBuilder private func finished(_ outcome: RecoveryOutcome) -> some View {
        let state = outcome.receipt?.state ?? outcome.status
        VStack(alignment: .leading, spacing: 8) {
            Label(outcome.receipt?.stateText ?? outcome.message, systemImage: RecoveryStateStyle.symbol(state)).fontWeight(.medium)
            Text(outcome.message).textSelection(.enabled)
            if let receipt = outcome.receipt {
                Text("영수증 \(receipt.ticket.prefix(8)) · \(receipt.updatedText) · \(receipt.count)건")
                    .font(.caption).foregroundStyle(.secondary)
            }
            ForEach(outcome.receipt?.checks ?? outcome.checks ?? []) { check in
                Label("\(check.name) · \(check.text)", systemImage: check.ok ? "checkmark.circle" : "xmark.octagon")
            }
            if state == "applied" {
                Text("아직 해결이 아닙니다. 전달 접수와 수집기 확인이 모두 확인되어야 해결로 표시됩니다.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("보관한 이전 값으로 되돌리는 것을 승인합니다.", isOn: $rollbackConfirmed)
            }
        }
    }

    @ViewBuilder private var footer: some View {
        HStack {
            switch model.phase {
            case .reviewing:
                Button("취소") { model.dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("승인하고 실행") { Task { await model.approve(confirmed: confirmed); onChange() } }
                    .keyboardShortcut(.return, modifiers: .command)
                    .buttonStyle(.borderedProminent).disabled(!confirmed)
            case .unconfirmed:
                Button("닫기(결과 미확인으로 남김)") { model.dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("영수증 조회") { Task { await model.lookup(); onChange() } }.buttonStyle(.borderedProminent)
            case .finished(let outcome):
                Button("닫기") { rollbackConfirmed = false; model.dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if let receipt = outcome.receipt, receipt.state == "applied" {
                    Button("다시 조회") { Task { await model.recheck(receipt.ticket); onChange() } }
                    Button("원복") { Task { await model.rollback(confirmed: rollbackConfirmed); rollbackConfirmed = false; onChange() } }
                        .disabled(!rollbackConfirmed)
                }
            case .blocked, .idle:
                Button("닫기") { model.dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
            case .applying, .loading:
                Spacer()
            }
        }
    }
}
