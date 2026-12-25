import SwiftUI

@MainActor struct PeerMappingPanel: View {
    @ObservedObject var sync: PeerSync
    let peerID: String
    let projects: [Inventory.Project]
    @ViewState private var project = ""
    private enum Source: Hashable { case fresh, received(UUID), entered }
    @ViewState private var source = Source.fresh
    @ViewState private var enteredID = ""
    @ViewState private var removing: UUID?
    @ViewState private var error = ""

    var body: some View {
        if let device = sync.peers.first(where: { $0.id == peerID }) {
            let mappings = device.scope.projects
            let available = PeerProjectMapping.candidates(projects, excluding: mappings)
            let pending = pendingIDs(excluding: mappings)
            Section("이 Mac의 개인 프로젝트 연결") {
                Text("경로는 이 Mac에만 저장됩니다. 처음 보낼 때는 새 ID를 만들고, 받을 때는 상대 Mac에서 확인한 ID를 선택하세요. 연결 후 보류된 변경은 충돌 화면에서 검토하세요.")
                    .font(.callout).foregroundStyle(.secondary)
                ForEach(mappings.keys.sorted(by: { $0.uuidString < $1.uuidString }), id: \.self) { id in
                    if let path = mappings[id] {
                        HStack {
                            VStack(alignment: .leading) {
                                if let match = projects.first(where: { $0.personalAllowed && $0.path == path }) {
                                    Text(match.name).font(.headline)
                                    Text(match.path).foregroundStyle(.secondary)
                                } else {
                                    Text("등록된 개인 프로젝트가 아님 · 공유 차단").foregroundStyle(.orange)
                                }
                                Text(id.uuidString).font(.caption.monospaced()).textSelection(.enabled)
                            }
                            Spacer()
                            Button("연결 해제", role: .destructive) { removing = id }
                        }
                    }
                }
                if available.isEmpty {
                    Text("연결할 수 있는 개인 프로젝트가 없습니다.")
                } else {
                    Picker("공유 ID", selection: $source) {
                        Text("새 ID 만들기 · 이 Mac에서 처음 보낼 때").tag(Source.fresh)
                        ForEach(pending, id: \.self) { id in
                            Text("받은 ID · " + id.uuidString).tag(Source.received(id))
                        }
                        Text("상대 Mac의 공유 ID 입력").tag(Source.entered)
                    }
                    if source == .entered {
                        TextField("상대 기기의 프로젝트 연결 화면에 표시된 UUID", text: $enteredID)
                            .textFieldStyle(.roundedBorder)
                        if !enteredID.isEmpty && !availableID(pending, mappings) {
                            Text("올바른 UUID가 아니거나 이미 연결된 ID입니다.").foregroundStyle(.orange)
                        }
                    }
                    Picker("로컬 프로젝트", selection: $project) {
                        Text("선택하세요").tag("")
                        ForEach(available) { item in Text(item.path).tag(item.path) }
                    }
                    Button("이 기기에만 연결") { add() }
                        .disabled(!available.contains(where: { $0.path == project }) || !availableID(pending, mappings))
                }
                if !error.isEmpty { Text(error).foregroundStyle(.red) }
            }
            .confirmationDialog("프로젝트 연결을 해제할까요?", isPresented: Binding(
                get: { removing != nil }, set: { if !$0 { removing = nil } }
            ), presenting: removing) { id in
                Button("연결 해제", role: .destructive) { remove(id, expected: mappings[id]) }
                Button("취소", role: .cancel) {}
            } message: { _ in
                Text("로컬 프로젝트와 받은 자료는 삭제되지 않습니다. 다시 연결할 때까지 해당 프로젝트의 변경을 주고받을 수 없습니다.")
            }
            .onChange(of: peerID) { _, _ in clear() }
        }
    }

    private func pendingIDs(excluding mappings: [UUID: String]) -> [UUID] {
        let ids = sync.conflicts.compactMap { conflict -> UUID? in
            guard conflict.peer == peerID, let raw = conflict.remote?.fields["project"],
                  let id = UUID(uuidString: raw), mappings[id] == nil else { return nil }
            return id
        }
        return Set(ids).sorted { $0.uuidString < $1.uuidString }
    }

    private var chosenID: UUID? {
        switch source {
        case .fresh: return nil
        case .received(let id): return id
        case .entered: return UUID(uuidString: enteredID.trimmingCharacters(in: .whitespacesAndNewlines))
        }
    }

    private func availableID(_ pending: [UUID], _ mappings: [UUID: String]) -> Bool {
        switch source {
        case .fresh: return true
        case .received(let id): return pending.contains(id)
        case .entered: return chosenID.map { mappings[$0] == nil } ?? false
        }
    }

    private func add() {
        guard var peer = sync.peers.first(where: { $0.id == peerID }),
              availableID(pendingIDs(excluding: peer.scope.projects), peer.scope.projects) else { return }
        do {
            peer.scope.projects = try PeerProjectMapping.adding(chosenID ?? UUID(), path: project,
                                                               projects: projects, to: peer.scope.projects)
            try sync.save(peer)
            clear()
        } catch { self.error = "프로젝트 연결을 저장하지 못했습니다. 현재 등록 상태와 공유 범위를 확인하세요." }
    }

    private func remove(_ id: UUID, expected: String?) {
        guard var peer = sync.peers.first(where: { $0.id == peerID }), peer.scope.projects[id] == expected else { return }
        peer.scope.projects.removeValue(forKey: id)
        do {
            try sync.save(peer)
            clear()
        } catch { self.error = "프로젝트 연결을 해제하지 못했습니다." }
    }

    private func clear() {
        project = ""
        source = .fresh
        enteredID = ""
        removing = nil
        error = ""
    }
}
