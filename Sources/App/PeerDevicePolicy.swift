import SwiftUI

// Only the policy belongs to this edit. A new connection timestamp, profile or nickname
// must not be rolled back when an older sheet saves.
struct PeerDevicePolicy: Equatable {
    var automatic: Bool
    var automaticReceive: Bool
    var mode: String {
        var labels = [String]()
        if direction.canSend { labels.append(automatic ? "자동 송신" : "수동 송신") }
        if direction.canReceive { labels.append(automaticReceive ? "자동 수신" : "수동 수신") }
        return labels.joined(separator: " · ")
    }
    var configurations: Bool
    var metadata: Bool
    var direction: PeerDirection
    var scope: PeerScope

    init(_ device: PeerDevice) {
        automatic = device.automatic
        automaticReceive = device.receivesAutomatically
        configurations = device.configurations
        metadata = device.metadata
        direction = device.direction
        scope = device.scope
    }

    var hasSharing: Bool { configurations || metadata || !scope.sprints.isEmpty || !scope.notes.isEmpty }

    mutating func select(_ sprint: UUID, enabled: Bool, notes: [SprintNote]) {
        if enabled { scope.sprints.insert(sprint) }
        else {
            scope.sprints.remove(sprint)
            for note in notes where note.sprintID == sprint { scope.notes.remove(note.id) }
            if scope.sprints.isEmpty { scope.blocks = false }
        }
    }

    func applying(to current: PeerDevice, original: PeerDevice) throws -> PeerDevice {
        guard current.id == original.id, PeerDevicePolicy(current) == PeerDevicePolicy(original) else {
            throw SprintIssue("공유 설정이나 프로젝트 연결이 변경되었습니다. 닫고 다시 검토하세요.")
        }
        var revised = current
        revised.automatic = automatic
        revised.automaticReceive = automaticReceive
        revised.configurations = configurations
        revised.metadata = metadata
        revised.direction = direction
        revised.scope = scope
        return revised
    }
}

@MainActor struct PeerDevicePolicyEditor: View {
    @ObservedObject var sync: PeerSync
    @ObservedObject var store: SprintStore
    let original: PeerDevice
    let offer: PeerOffer?
    @Environment(\.dismiss) private var dismiss
    @ViewState private var draft: PeerDevicePolicy
    @ViewState private var review: [PeerRecord]?
    @ViewState private var error = ""

    init(sync: PeerSync, store: SprintStore, device: PeerDevice, offer: PeerOffer? = nil) {
        self.sync = sync
        self.store = store
        self.original = device
        self.offer = offer
        var policy = PeerDevicePolicy(device)
        if let offer {
            policy.scope.sprints.insert(offer.sprint)
            if offer.isNote { policy.scope.notes.insert(offer.id) }
        }
        _draft = ViewState(initialValue: policy)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Label(review == nil ? "공유 설정 · \(original.name)" : "공유 범위 확인 · \(original.name)", systemImage: "lock.shield")
                .font(.title3.bold()).lineLimit(2)
            Text(verbatim: original.id).font(.caption.monospaced()).textSelection(.enabled)
            PeerScrollView {
                if let review { preview(review) }
                else { policy; sprintPicker; notePicker }
            }.id(review != nil)
            if !error.isEmpty { WBNotice(error, symbol: "exclamationmark.triangle", tint: .orange) }
            HStack {
                Button("취소", role: .cancel) { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if review != nil {
                    Button("다시 선택") { review = nil; error = "" }
                    Button(draft.hasSharing ? "공유 허용" : "공유 해제") { save() }.buttonStyle(.borderedProminent)
                } else {
                    Button("범위 검토") { prepare() }.buttonStyle(.borderedProminent)
                        .disabled(!includesOffer || draft == PeerDevicePolicy(original))
                }
            }
        }.padding(20).frame(width: 580, height: 580)
    }

    private var includesOffer: Bool {
        guard let offer else { return true }
        return draft.direction.canReceive && draft.scope.sprints.contains(offer.sprint)
            && (!offer.isNote || draft.scope.notes.contains(offer.id))
    }

