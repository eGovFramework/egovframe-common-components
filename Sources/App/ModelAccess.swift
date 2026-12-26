import SwiftUI
import UniformTypeIdentifiers

extension Notification.Name {
    static let modelAccessChanged = Notification.Name("ModelAccessChanged")
}

struct ModelAccessButton: View {
    @ViewState private var showing = false

    var body: some View {
        Button("모델 접근", systemImage: "lock.shield") { showing = true }
            .sheet(isPresented: $showing) { ModelAccessPanel() }
    }
}

private struct AccessRule: Codable, Equatable {
    var publicOnly: Bool
    var areas: Set<String>
}

private struct AccessModelRow: Decodable, Identifiable {
    let id, label, location: String
    let forced, usable: Bool
    let rule: AccessRule
}

private struct AccessReply: Decodable {
    let models: [AccessModelRow]?
    let sources, tasks: [String]?
    let revision, message, prompt, approval, answer: String?
}

private struct AccessRequest: Encodable, Sendable {
    let access: String
    var id, revision, source, task, approval: String?
    var confirmed: Bool?
    var rule: AccessRule?

    func run() async throws -> AccessReply {
        let process = Process()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let input = String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
            let data = try runCommand(process, "sprint-proposal", [], input: input, progress: nil)
            try Task.checkCancellation()
            return try JSONDecoder().decode(AccessReply.self, from: data)
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}

private struct ModelAccessPanel: View {
    @Environment(\.dismiss) private var dismiss
    @ViewState private var catalog: AccessReply?
    @ViewState private var selected = ""
    @ViewState private var search = ""
    @ViewState private var draft = AccessRule(publicOnly: true, areas: [])
    @ViewState private var source = ""
    @ViewState private var purpose = ""
    @ViewState private var preview: AccessReply?
    @ViewState private var answer = ""
    @ViewState private var message = ""
    @ViewState private var job: Task<Void, Never>?
    @ViewState private var confirm = false

