import SwiftUI
import AppKit

struct RuntimeStatus: Decodable {
    struct Row: Identifiable, Decodable {
        let id, name, version, path: String
        let installed, managed, active: Bool
        let `default`: Bool
    }
    let rows: [Row]
    let notes: [String]
    let home: [String:String]
    let uv: Bool
}

struct RuntimePlan: Decodable {
    let message, token: String
}

@MainActor final class RuntimeModel: ObservableObject {
    @Published var status: RuntimeStatus?
    @Published var folder: String?
    @Published var busy = false
    @Published var message = ""
    @Published var confirming = false
    @Published var preview = ""
    private var pending: [String] = []

    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK {
            folder = panel.url?.path
            load()
        }
    }

    func plan(_ action: String, _ id: String = "all", local: Bool = false) {
        guard !local || folder != nil else { return }
        run(["plan",action,id] + (local ? [folder ?? ""]:[]))
    }

    func apply() { run(pending) }

    func load() {
        guard !busy else { return }
        status = nil
        run(["status"] + (folder.map{[$0]} ?? []))
    }

    private func run(_ args: [String]) {
        guard !busy else { return }
        busy = true
        message = ""
        Task {
            var reload = false
            defer {
                busy = false
                if reload {
                    load()
                    message = "적용했습니다. 새 터미널에서 버전을 확인하세요."
                }
            }
            do {
                let data = try await Task.detached {
                    Data(try query("runtime",args).utf8)
                }.value
                switch args.first {
                case "status":
                    status = try JSONDecoder().decode(RuntimeStatus.self,from:data)
                case "plan":
                    let plan = try JSONDecoder().decode(RuntimePlan.self,from:data)
                    pending = ["apply",plan.token] + args.dropFirst()
                    preview = plan.message
                    confirming = true
                default:
                    reload = true
                }
            } catch { message = error.localizedDescription }
        }
    }
}

struct RuntimePanel: View {
    @ObservedObject var model: RuntimeModel
    let groups = ["java":"Java · JDK","node":"Node.js · npm 포함","python":"Python","maven":"Apache Maven","pnpm":"pnpm"]
    var body: some View {
        Section("mise · 전역 환경") {
            HStack {
                Button("기본 도구 5개 적용") { model.plan("defaults") }
                Button("전역 설정 되돌리기") { model.plan("restore") }
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
            }
            if !model.message.isEmpty { Text(model.message).textSelection(.enabled) }
            Text("기본 버전은 dotfiles에서 관리합니다. 실행 중인 셸과 프로젝트의 버전은 다를 수 있습니다.").foregroundStyle(.secondary)
        }.disabled(model.busy)
        .confirmationDialog("런타임 변경",isPresented:$model.confirming,titleVisibility:.visible) {
            Button("적용") { model.apply() }
            Button("취소",role:.cancel) {}
        } message: { Text(model.preview) }
        Section("프로젝트 요구 사항") {
            HStack {
                Button("폴더 선택…") { model.choose() }
                if model.folder != nil {
                    Button("프로젝트 설정 되돌리기") { model.plan("restore",local:true) }
                    Button("닫기") { model.folder = nil; model.load() }
                }
            }
            if let path = model.folder {
                Text(path).textSelection(.enabled)
                if let data = model.status {
                    if data.notes.isEmpty { Text("인식한 버전 정보가 없습니다.") }
                    ForEach(data.notes.indices,id:\.self) { i in
                        Text(data.notes[i]).font(.body.monospaced()).textSelection(.enabled)
                    }
                }
                Text("파일만 읽습니다. .mise.local.toml 적용 후 신뢰 여부를 직접 확인하세요.").foregroundStyle(.secondary)
            }
        }.disabled(model.busy)
        if let data = model.status {
            ForEach(["java","node","python","maven","pnpm"],id:\.self) { name in
                Section(groups[name] ?? name) {
                    LabeledContent("홈에서 활성화된 버전",value:data.home[name] ?? "없음")
                    if name == "python" { LabeledContent("uv",value:data.uv ? "설치됨":"개발 도구에서 설치") }
                    ForEach(data.rows.filter{$0.name == name}) { row in
                        HStack {
                            VStack(alignment:.leading) {
                                Text(row.id + (row.default ? " · 기본":"")).bold()
                                Text(row.version).font(.caption.monospaced()).foregroundStyle(.secondary)
                            }.help(row.path)
                            Spacer()
                            if row.installed {
                                if row.active { Image(systemName:"checkmark.circle.fill").foregroundStyle(.green) }
                                else { Button("전역 지정") { model.plan("default",row.id) } }
                                if model.folder != nil { Button("프로젝트 지정") { model.plan("project",row.id,local:true) } }
                                if row.managed && !row.active {
                                    Button("제거",role:.destructive) { model.plan("remove",row.id) }
                                }
                            } else {
                                Button("설치") { model.plan("install",row.id) }
                            }
                        }
                    }
                }.disabled(model.busy)
            }
        }
    }
}
