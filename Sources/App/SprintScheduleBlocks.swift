import SwiftUI

private struct SprintClockPicker: View {
    let title: String
    @Binding var value: SprintWallTime
    let zone: TimeZone

    var body: some View {
        DatePicker(title, selection: Binding(get: { value.clock }, set: {
            value.clock = $0
            value.occurrence = nil
        }), displayedComponents: [.date, .hourAndMinute])
        .environment(\.timeZone, SprintWallTime.utc)
        let options = value.candidates(in: zone)
        if options.isEmpty {
            Text("\(title) · 서머타임으로 없는 시각입니다. 다시 선택하세요.").foregroundStyle(.red)
        } else if options.count > 1 {
            Picker("\(title) · 중복 시각", selection: $value.occurrence) {
                Text("선택 필요").tag(Int?.none)
                ForEach(options.indices, id: \.self) { index in
                    let local = options[index].formatted(Date.FormatStyle(timeZone: zone).timeZone(.iso8601(.long)))
                    Text("\(index + 1)번째 · \(local)").tag(Optional(index))
                }
            }
        }
    }
}

struct SprintBlockEditor: View {
    @ObservedObject var store: SprintStore
    let task: SprintTask
    let original: SprintBlock?
    @ViewState var zoneID: String
    @ViewState var slots: [SprintSlot]
    let saved: (Date) -> Void
    @ViewState private var repeats = 1
    @ViewState private var approved = [SprintSchedule.Conflict]()

    private func appendWeeks() {
        let last = slots.count - 1
        let series = slots[last].seriesID ?? UUID()
        slots[last].seriesID = series
        for week in 1...repeats {
            let next = slots[last].shifted(days: 7 * week, series: series)
            slots.append(next)
        }
    }

    private func commit(_ blocks: [SprintBlock]) -> Bool {
        let ok = store.update { data in
            guard data.tasks.contains(task) else { throw SprintIssue("변경된 작업입니다. 작업을 다시 선택하세요.") }
            try SprintSchedule.save(blocks, replacing: original, accepted: approved, in: &data)
        }
        if ok, let first = blocks.first { saved(first.start) }
        return ok
    }

    @ViewBuilder private func slotFields(_ zone: TimeZone) -> some View {
        ForEach($slots) { $slot in
            Section {
                SprintClockPicker(title: "시작", value: $slot.start, zone: zone)
                SprintClockPicker(title: "종료", value: $slot.end, zone: zone)
                Stepper(slot.lead == 0 ? "시작할 때 알림" : "시작 \(slot.lead)분 전 알림", value: $slot.lead, in: 0...1440, step: 5)
                if slots.count > 1 {
                    Button("이 회차 제외", role: .destructive) {
                        let id = slot.id
                        slots.removeAll { $0.id == id }
                    }
                }
            } header: {
                Text(slot.seriesID == nil ? "시간 블록" : "주간 반복 · 이 회차만 편집")
            }
        }
        if original == nil {
            Section {
                Button("다른 날짜·시간 추가", systemImage: "plus") {
                    if let last = slots.last { slots.append(last.shifted(days: 1, series: nil)) }
                }
                Stepper("마지막 블록을 매주 \(repeats)회 더 반복", value: $repeats, in: 1...52)
                Button("반복 회차 추가", systemImage: "repeat") { appendWeeks() }
            }
        }
    }

    @ViewBuilder private func overlaps(_ items: [SprintSchedule.Conflict]) -> some View {
        if !items.isEmpty {
            Section("겹치는 일정 · 현지 시각") {
                ForEach(items.indices, id: \.self) { index in
                    let item = items[index]
                    let other = store.data.tasks.first { $0.id == item.second.taskID }
                    Text("\(task.title) ↔ \(other?.title ?? task.title)")
                    Text(SprintSchedule.interval(item.start, item.end)).foregroundStyle(.secondary)
                }
                Toggle("시간을 옮기지 않고 겹치는 일정 유지", isOn: Binding(
                    get: { approved == items }, set: { approved = $0 ? items : [] }
                )).toggleStyle(.checkbox)
            }
        }
    }

    var body: some View {
        let zone = TimeZone(identifier: zoneID) ?? .current
        let proposal = Result { try slots.map { try $0.block(taskID: task.id, zone: zone, version: (original?.version ?? 0) + 1) } }
        let blocks = (try? proposal.get()) ?? []
        let conflicts = SprintSchedule.conflicts(blocks, with: store.data.blocks)
        SprintEditForm(title: task.title, action: original == nil ? "\(slots.count)개 예약" : "다시 예약",
                       enabled: !blocks.isEmpty && conflicts == approved, save: { commit(blocks) }) {
            Section {
                SprintZonePicker(zone: $zoneID).onChange(of: zoneID) { _, _ in
                    for index in slots.indices {
                        slots[index].start.occurrence = nil
                        slots[index].end.occurrence = nil
                    }
                }
                Text("표시한 시각을 선택한 시간대에 예약합니다. 실행은 별도 승인이 필요합니다.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            slotFields(zone)
            if case let .failure(error) = proposal { Text(error.localizedDescription).foregroundStyle(.red) }
            overlaps(conflicts)
            if !store.error.isEmpty { Text(store.error).foregroundStyle(.red) }
        }.onChange(of: conflicts) { _, _ in approved = [] }
    }
}
