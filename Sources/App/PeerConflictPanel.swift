import SwiftUI

private extension PeerConflict {
    var record: PeerRecord? { local ?? remote ?? base }

    var heading: String {
        guard let record else { return "삭제 충돌" }
        let kind: String
        switch record.kind {
        case .sprint: kind = "스프린트"
        case .task: kind = "작업"
        case .note: kind = "노트·계획서"
        case .block: kind = "시간 블록"
        case .device: kind = "기기"
        }
        let title = record.fields["title"] ?? record.fields["name"] ?? ""
        let subtitle = title.isEmpty ? String(record.id.uuidString.prefix(8)) : String(title.prefix(80))
        return "\(kind) · \(subtitle)"
    }

    var keys: [String] {
        let fields = [local, remote, base].compactMap { $0 }.reduce(into: Set<String>()) { $0.formUnion($1.fields.keys) }
        return fields.sorted { a, b in
            let sameA = local?.fields[a] == remote?.fields[a], sameB = local?.fields[b] == remote?.fields[b]
            return sameA == sameB ? a < b : !sameA
        }
    }
}

private let fieldNames = ["title": "제목", "goal": "목표", "start": "시작", "end": "종료", "zone": "시간대",
                          "criteria": "완료 조건", "next": "다음 작업", "status": "상태", "project": "프로젝트",
                          "kind": "종류", "body": "본문", "tags": "태그", "taskID": "연결 작업", "seriesID": "반복 그룹",
                          "name": "기기 이름", "category": "유형", "roles": "역할", "memo": "메모", "icon": "아이콘", "color": "색상"]

struct PeerConflictPanel: View {
    @ObservedObject var sync: PeerSync
    @ViewState private var selection: PeerConflict?
    @ViewState private var deferred = Set<UUID>()

    var body: some View {
        PeerScrollView {
            if sync.conflicts.isEmpty {
                Label("해결할 충돌이 없습니다.", systemImage: "checkmark.circle")
            } else {
                Text("양쪽 원본을 비교한 뒤 결정하세요. 보류한 항목은 해결할 때까지 수신함에 남습니다.")
                    .foregroundStyle(.secondary)
                group("검토 대기", deferred: false)
                group("나중에 검토", deferred: true)
            }
        }
        .sheet(item: $selection) { item in
            PeerConflictEditor(sync: sync, conflict: item) { deferred.insert(item.id) }
        }
    }

    @ViewBuilder private func group(_ title: String, deferred isDeferred: Bool) -> some View {
        let items = sync.conflicts.filter { deferred.contains($0.id) == isDeferred }
        if !items.isEmpty {
            Section {
                ForEach(items) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(verbatim: item.heading).font(.headline).lineLimit(2)
                            Text(verbatim: item.reason)
                            Text(verbatim: "\(sync.name(item.peer)) · \(item.date.formatted())").foregroundStyle(.secondary)
                        }
                        Spacer()
                        Button("비교·해결…") { selection = item }
                    }
                }
            } header: {
                WBSectionTitle("\(title) · \(items.count)건", symbol: "arrow.triangle.branch")
            }
        }
    }
}

private struct PeerConflictEditor: View {
    @ObservedObject var sync: PeerSync
    let conflict: PeerConflict
    let postpone: () -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var draft: PeerRecord?
    @ViewState private var confirmation: Decision?
    @ViewState private var notice = ""
    @ViewState private var showEqual = false

    private enum Decision: String, Identifiable {
        case local = "이 Mac 유지", remote = "원격 선택", copy = "사본으로 보관", manual = "편집본으로 해결", later = "나중에 검토"
        var id: String { rawValue }
    }

    init(sync: PeerSync, conflict: PeerConflict, postpone: @escaping () -> Void) {
        self.sync = sync
        self.conflict = conflict
        self.postpone = postpone
        _draft = ViewState(initialValue: conflict.local ?? conflict.remote)
    }

