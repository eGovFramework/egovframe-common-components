import AppKit
import SwiftUI

struct NodeRestoreFlow {
    enum Kind: String, CaseIterable {
        case backup, restore, compare

        var title: String {
            switch self {
            case .backup: return "독립 백업"
            case .restore: return "격리 복원"
            case .compare: return "읽기 전용 대조"
            }
        }
    }

    struct Selection: Equatable {
        var kind: Kind = .backup
        var rehearsal = true
        var source: String?
        var destination: String?
    }

    struct Result: Decodable {
        let message: String
        let rows: [OperationItem]
        let token, backupID, path: String?
        let verified, rehearsal: Bool?
        var verifiedAt: Double?

        var hasDifferences: Bool {
            verified == false || rows.contains { $0.id == "modes" && $0.warning }
        }
    }

    struct Request {
        enum Action: String { case plan = "dr-plan", apply = "dr-apply", compare = "dr-compare" }
        let id = UUID()
        let action: Action
        let fields: [String: Any]
    }

    private(set) var selection = Selection()
    private(set) var pending: Request?
    private(set) var result: Result?
    private(set) var completed: Request.Action?
    private(set) var issue: String?
    private(set) var cancelled = false
    private(set) var unknown = false
    var acknowledged = false

    var canReview: Bool {
        guard pending == nil, completed != .apply, completed != .plan,
              let source = selection.source, let destination = selection.destination else { return false }
        return source != destination && (!unknown || selection.kind == .compare)
    }

    var canApply: Bool {
        pending == nil && !unknown && completed == .plan && acknowledged && result?.token?.isEmpty == false
    }

    mutating func select(_ value: Selection) {
        guard pending == nil, value != selection else { return }
        selection = value
        clearReview()
    }

    private mutating func clearReview() {
        acknowledged = false
        result = nil
        completed = nil
        issue = nil
        cancelled = false
    }

    mutating func cancelReview() {
        guard pending?.action == .plan || completed == .plan else { return }
        pending = nil
        clearReview()
        cancelled = true
    }

    mutating func begin(applying: Bool = false) -> Request? {
        guard applying ? canApply : canReview,
              let source = selection.source, let destination = selection.destination else { return nil }
        var fields: [String: Any] = ["source": source, "destination": destination]
        let action: Request.Action
        if selection.kind == .compare {
            action = .compare
        } else {
            fields["kind"] = selection.kind.rawValue
            fields["rehearsal"] = selection.rehearsal
            action = applying ? .apply : .plan
            if applying {
                fields["token"] = result?.token
                fields["confirmed"] = true
            }
        }
        clearReview()
        pending = Request(action: action, fields: fields)
        return pending
    }

    mutating func finish(_ request: Request, _ response: Result?, error: Error? = nil) {
        guard pending?.id == request.id else { return }
        pending = nil
        guard let response else {
            if request.action == .apply { unknown = true }
            if let failure = error as NSError?, failure.domain == "MARU" {
                issue = failure.localizedDescription
            } else {
                issue = "응답을 확인하지 못했습니다. 선택한 폴더와 접근 권한을 확인하세요."
            }
            return
        }
        result = response
        completed = request.action
        if request.action == .plan && response.token?.isEmpty != false {
            issue = "승인할 수 없는 계획입니다. 검토를 취소하고 조건을 확인하세요."
        } else if request.action == .apply && response.verified != true {
            unknown = true
        }
    }

    var nextSelection: Selection? {
        guard completed == .apply, !unknown, let path = result?.path, path.hasPrefix("/") else { return nil }
        if selection.kind == .backup {
            return Selection(kind: .restore, rehearsal: selection.rehearsal, source: path)
        }
        return Selection(kind: .compare, rehearsal: selection.rehearsal, source: selection.source, destination: path)
    }
}

