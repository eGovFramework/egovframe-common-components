import SwiftUI

struct SprintDashboard: View {
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]
    let navigate: (Int) -> Void

    var body: some View {
        Section {
            Picker("스프린트 보기", selection:$store.section) {
                ForEach(SprintSection.allCases,id:\.self) { Text($0.rawValue).tag($0) }
            }.labelsHidden().pickerStyle(.segmented)
        }
        SprintStorageAlert(store:store)
        if store.data.peer?.links.isEmpty == false {
            PeerSprintStatus(sync:PeerSync.shared,sprint:store.selectedSprint,navigate:navigate)
        }
        switch store.section {
        case .today:
            SprintToday(store:store,projects:projects,navigate:navigate)
            ForgeToday(store: store, projects: projects, navigate: navigate)
            SprintQuickNote(store:store,projects:projects)
            MacReadinessSummary(navigate:navigate)
            SprintReminderControls(store:store)
            SprintWorkspaceSettings()
        case .schedule:
            SprintSchedulePanel(store:store,projects:projects,navigate:navigate)
                .disclosureGroupStyle(WBDisclosureStyle())
        case .notes:
            SprintNotebookPanel(store:store,projects:projects)
                .disclosureGroupStyle(WBDisclosureStyle())
        case .review: SprintReviewPanel(store:store,projects:projects)
        case .trash: SprintTrashPanel(store:store)
        }
    }
}

private struct SprintStorageAlert: View {
    @ObservedObject var store: SprintStore
    var body: some View {
        if !store.error.isEmpty {
            Section {
                WBRecovery(title:"변경을 확인하세요",detail:store.error) { store.reload() }
            }
        }
    }
}

