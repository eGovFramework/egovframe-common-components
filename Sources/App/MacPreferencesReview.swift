import SwiftUI

private struct MacChangeDetails: View {
    let change: MacChange
    var body: some View {
        let item = change.setting.descriptor
        VStack(alignment: .leading, spacing: 5) {
            Text(item.title).font(.headline)
            Text("\(change.before.label) → \(change.after.label)")
            Text(item.impact).fixedSize(horizontal: false, vertical: true)
            if let name = item.restart {
                Text("현재 사용자 · \(name) 재시작이 필요할 수 있음 · 별도 동의 후 재시작")
            } else {
                Text("이 앱의 일시적 요청 · 재시작 불필요")
            }
            Text(item.verification).foregroundStyle(.secondary).font(.caption)
        }
    }
}

struct MacChangePreview: View {
    let batch: ChangeSet
    let apply: (ChangeSet) -> Void
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        let undo = batch.changes.first?.restoring != nil
        Form {
            Section(undo ? "원래 값으로 복원" : "변경 미리보기") {
                ForEach(batch.changes) { change in MacChangeDetails(change: change) }
            }
            Text("현재 값이 달라졌으면 멈춥니다. 확인된 변경만 기록에서 되돌릴 수 있습니다.")
        }.formStyle(.grouped).frame(width: 470, height: 285)
        HStack {
            Spacer()
            Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
            Button(undo ? "복원" : "적용") { apply(batch); dismiss() }.buttonStyle(.borderedProminent)
        }.padding()
    }
}

struct MacPreset: View {
    @ObservedObject var store: MacPreferencesStore
    @Environment(\.dismiss) private var dismiss
    @ViewState private var chosen = Set<MacSetting>()
    @ViewState private var review: ChangeSet?

    private let choices: [MacSetting] = [.extensions, .dock, .awake]

    private func proposal(_ id: MacSetting, at date: Date) -> MacChange? {
        guard let before = store.observations[id]?.original else { return nil }
        if case .awake(.some) = before { return nil }
        let after: MacValue = id == .awake ? .awake(date.addingTimeInterval(3600)) : .flag(true)
        guard before != after else { return nil }
        return MacChange(setting: id, before: before, after: after)
    }

    var body: some View {
        Form {
            if let review {
                Section("개발 준비 · 변경 미리보기") {
                    ForEach(review.changes) { change in MacChangeDetails(change: change) }
                }
                Text("현재 값이 달라졌으면 멈춥니다. 확인된 변경은 항목별로 되돌릴 수 있습니다.")
            } else {
                Section("개발 준비 · 원하는 항목만 선택하세요") {
                    ForEach(choices) { id in
                        let available = proposal(id, at: Date()) != nil
                        Toggle(isOn: Binding(get: { chosen.contains(id) }, set: { value in
                            if value { chosen.insert(id) } else { chosen.remove(id) }
                        })) {
                            VStack(alignment: .leading, spacing: 4) {
                                Text(id == .awake ? "60분 동안 깨어 있기" : id.descriptor.title)
                                Text("현재: \(store.observations[id]?.value ?? "확인 불가")").font(.caption).foregroundStyle(.secondary)
                            }
                        }.toggleStyle(.checkbox).disabled(!available)
                    }
                }
                Text("이미 설정했거나 직접 변경할 수 없는 항목은 선택할 수 없습니다. 네트워크 진단이나 세션 권한은 바뀌지 않습니다.")
            }
        }.formStyle(.grouped).frame(width: 500, height: review == nil ? 310 : 480)
        HStack {
            Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
            Spacer()
            if let batch = review {
                Button("다시 선택") { review = nil }
                Button("선택한 항목 적용") { store.apply(batch); dismiss() }.buttonStyle(.borderedProminent)
            } else {
                Button("미리보기") {
                    let now = Date()
                    let changes = choices.filter { chosen.contains($0) }.compactMap { proposal($0, at: now) }
                    if !changes.isEmpty { review = ChangeSet(changes: changes) }
                }.disabled(!chosen.contains { proposal($0, at: Date()) != nil })
            }
        }.padding()
        .onChange(of: store.observations[.awake]?.original) { _, _ in if review == nil { chosen.remove(.awake) } }
    }
}

struct MacChangeHistory: View {
    @ObservedObject var store: MacPreferencesStore
    let query: String
    @Binding var preview: ChangeSet?
    let selectedID: UUID?

    var body: some View {
        let rows = store.history.flatMap(\.changes)
        let restored = Set(rows.compactMap { $0.result == .verified ? $0.restoring : nil })
        let matches = rows.filter { (selectedID == nil || selectedID == $0.id) && $0.setting.matches(query) }
        Section("변경 기록 · 이 Mac") {
            if matches.isEmpty { Text("해당하는 변경 기록이 없습니다.").foregroundStyle(.secondary) }
            ForEach(matches) { change in
                HStack {
                    VStack(alignment: .leading, spacing: 4) {
                        Text(change.setting.descriptor.title).font(.headline)
                        Text("\(change.before.label) → \(change.after.label)")
                        Text("\(change.checked.formatted(date: .abbreviated, time: .standard)) · \(change.restoring != nil ? "복원 · " : "")\(change.result.rawValue)")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if restored.contains(change.id) { Text("복원됨") }
                    else if change.setting.descriptor.canRestore, let undo = change.undo(at: Date()) {
                        if store.observations[change.setting]?.original == change.after {
                            Button("되돌리기…") { preview = ChangeSet(changes: [undo]) }
                        } else { Text("현재 값 다름 · 복원 불가").foregroundStyle(.secondary) }
                    }
                }
            }
        }
    }
}

struct MacReadinessSummary: View {
    let navigate: (Int) -> Void
    @EnvironmentObject private var store: SprintStore
    @ViewState private var observation: SettingObservation?
    @ViewState private var revision = 0

    var body: some View {
        let upcoming = store.data.blocks.contains {
            $0.start > Date() && ["예약", "승인 대기"].contains($0.status)
        }
        Section("이 Mac 설정") {
            HStack {
                if upcoming, let observation, observation.state != .known {
                    Label("예약 알림 확인 필요 · \(observation.value)", systemImage: "bell.badge")
                } else if upcoming {
                    Label(observation == nil ? "알림 확인 중…" : "예약 알림 · \(observation?.value ?? "")", systemImage: "bell")
                } else { Label("권한과 작업 중 전원 관리", systemImage: "desktopcomputer") }
                Spacer()
                Button("설정 보기") {
                    MacPreferencesStore.shared.focus(upcoming ? .notifications : .awake)
                    navigate(WorkPage.macPreferences.rawValue)
                }
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in revision += 1 }
        .onWorkbenchRefresh { revision += 1 }
        .task(id: upcoming ? revision : -1) {
            if upcoming {
                let value = await MacPreferencesSystem.shared.notifications()
                if !Task.isCancelled { observation = value }
            } else { observation = nil }
        }
    }
}
