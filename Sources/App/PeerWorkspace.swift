import SwiftUI

struct PeerScheduleRow: Identifiable {
    struct ID: Hashable {
        let peer: String
        let block: UUID
    }

    let id: ID
    let deviceName: String
    let taskTitle: String
    let sprintTitle: String
    let start: Date
    let end: Date
    let status: String
    let zone: String

    static func rows(in data: SprintData) -> [Self] {
        guard let links = data.peer?.links, links.values.contains(where: { !$0.mirrors.isEmpty }) else { return [] }
        let tasks = Dictionary(data.tasks.lazy.map { ($0.id, (sprintID: $0.sprintID, title: $0.title)) },
                               uniquingKeysWith: { first, _ in first })
        let sprints = Dictionary(data.sprints.lazy.map { ($0.id, $0.title) }, uniquingKeysWith: { first, _ in first })
        var rows = [Self]()
        for (peer, link) in links {
            let name = link.device.name
            for (block, record) in link.mirrors where record.kind == .block {
                let fields = record.fields
                guard let start = try? PeerMerge.date(fields["start"]),
                      let end = try? PeerMerge.date(fields["end"]), start < end,
                      let status = fields["status"], let zone = fields["zone"] else { continue }
                let task = (try? PeerMerge.uuid(fields["taskID"])).flatMap { tasks[$0] }
                let title = task?.sprintID == record.scope ? task?.title : nil
                rows.append(Self(id: ID(peer: peer, block: block), deviceName: name,
                                 taskTitle: title ?? "작업을 찾을 수 없음",
                                 sprintTitle: sprints[record.scope] ?? "스프린트를 찾을 수 없음",
                                 start: start, end: end, status: status, zone: zone))
            }
        }
        rows.sort {
            if $0.start != $1.start { return $0.start < $1.start }
            if $0.id.peer != $1.id.peer { return $0.id.peer < $1.id.peer }
            return $0.id.block.uuidString < $1.id.block.uuidString
        }
        return rows
    }
}

// Peer updates can insert, move and remove rows while AppKit is querying a row.
// These panels have no table selection; keep live controls out of NSTableView callbacks.
struct PeerScrollView<Content: View>: View {
    @ViewBuilder let content: Content

    var body: some View {
        ScrollView {
            LazyVStack(alignment: .leading, spacing: 12) {
                content
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .wbSurface()
            .padding(.horizontal, 16)
            .padding(.vertical, 6)
        }
    }
}

@MainActor struct PeerWorkspace: View {
    @ObservedObject var sync: PeerSync
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]
    @ObservedObject var ops: Operations
    let navigate: (Int) -> Void
    @Binding var tab: Int

    var body: some View {
        let count = store.data.peer?.links.values.reduce(0) { $0 + $1.mirrors.count } ?? 0
        VStack(spacing:10) {
            Picker("기기 관리",selection:$tab) {
                Text("기기와 공유").tag(0)
                Text("원격 일정 · \(count)").tag(1)
                Text("충돌 · \(sync.conflicts.count)").tag(2)
                Text("구성 이전 · \(sync.inbox.count)").tag(3)
            }.labelsHidden().pickerStyle(.segmented).padding(.horizontal).padding(.top,12)
            if !sync.error.isEmpty {
                HStack { WBNotice(sync.error,symbol:"exclamationmark.triangle",tint:.orange); Button("닫기") {sync.error = ""} }.padding(.horizontal)
            }
            if tab == 0 {
                HStack {
                    Text("기기 공유는 서버 실행 권한을 부여하지 않습니다.").foregroundStyle(.secondary)
                    Spacer()
                    Button("역할과 점검 권한") { navigate(WorkPage.serviceHealth.rawValue) }
                }.padding(.horizontal)
            }
            switch tab {
            case 1:
                let schedule = PeerScheduleRow.rows(in: store.data)
                PeerScrollView {
                    Section {
                        if schedule.isEmpty { Text("공유 받은 일정이 없습니다.").foregroundStyle(.secondary) }
                        ForEach(schedule) { row in
                            VStack(alignment:.leading) {
                                Text(verbatim:row.taskTitle).font(.headline)
                                Text(verbatim:"\(row.sprintTitle) · \(row.deviceName)")
                                Text("\(row.start.formatted()) – \(row.end.formatted()) · \(row.status)")
                                Text("이 Mac 기준 · 원본 \(row.zone)").foregroundStyle(.secondary)
                            }
                        }
                    } header: {
                        WBSectionTitle("받은 일정 · 이 Mac에서 알림이나 작업을 실행하지 않습니다", symbol: "calendar")
                    }
                }
            case 2: PeerConflictPanel(sync:sync)
            case 3: PeerTransferPanel(sync:sync,ops:ops,navigate:navigate)
            default: PeerDevicePanel(sync:sync,store:store,projects:projects)
            }
        }
    }
}

@MainActor struct PeerOverview: View {
    @ObservedObject var sync: PeerSync
    let navigate: (Int) -> Void
    var body: some View {
        Section("WorkBench 기기") {
            HStack {
                Label("등록 \(sync.peers.count)대 · 연결 \(sync.connectionCounts.total)대 · 충돌 \(sync.conflicts.count)건",systemImage:"desktopcomputer")
                Spacer(); Button("기기와 공유 관리") { navigate(WorkPage.peers.rawValue) }
            }
        }
    }
}

@MainActor struct PeerSprintStatus: View {
    @ObservedObject var sync: PeerSync
    let sprint: UUID?
    let navigate: (Int) -> Void
    var body: some View {
        if let sprint {
            let devices = sync.peers.filter { $0.scope.sprints.contains(sprint) }
            if !devices.isEmpty {
                HStack {
                    Label("공유 기기 \(devices.count)대 · 연결 \(devices.filter {sync.connected.contains($0.id)}.count)대",systemImage:"arrow.triangle.2.circlepath")
                    Spacer(); Button("공유 상태와 충돌 확인") { navigate(WorkPage.peers.rawValue) }
                }
            }
        }
    }
}
