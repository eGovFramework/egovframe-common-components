import SwiftUI

struct ScopeSetting: Decodable, Identifiable {
    struct Option: Decodable, Identifiable { let id, label: String }
    let id, label, value: String
    let options: [Option]
    let condition, confirmation, date: String?
}

struct EnvironmentScope: View {
    let profile: String
    let settings: [ScopeSetting]
    let onSave: (EnvironmentCheck) -> Void
    @Environment(\.dismiss) private var dismiss
    private final class Draft: ObservableObject {
        @Published var choices: [String:String]
        @Published var confirmed: Set<String> = []
        @Published var saving = false
        @Published var error = ""
        init(_ settings: [ScopeSetting]) {
            choices = Dictionary(uniqueKeysWithValues:settings.map { ($0.id,$0.value) })
        }
    }
    @StateObject private var draft: Draft

    init(profile: String, settings: [ScopeSetting], onSave: @escaping (EnvironmentCheck) -> Void) {
        self.profile = profile
        self.settings = settings
        self.onSave = onSave
        _draft = StateObject(wrappedValue:Draft(settings))
    }

    private func save() {
        struct Request: Encodable { let choices: [String:String]; let confirm: [String] }
        let input = Request(choices:draft.choices,confirm:draft.confirmed.sorted())
        let key = profile
        draft.saving = true
        Task {
            defer { draft.saving = false }
            do {
                let report = try await Task.detached {
                    let text = String(decoding:try JSONEncoder().encode(input),as:UTF8.self)
                    let json = try query("baseline",[key,"scope"],input:text)
                    return try JSONDecoder().decode(EnvironmentCheck.self,from:Data(json.utf8))
                }.value
                onSave(report)
                dismiss()
            } catch { draft.error = error.localizedDescription }
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text(profile == "si" ? "실행환경 · 적용 범위" : "운영환경 · 기능별 점검").font(.title2.bold())
            Text(profile == "si" ? "웹 서비스와 DB는 사용할 때만 필수입니다. 사용하지 않으면 ‘해당 없음’을 고르세요." : "관제·소통 제품은 각 항목의 구성 창에서 관리합니다. 직접 확인은 30일간 유효합니다.")
            Text("자동 감지는 이 Mac에서 확인 가능한 근거를 사용합니다. 설정을 저장해도 제품을 설치하거나 서버에 접속하지 않습니다.").foregroundStyle(.secondary)
            ScrollView {
                VStack(alignment:.leading,spacing:12) {
                    ForEach(settings) { row in
                        Divider()
                        HStack {
                            VStack(alignment:.leading) {
                                Text(row.label).font(.headline)
                                if let condition = row.condition { Text(condition+" 시 필수").foregroundStyle(.secondary) }
                            }
                            Spacer()
                            Picker(row.label,selection:Binding(get:{draft.choices[row.id] ?? row.value},set:{ value in
                                draft.choices[row.id] = value
                                draft.confirmed.remove(row.id)
                            })) {
                                ForEach(row.options) { option in Text(option.label).tag(option.id) }
                            }.labelsHidden().frame(width:215)
                        }
                        if draft.choices[row.id] == "external", let text = row.confirmation {
                            if let date = row.date { Text("최근 직접 확인: "+date+" · 아래에 체크하면 갱신합니다.").font(.caption) }
                            Toggle(text,isOn:Binding(get:{draft.confirmed.contains(row.id)},set:{ yes in
                                if yes { draft.confirmed.insert(row.id) } else { draft.confirmed.remove(row.id) }
                            }))
                        }
                    }
                }.padding(.trailing,8)
            }
            if !draft.error.isEmpty { Text(draft.error).foregroundStyle(.orange) }
            HStack {
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if draft.saving { ProgressView().controlSize(.small) }
                Button("저장하고 다시 점검") { save() }.keyboardShortcut(.defaultAction)
            }
        }.disabled(draft.saving).interactiveDismissDisabled(draft.saving).padding(20).frame(width:580,height:520)
    }
}
