import SwiftUI

struct SprintEditForm<Fields: View>: View {
    @Environment(\.dismiss) private var dismiss
    let title: String
    let action: String
    let enabled: Bool
    let save: () -> Bool
    @ViewBuilder let fields: () -> Fields

    var body: some View {
        VStack(spacing: 0) {
            Text(title).font(.headline).frame(maxWidth: .infinity, alignment: .leading).padding()
            Form { fields() }.formStyle(.grouped)
            Divider()
            HStack {
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
                Button(action) { if save() { dismiss() } }
                    .keyboardShortcut(.defaultAction).disabled(!enabled)
            }.padding()
        }.frame(minWidth: 440, idealWidth: 520, minHeight: 390, idealHeight: 540)
    }
}

struct SprintZonePicker: View {
    @Binding var zone: String
    private static let zones = TimeZone.knownTimeZoneIdentifiers.sorted()

    var body: some View {
        Picker("시간대", selection: $zone) {
            if !Self.zones.contains(zone) { Text(zone).tag(zone) }
            ForEach(Self.zones, id: \.self) { Text($0) }
        }
    }
}

struct SprintEditor: View {
    @ObservedObject var store: SprintStore
    let original: Sprint?
    @ViewState var draft: Sprint

    private func save() -> Bool {
        var sprint = draft
        sprint.title = sprint.title.trimmingCharacters(in: .whitespacesAndNewlines)
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(identifier: sprint.zone) ?? .current
        var local = calendar
        local.timeZone = .current
        let units: Set<Calendar.Component> = [.year, .month, .day]
        let start = local.dateComponents(units, from: sprint.start)
        let end = local.dateComponents(units, from: sprint.end)
        guard let first = calendar.date(from: start), let last = calendar.date(from: end),
              calendar.dateComponents(units, from: first) == start, calendar.dateComponents(units, from: last) == end,
              let interval = calendar.dateInterval(of: .day, for: last) else {
            store.error = "선택한 시간대에 없는 날짜입니다. 다른 날짜를 선택하세요."
            return false
        }
        sprint.start = first
        sprint.end = interval.end.addingTimeInterval(-1)
        let saved = store.update { data in
            if let original {
                guard let index = data.sprints.firstIndex(of: original) else {
                    throw SprintIssue("편집 중 스프린트가 변경됐습니다. 다시 열어 확인하세요.")
                }
                data.sprints[index] = sprint
            } else { data.sprints.append(sprint) }
        }
        if saved { store.selectedSprint = sprint.id }
        return saved
    }

    var body: some View {
        let validDates = Calendar.current.startOfDay(for: draft.start) <= Calendar.current.startOfDay(for: draft.end)
        SprintEditForm(title: original == nil ? "새 스프린트" : "스프린트 편집", action: "저장",
                       enabled: validDates && !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       save: save) {
            Section {
                TextField("제목", text: $draft.title)
                TextField("목표", text: $draft.goal, axis: .vertical).lineLimit(2...6)
            }
            Section {
                SprintZonePicker(zone: $draft.zone)
                DatePicker("시작일", selection: $draft.start, displayedComponents: .date)
                DatePicker("종료일", selection: $draft.end, displayedComponents: .date)
                if !validDates { Text("시작일 이후의 종료일을 선택하세요.").foregroundStyle(.red) }
            }
            if !store.error.isEmpty { Text(store.error).foregroundStyle(.red) }
        }
    }
}

extension SprintNote {
    var scheduleLabel: String {
        guard accessible else { return "접근할 수 없는 자료" }
        let label = latest.title.isEmpty ? String(latest.body.prefix(48)) : latest.title
        return "\(kind) · \(label.isEmpty ? "제목 없음" : label)"
    }
}

