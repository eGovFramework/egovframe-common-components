import SwiftUI

struct AssistantStatus: Decodable {
    struct Service: Decodable, Identifiable {
        let id, label, guide, web, download, bundle, version: String
        let installed: Bool
        var appState: String {
            guard installed else { return "앱 미확인" }
            let running = !NSRunningApplication.runningApplications(withBundleIdentifier:bundle).isEmpty
            return (running ? "실행 중" : "설치됨") + " · " + (version.isEmpty ? "버전 미확인" : version)
        }
    }
    let restriction: String
    let services: [Service]
}

@MainActor final class AssistantModel: ObservableObject {
    @Published var status: AssistantStatus?
    @Published var choice = "muse" {
        didSet { if choice != oldValue { preview = ""; message = "" } }
    }
    @Published var draft = "" { didSet { preview = "" } }
    @Published var busy = false
    @Published var message = ""
    @Published var preview = ""
    @Published var composing = false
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
        Section("AI 비서") {
            if model.busy { ProgressView().controlSize(.small) }
            if !model.message.isEmpty { Text(model.message).textSelection(.enabled) }
            if let status = model.status {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:178),spacing:12)],spacing:12) {
                    ForEach(status.services) { service in
                        GroupBox {
                            VStack(alignment:.leading,spacing:6) {
                                HStack {
                                    Text(service.label).font(.headline)
                                    Spacer()
                                    if model.choice == service.id { Image(systemName:"checkmark.circle.fill").foregroundStyle(.tint) }
                                }
                                Text(service.appState).font(.caption).foregroundStyle(.secondary)
                                HStack {
                                    Button("선택") { model.choice = service.id }
                                        .accessibilityLabel(service.label+" 선택")
                                    Spacer()
                                    Button(service.installed ? "앱 열기" : "웹 열기") {
                                        model.choice = service.id
                                        model.run(service.installed ? "app" : "web")
                                    }.disabled(!model.enabled)
                                }
                            }.padding(4)
                        }
                    }
                }
                if !status.restriction.isEmpty { Text(status.restriction).foregroundStyle(.orange) }
            }
            if let service = model.selected {
                Text(service.label+" · "+service.guide).fixedSize(horizontal:false,vertical:true)
                HStack {
                    Button("공식 웹 열기") { model.run("web") }.help(service.web)
                    Button("설치 안내") { model.run("download") }.help(service.download)
                    Spacer()
                    Button("요청 전달…") { model.composing = true }
                }.disabled(!model.enabled)
                Text("로그인과 권한은 서비스에서 확인하세요. 프로젝트 자료나 대화를 자동으로 전달하지 않습니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.disabled(model.busy)
        .sheet(isPresented:$model.composing,onDismiss:{ model.preview = "" }) {
            if let service = model.selected {
                VStack(alignment:.leading,spacing:12) {
                    Text(service.label + (model.preview.isEmpty ? " · 요청 작성" : " · 요청 확인")).font(.title2.bold())
                    if model.preview.isEmpty {
                        Text("공개 가능한 내용만 작성하세요. 프로젝트와 대화는 가져오지 않습니다.").foregroundStyle(.secondary)
                        TextEditor(text:$model.draft).autocorrectionDisabled().border(.quaternary).accessibilityLabel("비서에게 보낼 요청")
                        HStack {
                            Text("\(model.draft.utf8.count) / 8192 B").font(.caption)
                            Spacer()
                            Button("입력 지우기") { model.draft = "" }.disabled(model.draft.isEmpty)
                        }
                        HStack {
                            Button("닫기") { model.composing = false }.keyboardShortcut(.cancelAction)
                            Spacer()
                            Group {
                                Button("웹 전달 미리보기") { model.preview = "web" }
                                if service.installed { Button("앱 전달 미리보기") { model.preview = "app" } }
                            }.disabled(!model.valid || !model.enabled)
                        }
                    } else {
                        Text(model.preview == "app" ? "Mac 앱" : service.web)
                        ScrollView { Text(verbatim:model.draft).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }
                        Text("기존 클립보드를 덮어씁니다. 다른 기기와 공유될 수 있습니다. 붙여넣기와 전송은 직접 진행하세요.").foregroundStyle(.secondary)
                        HStack {
                            Button("수정") { model.preview = "" }
                            Spacer()
                            Button("취소") { model.composing = false }.keyboardShortcut(.cancelAction)
                            Button("복사하고 열기") {
                                model.run(model.preview,copy:true)
                                model.composing = false
                            }.disabled(!model.enabled || !model.valid)
                        }
                    }
                }.padding().frame(width:480,height:360)
            }
        }
    }
}