    private var policy: some View {
        Section("이 Mac 기준") {
            if let offer {
                Text("받은 요청 · \(offer.isNote ? "노트와 상위 스프린트" : "스프린트")")
                Text(offer.id.uuidString).font(.caption.monospaced()).textSelection(.enabled)
                WBNotice("받기 권한이 필요합니다. 양방향은 이 Mac의 같은 범위도 보냅니다. 수신만 원하면 ‘받기만’을 선택하세요.")
            }
            Picker("방향", selection: $draft.direction) {
                ForEach(PeerDirection.allCases, id: \.self) { Text($0.rawValue) }
            }.pickerStyle(.segmented)
            if draft.direction.canSend { Toggle("자동 송신", isOn: $draft.automatic) }
            if draft.direction.canReceive {
                Toggle("자동 수신", isOn: $draft.automaticReceive)
                if !draft.automaticReceive {
                    Text("받은 변경은 ‘지금 동기화’를 누를 때만 적용합니다. 연결이 끊기면 상대가 다시 보내야 합니다.").font(.caption)
                }
            }
            Toggle("기기 프로필 · 이름, 유형, 역할, 태그, 아이콘, 색상, 메모", isOn: $draft.metadata)
            Toggle("개발 구성 · 매번 별도 전송 및 적용 승인", isOn: $draft.configurations)
            WBNotice("양쪽에서 모두 허용한 범위만 공유합니다. 역할은 분류용이며 원격 명령, 설치, 모델 전송 권한을 부여하지 않습니다.")
        }
    }

    private var sprintPicker: some View {
        Section("개인 스프린트 · \(draft.scope.sprints.count)개 선택") {
            WBNotice("선택한 스프린트와 그 안의 작업을 공유합니다. 프로젝트가 있는 작업은 이 기기의 개인 프로젝트 연결이 필요합니다.")
            ForEach(store.data.sprints) { sprint in
                let eligible = PeerMerge.eligible(sprint)
                Toggle(isOn: Binding(get: { draft.scope.sprints.contains(sprint.id) }, set: { enabled in
                    draft.select(sprint.id, enabled: enabled, notes: store.data.notes)
                })) {
                    Text(eligible ? sprint.title : "민감한 내용 또는 잘못된 기간 · 보내기 제외")
                    Text(sprint.id.uuidString).font(.caption.monospaced())
                }.disabled(!eligible && !draft.scope.sprints.contains(sprint.id))
            }
            let other = draft.scope.sprints.subtracting(store.data.sprints.map(\.id))
            if store.data.sprints.isEmpty && other.isEmpty { Text("스프린트가 없습니다.").foregroundStyle(.secondary) }
            ForEach(other.sorted { $0.uuidString < $1.uuidString }, id: \.self) { id in
                unmatched("로컬에 없는 스프린트", id: id) { draft.select(id, enabled: false, notes: store.data.notes) }
            }
            Toggle("선택한 스프린트의 시간 블록 · 받은 일정은 보기 전용", isOn: $draft.scope.blocks)
                .disabled(draft.scope.sprints.isEmpty)
        }
    }

    private var notePicker: some View {
        Section("노트·계획서 · \(draft.scope.notes.count)개 선택") {
            WBNotice("스프린트를 먼저 선택하세요. 승인한 문서의 확정본과 이후 확정 변경만 공유합니다. 초안, 외부 원본·발췌, 접근 불가, 민감한 내용, 연결되지 않은 프로젝트는 제외합니다.")
            ForEach(store.data.notes) { note in
                let eligible = PeerMerge.eligible(note, scope: draft.scope)
                Toggle(isOn: Binding(get: { draft.scope.notes.contains(note.id) }, set: { enabled in
                    if enabled { draft.scope.notes.insert(note.id) } else { draft.scope.notes.remove(note.id) }
                })) {
                    if eligible, let revision = note.revisions.last {
                        Text(revision.title.isEmpty ? "제목 없는 \(note.kind)" : revision.title)
                        Text(revision.created, style: .date)
                    } else {
                        Text(exclusion(note)).foregroundStyle(.secondary)
                    }
                    Text(note.id.uuidString).font(.caption.monospaced())
                }.disabled(!eligible && !draft.scope.notes.contains(note.id))
            }
            let other = draft.scope.notes.subtracting(store.data.notes.map(\.id))
            if store.data.notes.isEmpty && other.isEmpty { Text("확정한 문서가 없습니다.").foregroundStyle(.secondary) }
            ForEach(other.sorted { $0.uuidString < $1.uuidString }, id: \.self) { id in
                unmatched("로컬에 없는 노트", id: id) { draft.scope.notes.remove(id) }
            }
        }
    }

