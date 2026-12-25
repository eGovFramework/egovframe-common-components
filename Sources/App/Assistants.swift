import SwiftUI

struct AssistantStatus: Decodable {
    struct Service: Decodable, Identifiable {
        let id, label, guide, web, bundle, version: String
        let app, download, docs: String?
        let installed: Bool
        var appState: String {
            guard app != nil else { return "웹 전용" }
            guard installed else { return "Mac 앱 미확인" }
            let running = !NSRunningApplication.runningApplications(withBundleIdentifier:bundle).isEmpty
            return (running ? "실행 중" : "설치됨") + " · " + (version.isEmpty ? "버전 미확인" : version)
        }
    }
    let restriction: String
    let services: [Service]
}

@MainActor final class AssistantModel: ObservableObject {
    var openOnArrival = false
    @Published var status: AssistantStatus?
    @Published var choice = "muse" {
        didSet { if choice != oldValue { draft = ""; message = ""; composing = false } }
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
                } else if choice == args[1] {
                    if copy { draft = "" }
                    message = reply
                }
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
        Section {
            if model.busy && model.status == nil { WBLoading("비서 확인 중…") }
            else if model.busy { WBInlineProgress("비서 요청 처리 중…") }
            if !model.message.isEmpty {
                if model.status == nil {
                    WBRecovery(title:"비서 상태 확인 실패",detail:model.message) { model.run() }
                } else { Text(model.message).textSelection(.enabled) }
            }
            if let status = model.status {
                if !status.restriction.isEmpty {
                    Label(status.restriction,systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
                }
                ForEach(status.services) { service in
                    let selected = model.choice == service.id
                    VStack(alignment:.leading,spacing:8) {
                        HStack {
                            Button {
                                model.choice = service.id
                            } label: {
                                Label(service.label,systemImage:selected ? "checkmark.circle.fill" : "circle")
                            }.buttonStyle(.plain).help("사용 방법 및 설치 안내")
                            Spacer()
                            Text(service.appState).font(.caption).foregroundStyle(.secondary)
                            Group {
                                if service.installed {
                                    Button("앱 열기") {
                                        model.choice = service.id
                                        model.run("app")
                                    }.accessibilityLabel(service.label + " 앱 열기")
                                }
                                Button("웹 열기") {
                                    model.choice = service.id
                                    model.run("web")
                                }.help(service.web).accessibilityLabel(service.label + " 웹 열기")
                                Button("요청 작성…") {
                                    model.choice = service.id
                                    model.composing = true
                                }.accessibilityLabel(service.label + " 요청 작성")
                            }.disabled(!model.enabled)
                        }
                        if selected {
                            Text(service.guide).fixedSize(horizontal:false,vertical:true).foregroundStyle(.secondary)
                            HStack {
                                if let download = service.download {
                                    Button("설치 안내") { model.run("download") }.help(download)
                                }
                                if let docs = service.docs {
                                    Button("공식 도움말") { model.run("docs") }.help(docs)
                                }
                            }.disabled(!model.enabled)
                        }
                    }
                }
            }
        } header: {
            WBSectionTitle("AI 비서",symbol:"bubble.left.and.bubble.right")
        } footer: {
            Text("이름을 선택하면 사용 방법을 볼 수 있습니다. 앱과 웹을 열 때 프로젝트나 대화를 전달하지 않습니다. 작성한 요청은 확인 후 복사만 하며 직접 붙여넣고 전송해야 합니다.")
        }
        .disabled(model.busy)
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
                        Text(model.preview == "app" ? (service.app ?? service.label) + ".app" : service.web)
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
