import SwiftUI

@MainActor struct PeerDevicePanel: View {
    @ObservedObject var sync: PeerSync
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]
    @ViewState private var directory = PeerDeviceDirectory()
    @ViewState private var editingProfile: PeerProfile?
    private struct OfferReview: Identifiable {
        let device: PeerDevice
        let offer: PeerOffer
        var id: UUID { offer.id }
    }
    @ViewState private var reviewing: OfferReview?
    @ViewState private var declining: PeerOffer?

    var body: some View {
        PeerScrollView {
            Section {
                HStack {
                    WBIcon(sync.local.icon, tint: PeerProfile.tint(sync.local.color))
                    VStack(alignment: .leading) {
                        Text(verbatim: sync.local.name).font(.headline)
                        if !sync.localID.isEmpty {
                            Text(verbatim: sync.localID).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                    Spacer()
                    Button("프로필 편집") { editingProfile = sync.local }.fixedSize()
                }
                PeerDeviceTags(profile: sync.local)
            } header: { WBSectionTitle("이 Mac", symbol: "desktopcomputer") }
            PeerDeviceConnection(sync: sync)
            if !sync.offers.isEmpty { inbox }
            directorySections
            PeerDeviceHistory(sync: sync)
        }
        .sheet(item: $editingProfile) { profile in
            PeerProfileEditor(profile: profile) { edited in
                guard profile == sync.local else { throw SprintIssue("프로필이 변경되었습니다. 다시 열어 확인하세요.") }
                try sync.saveProfile(edited)
            }
        }
        .sheet(item: $reviewing) { request in
            PeerDevicePolicyEditor(sync: sync, store: store, device: request.device, offer: request.offer)
        }
        .confirmationDialog("공유 요청을 거절할까요?", isPresented: Binding(
            get: { declining != nil }, set: { if !$0 { declining = nil } }
        ), presenting: declining) { offer in
            Button("요청 거절", role: .destructive) { sync.decline(offer) }
            Button("취소", role: .cancel) {}
        } message: { offer in Text("\(sync.name(offer.peer)) · \(offer.id.uuidString)") }
    }

    private var inbox: some View {
        Section {
            WBNotice("아직 연결하지 않은 자료입니다. 상대 Mac에서 공유 ID를 확인한 뒤 받을 범위와 방향을 검토하세요.")
            ForEach(sync.offers) { offer in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(sync.name(offer.peer)) · \(offer.isNote ? "문서" : "스프린트")").font(.headline)
                        Text(offer.id.uuidString).font(.caption.monospaced()).textSelection(.enabled)
                        if offer.isNote {
                            Text("상위 스프린트 · \(offer.sprint.uuidString)").font(.caption).textSelection(.enabled)
                        }
                    }
                    Spacer()
                    Button("거절", role: .destructive) { declining = offer }.fixedSize()
                    if let peer = sync.peers.first(where: { $0.id == offer.peer }) {
                        Button("공유 검토") { reviewing = OfferReview(device: peer, offer: offer) }.fixedSize()
                    }
                }
            }
        } header: { WBSectionTitle("받은 공유 요청 · \(sync.offers.count)", symbol: "tray.and.arrow.down") }
    }

    @ViewBuilder private var directorySections: some View {
        let groups = directory.sections(sync.peers, connected: sync.connected)
        Section {
            if sync.peers.isEmpty {
                WBNotice("등록한 원격 Mac이 없습니다. ‘기기 찾기’로 두 기기를 등록하세요.")
            } else {
                PeerDeviceFilters(directory: $directory, tags: Set(sync.peers.flatMap { $0.profile?.tags ?? [] }).sorted())
                if groups.isEmpty { WBNotice("검색 조건에 맞는 기기가 없습니다.") }
            }
        } header: { WBSectionTitle("신뢰하는 원격 Mac · \(sync.peers.count)", symbol: "checkmark.shield") }
        ForEach(groups) { group in
            Section {
                ForEach(group.devices) { device in
                    PeerDeviceRow(sync: sync, store: store, device: device, projects: projects)
                }
            } header: {
                if directory.group != .none { Text(group.id ?? "미분류").font(.headline).accessibilityAddTraits(.isHeader) }
            }
        }
    }
}

