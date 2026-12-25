import SwiftUI

@MainActor struct PeerWorkspace: View {
    @ObservedObject var sync: PeerSync
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]
    @ObservedObject var ops: Operations
    let navigate: (Int) -> Void
    @ViewState private var tab = 0

    var body: some View {
        VStack(spacing:10) {
            Picker("기기 관리",selection:$tab) {
                Text("기기와 공유").tag(0)
                Text("원격 일정 · \(sync.mirrors.count)").tag(1)
                Text("충돌 · \(sync.conflicts.count)").tag(2)
                Text("구성 이전 · \(sync.inbox.count)").tag(3)
            }.labelsHidden().pickerStyle(.segmented).padding(.horizontal).padding(.top,12)
            if !sync.error.isEmpty {
                HStack { WBNotice(sync.error,symbol:"exclamationmark.triangle",tint:.orange); Button("닫기") {sync.error = ""} }.padding(.horizontal)
            }
            switch tab {
            case 1:
                List {
                    Section("받은 일정 · 이 Mac에서 알림이나 작업을 실행하지 않습니다") {
                        if sync.mirrors.isEmpty { Text("공유 받은 일정이 없습니다.").foregroundStyle(.secondary) }
                        ForEach(sync.mirrors) { row in
                            if let start = try? PeerMerge.date(row.fields["start"]), let end = try? PeerMerge.date(row.fields["end"]) {
                                VStack(alignment:.leading) {
                                    Text(verbatim:row.fields["title"] ?? "원격 일정").font(.headline)
                                    Text("\(start.formatted()) – \(end.formatted()) · \(row.fields["status"] ?? "")")
                                    Text("이 Mac 기준 · 원본 \(row.fields["zone"] ?? "")").foregroundStyle(.secondary)
                                }
                            }
                        }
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
                Label("등록 \(sync.peers.count)대 · 연결 \(sync.connected.count)대 · 충돌 \(sync.conflicts.count)건",systemImage:"desktopcomputer")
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
