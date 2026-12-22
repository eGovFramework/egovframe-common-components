import SwiftUI
import AppKit

private struct LibrarySnapshot: Decodable {
    struct Model: Decodable, Identifiable {
        let id, label, filename: String
        let bytes: Int
        let backedUp: Bool
        let projector: Bool?
    }
    struct Adapter: Decodable, Identifiable {
        let id, repo, revision: String
        let bytes: Int
        var scale: Double
        var enabled: Bool
        let linked: Bool
    }
    let message, folder, modelFolder, group: String
    let groups: [String]
    var builtIn: Bool { folder == modelFolder }
    var directory: URL { URL(fileURLWithPath: modelFolder, isDirectory: true) }
    let models: [Model]
    let adapters: [Adapter]
    let links: Bool
    let preview, token: String?

    var root: URL { URL(fileURLWithPath: folder, isDirectory: true) }
}

struct ModelLibrarySheet: View {
    var checks: [EnvironmentCheck.Item] = []
    private struct Request: Encodable {
        var id, repo, revision, token, group: String?
        var scale: Double?
        var enabled: Bool?
    }
    private struct Review {
        let request: Request
        let preview: String
        var isBackup: Bool { request.id != nil }
        var title: String { isBackup ? "Brain 파일 백업" : "LoRA 다운로드" }
    }
    private enum Action: String {
        case status, select, create, plan, backup
        case adapterPlan = "adapter-plan", download = "adapter-download", edit = "adapter-edit"

        var progress: String {
            switch self {
            case .status, .select: "이 Mac의 보관함을 읽는 중…"
            case .create: "모델 폴더를 만드는 중…"
            case .plan: "SSH로 Brain 파일과 용량 확인 중…"
            case .adapterPlan: "Hugging Face에서 파일 정보 확인 중…"
            case .backup: "Brain 파일 백업 및 SHA-256 대조 중 · 수십 분이 걸릴 수 있습니다."
            case .download: "LoRA 다운로드 및 검증 중…"
            case .edit: "로컬 프리셋 저장 중…"
            }
        }
    }

    @MainActor private final class Library: ObservableObject {
        @Published var data: LibrarySnapshot?
        @Published var repo = ""
        @Published var name = ""
        @Published var creatingFolder = false
        @Published var addingAdapter = false
        @Published var revision = "main"
        @Published var action: Action?
        @Published var review: Review?
        @Published var confirm = false
        @Published var draft: LibrarySnapshot.Adapter?
        @Published var failure: String?

        var busy: Bool { action != nil }
        var editing: Bool { draft != nil || review != nil }

        func back() {
            review = nil
            draft = nil
            failure = nil
        }

        func show(_ urls: [URL], open: Bool = false) {
            guard let root = data?.root, urls.allSatisfy({ url in
                guard url.path == root.path || url.path.hasPrefix(root.path + "/"),
                      url.resolvingSymlinksInPath().path == url.path,
                      let values = try? url.resourceValues(forKeys: [.isAliasFileKey, .isDirectoryKey, .isPackageKey, .isRegularFileKey]),
                      values.isAliasFile != true else { return false }
                return open ? values.isDirectory == true && values.isPackage != true : values.isRegularFile == true
            }) else {
                failure = "로컬 파일과 폴더를 확인한 뒤 목록을 새로고침하세요. 링크는 열 수 없습니다."
                return
            }
            if open {
                if !NSWorkspace.shared.open(urls[0]) { failure = "Finder에서 폴더를 열 수 없습니다." }
            } else {
                NSWorkspace.shared.activateFileViewerSelecting(urls)
            }
        }

