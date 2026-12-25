import SwiftUI

struct SprintDeleteSheet: View {
    @ObservedObject var store: SprintStore
    @Environment(\.dismiss) private var dismiss
    @ViewState private var selection: SprintSelection
    @ViewState private var cascade = false
    @ViewState private var series = false
    @ViewState private var query = ""
    @ViewState private var problem = ""
    private let bulk: Bool

    init(store: SprintStore, selection: SprintSelection) {
        self.store = store
        self.bulk = selection.count == 0
        _selection = ViewState(initialValue: selection)
    }

    private func option(_ title: String, _ id: UUID, _ ids: Binding<Set<UUID>>) -> some View {
        Toggle(isOn: Binding(get: { ids.wrappedValue.contains(id) }, set: { selected in
            if selected { ids.wrappedValue.insert(id) } else { ids.wrappedValue.remove(id) }
        })) { Text(verbatim: title).lineLimit(2) }.toggleStyle(.checkbox)
    }

    private func matches(_ text: String) -> Bool { query.isEmpty || text.localizedStandardContains(query) }

    @ViewBuilder private var choices: some View {
        let data = store.data
        let names = Dictionary(uniqueKeysWithValues: data.tasks.map { ($0.id, $0.title) })
        Section("스프린트") {
            ForEach(data.sprints) { sprint in
                if matches(sprint.title) { option(sprint.title, sprint.id, $selection.sprints) }
            }
        }
        Section("작업") {
            ForEach(data.tasks) { task in
                let title = task.title + " · " + task.status + (task.project.isEmpty ? "" : " · " + URL(fileURLWithPath:task.project).lastPathComponent)
                if matches(title) { option(title, task.id, $selection.tasks) }
            }
        }
        Section("예약") {
            ForEach(data.blocks.sorted { $0.start < $1.start }) { block in
                let title = (names[block.taskID] ?? "") + " · " + block.start.formatted() + " · " + block.status
                if matches(title) { option(title, block.id, $selection.blocks) }
            }
        }
    }

    var body: some View {
        let data = store.data
        let plan = Result { try SprintDeletion(selection, in: data, includeTasks: cascade, wholeSeries: series) }
        let ready = try? plan.get()
        VStack(alignment: .leading, spacing: 0) {
            HStack {
                Text(bulk ? "여러 항목 삭제" : "삭제 범위 확인").font(.headline)
                Spacer()
                if bulk {
                    TextField("전체 프로젝트에서 검색", text: $query).textFieldStyle(.roundedBorder).frame(maxWidth: 240)
                    Button("선택 해제") { selection = SprintSelection() }.disabled(selection.count == 0)
                }
            }.padding()
            if bulk { Form { choices }.formStyle(.grouped).frame(minHeight: 230) }
            Divider()
            VStack(alignment: .leading, spacing: 9) {
                if !selection.sprints.isEmpty {
                    Toggle("소속 작업과 예약도 함께 삭제", isOn: $cascade).toggleStyle(.checkbox)
                    Text("선택하지 않으면 직접 선택한 항목 외의 작업과 예약은 유지됩니다.").font(.caption)
                }
                if data.blocks.contains(where: { selection.blocks.contains($0.id) && $0.seriesID != nil }) {
                    Toggle("선택한 반복 예약의 모든 회차 삭제 · 과거 이력 포함", isOn: $series).toggleStyle(.checkbox)
                }
                if let entry = ready?.entry {
                    if !bulk { Text(verbatim: entry.label).font(.headline).lineLimit(2) }
                    Text(entry.summary).fontWeight(.medium)
                    if !entry.blocks.isEmpty { Text("선택된 예약의 WorkBench 알림도 제거됩니다.").font(.caption) }
                    if !bulk, let block = entry.blocks.first, selection.blocks.count == 1 {
                        Text(SprintSchedule.interval(block.start, block.end)).font(.caption)
                    }
                } else if selection.count == 0 { Text("삭제할 항목을 선택하세요.") }
                else if case let .failure(error) = plan { Text(error.localizedDescription).foregroundStyle(.orange) }
                Text("30일 동안 휴지통에서 묶음으로 복원할 수 있습니다. 메모·계획서와 외부 이슈·캘린더 원본은 삭제하지 않습니다.")
                    .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                if !problem.isEmpty { Text(problem).foregroundStyle(.orange) }
            }.padding()
            Divider()
            HStack {
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("휴지통으로 이동", role: .destructive) {
                    guard let ready else { return }
                    if store.update({ try ready.commit(to: &$0) }) { dismiss() } else { problem = store.error }
                }.disabled(ready == nil)
            }.padding()
        }.frame(width: 550, height: bulk ? 610 : nil)
    }
}

