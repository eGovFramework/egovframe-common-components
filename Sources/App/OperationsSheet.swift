import SwiftUI

private struct OperationsConfiguration: Decodable {
    struct Preset: Decodable, Identifiable {
        let id, label, detail: String
        let ids: [String]
        let requirements, fit, reason: String
    }
    struct Tool: Decodable, Identifiable {
        let id, label, detail, license, url, hint, method, package: String
        let port: Int
        var source: String {
            switch method {
            case "image": return "Docker 이미지 받기만"
            case "cask": return "Homebrew 앱"
            default: return "Homebrew 패키지"
            }
        }
    }
    struct Report: Decodable {
        struct Check: Decodable {
            let state, detail: String
            var label: String {
                switch state {
                case "ready": return "준비됨"
                case "missing": return "미설치"
                case "blocked": return "차단됨"
                default: return "미확인"
                }
            }
        }
        let memory, free: Int
        let used: [Int]
        let tools: [String:Check]
    }
    let category, title, target, message: String
    let ids: [String]
    let selections: [String:[String]]
    let presets: [Preset]
    let tools: [Tool]
    let saved, links: Bool
    let report: Report?
    let token, preview: String?
    let blocked: Bool?
}

@MainActor private final class OperationsSettings: ObservableObject {
    private struct Request: Encodable {
        let target: String
        let ids: [String]
        let token: String?
    }
    enum Action: String {
        case status, probe, save, reset, plan, apply
        var progress: String {
            switch self {
            case .status: return "저장값 불러오는 중…"
            case .probe: return "자원과 설치 상태 점검 중…"
            case .save: return "선택 저장 중…"
            case .reset: return "저장값 초기화 중…"
            case .plan: return "설치 계획 확인 중…"
            case .apply: return "설치 및 저장 중 · 완료될 때까지 기다려 주세요."
            }
        }
    }

    enum Replacement {
        case reload, close, target(String)
    }
    @Published var pending: Replacement?
    @Published var confirmReset = false
    @Published var confirmInstall = false
    let category: String
    @Published private(set) var data: OperationsConfiguration?
    @Published private(set) var target = "home"
    @Published private(set) var ids = [String]()
    @Published private(set) var report: OperationsConfiguration.Report?
    @Published private(set) var action: Action?
    @Published private(set) var plan: OperationsConfiguration?
    var reviewing: Bool { plan != nil }
    @Published private(set) var message = ""
    @Published private(set) var warning = false
    private(set) var changed = false

    init(category: String) { self.category = category }

    var busy: Bool { action != nil }
    var savedIDs: [String]? { data?.selections[target] }
    var dirty: Bool { Set(ids) != Set(savedIDs ?? []) }
    var canApprove: Bool {
        plan?.target == target && plan?.category == category && plan?.blocked == false &&
            plan?.token?.isEmpty == false && plan?.preview?.isEmpty == false
    }

    func switchTarget(_ key: String) {
        guard !busy, !reviewing else { return }
        target = key
        report = nil
        warning = false
        select(savedIDs ?? [])
    }

    func select(_ selection: [String]) {
        guard !busy, !reviewing else { return }
        ids = selection
        message = ""
    }

    func back() {
        guard !busy else { return }
        plan = nil
        message = ""
        warning = false
    }

    func run(_ verb: Action) {
        guard !busy, verb == .apply ? canApprove : !reviewing else { return }
        let request = Request(target: target, ids: ids, token: verb == .apply ? plan?.token : nil)
        let key = category
        action = verb
        message = ""
        warning = false
        if verb != .plan { report = nil }
        Task {
            defer { action = nil }
            do {
                let result = try await Task.detached {
                    let input = verb == .status ? nil : String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
                    let text = try query("configure", [verb.rawValue, key], input: input)
                    return try JSONDecoder().decode(OperationsConfiguration.self, from: Data(text.utf8))
                }.value
                // A plan checks only selected tools. Keep the full probe for the editor.
                if verb == .plan {
                    plan = result
                } else {
                    plan = nil
                    data = result
                    report = result.report
                }
                message = result.message
                warning = result.blocked == true
                switch verb {
                case .status:
                    target = result.target
                    ids = result.ids
                case .reset, .save, .apply:
                    if !warning {
                        changed = true
                        ids = savedIDs ?? []
                    }
                case .probe:
                    if savedIDs != nil { changed = true }
                case .plan:
                    if !canApprove && !warning {
                        warning = true
                        message = "승인 가능한 계획이 없습니다. \(result.message)"
                    }
                }
            } catch {
                if savedIDs != nil { changed = true }
                plan = nil
                warning = true
                message = error.localizedDescription
            }
        }
    }
}