        func run(_ verb: Action, _ request: Request? = nil) {
            guard !busy else { return }
            action = verb
            failure = nil
            review = nil
            Task {
                defer { action = nil }
                do {
                    let result = try await Task.detached {
                        let input = try request.map { String(decoding: try JSONEncoder().encode($0), as: UTF8.self) }
                        let text = try query("models", [verb.rawValue], input: input)
                        return try JSONDecoder().decode(LibrarySnapshot.self, from: Data(text.utf8))
                    }.value
                    if verb == .plan || verb == .adapterPlan {
                        guard var request, let preview = result.preview, !preview.isEmpty,
                              let token = result.token, !token.isEmpty, result.links else {
                            failure = "승인 가능한 계획이 없습니다. " + result.message
                            return
                        }
                        request.token = token
                        review = Review(request: request, preview: preview)
                    } else {
                        data = result
                        if verb == .edit { draft = nil }
                        if verb == .create {
                            name = ""
                            creatingFolder = false
                            show([result.directory], open: true)
                        }
                    }
                } catch {
                    failure = error.localizedDescription
                }
            }
        }
    }

    @Environment(\.dismiss) private var dismiss
    @StateObject private var model = Library()

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("모델 보관함").font(.title2.bold()).accessibilityAddTraits(.isHeader)
                Spacer()
                if !model.editing {
                    if let data = model.data {
                        Picker("모델 폴더", selection: Binding(get: { data.group }, set: {
                            model.run(.select, Request(group: $0))
                        })) {
                            ForEach(data.groups, id: \.self) { Text($0).tag($0) }
                        }.frame(maxWidth: 260)
                    }
                    Button("로컬 목록 새로고침", systemImage: "arrow.clockwise") {
                        if let data = model.data, !data.builtIn {
                            model.run(.select, Request(group: data.group))
                        } else { model.run(.status) }
                    }.labelStyle(.iconOnly).help("로컬 목록 새로고침")
                }
            }.padding(16).disabled(model.busy)
            Divider()
            if let review = model.review {
                preview(review)
            } else if let draft = Binding($model.draft) {
                preset(draft).disabled(model.busy)
            } else if let data = model.data {
                library(data).disabled(model.busy)
            } else { Spacer() }
            Divider()
            VStack(alignment: .leading, spacing: 12) {
                if let action = model.action {
                    HStack { ProgressView().controlSize(.small); Text(action.progress) }
                } else if let message = model.failure ?? (model.editing ? nil : model.data?.message), !message.isEmpty {
                    let notice = Text(message).textSelection(.enabled)
                        .foregroundStyle(model.failure == nil ? Color.primary : .orange)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    ViewThatFits(in: .vertical) {
                        notice.fixedSize(horizontal: false, vertical: true)
                        ScrollView { notice }
                    }.frame(maxHeight: 72, alignment: .topLeading)
                }
                buttons.disabled(model.busy)
            }.padding(16)
        }
        .frame(minWidth: 660, idealWidth: 730, maxWidth: 880, minHeight: 460, idealHeight: 600, maxHeight: 760)
        .interactiveDismissDisabled(model.busy || model.editing)
        .onAppear { if model.data == nil { model.run(.status) } }
    }

    private func library(_ data: LibrarySnapshot) -> some View {
        Form {
            if !data.links {
                Text("현재 네트워크 정책에서는 백업과 다운로드를 사용할 수 없습니다. 로컬 파일과 프리셋은 관리할 수 있습니다.").foregroundStyle(.orange)
            }
            Section {
                HStack {
                    Text(data.modelFolder).font(.callout.monospaced()).textSelection(.enabled)
                        .lineLimit(2).truncationMode(.middle).help(data.modelFolder)
                    Spacer()
                    Button("Finder에서 열기") { model.show([data.directory], open: true) }
                        .fixedSize().accessibilityLabel("\(data.group) 폴더를 Finder에서 열기")
                }
                DisclosureGroup("새 모델 폴더", isExpanded: $model.creatingFolder) {
                    HStack {
                        let name = model.name.trimmingCharacters(in: .whitespaces)
                        TextField("이름", text: $model.name, prompt: Text("한글·영문·숫자 등 64자 이내"))
                        Button("만들고 열기") { model.run(.create, Request(group: name)) }
                            .disabled(name.isEmpty || name.count > 64)
                    }
                }
            }
            if data.builtIn {
                Section("Brain → 이 Mac · GGUF 백업") {
                    Text("계획 확인과 전송 시 SSH로 연결합니다. 다시 받으려면 백업과 .sha256 파일을 함께 옮기고 목록을 새로고침하세요.")
                        .font(.callout).foregroundStyle(.secondary)
                    files(data)
                }
                if !checks.isEmpty { InferenceDetails(rows: checks) }
            } else {
                Section("이 Mac의 모델 구성") {
                    LabeledContent("작업대", value: "미연결 · 로컬 파일 보관 전용")
                    Text("Finder에서 이 폴더에 직접 GGUF를 복사하거나 옮긴 뒤 새로고침하세요. GGUF 헤더와 파일명(mmproj 포함 여부)으로 구분하며 호환성은 확인하지 않습니다.").foregroundStyle(.secondary)
                    if !data.models.contains(where: { $0.projector == false }) {
                        LabeledContent("모델 본체 · GGUF", value: "확인된 파일 없음")
                    }
                    if !data.models.contains(where: { $0.projector == true }) {
                        LabeledContent("이미지 입력 · mmproj", value: "확인된 파일 없음")
                    }
                    files(data)
                }
            }
            Section("\(data.group) · LoRA 프리셋") {
                Text("원본은 공유하고 모델별로 배율과 적용 후보 한 개를 저장합니다. 서버나 가중치는 변경하지 않습니다.")
                    .font(.callout).foregroundStyle(.secondary)
                DisclosureGroup("Hugging Face에서 LoRA 받기", isExpanded: $model.addingAdapter) {
                    let repo = model.repo.trimmingCharacters(in: .whitespacesAndNewlines)
                    Text("공개 PEFT LoRA만 지원합니다. 설정과 단일 safetensors 합계 512 MiB 이하이며 병합 여부나 모델 호환성은 확인하지 않습니다. 별도 LoRA 감지 결과는 Qwen4에서 확인하세요.")
                        .font(.callout).foregroundStyle(.secondary)
                    TextField("저장소", text: $model.repo, prompt: Text("owner/name"))
                    TextField("리비전", text: $model.revision, prompt: Text("main"))
                    Button("다운로드 계획…") {
                        let ref = model.revision.trimmingCharacters(in: .whitespacesAndNewlines)
                        model.run(.adapterPlan, Request(repo: repo, revision: ref.isEmpty ? "main" : ref, group: data.group))
                    }.disabled(!data.links || repo.isEmpty)
                }
                if data.adapters.isEmpty { Text("저장된 LoRA가 없습니다.").foregroundStyle(.secondary) }
                ForEach(data.adapters) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.repo).font(.headline)
                            Text(item.revision).font(.caption.monospaced()).textSelection(.enabled)
                            Text((item.linked ? (item.enabled ? "적용 후보" : "연결됨") + " · 배율 \(item.scale.formatted())" : "미연결") + " · " + size(item.bytes))
                        }
                        Spacer()
                        Menu("Finder에서 보기") {
                            let folder = data.root.appendingPathComponent("adapters").appendingPathComponent(item.id)
                            let preset = data.builtIn ? folder : data.directory.appendingPathComponent("presets").appendingPathComponent(item.id)
                            reveal(folder, ["adapter_model.safetensors", "adapter_config.json"])
                            if item.linked { reveal(preset, ["preset.json", "adapter_config.scaled.json"]) }
                        }.fixedSize().accessibilityLabel("\(item.repo) 파일을 Finder에서 보기")
                        Button(item.linked ? "수정…" : "연결…") { model.failure = nil; model.draft = item }
                            .accessibilityLabel("\(item.repo) 프리셋 \(item.linked ? "수정" : "연결")")
                    }
                }
            }
            if !data.builtIn {
                LabeledContent("보관함 위치", value: data.folder).textSelection(.enabled)
            }
        }.formStyle(.grouped)
    }

    private func reveal(_ folder: URL, _ names: [String]) -> some View {
        ForEach(names, id: \.self) { file in
            let url = folder.appendingPathComponent(file)
            Button(file) { model.show([url]) }
                .disabled(!FileManager.default.fileExists(atPath: url.path))
        }
    }

    private func files(_ data: LibrarySnapshot) -> some View {
        ForEach(data.models) { item in
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text(item.label).font(.headline)
                    Text(item.filename).font(.caption.monospaced()).textSelection(.enabled)
                    if item.bytes > 0 || item.backedUp {
                        let note = data.builtIn ? (item.backedUp ? "백업 있음 · " : "체크섬 미확인 · ") : ""
                        Text(note + size(item.bytes)).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if item.backedUp || item.bytes > 0 {
                    Button("Finder에서 보기") {
                        let file = data.directory.appendingPathComponent(item.filename)
                        model.show(item.backedUp ? [file, file.appendingPathExtension("sha256")] : [file])
                    }.accessibilityLabel("\(item.filename) Finder에서 보기")
                } else if data.builtIn {
                    Button("백업 계획…") { model.run(.plan, Request(id: item.id)) }.disabled(!data.links)
                        .accessibilityLabel("\(item.label) 백업 계획")
                }
            }
        }
    }

    private func size(_ bytes: Int) -> String {
        ByteCountFormatter.string(fromByteCount: Int64(bytes), countStyle: .file)
    }

    private func preset(_ item: Binding<LibrarySnapshot.Adapter>) -> some View {
        Form {
            Section("\(model.data?.group ?? "") · 로컬 프리셋") {
                Text(item.wrappedValue.repo).font(.headline)
                Text(item.wrappedValue.revision).font(.caption.monospaced()).textSelection(.enabled)
                Slider(value: item.scale, in: 0...2, step: 0.01) {
                    Text("배율 \(item.wrappedValue.scale.formatted())").monospacedDigit()
                } minimumValueLabel: { Text("0") } maximumValueLabel: { Text("2") }
                    .accessibilityLabel("배율").accessibilityValue(item.wrappedValue.scale.formatted())
                Toggle("이 모델의 적용 후보로 선택", isOn: item.enabled)
                Text("저장하면 이 모델에 연결하고 원본 alpha에 배율을 곱한 adapter_config.scaled.json을 별도로 만듭니다. 후보로 선택하면 이 모델의 기존 후보만 해제됩니다. 서버와 원본 가중치는 변경하지 않습니다.").foregroundStyle(.secondary)
            }
        }.formStyle(.grouped)
    }

    private func preview(_ review: Review) -> some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                Text(review.title + " 계획").font(.headline)
                Text(review.isBackup ? "파일명과 용량을 확인하세요. 전송 후 원본과 백업의 SHA-256을 대조합니다." : "저장소와 리비전, 공식 해시 및 용량을 확인하세요. 다운로드만 하며 서버에 적용하지 않습니다.")
                Text(review.preview).font(.body.monospaced()).textSelection(.enabled)
                if let data = model.data { LabeledContent("보관 위치", value: data.folder).textSelection(.enabled) }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(18)
        }
    }

    private var buttons: some View {
        HStack {
            if model.editing {
                Button("취소") { model.back() }.keyboardShortcut(.cancelAction)
            } else {
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Spacer()
            if let review = model.review {
                Button(review.title + " 승인…") { model.confirm = true }
                    .buttonStyle(.borderedProminent)
                    .confirmationDialog(review.title + " 시작을 승인할까요?", isPresented: $model.confirm, titleVisibility: .visible) {
                        Button("승인하고 시작") { model.run(review.isBackup ? .backup : .download, review.request) }
                        Button("취소", role: .cancel) {}
                    } message: { Text("계획에 표시된 파일을 이 Mac에 저장합니다. 전송 중에는 취소할 수 없습니다.") }
            } else if let draft = model.draft, let data = model.data {
                Button("프리셋 저장") { model.run(.edit, Request(id: draft.id, group: data.group, scale: draft.scale, enabled: draft.enabled)) }
                    .buttonStyle(.borderedProminent)
            }
        }
    }
}