struct SprintTrashPanel: View {
    @ObservedObject var store: SprintStore
    @ViewState private var purge: [SprintTrashEntry] = []
    @ViewState private var restore: SprintTrashEntry?

    var body: some View {
        Section("휴지통 · \(store.data.trash.count)건") {
            Text("삭제한 날부터 30일 동안 보관합니다. 공유 자료는 이전 버전까지 복원됩니다. 작업을 복원하면 예약과 앞으로의 알림도 돌아옵니다.")
                .font(.callout).foregroundStyle(.secondary)
            if store.data.trash.isEmpty { WBNotice("휴지통이 비어 있습니다.", symbol: "trash") }
            else { Button("휴지통 비우기…", role: .destructive) { purge = store.data.trash } }
        }
        .alert("영구 삭제할까요?", isPresented: Binding(get: { !purge.isEmpty }, set: { if !$0 { purge = [] } }), presenting: purge) { items in
            Button("영구 삭제", role: .destructive) { store.update { try $0.purge(items) } }
            Button("취소", role: .cancel) {}
        } message: { items in
            Text("\(items.count)건의 삭제 묶음을 복원할 수 없게 됩니다. 자료함과 외부 원본에는 영향을 주지 않습니다.")
        }
        .sheet(item: $restore) { entry in SprintRestoreSheet(store: store, entry: entry) }
        ForEach(store.data.trash.reversed()) { entry in
            Section {
                Text(verbatim: entry.label).font(.headline)
                Text(entry.summary)
                Text("삭제 \(entry.deleted.formatted()) · 만료 \(entry.expires.formatted())").font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("복원…", systemImage: "arrow.uturn.backward") { restore = entry }
                    Spacer()
                    Button("영구 삭제…", role: .destructive) { purge = [entry] }
                }
            }
        }
    }
}

private struct SprintRestoreSheet: View {
    @ObservedObject var store: SprintStore
    let entry: SprintTrashEntry
    @ViewState private var approved: [SprintSchedule.Conflict] = []

    var body: some View {
        let restored = store.data.restoredBlocks(for: entry)
        let collisions = SprintSchedule.conflicts(restored, with: store.data.blocks)
        SprintEditForm(title: "복원할 항목 확인", action: "복원", enabled: approved == collisions, save: {
            let success = store.update { try $0.restore(entry, acceptOverlaps: approved == collisions && !collisions.isEmpty) }
            if success {
                if let note = entry.deletedNote {
                    store.selectedNote = note.id
                } else {
                    store.selectedSprint = entry.sprints.first?.id
                    store.selectedTask = entry.tasks.first?.id ?? entry.blocks.first?.taskID
                }
            }
            return success
        }) {
            Section(entry.summary) {
                ForEach(entry.sprints) { Text(verbatim: $0.title) }
                ForEach(entry.tasks) { Text(verbatim: $0.title) }
                ForEach(restored) { block in
                    Text(block.status + " · " + SprintSchedule.interval(block.start, block.end))
                }
                if let note = entry.deletedNote {
                    Text(verbatim: entry.label)
                    if let parent = note.sprintID, !store.data.sprints.contains(where: { $0.id == parent }) {
                        Text("원래 스프린트가 없어 자료함에만 복원됩니다. 연결을 유지하려면 스프린트를 먼저 복원하세요.")
                            .foregroundStyle(.orange)
                    }
                    Text("삭제할 때 제거한 작업 연결과 제안, 발행 기록은 복원되지 않습니다.")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("삭제 후 다른 스프린트로 옮긴 항목은 그대로 유지합니다. 완료된 작업의 남은 예약은 취소 이력으로만 복원됩니다.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
            if !collisions.isEmpty {
                Section("겹치는 일정") {
                    ForEach(collisions.indices, id: \.self) { i in Text(SprintSchedule.interval(collisions[i].start, collisions[i].end)) }
                    Toggle("겹치는 시간 그대로 복원", isOn: Binding(get: { approved == collisions }, set: { approved = $0 ? collisions : [] }))
                        .toggleStyle(.checkbox)
                        .accessibilityLabel("겹치는 시간 그대로 복원")
                }
            }
            if !store.error.isEmpty { Text(store.error).foregroundStyle(.orange) }
        }
    }
}