@MainActor private struct PeerDeviceRow: View {
    @ObservedObject var sync: PeerSync
    let store: SprintStore
    let device: PeerDevice
    let projects: [Inventory.Project]
    @ViewState private var editingProfile: PeerProfile?
    @ViewState private var policy: PeerDevice?
    @ViewState private var mapping = false
    @ViewState private var editingName = false
    @ViewState private var nickname = ""
    @ViewState private var revoke = false
    @ViewState private var restoring = false
    @ViewState private var error = ""

    private var connected: Bool { sync.connected.contains(device.id) }
    private var sharing: Bool { PeerDevicePolicy(device).hasSharing }
    private var details: String {
        if !sharing { return "공유 없음" }
        var text = [device.direction.rawValue, PeerDevicePolicy(device).mode]
        if device.metadata { text.append("프로필") }
        if device.configurations { text.append("개발 구성") }
        if !device.scope.sprints.isEmpty { text.append("스프린트 \(device.scope.sprints.count)") }
        if !device.scope.notes.isEmpty { text.append("문서 \(device.scope.notes.count)") }
        if device.scope.blocks { text.append("시간 블록") }
        return text.joined(separator: " · ")
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            header
            if editingName { nameEditor }
            if let profile = device.profile { PeerDeviceTags(profile: profile) }
            else { Text("프로필을 주고받기 전에는 이 Mac의 별명과 즐겨찾기로 구분할 수 있습니다.").font(.callout).foregroundStyle(.secondary) }
            Text(details).font(.callout)
            timestamps
            ViewThatFits(in: .horizontal) {
                HStack { actions; Spacer(); more }
                VStack(alignment: .leading, spacing: 8) { actions; more }
            }
            if !error.isEmpty { WBNotice(error, symbol: "exclamationmark.triangle", tint: .orange) }
        }.padding(.vertical, 8)
        .sheet(item: $policy) { peer in PeerDevicePolicyEditor(sync: sync, store: store, device: peer) }
        .sheet(item: $editingProfile) { profile in
            PeerProfileEditor(profile: profile) { edited in
                guard let peer = sync.peers.first(where: { $0.id == device.id }), peer.profile == profile,
                      peer.metadata, peer.direction.canSend else {
                    throw SprintIssue("프로필 또는 공유 권한이 변경되었습니다. 다시 확인하세요.")
                }
                try sync.saveRemote(edited, peer: device.id)
            }
        }
        .sheet(isPresented: $mapping) {
            VStack(alignment: .leading) {
                Text("프로젝트 연결 · \(device.name)").font(.title3.bold())
                PeerScrollView { PeerMappingPanel(sync: sync, peerID: device.id, projects: projects) }
                HStack { Spacer(); Button("닫기") { mapping = false }.keyboardShortcut(.cancelAction) }
            }.padding(20).frame(width: 550, height: 470)
        }
        .confirmationDialog("\(device.name) 기기의 신뢰를 해제할까요?", isPresented: $revoke) {
            Button("신뢰 해제", role: .destructive) { sync.revoke(device.id) }
            Button("취소", role: .cancel) {}
        } message: {
            Text("이 기기와의 연결과 재시도를 중단하고 대기 중인 자료와 받은 구성·프로필·미러 사본을 지웁니다. 이미 전달한 사본과 이 Mac에 병합한 작업은 남습니다. 작업은 스프린트에서 별도로 휴지통에 넣으세요.")
        }
        .confirmationDialog("이 Mac의 작업을 복원할까요?", isPresented: $restoring) {
            Button("로컬 복원", role: .destructive) { sync.restore(device.id) }
            Button("취소", role: .cancel) {}
        } message: {
            Text("\(device.name)에서 변경을 받기 전의 최근 복원점으로 이 Mac의 작업을 되돌립니다. 이후 로컬 변경이 사라질 수 있으며 동기화는 일시 정지됩니다. 다시 시도와는 다른 작업입니다.")
        }
    }

    private var header: some View {
        HStack {
            WBIcon(device.profile?.icon ?? "desktopcomputer", tint: PeerProfile.tint(device.profile?.color ?? "indigo"))
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: device.name).font(.headline)
                if !device.nickname.isEmpty, let profile = device.profile { Text("원격 이름 · \(profile.name)").font(.caption) }
                if let status = device.status {
                    TimelineView(.periodic(from:.now,by:60)) { context in
                        let stale = context.date.timeIntervalSince(status.observed) > 900
                        Text("WorkBench \(status.version) · \(status.capabilities.map(\.rawValue).joined(separator:", ")) · \(stale ? "오래된 기록" : "확인") \(status.observed.formatted())")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                Text(verbatim: device.id).font(.caption.monospaced()).textSelection(.enabled)
            }
            Spacer()
            if device.paused { WBBadge("일시 정지", symbol: "pause", tint: .orange) }
            WBBadge(connected ? "연결됨" : "오프라인", symbol: connected ? "network" : "network.slash", tint: connected ? .green : .secondary)
            Button { update { $0.favorite.toggle() } } label: {
                Image(systemName: device.favorite ? "star.fill" : "star")
            }.buttonStyle(.plain).help(device.favorite ? "즐겨찾기 해제" : "즐겨찾기 추가")
                .accessibilityLabel(device.favorite ? "즐겨찾기 해제" : "즐겨찾기 추가")
        }
    }

    private var nameEditor: some View {
        HStack {
            TextField("이 Mac의 별명 · 비우면 원격 이름 사용", text: $nickname).textFieldStyle(.roundedBorder)
            Button("취소") { editingName = false }
            Button("저장") {
                update { $0.nickname = nickname.trimmingCharacters(in: .whitespacesAndNewlines) }
                if error.isEmpty { editingName = false }
            }
        }
    }

    private var timestamps: some View {
        let last = device.lastConnected?.formatted(date: .abbreviated, time: .shortened) ?? "없음"
        let synced = device.lastSync?.formatted(date: .abbreviated, time: .shortened) ?? "없음"
        let conflicts = sync.conflicts.lazy.filter { $0.peer == device.id }.count
        let pending = sync.pending[device.id] ?? 0
        let incoming = sync.incoming[device.id]?.items.count
        let progress = connected && !device.paused ? sync.progress[device.id] : nil
        let held = sync.held.contains(device.id)
        return VStack(alignment: .leading, spacing: 5) {
            Text("마지막 연결 \(last) · 마지막 송수신 \(synced)").font(.caption).foregroundStyle(.secondary)
            if let count = device.remoteConflicts, count > 0 {
                WBBadge("상대 기기에서 충돌 \(count)건 검토 중", symbol: "exclamationmark.triangle", tint: .orange)
            } else if device.lastSync != nil && device.remoteConflicts == nil {
                Text("상대 기기의 병합 결과 미확인").font(.caption).foregroundStyle(.secondary)
            } else if device.lastSync != nil && connected && conflicts == 0 && pending == 0 && incoming == nil && progress?.receive.active != true {
                Text("양쪽 충돌 없음").font(.caption).foregroundStyle(.secondary)
            }
            if let send = progress?.send, pending > 0 && (send.active || (send.remaining ?? 0) > 0) {
                PeerProgressRow(direction: send, sending: true, held: held)
            } else if pending > 0 {
                WBBadge(held ? "상대 수신 승인 대기" : "송신 대기 \(pending)건", symbol: "clock")
            } else if let send = progress?.send, send.completed > 0, send.remaining == 0 {
                PeerProgressRow(direction: send, sending: true)
            }
            if let incoming {
                WBBadge("수신 대기 \(incoming)건 · 지금 동기화로 적용", symbol: "arrow.down.circle", tint: .orange)
            } else if let receive = progress?.receive, receive.active || receive.completed > 0 {
                PeerProgressRow(direction: receive, sending: false)
            }
            if conflicts > 0 { WBBadge("충돌 \(conflicts)건 · 검토 필요", symbol: "exclamationmark.triangle", tint: .orange) }
            if !connected, let date = device.lastConnected, Date().timeIntervalSince(date) > 900 {
                WBNotice("15분 이상 지난 연결 기록입니다. 현재 상대 기기 상태와 다를 수 있습니다.", symbol: "clock")
            }
        }
    }

    private var actions: some View {
        HStack {
            Button("공유 설정") { policy = device }
            Button(device.paused ? "다시 시작" : "일시 정지") { update { $0.paused.toggle() } }
            Button("지금 동기화") { sync.synchronize(device.id) }
                .disabled(!connected || device.paused || !sharing)
        }.fixedSize()
    }

    private var more: some View {
        Menu("기기 관리") {
            Button("별명 변경") { nickname = device.nickname; editingName = true }
            if let profile = device.profile {
                Button("원격 프로필 편집") { editingProfile = profile }
                    .disabled(!device.metadata || !device.direction.canSend)
            }
            Button("프로젝트 연결 · \(device.scope.projects.count)개") { mapping = true }
            Divider()
            Button("이 Mac에서 복원…") { restoring = true }
            Button("신뢰 해제…", role: .destructive) { revoke = true }
        }.fixedSize()
    }

    private func update(_ change: (inout PeerDevice) -> Void) {
        guard var current = sync.peers.first(where: { $0.id == device.id }) else { return }
        change(&current)
        do { try sync.save(current); error = "" }
        catch { self.error = error.localizedDescription }
    }
}

