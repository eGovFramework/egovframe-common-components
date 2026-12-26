import SwiftUI

// Present the selected snapshot and its editor together, including the version checked on save.
private enum ScheduleSheet: Identifiable {
    case sprint(Sprint?)
    case task(SprintTask?)
    case booking(SprintTask, SprintBlock?)
    case copySprint(Sprint)
    case copyTask(SprintTask)
    case copyBlock(SprintTask, SprintBlock)
    case delete(SprintSelection)

    var id: String {
        switch self {
        case .sprint(let sprint): return "sprint:" + (sprint?.id.uuidString ?? "new")
        case .task(let task): return "task:" + (task?.id.uuidString ?? "new")
        case .booking(let task, let block): return "booking:" + (block?.id ?? task.id).uuidString
        case .copySprint(let item): return "copySprint:" + item.id.uuidString
        case .copyTask(let item): return "copyTask:" + item.id.uuidString
        case .copyBlock(_, let item): return "copyBlock:" + item.id.uuidString
        case .delete: return "delete"
        }
    }
}

struct SprintSchedulePanel: View {
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]
    let navigate: (Int) -> Void
    @ViewState private var project: String?
    @ViewState private var query = ""
    @ViewState private var sheet: ScheduleSheet?
    @ViewState private var cancelBlock: SprintBlock?
    @ViewState private var weekly = true
    @ViewState private var anchor = Date()
    @ViewState private var day: Date?
    @ViewState private var onlySelected = false
    @ViewState private var status = "전체"
    @ViewState private var limited = false
    @ViewState private var from = Date()
    @ViewState private var through = Date().addingTimeInterval(604800)

    private var sprint: Sprint? { store.data.sprints.first { $0.id == store.selectedSprint } }

    private var tasks: [SprintTask] {
        store.data.tasks.filter { item in
            (store.selectedSprint == nil || store.selectedSprint == item.sprintID) &&
            (project == nil || project == item.project) &&
            (query.isEmpty || item.title.localizedStandardContains(query) || item.next.localizedStandardContains(query)
                || item.criteria.localizedStandardContains(query) || item.assignee?.localizedStandardContains(query) == true
                || item.externalID?.localizedStandardContains(query) == true)
        }
    }

    private func projectName(_ path: String) -> String {
        if path.isEmpty { return "개인 수신함" }
        return projects.first { $0.path == path }?.name ?? path
    }

    private func focus(_ task: SprintTask) {
        if project != nil && project != task.project { project = nil }
        if store.selectedSprint != nil && store.selectedSprint != task.sprintID { store.selectedSprint = task.sprintID }
        query = ""
        store.selectedTask = task.id
    }

    private func initialBlock(_ task: SprintTask) -> SprintBlock {
        let calendar = Calendar.current
        let now = Date()
        let selected = day ?? (calendar.isDate(anchor, equalTo: now, toGranularity: .weekOfYear) ? now : anchor)
        let start = calendar.isDateInToday(selected)
            ? Date(timeIntervalSince1970: (now.timeIntervalSince1970 / 900 + 1).rounded(.down) * 900)
            : calendar.date(bySettingHour: 9, minute: 0, second: 0, of: selected) ?? selected
        let zone = store.data.sprints.first { $0.id == task.sprintID }?.zone ?? TimeZone.current.identifier
        return SprintBlock(taskID: task.id, start: start, end: start.addingTimeInterval(3600), zone: zone, reminder: start)
    }

    private func sprintDraft(_ original: Sprint?) -> Sprint {
        let now = Date()
        var draft = original ?? Sprint(title: "", goal: "", start: now, end: Calendar.current.date(byAdding: .day, value: 13, to: now)!)
        var source = Calendar.current
        source.timeZone = TimeZone(identifier: draft.zone) ?? .current
        let units: Set<Calendar.Component> = [.year, .month, .day]
        draft.start = Calendar.current.date(from: source.dateComponents(units, from: draft.start)) ?? draft.start
        draft.end = Calendar.current.date(from: source.dateComponents(units, from: draft.end)) ?? draft.end
        return draft
    }

    @ViewBuilder private func editor(_ route: ScheduleSheet) -> some View {
        switch route {
        case .sprint(let original):
            SprintEditor(store: store, original: original, draft: sprintDraft(original))
        case .task(let original):
            let draft = original ?? SprintTask(sprintID: store.selectedSprint, project: project ?? "", title: "")
            SprintTaskEditor(store: store, projects: projects, original: original, draft: draft)
        case .booking(let task, let original):
            booking(task, original: original, block: original ?? initialBlock(task))
        case .copySprint(let item):
            let draft = Sprint(title: item.title + " 복사본", goal: item.goal, start: item.start, end: item.end, zone: item.zone)
            SprintEditor(store: store, original: nil, draft: sprintDraft(draft))
        case .copyTask(let item):
            let draft = SprintTask(sprintID: item.sprintID, project: item.project, title: item.title + " 복사본",
                                   criteria: item.criteria, next: item.next, sourceIDs: item.sourceIDs)
            SprintTaskEditor(store: store, projects: projects, original: nil, draft: draft)
        case .copyBlock(let task, let block):
            let copy = SprintBlock(taskID: task.id, start: block.start, end: block.end, zone: block.zone, reminder: block.reminder)
            booking(task, original: nil, block: copy)
        case .delete(let selection):
            SprintDeleteSheet(store: store, selection: selection)
        }
    }

    private func booking(_ task: SprintTask, original: SprintBlock?, block: SprintBlock) -> some View {
        SprintBlockEditor(store: store, task: task, original: original, zoneID: block.zone, slots: [SprintSlot(block)]) { date in
            focus(task)
            anchor = date
            day = nil
            status = "전체"
            limited = false
        }
    }

    @ViewBuilder private func sprintActions(_ sprint: Sprint) -> some View {
        Button("계획 편집") { sheet = .sprint(sprint) }
        Button("스프린트 복제") { sheet = .copySprint(sprint) }
        Divider()
        Button("스프린트 삭제…", role: .destructive) { sheet = .delete(SprintSelection(sprints: [sprint.id])) }
    }

    @ViewBuilder private func taskActions(_ task: SprintTask) -> some View {
        Button("작업 편집") { sheet = .task(task) }.disabled(!SprintSchedule.canEdit(task, in: store.data))
        Button("작업 복제") { sheet = .copyTask(task) }
        Divider()
        Button("작업 삭제…", role: .destructive) { sheet = .delete(SprintSelection(tasks: [task.id])) }
            .disabled(!SprintSchedule.canEdit(task, in: store.data))
    }

    @ViewBuilder private func blockActions(_ block: SprintBlock, task: SprintTask) -> some View {
        Button("예약 편집") { sheet = .booking(task, block) }
            .disabled(!SprintSchedule.editable(block) || task.status == "완료")
        Button("예약 복제") { sheet = .copyBlock(task, block) }.disabled(task.status == "완료")
        Divider()
        Button("예약 삭제…", role: .destructive) { sheet = .delete(SprintSelection(blocks: [block.id])) }
            .disabled(!SprintSchedule.canEdit(task, in: store.data))
    }

    private func more<Actions: View>(_ title: String, @ViewBuilder actions: () -> Actions) -> some View {
        Menu(content: actions) { Label(title, systemImage: "ellipsis.circle").labelStyle(.iconOnly) }
            .menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize().help(title).accessibilityLabel(title)
    }

    private var overview: some View {
        Section("스프린트") {
            Picker("계획", selection: $store.selectedSprint) {
                Text("전체 스프린트").tag(UUID?.none)
                ForEach(store.data.sprints) { Text($0.title).tag(Optional($0.id)) }
            }
            .contextMenu { if let sprint { sprintActions(sprint) } }
            if let sprint {
                let zone = TimeZone(identifier: sprint.zone) ?? .current
                let style = Date.FormatStyle(date: .abbreviated, time: .omitted, timeZone: zone)
                Text("\(sprint.start.formatted(style)) – \(sprint.end.formatted(style)) · \(sprint.zone)").foregroundStyle(.secondary)
                    .contextMenu { sprintActions(sprint) }
                if !sprint.goal.isEmpty { Text(sprint.goal).textSelection(.enabled) }
            }
            HStack {
                Button("새 스프린트", systemImage: "plus") { sheet = .sprint(nil) }
                if let sprint {
                    Button("계획 편집") { sheet = .sprint(sprint) }
                    Button("기간 보기") {
                        weekly = false; limited = true; from = sprint.start; through = sprint.end
                    }
                }
                Spacer()
                Button("일괄 삭제…", systemImage: "checklist") { sheet = .delete(SprintSelection()) }
                    .disabled(store.data.sprints.isEmpty && store.data.tasks.isEmpty && store.data.blocks.isEmpty)
                if let sprint { more("스프린트 더보기") { sprintActions(sprint) } }
            }
            Picker("프로젝트", selection: $project) {
                Text("전체 프로젝트").tag(String?.none)
                Text("개인 수신함").tag(Optional(""))
                ForEach(projects) { Text("\($0.scope) · \($0.name)").tag(Optional($0.path)) }
            }
        }
    }

    @ViewBuilder private func detail(_ task: SprintTask) -> some View {
        Text("\(projectName(task.project)) · \(task.status)").foregroundStyle(.secondary)
        if let assignee = task.assignee { Text("담당자 · \(assignee)") }
        Text("다음 행동 · \(task.next.isEmpty ? "미지정" : task.next)").textSelection(.enabled)
        if !task.criteria.isEmpty { Text("완료 조건 · \(task.criteria)").textSelection(.enabled) }
        if let ref = task.externalID {
            if let check = ManagementCheck.resolve(ref) {
                Button("환경 개요에서 재점검", systemImage: "checklist") { navigate(WorkPage.management.rawValue) }
                    .help(check.title + " · 작업 완료와 실제 점검 결과는 별개입니다.")
            } else if SprintSchedule.imported(ref) { Text("가져온 이슈 연결됨") }
            else { Text("참조 · \(ref)").textSelection(.enabled) }
        }
        if let checkpoint = task.checkpoint { Text("체크포인트 · \(checkpoint)").textSelection(.enabled) }
        if !task.project.isEmpty {
            SprintWorkspaceDetail(store: store, task: task).id(task.id)
        }
        let approvals = store.data.proposals.flatMap(\.history).filter { approval in
            approval.tasks.contains { $0.after.id == task.id }
        }
        if !approvals.isEmpty {
            DisclosureGroup("제안 승인 이력 · \(approvals.count)건") {
                ForEach(approvals) { approval in
                    Text("\(approval.date.formatted()) · \(approval.undone == nil ? "승인" : "복원됨")")
                }
                Button("변경 내용 검토") { store.section = .review }
            }
        }
        if !task.sourceIDs.isEmpty {
            DisclosureGroup("연결 자료 · \(task.sourceIDs.count)개") {
                ForEach(task.sourceIDs, id: \.self) { id in
                    if let note = store.data.notes.first(where: { $0.id == id }), note.accessible {
                        Button(note.scheduleLabel) { store.selectedNote = id; store.section = .notes }
                    } else { Text("삭제됐거나 접근할 수 없는 자료") }
                }
            }
        }
        HStack {
            Button("시간 예약", systemImage: "calendar.badge.plus") { sheet = .booking(task, nil) }
                .buttonStyle(.borderedProminent).disabled(task.status == "완료")
            Button("작업 편집") { sheet = .task(task) }.disabled(!SprintSchedule.canEdit(task, in: store.data))
            Button("자료함") { store.section = .notes }
            Spacer()
            more("작업 더보기") { taskActions(task) }
        }
        if task.status == "완료" {
            Text("완료된 작업입니다. 시간을 예약하려면 새 작업을 만드세요.").font(.caption).foregroundStyle(.secondary)
        }
    }

    private func work(_ items: [SprintTask], _ task: SprintTask?) -> some View {
        Section("작업 · \(items.count)개") {
            HStack {
                TextField("목표·완료 조건·다음 행동 검색", text: $query)
                Button("새 작업", systemImage: "plus") { sheet = .task(nil) }
            }
            if let task {
                Picker("작업", selection: Binding(get: { task.id }, set: { store.selectedTask = $0 })) {
                    ForEach(items) { Text($0.title).tag($0.id) }
                }.contextMenu { taskActions(task) }
                detail(task).contextMenu { taskActions(task) }
            } else { Text("조건에 맞는 작업이 없습니다. 필터를 변경하거나 작업을 추가하세요.").foregroundStyle(.secondary) }
        }
    }

    private func navigate(_ delta: Int) {
        anchor = Calendar.current.date(byAdding: .weekOfYear, value: delta, to: anchor) ?? anchor
        day = nil
    }

    @ViewBuilder private func controls(_ week: DateInterval, blocks: [SprintBlock]) -> some View {
        Picker("보기", selection: $weekly) {
            Text("주간 시간표").tag(true)
            Text("목록").tag(false)
        }.pickerStyle(.segmented)
        if weekly {
            HStack {
                Button("이전 주", systemImage: "chevron.left") { navigate(-1) }.labelStyle(.iconOnly)
                DatePicker("주 선택", selection: $anchor, displayedComponents: .date)
                    .labelsHidden().onChange(of: anchor) { _, _ in day = nil }
                Button("다음 주", systemImage: "chevron.right") { navigate(1) }.labelStyle(.iconOnly)
                Button("이번 주") { anchor = Date(); day = nil }
                if day != nil { Button("주 전체") { day = nil } }
            }
            SprintWeekTimeline(week: week, blocks: blocks, day: $day)
        } else {
            Toggle("기간 지정", isOn: $limited)
            if limited {
                DatePicker("시작일", selection: $from, displayedComponents: .date)
                DatePicker("종료일", selection: $through, in: Calendar.current.startOfDay(for: from)..., displayedComponents: .date)
                    .onChange(of: from) { _, date in through = max(date, through) }
            }
        }
        Toggle("선택한 작업만 보기", isOn: $onlySelected)
        Picker("일정 상태", selection: $status) {
            ForEach(["전체", "예약", "승인 대기", "진행 중", "일시 중지", "완료", "건너뜀", "취소"], id: \.self) { Text($0) }
        }
    }

    private func row(_ block: SprintBlock, task: SprintTask) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack {
                Button(task.title) { focus(task) }.buttonStyle(.link).font(.headline)
                Spacer()
                more("예약 더보기") { blockActions(block, task: task) }
            }
            Text("\(block.status) · \(projectName(task.project))\(block.seriesID == nil ? "" : " · 주간 반복")")
            Text(SprintSchedule.interval(block.start, block.end)).monospacedDigit()
            if block.zone != TimeZone.current.identifier, let zone = TimeZone(identifier: block.zone) {
                Text("원래 시각 · \(block.zone) · \(SprintSchedule.interval(block.start, block.end, in: zone))").foregroundStyle(.secondary)
            }
            if task.status != "완료" && SprintSchedule.editable(block) {
                Text("알림 · \(block.reminder.formatted(date: .abbreviated, time: .shortened))").foregroundStyle(.secondary)
                HStack {
                    Button("다시 예약") { sheet = .booking(task, block) }
                    Button("예약 취소", role: .destructive) { cancelBlock = block }
                }
            }
            SprintBlockActions(store: store, block: block)
        }.padding(.vertical, 4)
        .contentShape(Rectangle()).contextMenu { blockActions(block, task: task) }
    }

    var body: some View {
        let items = tasks
        let task = items.first { $0.id == store.selectedTask } ?? items.first
        let byID = Dictionary(uniqueKeysWithValues: items.map { ($0.id, $0) })
        let calendar = Calendar.current
        let week = calendar.dateInterval(of: .weekOfYear, for: anchor)!
        let lower = weekly ? week.start : calendar.startOfDay(for: from)
        let upper = weekly ? week.end : calendar.dateInterval(of: .day, for: through)!.end
        let blocks = store.data.blocks.filter {
            byID[$0.taskID] != nil && (!onlySelected || task?.id == $0.taskID) &&
            (status == "전체" || status == $0.status) && ((!weekly && !limited) || ($0.start < upper && $0.end > lower))
        }.sorted { $0.start < $1.start }
        let selected = weekly ? day.flatMap { calendar.dateInterval(of: .day, for: $0) } : nil
        let visible = selected.map { range in blocks.filter { $0.start < range.end && $0.end > range.start } } ?? blocks
        overview.sheet(item: $sheet, content: editor)
            .onChange(of: store.selectedTask, initial: true) { _, id in
                if let selected = store.data.tasks.first(where: { $0.id == id }), !items.contains(selected) { focus(selected) }
            }
        work(items, task)
        Section("시간표 · \(TimeZone.current.identifier)") { controls(week, blocks: blocks) }
        Section("일정 · \(visible.count)개") {
            if visible.isEmpty { Text("이 기간과 조건에 해당하는 일정이 없습니다.").foregroundStyle(.secondary) }
            ForEach(visible) { block in
                if let task = byID[block.taskID] { row(block, task: task) }
            }
        }.alert("이 예약을 취소할까요?", isPresented: Binding(get: { cancelBlock != nil }, set: { if !$0 { cancelBlock = nil } }), presenting: cancelBlock) { block in
            Button("예약 취소", role: .destructive) {
                store.update { data in try SprintSchedule.change(block, in: &data) { $0.status = "취소" } }
            }
            Button("유지", role: .cancel) {}
        } message: { block in Text(SprintSchedule.interval(block.start, block.end)) }
    }
}