struct SprintTaskEditor: View {
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]
    let original: SprintTask?
    @ViewState var draft: SprintTask
    @ViewState private var search = ""

    private func save() -> Bool {
        let saved = store.update { data in
            try SprintSchedule.saveTask(draft, replacing: original, in: &data)
        }
        if saved {
            store.selectedSprint = draft.sprintID
            store.selectedTask = draft.id
        }
        return saved
    }

    private func linked(_ id: UUID) -> Binding<Bool> {
        Binding(get: { draft.sourceIDs.contains(id) }, set: { selected in
            draft.sourceIDs.removeAll { $0 == id }
            if selected { draft.sourceIDs.append(id) }
        })
    }

    var body: some View {
        let locked = !SprintSchedule.canEdit(draft, in: store.data)
        SprintEditForm(title: original == nil ? "새 작업" : "작업 편집", action: "저장",
                       enabled: !locked && !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
                       save: save) {
            Section {
                Picker("스프린트", selection: $draft.sprintID) {
                    Text("미지정").tag(UUID?.none)
                    ForEach(store.data.sprints) { Text($0.title).tag(Optional($0.id)) }
                }
                Picker("프로젝트", selection: $draft.project) {
                    Text("개인 수신함").tag("")
                    if !draft.project.isEmpty && !projects.contains(where: { $0.path == draft.project }) {
                        Text("등록 해제 · \(draft.project)").tag(draft.project)
                    }
                    ForEach(projects) { Text("\($0.scope) · \($0.name)").tag($0.path).help($0.path) }
                }
                if let original, original.project != draft.project, original.checkpoint != nil {
                    Text("프로젝트를 바꾸면 기존 체크포인트 연결이 해제됩니다.").foregroundStyle(.secondary)
                }
                TextField("작업 목표", text: $draft.title)
                TextField("담당자 · 이 Mac에서만", text: Binding(get: { draft.assignee ?? "" }, set: {
                    draft.assignee = $0.isEmpty ? nil : $0
                }))
                if let original, original.project != draft.project, !store.data.links(for: original).isEmpty {
                    Text("프로젝트를 변경하려면 작업 상세에서 출처·워크트리·실행 연결을 먼저 해제하세요.")
                        .foregroundStyle(.secondary)
                }
                TextField("완료 조건", text: $draft.criteria, axis: .vertical).lineLimit(1...5)
                TextField("다음 행동", text: $draft.next, axis: .vertical).lineLimit(1...5)
                if SprintSchedule.imported(original?.externalID), draft.externalID == original?.externalID {
                    Button("가져온 이슈 참조 해제") { draft.externalID = nil }
                } else {
                    TextField("이슈·기존 작업 참조", text: Binding(get: { draft.externalID ?? "" }, set: {
                        draft.externalID = $0.isEmpty ? nil : $0
                    }))
                }
                if let original, original.project != draft.project, !original.sourceIDs.isEmpty || original.externalID != nil {
                    Text("기존 프로젝트의 참조와 자료 연결을 해제한 뒤 저장하세요. 원본은 유지됩니다.").foregroundStyle(.secondary)
                }
            }
            Section("자료 연결 · \(draft.sourceIDs.count)개 선택") {
                if store.data.notes.isEmpty { Text("자료함에서 먼저 메모나 계획서를 작성하세요.").foregroundStyle(.secondary) }
                else {
                    TextField("자료 검색", text: $search)
                    ForEach(store.data.notes) { note in
                        let linkedAlready = draft.sourceIDs.contains(note.id)
                        if (linkedAlready || (note.accessible && note.project == draft.project)) && (search.isEmpty || note.scheduleLabel.localizedStandardContains(search)) {
                            Toggle(isOn: linked(note.id)) {
                                Text(note.scheduleLabel).lineLimit(2)
                                if note.accessible { Text(note.project.isEmpty ? "개인 수신함" : note.project).font(.caption) }
                            }.toggleStyle(.checkbox)
                        }
                    }
                }
            }
            if locked { Text("승인 대기 또는 진행 중인 작업은 중지 후 편집하세요.") }
            if !store.error.isEmpty { Text(store.error).foregroundStyle(.red) }
        }
    }
}
