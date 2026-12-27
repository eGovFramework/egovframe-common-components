import SwiftUI

private struct GateRecord: Decodable {
    struct Form: Decodable, Identifiable {
        struct Field: Decodable, Identifiable {
            let id, kind, label: String
            let choices: [String]
        }
        let id, title, hint: String
        let fields: [Field]
    }
    struct Restore: Decodable, Identifiable {
        let id: String
        let verifiedAt: Int
    }
    struct Entry: Decodable, Identifiable {
        let id, stamp: Int
        let title, detail: String
    }
    let seq: Int
    let nodeID, revision, observed, source, match, status, message, result, operationID: String
    let owner, targetOwner: String
    let nextReview: Int?
    let canStop, stopped: Bool
    let forms: [Form]
    let restores: [Restore]
    let history: [Entry]
}

private struct GateStop: Decodable { let message: String }

private func gateTime(_ seconds: Int) -> String {
    Date(timeIntervalSince1970: TimeInterval(seconds)).formatted(date: .abbreviated, time: .standard)
}

struct NodeGateView: View {
    let role: String
    let serviceID: String
    let origin: String
    @Environment(\.dismiss) private var dismiss
    @ViewState private var record: GateRecord?
    @ViewState private var selected = ""
    @ViewState private var values: [String: String] = [:]
    @ViewState private var busy = false
    @ViewState private var notice = ""
    @ViewState private var error = ""
    @ViewState private var confirming = false

    init(role: String, serviceID: String, origin: String) {
        self.role = role
        self.serviceID = serviceID
        self.origin = origin
    }

    private var target: String {
        let device = origin == "local" ? "이 Mac" : "원격"
        return "\(device) · \(role == "home" ? "서비스" : "추론") · \(serviceID)"
    }