struct SprintToday: View {
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]
    let navigate: (Int) -> Void
    @ViewState private var now = Date()
    private var active: [SprintBlock] {
        store.data.blocks.filter { !["완료","취소","건너뜀"].contains($0.status) }.sorted { $0.start < $1.start }
    }
    private func summary(_ title: String, count: Int, symbol: String, target: SprintSection) -> some View {
        Button { store.section = target } label: {
            VStack(alignment:.leading,spacing:6) {
                Label(title,systemImage:symbol).font(.callout).foregroundStyle(.secondary)
                Text(count.formatted()).font(.title2.bold()).monospacedDigit()
            }.frame(maxWidth:.infinity,alignment:.leading).padding(10)
                .background(Color.indigo.opacity(0.06),in:RoundedRectangle(cornerRadius:10))
        }.buttonStyle(.plain)
    }
    var body: some View {
        let data = store.data
        let blocks = active
        let tasks = Dictionary(uniqueKeysWithValues:data.tasks.map { ($0.id,$0) })
        let upcoming = blocks.filter { $0.end > now }
        let missed = blocks.filter { $0.end <= now && ["예약","승인 대기"].contains($0.status) }
        Section {
            HStack {
                VStack(alignment:.leading,spacing:5) {
                    Text(now.formatted(.dateTime.month().day().weekday(.wide))).font(.title2.bold())
                    if let current = data.sprints.first(where: { $0.id == store.selectedSprint }) ?? data.sprints.first(where: { $0.start <= now && now <= $0.end }) {
                        Text(verbatim:current.title+" · "+current.goal).foregroundStyle(.secondary).lineLimit(2)
                    } else { Text("다음 작업과 검토할 자료를 한곳에서 확인하세요.").foregroundStyle(.secondary) }
                }
                Spacer()
                Button("일정 관리",systemImage:"calendar") { store.section = .schedule }.buttonStyle(.borderedProminent)
            }
            HStack {
                summary("오늘 남은 일정",count:upcoming.filter { Calendar.current.isDate($0.start,inSameDayAs:now) || $0.start < now }.count,symbol:"clock",target:.schedule)
                summary("미분류 자료",count:data.notes.filter { $0.accessible && $0.project.isEmpty }.count,symbol:"tray",target:.notes)
                summary("검토 대기",count:data.proposals.filter(\.pending).count,symbol:"text.badge.checkmark",target:.review)
            }
        }.onReceive(Timer.publish(every:30,on:.main,in:.common).autoconnect()) { now = $0 }
        Section {
            if upcoming.isEmpty { WBNotice("예정된 작업이 없습니다. ‘일정 관리’에서 작업과 시간 블록을 추가하세요.",symbol:"calendar") }
            ForEach(upcoming.prefix(4)) { block in row(block,tasks[block.taskID]) }
            ForEach(blocks.filter { $0.end <= now && ["진행 중","일시 중지"].contains($0.status) }) { block in row(block,tasks[block.taskID]) }
        } header: { WBSectionTitle("다음 작업",symbol:"clock") }
        if let links = data.expertLinks, !links.isEmpty {
            Section {
                ForEach(links.reversed().filter { tasks[$0.taskID] != nil }.prefix(4)) { link in
                    if let task = tasks[link.taskID] {
                        Button {
                            store.selectedSprint = task.sprintID; store.selectedTask = task.id; store.section = .schedule
                        } label: {
                            HStack {
                                Text(verbatim: task.title).lineLimit(1)
                                Spacer()
                                WBBadge(task.status, symbol: "checklist", tint: .blue)
                            }.contentShape(Rectangle())
                        }.buttonStyle(.plain)
                    }
                }
                Button("판정 기록 보기", systemImage: "clock.arrow.circlepath") { navigate(WorkPage.expertHistory.rawValue) }
            } header: { WBSectionTitle("진단에서 연결한 작업", symbol: "checkmark.seal", tint: .green) }
        }
        if !missed.isEmpty {
            Section("놓친 예약 · \(missed.count)") {
                ForEach(missed.suffix(4)) { block in row(block,tasks[block.taskID]) }
                Button("시간표에서 다시 예약하기") { store.section = .schedule }
            }
        }
        let linked = Set(data.tasks.flatMap(\.sourceIDs))
        let decisions = data.notes.filter { $0.accessible && $0.kind == "결정" && !linked.contains($0.id) }
        if !decisions.isEmpty {
            Section("작업에 연결되지 않은 결정") {
                ForEach(decisions.prefix(5)) { note in
                    Button(note.latest.title.isEmpty ? "제목 없는 결정" : note.latest.title) {
                        store.selectedNote = note.id; store.section = .notes
                    }
                }
            }
        }
        Section {
            HStack {
                Button("외부 서비스",systemImage:"link") { navigate(WorkPage.connectors.rawValue) }
                Spacer()
                Text("예약은 알림만 보냅니다. 실행하려면 승인이 필요합니다.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    @ViewBuilder private func row(_ block: SprintBlock, _ task: SprintTask?) -> some View {
        if let task {
            VStack(alignment:.leading,spacing:7) {
                HStack {
                    Button { store.selectedTask = task.id; store.selectedSprint = task.sprintID; store.section = .schedule } label: {
                        Text(verbatim:task.title).font(.headline).lineLimit(2)
                    }.buttonStyle(.link)
                    Spacer()
                    Text(block.status).font(.caption).foregroundStyle(.secondary)
                }
                Text(block.start.formatted(date:.abbreviated,time:.shortened)+" – "+block.end.formatted(date:.omitted,time:.shortened)).monospacedDigit()
                if !task.next.isEmpty { Text(verbatim:task.next).lineLimit(2).foregroundStyle(.secondary) }
                SprintBlockActions(store:store,block:block)
            }.padding(.vertical,4)
        }
    }
}

struct SprintServices: View {
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]
    @ViewState private var tab = 0
    var body: some View {
        Section {
            Picker("연결 종류",selection:$tab) {
                Text("GitHub · 파일").tag(0)
                Text("캘린더 · 미리 알림").tag(1)
                Text("업무 서비스").tag(2)
            }.pickerStyle(.segmented).labelsHidden()
        }
        SprintStorageAlert(store:store)
        switch tab {
        case 0: SprintConnectionsPanel(store:store,projects:projects)
        case 1: SprintCalendarPanel(store:store)
        default: SprintRemotePanel(store:store,projects:projects)
        }
    }
}
