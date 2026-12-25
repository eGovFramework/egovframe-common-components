import SwiftUI
import AppKit

private struct ShellReport: Decodable {
    let shell: String
    let paths, issues, files: [String]
    let commands, variables: [String:String]
}

private struct ShellDetails: View {
    let report: ShellReport
    var body: some View {
        HStack(spacing: 16) {
            WBMetric("로그인 셸", value: report.shell, symbol: "terminal")
            WBMetric("PATH 점검", value: "확인 필요 \(report.issues.count)건", symbol: "list.bullet",
                     tint: report.issues.isEmpty ? .teal : .orange)
        }
        ForEach(report.issues.indices,id:\.self) { i in
            SecurityWarning(report.issues[i])
        }
        WBNotice("MARU가 실행하는 명령 기준으로, 열린 터미널의 PATH와 다를 수 있습니다. 셸 설정은 실행하지 않으며 환경변수 값은 표시하지 않습니다.", symbol: "lock")
        DisclosureGroup("PATH 순서와 명령 위치") {
            Text(report.paths.joined(separator:" → ")).font(.caption.monospaced()).textSelection(.enabled)
            ForEach(report.commands.keys.sorted(),id:\.self) { key in
                LabeledContent(key,value:report.commands[key] ?? "").textSelection(.enabled)
            }
        }
        DisclosureGroup("환경변수 설정 여부") {
            ForEach(report.variables.keys.sorted(),id:\.self) { key in
                LabeledContent(key,value:report.variables[key] ?? "")
            }
        }
        if !report.files.isEmpty {
            DisclosureGroup("터미널·셸 설정 파일") {
                ForEach(report.files,id:\.self) { path in
                    HStack {
                        Text((path as NSString).abbreviatingWithTildeInPath).textSelection(.enabled)
                        Spacer()
                        Button("Finder에서 보기") {
                            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:path)])
                        }
                    }
                }
            }
        }
    }
}

struct TerminalDiagnostics: View {
    @ViewState private var report: ShellReport?
    @ViewState private var errorMessage = ""
    @ViewState private var revision = 0
    nonisolated private static func read() async throws -> ShellReport {
        try Task.checkCancellation()
        let data = try queryData("runtime",["diagnostics"])
        try Task.checkCancellation()
        return try JSONDecoder().decode(ShellReport.self,from:data)
    }
    var body: some View {
        Section("셸과 실행 경로") {
            if let report { ShellDetails(report:report) }
            else if !errorMessage.isEmpty {
                SecurityWarning(errorMessage)
                Button("다시 점검", systemImage: "arrow.clockwise") { revision += 1 }
            }
            else { WBInlineProgress("실행 경로 확인 중…") }
        }.onWorkbenchRefresh {
            revision += 1
        }.task(id:revision) {
            report = nil
            errorMessage = ""
            do {
                let result = try await Self.read()
                if !Task.isCancelled { report = result }
            } catch {
                if !Task.isCancelled { errorMessage = error.localizedDescription }
            }
        }
    }
}

struct RuntimeStatus: Decodable {
    struct Usage: Decodable {
        let path, label, version, sources: String
    }
    struct Project: Decodable {
        let path, label: String
        let pins: [String:[String:[String]]]
    }
    struct Row: Identifiable, Decodable {
        let id, name, version, path, source: String
        let installed, managed, active: Bool
        let `default`: Bool
        let usage: [Usage]
    }
    let rows: [Row]
    let projects: [Project]
    let notes, warnings: [String]
    let home, globalPins, projectPins: [String:String]
    let uv, ready: Bool
    fileprivate let diagnostics: ShellReport
}

struct RuntimePlan: Decodable {
    let message, token: String
}

@MainActor final class RuntimeModel: ObservableObject {
    @Published var status: RuntimeStatus?
    @Published var folder: String?
    @Published var busy = false
    @Published var message = ""
    @Published private(set) var failed = false
    @Published var confirming = false
    @Published var preview = ""
    private var pending: [String] = []
    private var needsReload = false
    private var loading: [String]?

    func select(_ path: String?) {
        if path == folder { WorkbenchCache.shared.invalidate() }
        folder = path
        load(force:true)
    }