private struct PeerProgressRow: View {
    let direction: PeerProgress.Direction
    let sending: Bool
    var held = false

    private var title: String {
        if held { return "송신 · 상대 수신 승인 대기" }
        if direction.active { return sending ? "송신 · 수신 확인 대기" : "수신 처리 중" }
        if direction.remaining == 0 { return sending ? "최근 송신 완료" : "최근 수신 완료" }
        if sending { return "송신 · 다음 변경 준비 중" }
        return direction.total == nil ? "수신 누계" : "수신 · 다음 변경 대기"
    }

    private var summary: String {
        let completed = direction.completed.formatted()
        var text: String
        if let total = direction.total, let remaining = direction.remaining {
            text = "총 \(total.formatted())건 중 \(completed)건 완료 · \(remaining.formatted())건 남음"
        } else {
            text = "\(completed)건 완료 · 전체 건수 미확인"
        }
        if !held, let rate = direction.itemsPerSecond {
            let speed = rate < 0.1 ? "0.1건 미만" : "\(rate.formatted(.number.precision(.fractionLength(0...1))))건"
            text += " · 평균 초당 \(speed)"
        }
        return text
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: sending ? "arrow.up.circle" : "arrow.down.circle")
                .font(.callout.weight(.medium))
            Text(verbatim: summary).font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                .fixedSize(horizontal: false, vertical: true)
            if let total = direction.total, direction.completed < total {
                ProgressView(value: Double(direction.completed), total: Double(total))
                    .progressViewStyle(.linear).accessibilityHidden(true)
            }
        }
        .accessibilityElement(children: .combine)
    }
}