    private var current: Bool { sync.conflicts.contains(conflict) }
    private var changed: Bool { draft != (conflict.local ?? conflict.remote) }
    private var canEdit: Bool { draft != nil && draft?.kind != .device }
    private var canCopy: Bool {
        guard let remote = conflict.remote else { return false }
        return [.sprint, .task, .note].contains(remote.kind)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text(verbatim: conflict.heading).font(.title2).lineLimit(2)
            Text(verbatim: "\(sync.name(conflict.peer)) · \(conflict.reason)")
            if !current { Text("충돌 내용이 달라졌습니다. 다시 열어 비교하세요.").foregroundStyle(.orange) }
            PeerScrollView {
                Section("버전 비교") {
                    if conflict.base == nil { Text("공통 기준 없음 · 수정 시각으로 우선순위를 정하지 않습니다.") }
                    if conflict.local == nil { Text("이 Mac · 삭제 또는 항목 없음").foregroundStyle(.orange) }
                    if conflict.remote == nil { Text("원격 · 삭제 또는 항목 없음").foregroundStyle(.orange) }
                    if canEdit { Text("편집본은 이 Mac의 값에서 시작합니다. 로컬 항목이 없으면 원격 값에서 시작합니다.").foregroundStyle(.secondary) }
                    Toggle("양쪽이 같은 항목도 표시", isOn: $showEqual)
                }
                ForEach(conflict.keys, id: \.self) { key in
                    if showEqual || conflict.local?.fields[key] != conflict.remote?.fields[key] || draft?.fields[key] != (conflict.local ?? conflict.remote)?.fields[key] {
                        comparison(key)
                    }
                }
                if canEdit {
                    PeerConflictAssistant(sync: sync, conflict: conflict, fieldNames: fieldNames, draft: $draft)
                }
            }
            .buttonStyle(.bordered)
            .disabled(!current)
            if !notice.isEmpty { Text(verbatim: notice).foregroundStyle(.orange).textSelection(.enabled) }
            HStack {
                Button("나중에 검토") {
                    if changed { confirmation = .later } else { postpone(); dismiss() }
                }.keyboardShortcut(.cancelAction)
                Spacer()
                Group {
                    Button("이 Mac 유지") { confirmation = .local }
                    Button("원격 선택") { confirmation = .remote }
                    if canCopy { Button("사본으로 보관") { confirmation = .copy } }
                    if canEdit { Button("편집본으로 해결") { confirmation = .manual }.disabled(!changed) }
                }.disabled(!current)
            }
        }
        .padding().frame(minWidth: 690, idealWidth: 810, minHeight: 500, idealHeight: 680)
        .interactiveDismissDisabled(changed)
        .alert(item: $confirmation) { decision in
            Alert(title: Text(decision.rawValue), message: Text(verbatim: explanation(decision)),
                  primaryButton: .default(Text(decision == .later ? "편집 취소 후 보류" : "결정 적용")) { apply(decision) },
                  secondaryButton: .cancel(Text("취소")))
        }
    }

    private func explanation(_ action: Decision) -> String {
        let message: String
        switch action {
        case .later: return "저장하지 않은 편집본은 사라지고 양쪽 원본은 해결 대기로 남습니다."
        case .local: message = conflict.local == nil ? "이 Mac의 삭제를 선택합니다." : "원격 변경 대신 이 Mac의 원본을 유지합니다."
        case .remote: message = conflict.remote == nil ? "원격 삭제를 선택합니다." : "이 Mac의 항목을 원격 원본으로 바꿉니다."
        case .copy: message = "이 Mac의 상태를 유지하고 원격 항목을 별도 사본으로 보관합니다."
        case .manual: message = "화면에 표시한 편집본으로 결정합니다. 모델 제안도 편집본에 옮긴 내용만 반영됩니다."
        }
        return message + "\n해결 결과는 동기화 대상이 됩니다." + (changed && action != .manual ? " 편집본은 버립니다." : "")
    }

    private func apply(_ action: Decision) {
        if action == .later { postpone(); dismiss(); return }
        guard current else { return }
        do {
            let choice: PeerChoice
            switch action {
            case .local: choice = .local
            case .remote: choice = .remote
            case .copy: choice = .copy
            case .manual:
                guard let draft else { return }
                try PeerMerge.validate(draft)
                choice = .manual(draft)
            case .later: return
            }
            try sync.resolve(conflict, choice: choice)
            dismiss()
        } catch { notice = error.localizedDescription }
    }

    @ViewBuilder private func comparison(_ key: String) -> some View {
        let name = fieldNames[key] ?? key
        Section(name) {
            if let base = conflict.base { version("공통 기준", base, key) }
            if let local = conflict.local { version("이 Mac", local, key) }
            if let remote = conflict.remote { version("원격", remote, key) }
            if canEdit, draft?.fields[key] != nil {
                let value = Binding(get: { draft?.fields[key] ?? "" }, set: { draft?.fields[key] = $0 })
                switch key {
                case "title", "goal", "body", "next", "criteria", "tags", "zone":
                    if key == "tags" { Text("태그는 문자열 목록으로 입력하세요. 예: [\"기획\",\"긴급\"]").font(.caption) }
                    TextField("편집본 · \(name)", text: value, axis: .vertical).lineLimit(1...12).textFieldStyle(.roundedBorder)
                case "status":
                    let statuses = draft?.kind == .block ? ["예약", "완료", "취소", "건너뜀"] : ["대기", "완료"]
                    Picker("편집본 · 상태", selection: value) { ForEach(statuses, id: \.self) { Text($0) } }
                case "kind":
                    Picker("편집본 · 종류", selection: value) { ForEach(["메모", "계획서", "결정", "질문"], id: \.self) { Text($0) } }
                case "start", "end":
                    if let date = try? PeerMerge.date(value.wrappedValue) {
                        DatePicker("편집본 · \(name)", selection: Binding(get: { date },
                            set: { value.wrappedValue = String($0.timeIntervalSince1970) }))
                            .environment(\.timeZone, TimeZone(identifier: draft?.fields["zone"] ?? "") ?? .current)
                    }
                default: EmptyView()
                }
            }
        }
    }

    private func version(_ label: String, _ record: PeerRecord, _ key: String) -> some View {
        let text = record.fields[key]
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(label).font(.headline)
                Spacer()
                if canEdit, let text, ["title", "goal", "body", "next", "criteria", "tags", "zone", "start", "end", "kind", "status"].contains(key) {
                    Button("편집본에 사용") { draft?.fields[key] = text }.disabled(draft?.fields[key] == text)
                }
            }
            if ["start", "end"].contains(key), let date = try? PeerMerge.date(text) {
                let zone = TimeZone(identifier: record.fields["zone"] ?? "") ?? .current
                Text(date, format: .dateTime.year().month().day().hour().minute().second().timeZone())
                    .environment(\.timeZone, zone).textSelection(.enabled)
            } else {
                Text(verbatim: text.map { $0.isEmpty ? "(빈 값)" : $0 } ?? "(없음)").textSelection(.enabled)
            }
        }.padding(.vertical, 3)
    }
}
