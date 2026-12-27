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
        let token: String
        @Published var choices: [String:String]
        @Published var confirmed: Set<String> = []
        @Published var saving = false
        @Published var error = ""
        init(_ settings: [ScopeSetting], token: String) {
            self.token = token
            choices = Dictionary(uniqueKeysWithValues:settings.map { ($0.id,$0.value) })
        }
    }
    @StateObject private var draft: Draft

    init(profile: String, settings: [ScopeSetting], token: String, onSave: @escaping (EnvironmentCheck) -> Void) {
        self.profile = profile
        self.settings = settings
        self.onSave = onSave
        _draft = StateObject(wrappedValue:Draft(settings,token:token))
    }

    private func save() {
        struct Request: Encodable { let choices: [String:String]; let confirm: [String]; let scopeToken: String }
        let input = Request(choices:draft.choices,confirm:draft.confirmed.sorted(),scopeToken:draft.token)
        let key = profile
        draft.error = ""
        draft.saving = true
        Task {
            defer { draft.saving = false }
            do {
                let report = try await Task.detached {
                    let text = String(decoding:try JSONEncoder().encode(input),as:UTF8.self)
                    let data = try queryData("baseline",[key,"scope"],input:text)
                    return try JSONDecoder().decode(EnvironmentCheck.self,from:data)
                }.value
                onSave(report)
                dismiss()
            } catch { draft.error = error.localizedDescription }
        }
    }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            Text(profile == "si" ? "실행환경 · 적용 범위" : "운영환경 · 기능별 점검").font(.title2.bold())
            Text(profile == "si" ? "웹 서비스와 DB는 사용할 때만 필수입니다. 사용하지 않으면 ‘해당 없음’을 고르세요." : "운영 도구는 각 항목의 구성 창에서 선택하세요. 로그와 인증서는 자동 감지 시 저장한 장비를 우선하고, 특정 제품을 지정하면 이 Mac만 점검합니다. 직접 확인은 30일간 유효합니다.")
                .fixedSize(horizontal: false, vertical: true)
            Form {
                Section {
                    ForEach(settings) { row in
                        Picker(selection:Binding(get:{draft.choices[row.id] ?? row.value},set:{ value in
                            draft.choices[row.id] = value
                            draft.confirmed.remove(row.id)
                        })) {
                            ForEach(row.options) { option in Text(option.label).tag(option.id) }
                        } label: {
                            VStack(alignment:.leading,spacing:3) {
                                Text(row.label)
                                if let condition = row.condition {
                                    Text(condition+" 시 필수").font(.caption).foregroundStyle(.secondary)
                                }
                            }
                        }
                        if draft.choices[row.id] == "external", let text = row.confirmation {
                            Toggle(isOn:Binding(get:{draft.confirmed.contains(row.id)},set:{ yes in
                                if yes { draft.confirmed.insert(row.id) } else { draft.confirmed.remove(row.id) }
                            })) {
                                VStack(alignment:.leading,spacing:3) {
                                    Text(text)
                                    if let date = row.date {
                                        Text("최근 직접 확인: "+date+" · 체크하면 갱신합니다.").font(.caption).foregroundStyle(.secondary)
                                    }
                                }.fixedSize(horizontal:false,vertical:true)
                            }.toggleStyle(.checkbox)
                        }
                    }
                }
            }.formStyle(.grouped).scrollContentBackground(.hidden)
            Text("저장하면 로컬 정보와 기존 점검 기록을 다시 읽습니다. 제품을 설치하거나 서버에 접속하지 않습니다.")
                .font(.callout).foregroundStyle(.secondary)
            if !draft.error.isEmpty { Text(draft.error).foregroundStyle(.orange).textSelection(.enabled) }
            HStack {
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                if draft.saving { ProgressView().controlSize(.small) }
                Button("저장하고 다시 점검") { save() }.keyboardShortcut(.defaultAction)
            }
        }.disabled(draft.saving).interactiveDismissDisabled(draft.saving).padding(20).frame(width:580,height:520)
    }
}
