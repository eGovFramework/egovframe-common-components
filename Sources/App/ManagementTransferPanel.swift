import SwiftUI
import UniformTypeIdentifiers

private typealias TransferPreference = ManagementTransfer.Preference

private struct TransferReview: Identifiable {
    let id = UUID()
    let plan: InstallPlan
    let local: [TransferPreference]
    let imported: ManagementTransfer?
    let destination: PeerDevice?
    let received: PeerManifest?
    let changes: [MacChange]

    @MainActor init(plan: InstallPlan, imported: ManagementTransfer? = nil, destination: PeerDevice? = nil, received: PeerManifest? = nil) {
        self.plan = plan
        self.imported = imported
        self.destination = destination
        self.received = received
        local = TransferPreference.Key.allCases.compactMap { key in
            TransferPreference(id: key, current: try? MacPreferencesSystem.shared.read(key.setting).get())
        }
        changes = received == nil ? [] : (imported?.proposedChanges(local: local) ?? [])
    }
}

@MainActor struct PeerTransferPanel: View {
    @ObservedObject var sync: PeerSync
    @ObservedObject var ops: Operations
    let navigate: (Int) -> Void

    @Environment(\.scenePhase) private var phase

    var body: some View {
        PeerScrollView {
            ManagementTransferPanel(ops: ops, navigate: navigate, sync: sync, standalone: true)
        }
        .onAppear {
            if ops.plan?.profile != ops.profile && !ops.busy { ops.load() }
        }
        .task(id: phase == .active && ops.plan?.changing == true && !ops.busy) {
            if phase == .active && ops.plan?.changing == true && !ops.busy { await ops.watchChanges() }
        }
    }
}

@MainActor struct ManagementTransferPanel: View {
    @ObservedObject var ops: Operations
    let navigate: (Int) -> Void
    @ObservedObject var sync: PeerSync = .shared
    var standalone = false
    @ViewState private var review: TransferReview?
    @ViewState private var notice = ""
    @ViewState private var reading = false
    @ViewState private var discard: PeerManifest?

    private var ready: Bool {
        !ops.busy && ops.error.isEmpty && ops.plan?.profile == ops.profile && ops.plan?.changing != true && !reading
    }

    var body: some View {
        Section("새 Mac으로 구성 이전") {
            Text("현재 설치 프로필의 도구 이름·버전과 선택한 Finder·Dock 설정만 이전합니다. 비교만으로 설치하거나 설정을 변경하지 않습니다.")
                .font(.callout).foregroundStyle(.secondary)
            if ops.busy && ops.plan == nil {
                WBLoading("설치 목록 확인 중…")
            } else if let plan = ops.plan, plan.profile == ops.profile, ops.error.isEmpty {
                HStack {
                    Button("파일로 내보낼 구성 검토…") {
                        notice = ""
                        review = TransferReview(plan: plan)
                    }
                    Button("파일 가져와서 비교…") { open(plan) }
                    if reading { ProgressView().controlSize(.small) }
                }.disabled(ops.busy || plan.changing == true || reading)
            } else {
                Text("개발 환경에서 설치 목록을 먼저 확인하세요.")
                Button("개발 환경 열기") { navigate(10) }
            }
            if !notice.isEmpty { Text(notice) }
            deviceTransfer
        }
        .sheet(item: $review) { item in
            TransferSheet(ops: ops, sync: sync, review: item, notice: $notice, navigate: navigate)
        }
        .confirmationDialog("받은 구성을 삭제할까요?", isPresented: Binding(
            get: { discard != nil }, set: { if !$0 { discard = nil } }
        ), presenting: discard) { item in
            Button("이 Mac에서 삭제", role: .destructive) {
                do {
                    try sync.discard(item)
                    notice = "받은 구성을 삭제했습니다."
                } catch { notice = "받은 구성을 삭제하지 못했습니다." }
            }
            Button("취소", role: .cancel) {}
        } message: { item in
            Text("\(sync.name(item.peer))에서 받은 목록만 삭제합니다. 이미 적용한 설정과 설치한 도구는 유지됩니다.")
        }
    }