    private var model: AccessModelRow? { catalog?.models?.first { $0.id == selected } }
    private var dirty: Bool { model.map { $0.rule != draft } ?? false }
    private let areas = [("public", "공개 자료 수집·단순 처리"), ("knowledge", "지식관리 질문"),
                         ("expert", "전문가 설명"), ("sprint", "스프린트 개선안"),
                         ("collaboration", "프로젝트 협업·에이전트 실행·평가")]

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("모델 접근").font(.title2.bold())
                Spacer()
                Button("목록 새로고침") { perform(AccessRequest(access: "list")) }.disabled(job != nil || dirty)
                Button("닫기") { dismiss() }.disabled(dirty || job != nil)
            }
            if let models = catalog?.models {
                TextField("제공자 또는 모델 검색", text: $search).textFieldStyle(.roundedBorder).disabled(dirty || job != nil)
                Picker("모델", selection: $selected) {
                    Text("선택하세요").tag("")
                    ForEach(models.filter { $0.id == selected || search.isEmpty || ($0.id + " " + $0.label).localizedCaseInsensitiveContains(search) }) { item in
                        Text(verbatim: (item.rule.publicOnly ? "공개 전용 · " : "") + item.id).tag(item.id)
                    }
                }.disabled(dirty || job != nil)
                .onChange(of: selected) { loadSelection() }
            }
            if let job {
                HStack { ProgressView().controlSize(.small); Text("처리 중…"); Button("중단") { job.cancel() } }
            }
            if !message.isEmpty { Text(verbatim: message).foregroundStyle(.secondary).textSelection(.enabled) }
            Form {
                if let model {
                    Section("이 Mac의 허용 영역") {
                        Text(verbatim: model.label + " · " + model.location)
                        Toggle("공개 자료 전용", isOn: $draft.publicOnly).disabled(model.forced)
                            .onChange(of: draft.publicOnly) { if draft.publicOnly { draft.areas.formIntersection(["public"]) } }
                        if model.forced {
                            Text("Contribution·무료 공개 모델은 내부 자료와 프로젝트에 접근할 수 없습니다. 목록에 있어도 제공자 계정에 따라 호출이 거절될 수 있습니다.")
                                .foregroundStyle(.secondary)
                        }
                        ForEach(areas, id: \.0) { key, label in
                            Toggle(label, isOn: Binding(get: { draft.areas.contains(key) }, set: { enabled in
                                if enabled { draft.areas.insert(key) } else { draft.areas.remove(key) }
                            })).disabled(draft.publicOnly && key != "public")
                        }
                        Text("기존 저장소·세션 권한과 제공자 예비량 제한도 적용됩니다. 실행 중인 일반 터미널의 설정은 바꾸지 않습니다.").font(.callout).foregroundStyle(.secondary)
                        HStack {
                            Button("모두 차단") { draft.areas.removeAll() }
                            Spacer()
                            Button("변경 취소") { loadSelection() }.disabled(!dirty)
                            Button("접근 저장") { perform(AccessRequest(access: "save", id: selected, revision: catalog?.revision, rule: draft)) }
                                .disabled(!dirty).buttonStyle(.borderedProminent)
                        }
                    }
                    if !dirty && draft.areas.contains("public") { publicWork(model) }
                } else {
                    Text("모델을 선택해 접근 범위를 관리하세요. 공개 전용 모델에는 공개 릴리즈 자료만 전송할 수 있습니다.")
                }
            }.formStyle(.grouped).disabled(job != nil)
        }
        .padding().frame(minWidth: 570, idealWidth: 680, minHeight: 530, idealHeight: 720)
        .interactiveDismissDisabled(dirty || job != nil)
        .onAppear { perform(AccessRequest(access: "list")) }
        .onDisappear { job?.cancel() }
        .onChange(of: source) { clear() }
        .onChange(of: purpose) { clear() }
        .onChange(of: draft) { clear() }
    }

    @ViewBuilder private func publicWork(_ model: AccessModelRow) -> some View {
        Section("공개 자료 협업") {
            if !model.usable {
                Text("등록된 기본 제공자 또는 관리 중인 추론 서버만 사용할 수 있습니다.")
            } else {
                Text("GitHub에서 인증 없이 최신 릴리즈를 읽습니다. 본문은 최대 4,000자이며 내부 문서·대화·파일·도구는 전달하지 않습니다.")
                Picker("공개 출처", selection: $source) { ForEach(catalog?.sources ?? [], id: \.self) { Text($0) } }
                Picker("단순 작업", selection: $purpose) { ForEach(catalog?.tasks ?? [], id: \.self) { Text($0) } }
                Button("공개 자료 수집·미리보기") {
                    clear()
                    perform(AccessRequest(access: "preview", id: selected, revision: catalog?.revision, source: source, task: purpose))
                }
                if let prompt = preview?.prompt, let approval = preview?.approval {
                    Text("전송 전문 · 모델에 따라 과금될 수 있습니다.").font(.headline)
                    Text(verbatim: prompt).textSelection(.enabled)
                    Button("전송 검토…") { confirm = true }
                        .confirmationDialog("\(selected) · \(source) · \(purpose)", isPresented: $confirm, titleVisibility: .visible) {
                            Button("이번 한 번 전송") {
                                preview = nil
                                perform(AccessRequest(access: "send", id: selected, revision: catalog?.revision, source: source,
                                                      task: purpose, approval: approval, confirmed: true))
                            }
                            Button("취소", role: .cancel) {}
                        }
                }
                if !answer.isEmpty {
                    Text("검토 전 모델 결과 · 자동 반영되지 않습니다").font(.headline)
                    Text(verbatim: answer).textSelection(.enabled)
                    Button("텍스트로 저장…") {
                        let panel = NSSavePanel()
                        panel.allowedContentTypes = [.plainText]
                        panel.nameFieldStringValue = "공개 자료 요약.txt"
                        guard panel.runModal() == .OK, let url = panel.url else { return }
                        do {
                            try "공개 출처: https://github.com/\(source)/releases\n모델: \(selected)\n작업: \(purpose)\n\n\(answer)".write(to: url, atomically: true, encoding: .utf8)
                            message = "파일을 저장했습니다."
                        } catch { message = "저장 위치와 쓰기 권한을 확인하세요." }
                    }
                }
            }
        }
    }

    private func clear() { preview = nil; answer = ""; confirm = false }
    private func loadSelection() {
        clear()
        if let model { draft = model.rule }
    }

    private func perform(_ request: AccessRequest) {
        guard job == nil else { return }
        message = ""
        job = Task { @MainActor in
            defer { job = nil }
            do {
                let reply = try await request.run()
                try Task.checkCancellation()
                message = reply.message ?? ""
                if let models = reply.models {
                    catalog = reply
                    if !models.contains(where: { $0.id == selected }) { selected = "" }
                    source = reply.sources?.first ?? ""
                    purpose = reply.tasks?.first ?? ""
                    loadSelection()
                    if request.access == "save" {
                        message = "접근 설정을 저장했습니다. " + message
                        NotificationCenter.default.post(name: .modelAccessChanged, object: nil)
                    }
                } else if reply.approval != nil { preview = reply }
                else if let text = reply.answer { answer = text }
            } catch { message = Task.isCancelled ? "중단했습니다. 이미 전송한 내용은 회수할 수 없습니다." : "모델과 접근 설정을 다시 확인하세요." }
        }
    }
}