    private var currentForm: GateRecord.Form? { record?.forms.first { $0.id == selected } }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Text("전환 심사 · \(target)").font(.title2.bold())
                Spacer()
                Button("새로고침") { perform("show") }
                Button("신규 접수 중단", role: .destructive) { perform("stop") }
                    .disabled(record?.canStop == false)
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            .disabled(busy)
            Text("이 Mac의 심사 원장입니다. 운영 서비스·예약·권한은 변경하지 않으며 외부 효과는 현장 담당자가 직접 확인합니다.")
                .font(.callout).foregroundStyle(.secondary)
            if busy { ProgressView("심사 원장 확인 중…").controlSize(.small) }
            if !notice.isEmpty { Text(verbatim: notice).textSelection(.enabled) }
            if !error.isEmpty { Text(verbatim: error).foregroundStyle(.red).textSelection(.enabled) }
            Divider()
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    if let record {
                        summary(record)
                        if !record.forms.isEmpty { editor(record) }
                        if !record.history.isEmpty { history(record) }
                    }
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .padding(.trailing, 6)
            }
            .disabled(busy)
        }
        .padding(20)
        .frame(minWidth: 610, idealWidth: 740, minHeight: 480, idealHeight: 660)
        .interactiveDismissDisabled(busy)
        .onAppear { if record == nil { perform("show") } }
        .alert(currentForm?.title ?? "심사 기록", isPresented: $confirming) {
            Button("취소", role: .cancel) {}
            Button("현장 확인 기록") { perform(selected) }
        } message: {
            Text("\(target)\n\(currentForm?.hint ?? "")\n입력한 증거와 확인 결과를 심사 이력에 남깁니다.")
        }
    }

    private func summary(_ data: GateRecord) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("\(data.status) · 등록 \(data.match)").font(.headline)
            if data.stopped { Label("신규 접수 중단 · 종료 확인과 다릅니다", systemImage: "pause.circle") }
            if !data.result.isEmpty {
                Text(verbatim: data.result).fontWeight(.medium)
                Text("요청 \(data.operationID)").font(.callout.monospaced())
            }
            if !data.message.isEmpty { Text(verbatim: data.message).fontWeight(.medium) }
            if !data.owner.isEmpty {
                Text("현재 \(data.owner) → 목표 \(data.targetOwner)")
            }
            if let next = data.nextReview { Text("다음 검증 \(gateTime(next))") }
            if !data.nodeID.isEmpty {
                Text("기기 \(data.nodeID.prefix(12)) · 판본 \(data.revision.prefix(12))").font(.callout.monospaced())
            }
            Text(verbatim: data.source).font(.callout).foregroundStyle(.secondary)
            if let observed = observationDate(data.observed) {
                TimelineView(.periodic(from: .now, by: 15)) { context in
                    if !(0..<900).contains(context.date.timeIntervalSince(observed)) {
                        Text("오래되었거나 미래의 관측 · 대장에서 다시 조사하세요.").foregroundStyle(.orange)
                    }
                }
            }
        }
        .textSelection(.enabled)
    }

    private func observationDate(_ value: String) -> Date? {
        let formatter = ISO8601DateFormatter()
        formatter.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
        return formatter.date(from: value) ?? ISO8601DateFormatter().date(from: value)
    }

    private func editor(_ data: GateRecord) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            Divider()
            Picker("심사 동작", selection: $selected) {
                ForEach(data.forms) { item in Text(verbatim: item.title).tag(item.id) }
            }
            .onChange(of: selected) { _, _ in values.removeAll() }
            if let form = currentForm {
                Text(verbatim: form.hint)
                Text(verbatim: "참조 예시: DR-123 · 영문 대문자 1~6자와 숫자 1~12자를 하이픈으로 연결하세요. 이름·계정·경로·비밀·원문은 입력하지 마세요.")
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(form.fields) { field in input(field, data) }
                Button(form.title + "…") { confirming = true }
                    .buttonStyle(.borderedProminent)
                    .disabled(!form.fields.allSatisfy { evidenceValue($0) != nil })
            }
        }
    }

    @ViewBuilder
    private func input(_ field: GateRecord.Form.Field, _ data: GateRecord) -> some View {
        let text = Binding(get: { values[field.id] ?? "" }, set: { values[field.id] = $0 })
        switch field.kind {
        case "check":
            Toggle(field.label, isOn: Binding(get: { text.wrappedValue == "yes" },
                                              set: { text.wrappedValue = $0 ? "yes" : "" }))
                .toggleStyle(.checkbox)
        case "past", "future", "optionalPast":
            LabeledContent(field.label) {
                if let seconds = Int(text.wrappedValue) {
                    DatePicker(field.label, selection: Binding(
                        get: { Date(timeIntervalSince1970: TimeInterval(seconds)) },
                        set: { text.wrappedValue = String(Int($0.timeIntervalSince1970)) }))
                        .labelsHidden()
                } else {
                    Button("시각 선택") {
                        let shift = field.kind == "future" ? 8 * 86400.0 : 0.0
                        text.wrappedValue = String(Int(Date().addingTimeInterval(shift).timeIntervalSince1970))
                    }.accessibilityLabel(field.label + " 선택")
                }
                if field.kind == "optionalPast" {
                    Button(text.wrappedValue == "unknown" ? "미확인 선택됨" : "미확인") { text.wrappedValue = "unknown" }
                }
            }
        case "optionalCount":
            LabeledContent(field.label) {
                if text.wrappedValue != "unknown" {
                    TextField(field.label, text: text).labelsHidden().textFieldStyle(.roundedBorder).frame(maxWidth: 100)
                }
                Button(text.wrappedValue == "unknown" ? "미확인 · 수 입력" : "미확인") {
                    text.wrappedValue = text.wrappedValue == "unknown" ? "" : "unknown"
                }
            }
        case "backup":
            Picker(field.label, selection: text) {
                Text("사본 선택").tag("")
                ForEach(data.restores) { restore in
                    Text("\(restore.id.prefix(16)) · \(gateTime(restore.verifiedAt))").tag(restore.id)
                }
            }
            if !text.wrappedValue.isEmpty {
                Text(verbatim: text.wrappedValue).font(.caption.monospaced()).textSelection(.enabled)
            }
        default:
            if field.choices.isEmpty {
                LabeledContent(field.label) {
                    TextField(field.label, text: text, prompt: Text(prompt(field.kind)))
                        .labelsHidden().textFieldStyle(.roundedBorder).frame(maxWidth: 190)
                }
            } else {
                Picker(field.label, selection: text) {
                    Text("선택").tag("")
                    ForEach(field.choices, id: \.self) { choice in Text(verbatim: choice).tag(choice) }
                }
            }
        }
    }

    private func prompt(_ kind: String) -> String {
        switch kind {
        case "ref": return "예: OP-123"
        case "zero": return "통과 조건 0건"
        case "cycles": return "최소 2회"
        default: return "분 단위 정수"
        }
    }

    private func evidenceValue(_ field: GateRecord.Form.Field) -> Any? {
        guard let value = values[field.id], !value.isEmpty else { return nil }
        switch field.kind {
        case "check": return true
        case "optionalPast", "optionalCount":
            if value == "unknown" { return value }
            return Int(value)
        case "minutes", "zero", "cycles", "past", "future": return Int(value)
        default: return value
        }
    }

    private func history(_ data: GateRecord) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Divider()
            Text("심사 이력 · 최근순").font(.headline)
            ForEach(data.history) { item in
                DisclosureGroup("\(item.title) · \(gateTime(item.stamp))") {
                    Text(verbatim: item.detail).font(.callout).textSelection(.enabled)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    private func perform(_ action: String) {
        guard !busy else { return }
        var fields: [String: Any] = ["role": role, "serviceID": serviceID, "origin": origin]
        if action != "show", action != "stop", let record, let form = currentForm {
            fields["seq"] = record.seq
            fields["nodeID"] = record.nodeID
            fields["revision"] = record.revision
            var evidence: [String: Any] = [:]
            for field in form.fields { evidence[field.id] = evidenceValue(field) }
            fields["evidence"] = evidence
        }
        busy = true
        notice = ""
        error = ""
        Task { @MainActor in
            defer { busy = false }
            do {
                if action == "stop" {
                    let stopped = try await NodeClient.request("gate-stop", fields, as: GateStop.self)
                    notice = stopped.message
                }
                let result = try await NodeClient.request(action == "stop" ? "gate-show" : "gate-" + action,
                                                          fields, as: GateRecord.self)
                record = result
                selected = result.forms.first?.id ?? ""
                values.removeAll()
                if action != "show", action != "stop" { notice = "심사 이력에 기록했습니다." }
            } catch {
                self.error = error.localizedDescription
            }
        }
    }
}
