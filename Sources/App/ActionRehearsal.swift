import SwiftUI

struct RehearsalSummary: View {
    let target, change, before, after, recovery: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(target, systemImage: "scope").font(.headline)
            Text(change)
            Text("변경 전: \(before)")
            Text("변경 후: \(after)")
            Label(recovery, systemImage: "arrow.uturn.backward").font(.callout).foregroundStyle(.secondary)
        }.fixedSize(horizontal: false, vertical: true).accessibilityElement(children: .combine)
    }
}

extension MacSetting {
    static func matching(_ query: String) -> MacSetting? {
        let text = query.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty else { return nil }
        let words = text.lowercased().split(whereSeparator: \.isWhitespace)
        if words.contains("appleshowallextensions") { return .extensions }
        if words.contains("autohide") { return .dock }
        if text == "잠자기" { return .awake }
        return allCases.first { $0.descriptor.title.localizedStandardContains(text) }
            ?? allCases.first { $0.matches(text) }
    }
}

extension MacChange {
    var summary: RehearsalSummary {
        let kind: String
        switch (before, after) {
        case (.flag(nil), _), (.awake(nil), _): kind = "추가"
        case (_, .flag(nil)), (_, .awake(nil)): kind = "삭제"
        default: kind = "변경"
        }
        return RehearsalSummary(target: "이 Mac · 현재 사용자 · " + setting.descriptor.title,
                                change: kind + " · " + setting.descriptor.impact,
                                before: before.label, after: after.label,
                                recovery: setting == .awake ? "요청을 해제할 수 있습니다. 해제한 요청은 다시 시작해야 합니다." : "macOS 설정 → 변경 기록에서 원래 값으로 복원하세요.")
    }

    @MainActor static func proposals(for setting: MacSetting, on target: MacChangeTarget, at now: Date) throws -> [MacChange] {
        guard setting.descriptor.canWrite else { throw MacChangeResult.unsupported }
        let value = try target.read(setting).get()
        let options: [MacValue]
        switch value {
        case .flag: options = [.flag(true), .flag(false)]
        case .awake(nil): options = [15, 30, 60, 120].map { .awake(now.addingTimeInterval(Double($0 * 60))) }
        case .awake: options = [.awake(nil)]
        }
        return options.compactMap {
            let proposal = MacChange(setting: setting, before: value, after: $0, checked: now)
            return proposal.validate(at: now) == nil ? proposal : nil
        }
    }
}

struct ActionRehearsal: View {
    let route: Int
    let query: String
    @Environment(\.dismiss) private var dismiss
    @EnvironmentObject private var model: Model
    @ViewState private var setting: MacSetting?
    @ViewState private var options: [MacChange] = []
    @ViewState private var choice: UUID?
    @ViewState private var error = ""
    private var proposal: MacChange? { options.first { $0.id == choice } }

    private func read(_ target: MacSetting?) {
        options = []; choice = nil; error = ""
        guard let target else { return }
        do {
            options = try MacChange.proposals(for: target, on: MacPreferencesSystem.shared, at: Date())
            choice = options.first?.id
            if options.isEmpty { error = "유효한 변경이 없습니다. 현재 값과 요청 종료 시각을 확인하세요." }
        } catch let issue as MacChangeResult { error = issue.rawValue }
        catch { self.error = "현재 값 조회 실패" }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("변경 미리보기").font(.title2.bold())
            Text(MenuGroup.scope(route) + " → " + pages[route]).foregroundStyle(.secondary)
            Form {
                Section("읽기 전용 · 명령을 실행하거나 변경을 승인하지 않습니다") {
                    if route == WorkPage.macPreferences.rawValue {
                        Picker("대상", selection: $setting) {
                            Text("설정 선택").tag(MacSetting?.none)
                            ForEach(MacSetting.allCases) { Text($0.descriptor.title).tag(Optional($0)) }
                        }
                        if options.count > 1 {
                            Picker("제안할 값", selection: $choice) {
                                ForEach(options) { Text($0.after.label).tag(Optional($0.id)) }
                            }
                        }
                        if let proposal {
                            proposal.summary
                            Text("검토 기한 \(proposal.reviewUntil.formatted(date: .omitted, time: .standard)) · 값이 바뀌면 재검토합니다.")
                        } else if let setting {
                            Text("미리보기 불가 · \(error)")
                            Text(setting.descriptor.path)
                        }
                    } else if route == 2 {
                        RehearsalSummary(target: "이 Mac의 네트워크", change: "조회 · 인터페이스와 DNS 설정 확인. 인터넷 속도나 도달성을 보장하지 않습니다.", before: "현재 설정", after: "변경 없음", recovery: "설정 복원 불필요 · 추가 검사는 해당 화면에서 확인하세요.")
                    } else {
                        Text("미리보기 불가 · 대상과 변경 전후를 확정할 수 없습니다. 원래 화면에서 대상·권한과 복원 방법을 확인하세요.")
                    }
                }
            }.formStyle(.grouped)
            HStack {
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                if let setting { Button("다시 읽기") { read(setting) } }
                Spacer()
                if let proposal {
                    Button("macOS 설정에서 검토…") {
                        let store = MacPreferencesStore.shared
                        store.focus(proposal.setting)
                        store.requestedReview = proposal
                        dismiss()
                        model.palette = false
                        model.navigate(route)
                    }
                }
            }
        }.padding(20).frame(minWidth: 480, idealWidth: 530, minHeight: 400, idealHeight: 450)
            .onAppear { if route == WorkPage.macPreferences.rawValue { setting = MacSetting.matching(query) } }
            .onChange(of: setting) { _, value in read(value) }
    }
}
