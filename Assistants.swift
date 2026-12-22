import SwiftUI

struct AssistantStatus: Decodable {
    struct Service: Decodable, Identifiable {
        let id, label, guide, web, download: String
        let installed: Bool
    }
    let restriction: String
    let services: [Service]
}

@MainActor final class AssistantModel: ObservableObject {
    @Published var status: AssistantStatus?
    @Published var choice = "muse"
    @Published var draft = ""
    @Published var busy = false
    @Published var message = ""
    @Published var preview = ""
    var selected: AssistantStatus.Service? { status?.services.first { $0.id == choice } }
    var enabled: Bool { status?.restriction.isEmpty == true && !busy }
    var valid: Bool { draft.utf8.count <= 8192 && !draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty }
    func run(_ mode: String? = nil, copy: Bool = false) {
        guard !busy else { return }
        if let mode {
            guard enabled, let service = selected, mode != "app" || service.installed,
                  !copy || (valid && preview == mode) else { return }
        }
        let args = mode.map { [copy ? "handoff" : "open", choice, $0] } ?? ["status"]
        let input = copy ? draft : nil
        preview = ""
        busy = true
        message = ""
        Task {
            defer { busy = false }
            do {
                let reply = try await Task.detached { try query("assistants",args,input:input) }.value
                if mode == nil {
                    status = try JSONDecoder().decode(AssistantStatus.self,from:Data(reply.utf8))
                } else { message = reply }
            } catch {
                if mode == nil { status = nil }
                message = error.localizedDescription
            }
        }
    }
}

struct AssistantPanel: View {
    @ObservedObject var model: AssistantModel
    var body: some View {
        Section("AI 비서 연동") {
            if model.busy { ProgressView().controlSize(.small) }
            if !model.message.isEmpty { Text(model.message).textSelection(.enabled) }
            if let status = model.status {
                Picker("비서",selection:$model.choice) {
                    ForEach(status.services) { service in Text(service.label).tag(service.id) }
                }.pickerStyle(.segmented).labelsHidden()
                if !status.restriction.isEmpty { Text(status.restriction).foregroundStyle(.orange) }
            }
        }.disabled(model.busy)
        if let service = model.selected {
            Section(service.label) {
                LabeledContent("Mac 앱",value:service.installed ? "설치 확인" : "미확인")
                Text(service.guide).fixedSize(horizontal:false,vertical:true)
                HStack {
                    Button("공식 웹 열기") { model.run("web") }.help(service.web)
                    if service.installed { Button("Mac 앱 열기") { model.run("app") } }
                    Button("설치 안내") { model.run("download") }.help(service.download)
                }.disabled(!model.enabled)
                Text("앱 설치 여부만 확인합니다. 로그인·비서 활성화·계정 권한은 서비스에서 확인하세요.").font(.caption).foregroundStyle(.secondary)
            }
            Section("요청 전달") {
                Text("공개 가능한 내용만 작성하세요. 프로젝트·대화는 가져오지 않으며 자동으로 전송하지 않습니다.").foregroundStyle(.secondary)
                TextEditor(text:$model.draft).autocorrectionDisabled().frame(height:130).border(.quaternary).accessibilityLabel("비서에게 보낼 요청")
                HStack {
                    Text("\(model.draft.utf8.count) / 8192 B").font(.caption)
                    Spacer()
                    Button("입력 지우기") { model.draft = "" }.disabled(model.draft.isEmpty)
                }
                HStack {
                    Button("복사 후 웹 열기…") { model.preview = "web" }
                    if service.installed { Button("복사 후 앱 열기…") { model.preview = "app" } }
                }.disabled(!model.enabled || !model.valid)
            }.disabled(model.busy)
            .sheet(isPresented:Binding(get:{ !model.preview.isEmpty },set:{ if !$0 { model.preview = "" } })) {
                VStack(alignment:.leading,spacing:12) {
                    Text(service.label + " · 요청 확인").font(.title2.bold())
                    Text(model.preview == "app" ? "Mac 앱" : service.web)
                    ScrollView { Text(verbatim:model.draft).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }
                    Text("기존 클립보드를 덮어씁니다. 다른 기기와 공유될 수 있습니다. 붙여넣기와 전송은 직접 진행하세요.").foregroundStyle(.secondary)
                    HStack {
                        Spacer()
                        Button("취소") { model.preview = "" }.keyboardShortcut(.cancelAction)
                        Button("복사하고 열기") { model.run(model.preview,copy:true) }.disabled(!model.enabled || !model.valid)
                    }
                }.padding().frame(width:480,height:360)
            }
        }
    }
}