    @ViewBuilder private var deviceTransfer: some View {
        HStack {
            Text("연결된 Mac으로 보내기").font(.headline)
            Spacer()
            if !standalone {
                Button("WorkBench 기기 열기") { navigate(WorkPage.peers.rawValue) }
            }
        }
        let destinations = sync.peers.filter { $0.configurations && $0.direction.canSend }
        if destinations.isEmpty {
            Text("WorkBench 기기에서 구성 보내기를 허용하세요. 상대 Mac도 받기를 허용해야 합니다.").foregroundStyle(.secondary)
        }
        ForEach(destinations) { device in
            HStack {
                Text("\(device.name) · \(String(device.id.prefix(8)))")
                Spacer()
                if device.paused { Text("일시 정지") }
                else if !sync.connected.contains(device.id) { Text("오프라인") }
                Button("보낼 구성 선택…") {
                    guard let plan = ops.plan, ready else { return }
                    notice = ""
                    review = TransferReview(plan: plan, destination: device)
                }.disabled(!ready || device.paused || !sync.connected.contains(device.id))
            }
        }
        Text("받은 구성 · \(sync.inbox.count)건").font(.headline)
        ForEach(sync.inbox) { item in
            HStack {
                VStack(alignment: .leading) {
                    Text("\(sync.name(item.peer)) · \(String(item.peer.prefix(8)))")
                    Text("\(item.date.formatted()) · \(String(item.id.uuidString.prefix(8)))")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("비교…") {
                    guard let plan = ops.plan, ready else { return }
                    do {
                        let document = try ManagementTransfer.decode(item.data)
                        notice = ""
                        review = TransferReview(plan: plan, imported: document, received: item)
                    } catch { notice = "올바른 WorkBench 구성이 아닙니다. 상대에게 다시 보내도록 요청하세요." }
                }.disabled(!ready)
                Button("삭제…", role: .destructive) { discard = item }
            }
        }
    }

    private func open(_ plan: InstallPlan) {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        panel.resolvesAliases = false
        guard panel.runModal() == .OK, let url = panel.url else { return }
        reading = true
        notice = ""
        Task {
            defer { reading = false }
            do {
                let document = try await Task.detached(priority: .utility) { try ManagementTransfer.read(url) }.value
                review = TransferReview(plan: plan, imported: document)
            } catch {
                notice = "이전 목록을 읽을 수 없습니다. WorkBench에서 내보낸 원본 JSON 파일(버전 1, 최대 64KB)을 선택하세요."
            }
        }
    }
}

@MainActor private struct TransferSheet: View {
    @ObservedObject var ops: Operations
    @ObservedObject var sync: PeerSync
    let review: TransferReview
    @Binding var notice: String
    let navigate: (Int) -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var selected = Set<TransferPreference.Key>()
    @ViewState private var tools = Set<String>()
    @ViewState private var preview: ChangeSet?
    @ViewState private var applied = false
    @ViewState private var error = ""
    @ViewState private var saving = false

    private var current: Bool {
        guard !ops.busy, ops.error.isEmpty, ops.plan?.changing != true,
              ops.profile == review.plan.profile, ops.plan?.token == review.plan.token else { return false }
        if let destination = review.destination {
            return sync.connected.contains(destination.id) && sync.peers.contains { destination.permitsTransfer(to: $0) }
        }
        if let item = review.received { return sync.inbox.contains(item) }
        return true
    }

    var body: some View {
        VStack(alignment: .leading) {
            Text(review.imported == nil ? "내보낼 구성 검토" : "이전 목록과 이 Mac 비교").font(.title2.bold())
            if let destination = review.destination {
                Text("받는 기기 · \(destination.name) · \(String(destination.id.prefix(8)))")
            } else if let item = review.received {
                Text("보낸 기기 · \(sync.name(item.peer)) · \(String(item.peer.prefix(8))) · \(item.date.formatted())")
            }
            Form {
                if let document = review.imported { comparison(document) }
                else { exportReview }
            }.formStyle(.grouped)
            if !current { Text("설치 목록, 연결 상태 또는 공유 범위가 변경되었습니다. 닫고 다시 검토하세요.") }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
            HStack {
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            }
        }.padding().frame(minWidth: 460, idealWidth: 580, minHeight: 380, idealHeight: 540)
            .disabled(saving).interactiveDismissDisabled(saving)
            .sheet(item: $preview, onDismiss: {
                if applied {
                    dismiss()
                    navigate(WorkPage.macPreferences.rawValue)
                }
            }) { batch in
                MacChangePreview(batch: batch) { confirmed in
                    guard current, let first = confirmed.changes.first else { return }
                    MacPreferencesStore.shared.focus(first.setting)
                    MacPreferencesStore.shared.apply(confirmed)
                    applied = true
                }
            }
    }