@MainActor private struct PeerDeviceHistory: View {
    @ObservedObject var sync: PeerSync
    @ViewState private var peerID: String?

    var body: some View {
        Section {
            Picker("대상 기기", selection: $peerID) {
                Text("모두").tag(String?.none)
                ForEach(sync.peers) { peer in Text("\(peer.name) · \(peer.id.prefix(8))").tag(Optional(peer.id)) }
            }
            let events = sync.history.filter { peerID == nil || peerID == $0.peer }.sorted { $0.date > $1.date }
            if events.isEmpty { Text("표시할 기록이 없습니다.").foregroundStyle(.secondary) }
            ForEach(events) { event in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text("\(event.date.formatted()) · \(sync.name(event.peer))").font(.caption).foregroundStyle(.secondary)
                        Text(verbatim: event.message).textSelection(.enabled)
                    }
                    Spacer()
                    if let device = sync.peers.first(where: { $0.id == event.peer }) {
                        Button("동기화 다시 시도") { sync.synchronize(device.id) }
                            .fixedSize().disabled(device.paused || !sync.connected.contains(device.id) || !PeerDevicePolicy(device).hasSharing)
                            .help("기록 당시의 작업이 아닌 현재 허용된 범위를 다시 동기화합니다.")
                    }
                }
            }
        } header: { WBSectionTitle("동기화 기록", symbol: "clock.arrow.circlepath") }
        .onChange(of: sync.peers.map(\.id)) { _, ids in
            if let peerID, !ids.contains(peerID) { self.peerID = nil }
        }
    }
}