struct NodeRestoreView: View {
    @Environment(\.dismiss) private var dismiss
    @ViewState private var flow = NodeRestoreFlow()
    private var selection: NodeRestoreFlow.Selection { flow.selection }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("새 기기에 서비스 복구").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction).disabled(flow.pending != nil)
            }
            WBNotice("서비스 자료만 다룹니다. 파일 대조는 제품별 복구 시험이나 쓰기 전환 승인이 아닙니다. 서비스와 예약은 시작하지 않습니다.")
            if let result = flow.result {
                if result.hasDifferences { SecurityWarning(result.message) }
                else { WBNotice(result.message) }
            }
            if flow.unknown {
                SecurityWarning("실행 결과 불명 · 재실행하지 마세요. 양쪽 쓰기를 중지한 채 담당자와 작업 기록 및 생성된 사본을 대조하세요. 이미 반영된 변경은 취소되지 않습니다.")
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 14) {
                    inputs.disabled(flow.pending != nil)
                    if flow.cancelled { WBNotice("계획 검토를 취소했습니다. 백업이나 복원을 요청하지 않았습니다.") }
                    if let issue = flow.issue { SecurityWarning(issue) }
                    if let result = flow.result { report(result) }
                    controls
                }.frame(maxWidth: .infinity, alignment: .leading).padding(4)
            }
        }.padding().frame(minWidth: 580, idealWidth: 660, minHeight: 440, idealHeight: 580)
        .interactiveDismissDisabled(flow.pending != nil)
    }

    @ViewBuilder private var inputs: some View {
        Picker("작업", selection: Binding(get: { selection.kind }, set: { kind in
            flow.select(.init(kind: kind, rehearsal: selection.rehearsal))
        })) {
            ForEach(NodeRestoreFlow.Kind.allCases, id: \.self) { kind in Text(kind.title).tag(kind) }
        }.pickerStyle(.segmented)
        if selection.kind == .compare {
            WBNotice("백업 세대와 복원된 폴더 또는 같은 시점의 내보내기 폴더를 읽기 전용으로 대조합니다.")
        } else {
            Toggle("연습용 합성 자료만 사용", isOn: Binding(get: { selection.rehearsal }, set: { rehearsal in
                flow.select(.init(kind: selection.kind, rehearsal: rehearsal))
            }))
            if selection.rehearsal {
                SecurityWarning("연습도 실제 파일을 만듭니다. 같은 디스크를 쓸 수 있지만 운영 복구 증거로 인정되지 않습니다.")
            } else {
                SecurityWarning("실제 자료 · 내보내기와 격리 복원은 로컬 APFS, 백업은 다른 물리 디스크의 암호화된 외장 APFS를 사용하세요. 복호화 수단은 별도 보관하세요.")
            }
            WBNotice(selection.kind == .backup
                ? "양쪽 서비스의 쓰기와 예약을 함께 멈춘 뒤 같은 시점에 내보낸 폴더를 선택하세요. 실행 중인 DB는 선택하지 마세요."
                : "백업을 만들 때와 같은 연습 설정을 선택하세요. 기존 운영 환경과 분리된 빈 복원 공간을 준비하세요.")
            WBNotice("대상은 새 하위 폴더를 만들 상위 폴더입니다. 기존 자료는 덮어쓰지 않습니다.")
        }
        folder(selection.kind == .backup ? "중지 후 내보낸 폴더" : "백업 세대 폴더", \.source)
        folder(selection.kind == .compare ? "복원 또는 내보내기 폴더" : "대상 상위 폴더", \.destination)
        if let source = selection.source, source == selection.destination {
            SecurityWarning("서로 다른 두 폴더를 선택하세요.")
        }
    }

    private func folder(_ title: String, _ key: WritableKeyPath<NodeRestoreFlow.Selection, String?>) -> some View {
        let selected = selection[keyPath: key] != nil
        return HStack {
            Text(title)
            Spacer()
            Text(selected ? "선택됨" : "미선택").foregroundStyle(.secondary)
            Button(selected ? "다시 선택…" : "선택…") {
                let panel = NSOpenPanel()
                panel.message = title
                panel.canChooseFiles = false
                panel.canChooseDirectories = true
                panel.canCreateDirectories = false
                panel.resolvesAliases = false
                guard panel.runModal() == .OK, let url = panel.url else { return }
                var updated = selection
                updated[keyPath: key] = url.path
                flow.select(updated)
            }.accessibilityLabel("\(title) \(selected ? "다시 선택" : "선택")")
        }
    }

    @ViewBuilder private func report(_ result: NodeRestoreFlow.Result) -> some View {
        Divider()
        Text(flow.completed == .plan ? "실행 전 검토" : "\(selection.kind.title) 결과").font(.headline).accessibilityAddTraits(.isHeader)
        if let id = result.backupID { LabeledContent("백업 세대", value: id).textSelection(.enabled) }
        if flow.completed != .plan {
            switch result.rehearsal {
            case true?: SecurityWarning("연습 사본 · 실제 복구 증거가 아닙니다.")
            case false?: WBNotice("실제 사본 · 파일 수준의 검증입니다. 서비스 동작과 접근 권한은 따로 확인하세요.")
            case nil: SecurityWarning("연습 여부 미확인 · 실제 복구 증거로 사용하지 마세요.")
            }
            if result.verified == true {
                if let time = result.verifiedAt {
                    LabeledContent("파일 내용·목록 검증 시각", value: Date(timeIntervalSince1970: time).formatted())
                }
            } else {
                SecurityWarning("파일 내용·목록의 일치를 확인하지 못했습니다. 다음 단계로 진행하지 마세요.")
            }
        }
        ForEach(result.rows) { row in
            VStack(alignment: .leading, spacing: 4) {
                Text("\(row.title) · \(row.status)").font(.headline)
                if row.warning { SecurityWarning(row.detail) }
                else { Text(verbatim: row.detail).foregroundStyle(.secondary) }
            }.accessibilityElement(children: .combine)
        }
    }

    @ViewBuilder private var controls: some View {
        if let request = flow.pending {
            if request.action == .apply {
                ProgressView("\(selection.kind.title) 실행 중 · 시작한 작업은 취소할 수 없습니다.").controlSize(.small)
            } else {
                HStack {
                    ProgressView(request.action == .plan ? "계획 확인 중…" : "대조 중…").controlSize(.small)
                    if request.action == .plan { Button("검토 취소") { flow.cancelReview() } }
                }
            }
        } else if flow.completed == .plan {
            Toggle("자격 증명·승인·진행 중 작업·세션을 제외하고, 저장 공간을 격리했으며 네트워크와 예약 실행을 차단했습니다.", isOn: $flow.acknowledged)
                .fixedSize(horizontal: false, vertical: true)
            HStack {
                Button("검토 취소") { flow.cancelReview() }
                Button("\(selection.kind.title) 승인 및 실행") { submit(applying: true) }
                    .buttonStyle(.borderedProminent).disabled(!flow.canApply)
            }
        } else if let next = flow.nextSelection {
            Button("\(next.kind.title) 준비") { flow.select(next) }
        } else if flow.completed != .apply {
            Button(selection.kind == .compare ? "읽기 전용 대조" : "\(selection.kind.title) 계획 검토") { submit() }
                .disabled(!flow.canReview)
        }
    }

    private func submit(applying: Bool = false) {
        guard let request = flow.begin(applying: applying) else { return }
        Task { @MainActor in
            do {
                let reply = try await NodeClient.request(request.action.rawValue, request.fields, as: NodeRestoreFlow.Result.self)
                flow.finish(request, reply)
            } catch {
                flow.finish(request, nil, error: error)
            }
        }
    }
}