    func choose() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK { select(panel.url?.path) }
    }

    func plan(_ action: String, _ id: String = "all", local: Bool = false) {
        guard !local || folder != nil else { return }
        run(["plan",action,id] + (local ? [folder ?? ""]:[]))
    }

    func apply() {
        guard !pending.isEmpty else { return }
        run(pending)
        pending = []
    }

    func load(force: Bool = false) {
        let args = ["status"] + (folder.map{[$0]} ?? [])
        if busy && !force && loading == args { return }
        status = nil
        confirming = false
        pending = []
        guard !busy else { needsReload = true; return }
        loading = args
        run(args)
    }

    private enum Response {
        case status(RuntimeStatus), plan(RuntimePlan), applied
    }

    nonisolated private static func request(_ args:[String]) async throws -> Response {
        let data = try queryData("runtime",args)
        switch args.first {
        case "status": return .status(try JSONDecoder().decode(RuntimeStatus.self,from:data))
        case "plan": return .plan(try JSONDecoder().decode(RuntimePlan.self,from:data))
        default: return .applied
        }
    }

    private func run(_ args: [String]) {
        guard !busy else { return }
        busy = true
        message = ""
        failed = false
        Task {
            defer {
                loading = nil
                busy = false
                if needsReload {
                    needsReload = false
                    let result = message
                    let wasFailure = failed
                    load()
                    message = result
                    failed = wasFailure
                }
            }
            do {
                let response = try await Self.request(args)
                guard !needsReload || args.first == "apply" else { return }
                switch response {
                case .status(let result):
                    status = result
                case .plan(let plan):
                    pending = ["apply",plan.token] + args.dropFirst()
                    preview = plan.message
                    confirming = true
                case .applied:
                    message = "적용했습니다. 새 터미널에서 버전을 확인하세요."
                    needsReload = true
                }
            } catch {
                if !needsReload || args.first == "apply" {
                    failed = true
                    message = error.localizedDescription
                }
                if args.first == "apply" { needsReload = true }
            }
        }
    }
}

struct RuntimePanel: View {
    @ObservedObject var model: RuntimeModel
    private let groups = ["java":"Java · JDK","node":"Node.js · npm 포함","python":"Python","maven":"Apache Maven","pnpm":"pnpm"]
    @ViewState private var installedOnly = false
    @ViewState private var selectedGroup = "all"
    var body: some View {
        Section {
            if let data = model.status {
                HStack(spacing: 16) {
                    WBMetric("mise", value: data.ready ? "준비됨" : "확인 필요", symbol: "terminal",
                             tint: data.ready ? .teal : .orange)
                    WBMetric("설치된 버전", value: "\(data.rows.lazy.filter(\.installed).count)개", symbol: "shippingbox")
                    WBMetric("버전 선언 프로젝트", value: "\(data.projects.count)개", symbol: "folder")
                }
            }
            if !model.message.isEmpty {
                if model.failed {
                    SecurityWarning(model.message)
                    Button("상태 다시 확인", systemImage: "arrow.clockwise") { model.load(force: true) }
                } else {
                    WBNotice(model.message, symbol: "checkmark.circle", tint: .teal).textSelection(.enabled)
                }
            }
            HStack {
                Button("전역 기준 적용…") { model.plan("defaults") }
                    .disabled(model.status?.rows.contains(where:{$0.default}) != true)
                Button("전역 설정 복원…") { model.plan("restore") }
                Spacer()
                if model.busy && model.status == nil { WBLoading("런타임 확인 중…") }
                else if model.busy { ProgressView().controlSize(.small).accessibilityLabel("런타임 처리 중") }
            }
            if let data = model.status {
                ForEach(data.warnings.indices,id:\.self) { i in
                    SecurityWarning(data.warnings[i])
                }
            }
        } header: { Text("런타임 · 공용 설치와 전역 설정") } footer: {
            Text("기준은 dotfiles의 권장 버전입니다. mise만 변경하며 Homebrew·macOS JDK는 조회만 합니다. 전역·프로젝트 설정은 각각 직전 변경만 복원하며 설치 파일은 유지합니다.")
        }.disabled(model.busy)
        .confirmationDialog("런타임 변경",isPresented:$model.confirming,titleVisibility:.visible) {
            Button("적용") { model.apply() }
            Button("취소",role:.cancel) {}
        } message: { Text(model.preview) }
        Section("프로젝트 요구 사항") {
            HStack {
                Button("폴더 선택…") { model.choose() }
                if let projects = model.status?.projects, !projects.isEmpty {
                    Menu("버전 선언 프로젝트 · \(projects.count)") {
                        ForEach(projects,id:\.path) { project in
                            Button(project.label) { model.select(project.path) }
                        }
                    }.fixedSize()
                }
            }
            if let path = model.folder {
                HStack {
                    Text(path).textSelection(.enabled)
                    Spacer()
                    Button("설정 복원…") { model.plan("restore",local:true) }.fixedSize()
                    Button("닫기") { model.select(nil) }.fixedSize().accessibilityLabel("프로젝트 닫기")
                }
                if let data = model.status {
                    if data.notes.isEmpty { Text("인식한 버전 정보가 없습니다.") }
                    ForEach(data.notes,id:\.self) { note in
                        Text(note).font(.body.monospaced()).textSelection(.enabled)
                    }
                }
                WBNotice("프로젝트는 파일만 읽습니다. .mise.local.toml은 커밋하지 말고 신뢰할 수 있는 설정만 승인하세요.", symbol: "lock")
            }
            Text("버전별 프로젝트는 선언과 일치하는 목록입니다. 범위 선언은 여러 버전에 해당하며 실제 실행 여부를 뜻하지 않습니다.").font(.callout).foregroundStyle(.secondary)
        }.disabled(model.busy)
        if let data = model.status {
            let versions = Dictionary(grouping:data.rows,by:\.name)
            let project = data.projects.first { $0.path == model.folder }
            let names = ["java","node","python","maven","pnpm"]
            Section {
                HStack {
                    Picker("런타임", selection: $selectedGroup) {
                        Text("전체").tag("all")
                        ForEach(names, id: \.self) { name in Text(groups[name] ?? name).tag(name) }
                    }.fixedSize()
                    Spacer()
                    Toggle("설치된 버전만 보기", isOn: $installedOnly).toggleStyle(.checkbox)
                }
            }
            ForEach(names.filter { selectedGroup == "all" || selectedGroup == $0 },id:\.self) { name in
                Section(groups[name] ?? name) {
                    LabeledContent("mise · 홈 활성",value:data.home[name] ?? (data.ready ? "없음":"미확인"))
                    LabeledContent("MARU 전역 지정",value:data.globalPins[name] ?? "상속")
                    if model.folder != nil {
                        LabeledContent("MARU 프로젝트 지정",value:data.projectPins[name] ?? "상속")
                    }
                    if let pins = project?.pins[name] {
                        LabeledContent("선택한 프로젝트 요구",value:pins.keys.sorted().joined(separator:" · "))
                    }
                    if name == "python" { LabeledContent("uv",value:data.uv ? "설치됨":"패키지에서 설치") }
                    let rows = versions[name] ?? []
                    if installedOnly && !rows.contains(where: \.installed) {
                        HStack {
                            Text("설치된 버전이 없습니다.").foregroundStyle(.secondary)
                            Button("전체 버전 보기") { installedOnly = false }
                        }
                    }
                    ForEach(rows) { row in
                        if !installedOnly || row.installed {
                            version(row,ready:data.ready)
                        }
                    }
                }.disabled(model.busy)
            }
            Section("실행 환경 진단") { ShellDetails(report:data.diagnostics) }
        }
    }