    private func exclusion(_ note: SprintNote) -> String {
        guard note.accessible else { return "접근 불가" }
        guard note.origin == nil, note.externalID == nil else { return "외부 자료 제외" }
        guard let parent = note.sprintID, draft.scope.sprints.contains(parent) else { return "공유 스프린트에 속하지 않음" }
        guard note.project.isEmpty || draft.scope.projects.values.contains(note.project) else { return "개인 프로젝트 연결 필요" }
        return "민감한 내용 또는 허용되지 않은 문서 형식·출처"
    }

    private func unmatched(_ title: String, id: UUID, remove: @escaping () -> Void) -> some View {
        HStack {
            VStack(alignment: .leading) {
                Text(title)
                Text(id.uuidString).font(.caption.monospaced()).textSelection(.enabled)
            }
            Spacer()
            Button("선택 해제", action: remove)
        }
    }

    @ViewBuilder private func preview(_ records: [PeerRecord]) -> some View {
        Section("승인 후 적용할 범위") {
            Text("\(draft.direction.rawValue) · \(draft.mode)")
            Text("프로필 \(draft.metadata ? "허용" : "차단") · 개발 구성 \(draft.configurations ? "개별 승인" : "차단")")
            Text("스프린트 \(draft.scope.sprints.count)개 · 문서 \(draft.scope.notes.count)개 · 시간 블록 \(draft.scope.blocks ? "포함" : "제외")")
            if original.paused { WBNotice("일시 정지 상태입니다. 다시 시작할 때 적용됩니다.") }
            if !draft.hasSharing { WBNotice("공유를 해제해도 이미 전달한 사본은 삭제되지 않습니다.") }
        }
        if draft.direction.canSend && !draft.scope.sprints.isEmpty {
            Section("현재 보낼 수 있는 작업 자료 · \(records.count)건") {
                let counts = records.reduce(into: [PeerRecord.Kind: Int]()) { $0[$1.kind, default: 0] += 1 }
                Text("스프린트 \(counts[.sprint, default: 0]) · 작업 \(counts[.task, default: 0]) · 문서 \(counts[.note, default: 0]) · 일정 \(counts[.block, default: 0])")
                WBNotice("제목, 목표, 일정·시간대, 작업 기준·다음 단계·완료 여부, 연결한 프로젝트 ID를 포함합니다. 선택한 문서는 본문·분류·태그도 보냅니다. 민감한 내용, 외부 자료, 매핑이 없는 작업, 로컬 경로, 계정·실행 정보는 제외합니다.")
                ForEach(records) { record in
                    VStack(alignment: .leading) {
                        Text(verbatim: record.fields["title"] ?? "시간 블록").lineLimit(2)
                        Text(record.id.uuidString).font(.caption.monospaced()).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }

    private func exports() throws -> [PeerRecord] {
        draft.direction.canSend ? try PeerMerge.export(store.data, scope: draft.scope) : []
    }

    private func prepare() {
        do { review = try exports(); error = "" }
        catch { self.error = error.localizedDescription }
    }

    private func save() {
        do {
            guard let current = sync.peers.first(where: { $0.id == original.id }),
                  offer.map({ sync.offers.contains($0) }) ?? true,
                  try exports() == review else {
                throw SprintIssue("기기, 요청 또는 전송 자료가 변경되었습니다. 다시 검토하세요.")
            }
            try sync.save(draft.applying(to: current, original: original))
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}
