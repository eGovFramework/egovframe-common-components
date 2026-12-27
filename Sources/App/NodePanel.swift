import SwiftUI

enum NodeClient {
    static func request<T: Decodable>(_ action: String, _ fields: [String:Any], as: T.Type) async throws -> T {
        let input = String(decoding: try JSONSerialization.data(withJSONObject: fields), as: UTF8.self)
        return try await Task.detached(priority: .utility) {
            let data = try queryData("node", [action], input: input)
            return try JSONDecoder().decode(T.self, from: data)
        }.value
    }
}

private struct NodeSample: Decodable {
    let observed, freeBytes, uptime: Int64
    let pressure, status: String
    let load: Double

    var summary: String {
        let available = ByteCountFormatter.string(fromByteCount: freeBytes, countStyle: .file)
        let memory = ["normal":"정상", "warning":"주의", "critical":"위험"][pressure] ?? "미확인"
        return "여유 \(available) · 메모리 \(memory) · 부하 \(load.formatted(.number.precision(.fractionLength(2)))) · 가동 \(uptime / 60)분"
    }
}

private struct NodeReceipt: Decodable, Identifiable {
    let id, serviceID, label, nodeID, planDigest: String
    let updated: Int64
    let generation: Int
    let pending: Bool
    let report: NodeSample?
}

private struct NodeStatus: Decodable {
    struct Authority: Decodable {
        let generation: Int
        let enabled: Bool
        let expiry: Int64
    }
    let message, nodeID, revision, observed, pilot: String
    let pendingRole: String?
    let fresh: Bool
    let rows: [OperationItem]
    let heartbeat: NodeSample?
    let authority: Authority?
    let receipts: [NodeReceipt]
}

private struct NodePlan: Codable {
    let role, nodeID, serviceID, operationID, action, expectedRevision, planDigest, observed, boot, runner: String
    let protocolVersion, generation, approval, owner, ticks, issuedAt, expiresAt: Int64
}

private struct NodeNotice: Decodable { let message: String }

private enum NodeSheet: Identifiable {
    case restore, gate(String)
    var id: String {
        switch self {
        case .restore: return "restore"
        case .gate(let service): return service
        }
    }
}

private func nodeTime(_ value: Int64) -> String {
    Date(timeIntervalSince1970: TimeInterval(value)).formatted(date: .abbreviated, time: .standard)
}

struct NodePanel: View {
    @Environment(\.dismiss) private var dismiss
    @ViewState private var role: String
    @ViewState private var origin: String
    @ViewState private var status: NodeStatus?
    @ViewState private var sheet: NodeSheet?
    @ViewState private var plan: NodePlan?
    @ViewState private var prompt = ""
    @ViewState private var busy = false
    @ViewState private var error = ""
    @ViewState private var notice = ""
    @ViewState private var term = ""
    @ViewState private var warnings = false
    @ViewState private var ledger = false

    init(role: String, receipts: Bool = false) {
        _origin = ViewState(initialValue: role == "local" ? "local" : "remote")
        _role = ViewState(initialValue: role == "brain" ? "brain" : "home")
        _ledger = ViewState(initialValue: receipts)
    }