private struct SprintWeekTimeline: View {
    let week: DateInterval
    let blocks: [SprintBlock]
    @Binding var day: Date?

    var body: some View {
        let calendar = Calendar.current
        VStack(spacing: 5) {
            HStack {
                Text("현지").frame(width: 80, alignment: .leading)
                ForEach(["00", "06", "12", "18", "24"], id: \.self) { label in
                    if label != "00" { Spacer() }
                    Text(label)
                }
                Color.clear.frame(width: 26, height: 1)
            }.foregroundStyle(.secondary)
            ForEach(0..<7, id: \.self) { index in
                let date = calendar.date(byAdding: .day, value: index, to: week.start)!
                let interval = calendar.dateInterval(of: .day, for: date)!
                let rows = blocks.filter { $0.start < interval.end && $0.end > interval.start }
                Button { day = day == date ? nil : date } label: {
                    HStack {
                        Text(date.formatted(.dateTime.month().day().weekday())).frame(width: 80, alignment: .leading)
                        GeometryReader { proxy in
                            let scale = proxy.size.width / interval.duration
                            ZStack(alignment: .leading) {
                                RoundedRectangle(cornerRadius: 3).fill(.quaternary)
                                ForEach(rows) { block in
                                    let start = max(interval.start, block.start)
                                    let end = min(interval.end, block.end)
                                    RoundedRectangle(cornerRadius: 2).fill(Color.accentColor.opacity(0.7))
                                        .frame(width: max(2, end.timeIntervalSince(start) * scale))
                                        .offset(x: start.timeIntervalSince(interval.start) * scale)
                                }
                            }.clipped()
                        }.frame(height: 10)
                        Text("\(rows.count)건").frame(minWidth: 26)
                    }.padding(.vertical, 2).contentShape(Rectangle())
                }.buttonStyle(.plain).fontWeight(day == date || calendar.isDateInToday(date) ? .bold : .regular)
                    .background(day == date ? Color.accentColor.opacity(0.15) : .clear, in: RoundedRectangle(cornerRadius: 4))
                    .accessibilityLabel("\(date.formatted(date: .complete, time: .omitted)), 일정 \(rows.count)건")
                    .accessibilityAddTraits(day == date ? .isSelected : [])
            }
        }.font(.caption.monospacedDigit())
    }
}