    @ViewBuilder private var exportReview: some View {
        let document = ManagementTransfer(rows: review.plan.rows, settings: review.local.filter { selected.contains($0.id) })
        Section("설치 확인된 도구 · \(document.tools.count)개") {
            if review.destination != nil && !document.tools.isEmpty {
                Button(tools.isEmpty ? "모두 선택" : "선택 해제") {
                    tools = tools.isEmpty ? Set(document.tools.map(\.id)) : []
                }
            }
            ForEach(document.tools) { tool in
                if review.destination != nil {
                    Toggle("\(tool.id) · \(tool.version ?? "버전 확인 불가")", isOn: selection($tools, tool.id))
                } else {
                    LabeledContent(tool.id, value: tool.version ?? "버전 확인 불가")
                }
            }
            Text("설치가 확인되지 않은 도구는 제외하고 버전을 확인하지 못하면 이름만 포함합니다. 경로·계정·인증 정보·설치 이력·작업 내용은 포함하지 않습니다.").font(.callout)
        }
        Section("함께 이전할 설정") {
            ForEach(TransferPreference.Key.allCases, id: \.self) { key in
                if let item = review.local.first(where: { $0.id == key }) {
                    Toggle(key.setting.descriptor.title + " · " + item.value.label, isOn: selection($selected, key))
                } else { LabeledContent(key.setting.descriptor.title, value: "확인 불가 · 제외") }
            }
        }
        if let destination = review.destination {
            Button("도구 \(tools.count)개 · 설정 \(selected.count)개 한 번 보내기") {
                guard current else { return }
                let chosen = ManagementTransfer(reviewing: review.plan.rows, local: review.local, tools: tools, settings: selected)
                do {
                    try sync.send(chosen.data(), to: destination.id)
                    notice = "\(destination.name)에 구성 전송을 요청했습니다. 결과는 동기화 기록에서 확인하세요."
                    dismiss()
                } catch { self.error = "구성을 보내지 못했습니다. 양쪽의 연결과 구성 공유 권한을 확인하세요." }
            }.disabled(!current || (tools.isEmpty && selected.isEmpty))
        } else {
            Button("JSON 파일 저장…") { save(document) }
                .disabled(!current || (document.tools.isEmpty && document.settings.isEmpty))
        }
    }

    private func selection<Key: Hashable>(_ values: Binding<Set<Key>>, _ key: Key) -> Binding<Bool> {
        Binding(get: { values.wrappedValue.contains(key) }, set: { include in
            if include { values.wrappedValue.insert(key) } else { values.wrappedValue.remove(key) }
        })
    }

    @ViewBuilder private func comparison(_ document: ManagementTransfer) -> some View {
        let differences = document.compare(with: review.plan.rows)
        let missing = differences.filter { $0.state == .missing }.map(\.id)
        Section("도구 · 이전 목록 → 이 Mac") {
            ForEach(differences) { row in
                let status = "\(row.source ?? "—") → \(row.current ?? "—") · \(row.state.rawValue)"
                if review.received != nil && row.state == .missing {
                    Toggle("\(row.id) · \(status)", isOn: selection($tools, row.id))
                } else { LabeledContent(row.id, value: status) }
            }
            Text("현재 프로필에서 설치할 수 있는 누락 도구만 선택합니다. 버전을 맞추거나 도구를 제거하지 않습니다. 실제 설치는 개발 환경에서 별도로 승인하세요.").font(.callout)
            if !missing.isEmpty {
                let handoff = review.received == nil ? missing : missing.filter { tools.contains($0) }
                let title = review.received == nil ? "누락 \(missing.count)개 선택하고 개발 환경 열기" :
                    "누락 \(missing.count)개 중 선택한 \(handoff.count)개로 개발 환경 열기"
                Button(title) {
                    guard current, !handoff.isEmpty else { return }
                    ops.prepare(review.plan.profile, handoff)
                    dismiss()
                    navigate(10)
                }.disabled(!current || handoff.isEmpty)
            }
        }
        if !document.settings.isEmpty {
            Section("설정 · 이전 목록 → 이 Mac") {
                ForEach(document.settings) { item in
                    let value = review.local.first { $0.id == item.id }?.value
                    let status = value == nil ? "확인 불가" : value == item.value ? "같음" : "다름"
                    let description = "\(item.value.label) → \(value?.label ?? "—") · \(status)"
                    if review.changes.contains(where: { $0.setting == item.id.setting }) {
                        Toggle("\(item.id.setting.descriptor.title) · \(description)", isOn: selection($selected, item.id))
                    } else {
                        LabeledContent(item.id.setting.descriptor.title, value: description)
                        if item.value == .systemDefault && value != item.value {
                            Text("다른 Mac의 기본값으로 이 Mac의 설정을 삭제하지 않습니다.").font(.callout)
                        }
                    }
                    Button(item.id.setting.descriptor.title + " 설정 열기") {
                        MacPreferencesStore.shared.focus(item.id.setting)
                        dismiss()
                        navigate(WorkPage.macPreferences.rawValue)
                    }
                }
                if !review.changes.isEmpty {
                    Button("선택한 설정 \(selected.count)개 변경 미리보기…") {
                        guard current else { return }
                        let changes = review.changes.filter { change in selected.contains { $0.setting == change.setting } }
                        if !changes.isEmpty { preview = ChangeSet(changes: changes) }
                    }.disabled(!current || selected.isEmpty)
                }
            }
        }
    }

    private func save(_ document: ManagementTransfer) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.json]
        panel.nameFieldStringValue = "WorkBench-v1.json"
        guard panel.runModal() == .OK, let url = panel.url, current else { return }
        saving = true
        Task {
            defer { saving = false }
            do {
                try await Task.detached(priority: .utility) { try document.data().write(to: url, options: .atomic) }.value
                notice = "이전 목록을 저장했습니다. 도구 \(document.tools.count)개 · 설정 \(document.settings.count)개"
                dismiss()
            } catch { self.error = "목록을 저장하지 못했습니다. 저장 위치와 쓰기 권한을 확인하세요." }
        }
    }
}