    private var fields: [String:Any] { ["role":role, "origin":origin] }
    private var local: Bool { origin == "local" }
    private var roleName: String { role == "home" ? "서비스" : "추론" }
    private var target: String { local ? "이 Mac · \(roleName) 역할" : "원격 \(roleName)" }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("서버 전환 대장", systemImage: "server.rack").font(.title2.bold())
                Spacer()
                Button("격리 복원…") { sheet = .restore }.disabled(busy)
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction).disabled(busy)
            }
            controls.disabled(busy)
            if busy { ProgressView("\(target) 확인 중…").controlSize(.small) }
            if !error.isEmpty { Text(verbatim:error).foregroundStyle(.red).textSelection(.enabled) }
            if !notice.isEmpty { Text(verbatim:notice).foregroundStyle(.secondary).textSelection(.enabled) }
            if let status {
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    summary(status, now: context.date)
                }
                if local {
                    Picker("보기", selection: $ledger) {
                        Text("등록 대조").tag(false)
                        Text("1회 점검과 영수증").tag(true)
                    }.pickerStyle(.segmented).labelsHidden()
                }
                if local && ledger { records(status) } else { catalog(status.rows) }
            } else { Spacer() }
        }
        .padding(20).frame(minWidth: 660, idealWidth: 800, minHeight: 530, idealHeight: 680)
        .interactiveDismissDisabled(busy)
        .onAppear { if status == nil { perform("show") } }
        .onChange(of: role) { _,_ in reset() }
        .onChange(of: origin) { _,_ in reset() }
        .sheet(item: $sheet, onDismiss: { perform("show") }) { item in
            switch item {
            case .restore: NodeRestoreView()
            case .gate(let id): NodeGateView(role:role, serviceID:id, origin:origin)
            }
        }
        .alert(confirmationTitle, isPresented: Binding(get: { !prompt.isEmpty }, set: { if !$0 { prompt = "" } }), presenting: prompt) { action in
            Button("취소", role:.cancel) { plan = nil }
            Button(action == "apply" ? "이 계획 1회 실행" : "확인", role: action == "revoke" ? .destructive : nil) { perform(action) }
        } message: { _ in Text(confirmation) }
    }

    private var controls: some View {
        VStack(alignment:.leading, spacing:8) {
            HStack {
                Picker("조사 대상", selection:$origin) {
                    Text("이 Mac").tag("local"); Text("등록된 원격").tag("remote")
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth:215)
                Picker("대조 역할", selection:$role) {
                    Text("서비스 · 64").tag("home"); Text("추론 · 14").tag("brain")
                }.pickerStyle(.segmented).frame(maxWidth:275)
                Spacer()
                Button("새로고침", systemImage:"arrow.clockwise") { perform("show") }
                    .labelStyle(.iconOnly).help("저장된 결과 다시 읽기")
                Button("읽기 전용 조사") { prompt = "probe" }.buttonStyle(.borderedProminent)
            }
            Text(local ? "역할은 비교 기준입니다. 실행 권한은 따로 승인하며 자동 등록이나 서비스 변경은 없습니다." : "저장된 관측만 표시합니다. 조사할 때만 기존 SSH 연결을 사용하며 원격 실행권은 부여하지 않습니다.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }

    private func summary(_ data: NodeStatus, now: Date) -> some View {
        let age = data.heartbeat.map { now.timeIntervalSince1970 - Double($0.observed) }
        let delayed = age.map { $0 < 0 || $0 >= 120 } ?? true
        let observed = ISO8601DateFormatter.nodeObservation(data.observed)
        let current = data.fresh && (observed.map { (0..<900).contains(now.timeIntervalSince($0)) } ?? false)
        return VStack(alignment:.leading, spacing:5) {
            HStack {
                Text(target).font(.headline)
                if !data.nodeID.isEmpty { Text(verbatim:String(data.nodeID.prefix(10))).font(.caption.monospaced()) }
                Spacer()
                Text(current ? "최근 관측" : "재조사 필요").foregroundStyle(current ? Color.primary : .orange)
                if let observed { Text(observed.formatted(date:.abbreviated,time:.standard)) }
            }
            Text(verbatim:data.message).lineLimit(3).help(data.message).textSelection(.enabled)
            if let report = data.heartbeat {
                Text("실행 서비스 · \(delayed ? "수신 지연" : report.status == "ok" ? "최근 기록" : "주의") · \(nodeTime(report.observed)) · \(report.summary)")
                    .foregroundStyle(delayed || report.status != "ok" ? Color.orange : .secondary)
            } else {
                Text("실행 서비스 기록 없음 · 대상 Mac의 별도 설치·권한을 확인하세요.").foregroundStyle(.secondary)
            }
            Text("기능 응답 미확인 · 프로세스 실행과 업무 성공은 다릅니다.").foregroundStyle(.secondary)
        }.font(.callout).frame(maxWidth:.infinity,alignment:.leading).padding(10).background(.quaternary,in:RoundedRectangle(cornerRadius:8))
    }

    private func catalog(_ rows: [OperationItem]) -> some View {
        let visible = rows.filter { (!warnings || $0.warning) && (term.isEmpty || "\($0.id) \($0.status) \($0.title) \($0.detail)".localizedCaseInsensitiveContains(term)) }
        return VStack(spacing:8) {
            HStack {
                TextField("번호·역할·상태 찾기",text:$term)
                Toggle("주의만", isOn:$warnings).toggleStyle(.checkbox)
                Text("\(visible.count)건 표시").foregroundStyle(.secondary)
            }
            List(visible) { item in
                HStack {
                    VStack(alignment:.leading,spacing:3) {
                        Text(verbatim:item.title).fontWeight(.medium).textSelection(.enabled)
                        Text(verbatim:item.detail).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                    Spacer()
                    Text(verbatim:item.status).foregroundStyle(item.warning ? Color.orange : .secondary)
                    if item.id.range(of:#"^[IS]\d{2}$"#,options:.regularExpression) != nil {
                        Button("전환 심사…") { sheet = .gate(item.id) }.accessibilityLabel("\(item.id) 전환 심사").disabled(busy)
                    }
                }.padding(.vertical,4)
            }.listStyle(.inset).overlay { if visible.isEmpty { Text("조건에 맞는 항목이 없습니다.").foregroundStyle(.secondary) } }
        }
    }

    private func records(_ data: NodeStatus) -> some View {
        VStack(alignment:.leading,spacing:8) {
            if let pending = data.pendingRole, pending != role {
                Button("다른 역할에 미종결 요청이 있습니다 · \(pending == "home" ? "서비스" : "추론") 영수증 열기") { role = pending }
                    .disabled(busy)
            }
            if let auth = data.authority {
                HStack {
                    Text(auth.enabled ? "\(auth.generation)세대 · \(nodeTime(auth.expiry))까지" : "현장 점검 비허용 · \(auth.generation)세대")
                    Spacer()
                    if !auth.enabled { Button("점검 허용…") { prompt = "allow" }.disabled(!data.fresh) }
                    if auth.expiry > 0 { Button("철회…") { prompt = "revoke" } }
                    Button("1회 측정 계획") { perform("plan",service:"health") }.disabled(!auth.enabled)
                    Button("\(data.pilot) 시범 계획") { perform("plan",service:data.pilot) }.disabled(!auth.enabled)
                }.disabled(busy)
                Text("기기 자원만 기록합니다. 시범은 등록 대조에서 해당 항목의 G3 승인을 마친 경우에만 가능합니다. 서비스 재시작·외부 전송은 없습니다.").font(.callout).foregroundStyle(.secondary)
            }
            if data.receipts.isEmpty { Text("이 역할의 점검 영수증이 없습니다.").foregroundStyle(.secondary); Spacer() }
            else {
                List(data.receipts) { item in
                    HStack {
                        receiptDescription(item)
                        Spacer()
                        if item.pending {
                            Button("결과 대조") { perform("receipt",operation:item.id) }.disabled(busy)
                        }
                    }
                }.listStyle(.inset)
            }
        }
    }

    private func receiptDescription(_ item: NodeReceipt) -> some View {
        VStack(alignment:.leading,spacing:3) {
            Text("\(item.serviceID == "health" ? "기기 측정" : item.serviceID) · \(item.pending ? "결과 미확인 · 마지막 단계 " : "")\(item.label) · \(nodeTime(item.updated))")
                .foregroundStyle(item.pending ? Color.orange : .primary)
            Text("\(item.generation)세대 · \(item.nodeID.prefix(10)) · \(item.id)").font(.caption.monospaced()).textSelection(.enabled)
            if let report = item.report { Text(verbatim:report.summary).font(.callout) }
        }.padding(.vertical,3)
    }

    private var confirmationTitle: String {
        switch prompt {
        case "allow": return "\(target)에서 점검을 허용할까요?"
        case "revoke": return "\(target)의 점검 권한을 철회할까요?"
        case "apply": return "\(target) · \(plan?.serviceID ?? "") 1회 점검"
        default: return "\(target)을 조사할까요?"
        }
    }
    private var confirmation: String {
        if let plan, prompt == "apply" {
            return "대상 \(plan.nodeID.prefix(10)) · \(plan.generation)세대 · \(nodeTime(plan.expiresAt)) 전까지\n요청 \(plan.operationID)\n저장 공간·메모리·부하·가동 시간을 이 Mac의 원장에 한 번 기록합니다. 서비스 변경·과금·발송은 없습니다."
        }
        if prompt == "allow" { return "대상 \(status?.nodeID.prefix(10) ?? "") · 8시간 이내 매번 별도 승인합니다. 재시동·등록 정보 변경 시 다시 허용해야 합니다." }
        if prompt == "revoke" { return "새 점검과 이전 승인을 차단합니다. 이미 시작된 측정의 종료를 보장하지 않습니다. 별도 설치한 상시 관측은 현장에서 관리합니다." }
        return "등록 작업과 앱 판본, 보호 설정 및 실행 서비스 기록을 읽어 이 Mac에 저장합니다. 기존 작업을 끄지 않습니다."
    }

    private func reset() {
        status = nil; term = ""; warnings = false; plan = nil
        perform("show")
    }

    private func perform(_ action: String, service: String = "", operation: String = "") {
        guard !busy else { return }
        busy = true; error = ""; notice = ""
        let approval = plan
        plan = nil
        Task { @MainActor in
            defer { busy = false }
            var args = fields
            args["confirmed"] = true
            do {
                switch action {
                case "allow", "revoke":
                    args["nodeID"] = status?.nodeID; args["revision"] = status?.revision
                    args["generation"] = status?.authority?.generation
                    notice = try await NodeClient.request(action,args,as:NodeNotice.self).message
                case "plan":
                    args["serviceID"] = service
                    plan = try await NodeClient.request(action,args,as:NodePlan.self)
                    prompt = "apply"
                    return
                case "apply", "receipt":
                    if let approval { args["plan"] = try JSONSerialization.jsonObject(with: JSONEncoder().encode(approval)) }
                    args["operationID"] = operation
                    let receipt = try await NodeClient.request(action,args,as:NodeReceipt.self)
                    notice = "요청 \(receipt.id) · \(receipt.label)"
                default: break
                }
                status = try await NodeClient.request(action == "probe" ? "probe" : "show",args,as:NodeStatus.self)
            } catch {
                self.error = error.localizedDescription
                if action == "apply" { self.error += " 다시 실행하지 말고 요청 \(approval?.operationID ?? "")의 영수증을 대조하세요." }
                status = try? await NodeClient.request("show",fields,as:NodeStatus.self)
            }
        }
    }
}

private extension ISO8601DateFormatter {
    static func nodeObservation(_ value: String) -> Date? {
        let parser = ISO8601DateFormatter()
        if value.contains(".") { parser.formatOptions.insert(.withFractionalSeconds) }
        return parser.date(from:value)
    }
}