    private func version(_ row: RuntimeStatus.Row, ready: Bool) -> some View {
        let summary = VStack(alignment:.leading,spacing:3) {
            HStack {
                Text(row.version).font(.body.monospaced().bold()).textSelection(.enabled)
                if row.default { Text("기준").foregroundStyle(.secondary) }
                if row.active { WBBadge("홈 활성", symbol: "checkmark.circle.fill", tint: .teal) }
            }
            HStack {
                Text(row.installed ? (row.managed ? "MARU 설치":row.source+" 설치"):"미설치").foregroundStyle(.secondary)
                if row.usage.contains(where:{$0.path == model.folder}) { Text("프로젝트 일치").foregroundStyle(Color.accentColor) }
            }.font(.callout)
        }
        let actions = HStack {
            if !row.usage.isEmpty {
                Menu("요구 프로젝트 · \(Set(row.usage.lazy.map(\.path)).count)") {
                    ForEach(row.usage.indices,id:\.self) { i in
                        let use = row.usage[i]
                        Button("\(use.label) · \(use.version) (\(use.sources))") { model.select(use.path) }
                    }
                }.fixedSize()
            }
            if ready && row.source == "mise" && (!row.installed || !row.active || model.folder != nil) {
                Menu(row.installed ? "관리" : "설치") {
                    if row.installed { location(row) }
                    else { Button("설치만…") { model.plan("install",row.id) } }
                    if !row.active { Button(row.installed ? "전역 지정…":"설치 및 전역 지정…") { model.plan("default",row.id) } }
                    if model.folder != nil {
                        Button(row.installed ? "프로젝트 지정…":"설치 및 프로젝트 지정…") { model.plan("project",row.id,local:true) }
                    }
                    if row.managed && !row.active && row.usage.isEmpty {
                        Divider()
                        Button("제거…",role:.destructive) { model.plan("remove",row.id) }
                    }
                }.fixedSize().accessibilityLabel("\(row.name) \(row.version) \(row.installed ? "관리" : "설치")")
            } else if row.installed {
                location(row)
            }
        }.controlSize(.small)
        return ViewThatFits(in: .horizontal) {
            HStack { summary.fixedSize(); Spacer(); actions.fixedSize() }
            VStack(alignment: .leading, spacing: 8) { summary; actions }
        }
    }

    private func location(_ row: RuntimeStatus.Row) -> some View {
        Button("설치 위치") {
            NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:row.path)])
        }.help(row.path).accessibilityLabel("\(row.name) \(row.version) 설치 위치")
    }
}