struct OperationsSheet: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var model: OperationsSettings
    private let onChanged: () -> Void

    init(category: String, onChanged: @escaping () -> Void) {
        _model = StateObject(wrappedValue: OperationsSettings(category: category))
        self.onChanged = onChanged
    }

    private func name(_ target: String) -> String {
        target == "mac" ? "로컬" : target == "home" ? "원격 서비스" : "원격 추론"
    }

    private func replacingSelection(_ operation: OperationsSettings.Replacement, confirmed: Bool = false) {
        if model.dirty && !confirmed { model.pending = operation; return }
        switch operation {
        case .reload: model.run(.status)
        case .close: dismiss()
        case .target(let key): model.switchTarget(key)
        }
    }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                WBIcon("slider.horizontal.3")
                Text(model.data?.title ?? "운영환경 설정").font(.headline)
                Spacer()
                Button("저장값 다시 불러오기", systemImage: "arrow.clockwise") {
                    replacingSelection(.reload)
                }
            }.padding(16).disabled(model.busy)
            Divider()
            if let data = model.data {
                editor(data)
            } else if model.warning {
                ContentUnavailableView {
                    Label("설정을 불러오지 못했습니다", systemImage: "exclamationmark.triangle")
                } description: {
                    Text("아래 오류 내용을 확인한 뒤 저장값을 다시 불러오세요.")
                } actions: {
                    Button("다시 불러오기") { replacingSelection(.reload) }
                }
            } else { Spacer() }
            Divider()
            footer
        }
        .frame(minWidth: 640, idealWidth: 700, maxWidth: 860, minHeight: 430, idealHeight: 560, maxHeight: 720)
        .interactiveDismissDisabled(model.busy || model.dirty || model.reviewing)
        .sheet(isPresented: Binding(get: { model.reviewing }, set: { if !$0 { model.back() } })) {
            if let plan = model.plan { approvalSheet(plan) }
        }
        .onAppear { if model.data == nil { model.run(.status) } }
        .onDisappear { if model.changed { onChanged() } }
        .confirmationDialog("저장하지 않은 선택을 버릴까요?", isPresented: Binding(
            get: { model.pending != nil }, set: { if !$0 { model.pending = nil } }
        ), titleVisibility: .visible, presenting: model.pending) { operation in
            Button("변경 버리기", role: .destructive) { replacingSelection(operation, confirmed: true) }
            Button("취소", role: .cancel) {}
        }
    }

    private func editor(_ data: OperationsConfiguration) -> some View {
        VStack(spacing: 0) {
            HStack {
                Picker("대상", selection: Binding(get: { model.target }, set: { key in
                    if key != model.target { replacingSelection(.target(key)) }
                })) {
                    ForEach(["mac", "home", "brain"], id: \.self) { key in
                        Text(name(key)).tag(key)
                    }
                }.pickerStyle(.segmented)
                Button("대상 점검", systemImage: "stethoscope") { model.run(.probe) }
            }.padding(.horizontal, 16).padding(.vertical, 10).disabled(model.busy)
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if model.target != "mac" {
                        WBNotice("점검·미리보기·설치 시 기존 SSH 연결을 사용합니다.", symbol: "lock")
                    }
                    if let report = model.report { resources(report) }
                    else { WBNotice("대상 점검을 누르면 메모리·디스크 여유·사용 중인 포트와 설치 상태를 비교해 추천합니다.", symbol: "stethoscope") }
                    if model.category == "cert" {
                        WBNotice("도구만 준비합니다. 인증서 발급·갱신, 키체인과 신뢰 설정은 변경하지 않습니다.", symbol: "lock.shield")
                    } else if model.category == "logs" {
                        WBNotice("도구만 준비합니다. 수집할 로그와 보존 기간, 전송 대상은 별도로 설정하세요.", symbol: "doc.text")
                    }
                    WBSectionTitle("사양별 구성 · 선택 후 도구 조정 가능", symbol: "square.grid.2x2")
                    let checked = model.report != nil && data.target == model.target
                    let options = checked ? data.presets.sorted { $0.fit == "recommended" && $1.fit != "recommended" } : data.presets
                    Grid(alignment: .topLeading, horizontalSpacing: 10, verticalSpacing: 10) {
                        ForEach(0..<((options.count + 1) / 2), id: \.self) { row in
                            GridRow {
                                presetCard(options[row * 2], tools: data.tools, checked: checked)
                                if row * 2 + 1 < options.count {
                                    presetCard(options[row * 2 + 1], tools: data.tools, checked: checked)
                                }
                            }
                        }
                    }
                    HStack {
                        WBSectionTitle("도구 선택 · \(model.ids.count)/\(data.tools.count)", symbol: "checklist")
                        Spacer()
                        Button("선택 해제") { model.select([]) }.disabled(model.ids.isEmpty)
                    }
                    if data.tools.contains(where: { $0.method == "image" }) {
                        Text("Docker 항목은 실행 중인 로컬 ARM64 엔진이 필요합니다. 설치 시 이미지만 받습니다.").font(.callout).foregroundStyle(.secondary)
                    }
                    if !data.links { Text("현재 네트워크 정책에서는 공식 사이트 링크를 열 수 없습니다.").foregroundStyle(.secondary) }
                    ForEach(data.tools) { tool in
                        Divider()
                        toolRow(tool, links: data.links)
                    }
                }.padding(.horizontal, 16).padding(.bottom, 16).disabled(model.busy)
            }.id(model.target)
        }
    }

    private func resources(_ report: OperationsConfiguration.Report) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                Label("총 메모리 \(capacity(report.memory))", systemImage: "memorychip")
                Label("디스크 여유 \(capacity(report.free))", systemImage: "internaldrive")
                Label("준비된 도구 \(report.tools.values.lazy.filter { $0.state == "ready" }.count)개", systemImage: "shippingbox")
            }.font(.headline).monospacedDigit()
            WBNotice(report.used.isEmpty ? "점검한 TCP 포트 충돌 없음" : "사용 중인 TCP 포트: " + report.used.map(String.init).joined(separator: ", "),
                     symbol: report.used.isEmpty ? "checkmark.circle" : "exclamationmark.triangle",
                     tint: report.used.isEmpty ? .teal : .orange)
        }.frame(maxWidth: .infinity, alignment: .leading).wbSurface()
    }

    private func capacity(_ mib: Int) -> String {
        mib < 1024 ? "\(mib) MiB" : String(format: "%.1f GiB", Double(mib) / 1024)
    }

    private func presetCard(_ preset: OperationsConfiguration.Preset, tools: [OperationsConfiguration.Tool], checked: Bool) -> some View {
        let selected = Set(model.ids) == Set(preset.ids)
        let labels = tools.filter { preset.ids.contains($0.id) }.map(\.label)
        let fit = checked ? preset.fit : "unchecked"
        return Button { model.select(preset.ids) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    Text(preset.label).font(.headline)
                    Spacer(minLength: 2)
                    switch fit {
                    case "recommended": Text("권장").foregroundStyle(.teal).bold()
                    case "alternate": Text("대안").foregroundStyle(.secondary)
                    case "limited": Text("제약 있음").foregroundStyle(.orange)
                    default: Text("점검 전").foregroundStyle(.secondary)
                    }
                }
                Text(preset.detail)
                Text(labels.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
                Text(preset.requirements).font(.callout).fontWeight(.medium)
                if fit != "unchecked" {
                    Text(preset.reason).font(.callout).foregroundStyle(fit == "limited" ? Color.orange : Color.secondary)
                }
            }.fixedSize(horizontal: false, vertical: true)
                .frame(maxWidth: .infinity, alignment: .leading).padding(10)
                .background(selected ? Color.accentColor.opacity(0.12) : Color.secondary.opacity(0.07), in: RoundedRectangle(cornerRadius: 9))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityAddTraits(selected ? .isSelected : [])
    }

    private func toolRow(_ tool: OperationsConfiguration.Tool, links: Bool) -> some View {
        let check = model.report?.tools[tool.id]
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Toggle(tool.label, isOn: Binding(get: { model.ids.contains(tool.id) }, set: { enabled in
                    model.select(enabled ? model.ids + [tool.id] : model.ids.filter { $0 != tool.id })
                })).toggleStyle(.checkbox).font(.headline)
                Text(tool.license).foregroundStyle(.secondary)
                if links, let url = URL(string: tool.url), url.scheme == "https" { Link("공식 사이트", destination: url) }
                Spacer()
                if let check {
                    WBBadge(check.label, symbol: check.state == "ready" ? "checkmark.circle" : "exclamationmark.circle",
                            tint: check.state == "ready" ? .teal : .orange)
                } else if model.report != nil { Text("미점검").foregroundStyle(.secondary) }
            }
            Text(tool.detail)
            Text(tool.source + " · " + tool.package + (tool.port > 0 ? " · TCP \(tool.port)" : ""))
                .font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            if !tool.hint.isEmpty { Text(tool.hint).foregroundStyle(.secondary) }
            if let check, !check.detail.isEmpty { Text(check.detail) }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func approvalSheet(_ plan: OperationsConfiguration) -> some View {
        VStack(spacing: 0) {
            HStack {
                WBIcon("checklist")
                Text(plan.title).font(.headline)
                Spacer()
                WBBadge(name(plan.target) + (model.canApprove ? " · 설치 미리보기" : " · 설치 승인 불가"),
                        symbol: model.canApprove ? "eye" : "exclamationmark.triangle", tint: model.canApprove ? .indigo : .orange)
            }.padding(16)
            Divider()
            review(plan)
            Divider()
            HStack {
                Button("선택으로 돌아가기") { model.back() }.keyboardShortcut(.cancelAction)
                Spacer()
                if let action = model.action {
                    ProgressView().controlSize(.small)
                    Text(action.progress)
                } else {
                    Button("설치 및 저장 승인…") { model.confirmInstall = true }
                        .buttonStyle(.borderedProminent).disabled(!model.canApprove)
                }
            }.disabled(model.busy).padding(16)
        }
        .frame(width: 620, height: 460)
        .interactiveDismissDisabled(model.busy)
        .confirmationDialog("\(name(plan.target))에 설치하고 선택을 저장할까요?", isPresented: $model.confirmInstall, titleVisibility: .visible) {
            Button("승인하고 설치") { model.run(.apply) }
            Button("취소", role: .cancel) {}
        } message: { Text("미리 본 계획을 실행합니다. 설치 중에는 취소할 수 없습니다.") }
    }

    private func review(_ data: OperationsConfiguration) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 12) {
                WBSectionTitle("\(name(model.target)) · 선택한 도구 \(model.ids.count)개", symbol: "shippingbox")
                let previous = Set(model.savedIDs ?? [])
                let selected = Set(model.ids)
                Text("저장한 선택 \(previous.count)개 → \(selected.count)개")
                ForEach(data.tools.filter { selected.contains($0.id) || previous.contains($0.id) }) { tool in
                    let prior = previous.contains(tool.id) ? "선택" : "미선택"
                    let next = selected.contains(tool.id) ? "선택" : "미선택"
                    let check = data.report?.tools[tool.id]
                    let change = !selected.contains(tool.id) || check?.state == "ready" ? "설치 상태 유지" :
                        check?.state == "missing" ? tool.source : "설치 확인 필요"
                    Text("\(tool.label) · \(prior) → \(next) · \(check?.label ?? "미점검") → \(change)")
                }
                Text(model.target == "mac" ? "이 Mac의 패키지 폴더 쓰기 권한이 필요합니다." :
                    "해당 서버의 SSH 계정과 패키지 폴더 쓰기 권한이 필요합니다. 서버 전체를 백업하지 않습니다.")
                Text("선택 해제는 도구를 제거하지 않습니다. 부분 실패 시 설치한 항목은 유지되며 제거와 이전 선택 복구는 수동입니다. 승인 시 대상과 상태를 다시 확인합니다.")
                if let report = data.report { resources(report) }
                WBNotice("패키지만 준비합니다. Docker 이미지는 내려받기만 하며 로그인, 서비스 시작, 포트 개방, 기존 설정 덮어쓰기는 하지 않습니다.", symbol: "lock")
                if let preview = data.preview {
                    HStack {
                        WBSectionTitle("변경 계획", symbol: "list.bullet.rectangle")
                        Spacer()
                        Button("계획 복사", systemImage: "doc.on.doc") {
                            NSPasteboard.general.clearContents()
                            NSPasteboard.general.setString(preview, forType: .string)
                        }
                    }
                    Text(verbatim: preview).font(.callout.monospaced()).fixedSize(horizontal: false, vertical: true)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let action = model.action {
                HStack { ProgressView().controlSize(.small); Text(action.progress) }
            } else if !model.message.isEmpty {
                Label(model.message, systemImage: model.warning ? "exclamationmark.triangle" : "info.circle")
                    .font(.callout).foregroundStyle(model.warning ? Color.orange : Color.primary)
                    .lineLimit(3).help(model.message)
            }
            HStack {
                Button("닫기") { replacingSelection(.close) }.keyboardShortcut(.cancelAction)
                if model.data != nil {
                    Button("저장값 초기화…") { model.confirmReset = true }.disabled(model.savedIDs == nil)
                        .confirmationDialog("\(name(model.target))의 저장값을 지울까요?", isPresented: $model.confirmReset, titleVisibility: .visible) {
                            Button("저장값 초기화", role: .destructive) { model.run(.reset) }
                            Button("취소", role: .cancel) {}
                        } message: { Text("현재 선택도 지워집니다. 다른 대상과 설치된 도구는 그대로 둡니다.") }
                    Spacer()
                    Text((model.ids.isEmpty ? "미구성" : "\(model.ids.count)개 선택") + (model.dirty ? " · 변경됨" : model.savedIDs != nil ? " · 저장됨" : ""))
                        .font(.callout).foregroundStyle(.secondary)
                    Button("선택만 저장") { model.run(.save) }
                    Button("설치 미리보기…") { model.run(.plan) }
                        .buttonStyle(.borderedProminent).disabled(model.ids.isEmpty)
                } else { Spacer() }
            }.disabled(model.busy)
        }.padding(16)
    }
}
