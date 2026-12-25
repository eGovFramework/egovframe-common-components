import SwiftUI

private struct OperationsConfiguration: Decodable {
    struct Preset: Decodable, Identifiable {
        let id, label, detail: String
        let ids, recommendedTargets: [String]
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
    @Published private(set) var reviewing = false
    @Published private(set) var message = ""
    @Published private(set) var warning = false
    private(set) var changed = false

    init(category: String) { self.category = category }

    var busy: Bool { action != nil }
    var savedIDs: [String]? { data?.selections[target] }
    var dirty: Bool { Set(ids) != Set(savedIDs ?? []) }
    var canApprove: Bool {
        reviewing && data?.target == target && data?.category == category && data?.blocked == false &&
            data?.token?.isEmpty == false && data?.preview?.isEmpty == false
    }

    func switchTarget(_ key: String) {
        guard !busy, !reviewing else { return }
        target = key
        report = nil
        select(savedIDs ?? [])
    }

    func select(_ selection: [String]) {
        guard !busy, !reviewing else { return }
        ids = selection
        message = ""
    }

    func back() {
        guard !busy else { return }
        reviewing = false
        message = ""
    }

    func run(_ verb: Action) {
        guard !busy, verb == .apply ? canApprove : !reviewing else { return }
        let request = Request(target: target, ids: ids, token: verb == .apply ? data?.token : nil)
        let key = category
        action = verb
        message = ""
        warning = false
        if verb == .probe || verb == .plan || verb == .apply { report = nil }
        Task {
            defer { action = nil }
            do {
                let result = try await Task.detached {
                    let input = verb == .status ? nil : String(decoding: try JSONEncoder().encode(request), as: UTF8.self)
                    let text = try query("configure", [verb.rawValue, key], input: input)
                    return try JSONDecoder().decode(OperationsConfiguration.self, from: Data(text.utf8))
                }.value
                data = result
                report = result.report
                message = result.message
                warning = result.blocked == true
                reviewing = verb == .plan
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
                reviewing = false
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
                WBIcon(model.reviewing ? "checklist" : "slider.horizontal.3")
                Text(model.data?.title ?? "운영환경 설정").font(.headline)
                Spacer()
                if model.reviewing {
                    WBBadge(name(model.target) + (model.canApprove ? " · 설치 미리보기" : " · 설치 승인 불가"),
                            symbol: model.canApprove ? "eye" : "exclamationmark.triangle", tint: model.canApprove ? .indigo : .orange)
                } else {
                    Button("저장값 다시 불러오기", systemImage: "arrow.clockwise") {
                        replacingSelection(.reload)
                    }
                }
            }.padding(16).disabled(model.busy)
            Divider()
            if let data = model.data {
                if model.reviewing {
                    review(data)
                } else {
                    editor(data)
                }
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
                    else { WBNotice("대상 점검으로 자원과 도구 상태를 확인하세요.", symbol: "stethoscope") }
                    WBSectionTitle("추천 구성", symbol: "square.grid.2x2")
                    LazyVGrid(columns: [GridItem(.flexible()), GridItem(.flexible())], spacing: 8) {
                        ForEach(data.presets) { preset in
                            presetCard(preset, tools: data.tools)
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
                WBMetric("총 메모리", value: "\(report.memory) MiB", symbol: "memorychip")
                WBMetric("디스크 여유", value: "\(report.free) MiB", symbol: "internaldrive")
                WBMetric("준비된 도구", value: "\(report.tools.values.lazy.filter { $0.state == "ready" }.count)개", symbol: "shippingbox", tint: .teal)
            }
            WBNotice(report.used.isEmpty ? "점검한 TCP 포트 충돌 없음" : "사용 중인 TCP 포트: " + report.used.map(String.init).joined(separator: ", "),
                     symbol: report.used.isEmpty ? "checkmark.circle" : "exclamationmark.triangle",
                     tint: report.used.isEmpty ? .teal : .orange)
        }.frame(maxWidth: .infinity, alignment: .leading).wbSurface()
    }

    private func presetCard(_ preset: OperationsConfiguration.Preset, tools: [OperationsConfiguration.Tool]) -> some View {
        let selected = Set(model.ids) == Set(preset.ids)
        let labels = tools.filter { preset.ids.contains($0.id) }.map(\.label)
        return Button { model.select(preset.ids) } label: {
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Image(systemName: selected ? "checkmark.circle.fill" : "circle")
                    Text(preset.label).font(.headline)
                    if preset.recommendedTargets.contains(model.target) {
                        Text("추천").font(.caption.bold()).foregroundStyle(Color.accentColor)
                    }
                }
                Text(preset.detail)
                Text(labels.joined(separator: " · ")).font(.callout).foregroundStyle(.secondary)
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
            if let check, !check.detail.isEmpty { Text(check.detail).textSelection(.enabled) }
        }.fixedSize(horizontal: false, vertical: true)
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
                    let check = model.report?.tools[tool.id]
                    let change = !selected.contains(tool.id) || check?.state == "ready" ? "설치 상태 유지" :
                        check?.state == "missing" ? tool.source : "설치 확인 필요"
                    Text("\(tool.label) · \(prior) → \(next) · \(check?.label ?? "미점검") → \(change)")
                }
                Text(model.target == "mac" ? "이 Mac의 패키지 폴더 쓰기 권한이 필요합니다." :
                    "해당 서버의 SSH 계정과 패키지 폴더 쓰기 권한이 필요합니다. 서버 전체를 백업하지 않습니다.")
                Text("선택 해제는 도구를 제거하지 않습니다. 부분 실패 시 설치한 항목은 유지되며 제거와 이전 선택 복구는 수동입니다. 승인 시 대상과 상태를 다시 확인합니다.")
                if let report = model.report { resources(report) }
                WBNotice("패키지만 준비합니다. Docker 이미지는 내려받기만 하며 로그인, 서비스 시작, 포트 개방, 기존 설정 덮어쓰기는 하지 않습니다.", symbol: "lock")
                WBSectionTitle("변경 계획", symbol: "list.bullet.rectangle")
                if let preview = data.preview {
                    Text(verbatim: preview).font(.callout.monospaced()).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(16)
        }
    }

    private var footer: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let action = model.action {
                HStack { ProgressView().controlSize(.small); Text(action.progress) }
            } else if !model.message.isEmpty {
                ViewThatFits(in: .vertical) {
                    notice.fixedSize(horizontal: false, vertical: true)
                    ScrollView { notice }
                }.frame(maxHeight: 84, alignment: .topLeading)
            }
            HStack {
                if model.reviewing {
                    Button("선택으로 돌아가기") { model.back() }.keyboardShortcut(.cancelAction)
                    Spacer()
                    Button("설치 및 저장 승인…") { model.confirmInstall = true }
                        .buttonStyle(.borderedProminent).disabled(!model.canApprove)
                        .confirmationDialog("\(name(model.target))에 설치하고 선택을 저장할까요?", isPresented: $model.confirmInstall, titleVisibility: .visible) {
                            Button("승인하고 설치") { model.run(.apply) }
                            Button("취소", role: .cancel) {}
                        } message: { Text("미리 본 계획을 실행합니다. 설치 중에는 취소할 수 없습니다.") }
                } else {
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
                }
            }.disabled(model.busy)
        }.padding(16)
    }

    private var notice: some View {
        WBNotice(model.message, symbol: model.warning ? "exclamationmark.triangle" : "info.circle",
                 tint: model.warning ? .orange : .primary)
            .frame(maxWidth: .infinity, alignment: .leading).textSelection(.enabled)
    }
}
