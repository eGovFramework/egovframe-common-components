import SwiftUI

struct LLMEndpoint: Decodable, Identifiable {
    enum Transport: String, Decodable {
        case loopback, tunnel, tailscale
        var title: String {
            switch self {
            case .loopback: "로컬 · 루프백"
            case .tunnel: "원격 · SSH 터널"
            case .tailscale: "원격 · Tailscale"
            }
        }
    }
    let base: String
    let transport: Transport
    let models: [String]
    var id: String { base }
    var remote: Bool { transport != .loopback }
}

struct LLMEnvironment: View {
    let remote: Bool
    let refresh: Int
    let navigate: (Int) -> Void
    @ViewState private var registered: [LLMEndpoint]?
    @ViewState private var refreshing = false
    @ViewState private var scanning = false
    @ViewState private var requestedScan = false
    @ViewState private var scanRetry = 0
    @ViewState private var scanSkipped = false
    @ViewState private var issue = ""
    @ViewState private var retry = 0

    private var title: some View {
        HStack(spacing: 12) {
            WBIcon(remote ? "server.rack" : "desktopcomputer", tint: remote ? .teal : .indigo, size: 40)
            VStack(alignment: .leading, spacing: 3) {
                Text(remote ? "원격 추론 서버" : "이 Mac의 추론 환경")
                    .font(.title3.weight(.semibold)).accessibilityAddTraits(.isHeader)
                if refreshing || (registered == nil && issue.isEmpty) {
                    WBInlineProgress(registered == nil ? "등록 목록 읽는 중…" : "등록 목록 새로고침 중…")
                } else {
                    Text(issue.isEmpty ? "OMP에 등록된 서버와 모델" : "등록 목록 확인 필요")
                        .font(.callout).foregroundStyle(.secondary)
                }
            }
        }
    }

    private var actions: some View {
        HStack {
            Button("모델 관리", systemImage: "slider.horizontal.3") { navigate(20) }
                .buttonStyle(.borderedProminent)
            Button("에이전트 실행", systemImage: "terminal") { navigate(7) }
        }.fixedSize()
    }

    private func overview(_ endpoints: [LLMEndpoint]) -> some View {
        HStack(spacing: 14) {
            WBMetric("등록 서버", value: "\(endpoints.count)대", symbol: "server.rack")
            WBMetric("등록 모델", value: "\(endpoints.reduce(0) { $0 + $1.models.count })개", symbol: "cube")
            Divider()
            if remote {
                let tunnels = endpoints.lazy.filter { $0.transport == .tunnel }.count
                WBMetric("SSH 터널", value: "\(tunnels)대", symbol: "lock.shield", tint: .teal)
                WBMetric("Tailscale", value: "\(endpoints.count - tunnels)대", symbol: "network", tint: .teal)
            } else {
                LocalEngineMetrics()
            }
        }.fixedSize(horizontal: false, vertical: true)
    }

    var body: some View {
        let endpoints = registered?.filter { $0.remote == remote }
        Section {
            VStack(alignment: .leading, spacing: 16) {
                ViewThatFits(in: .horizontal) {
                    HStack { title.fixedSize(); Spacer(); actions }
                    VStack(alignment: .leading, spacing: 10) { title; actions }
                }
                if let endpoints { overview(endpoints) }
                if !remote && scanning { WBInlineProgress("엔진 설치 상태 확인 중…") }
                if !remote && scanSkipped {
                    WBRecovery(title: "로컬 엔진 점검 대기 종료", detail: "현재 설치 상태를 다시 확인하세요.") { scanRetry += 1 }
                }
                if !issue.isEmpty {
                    WBRecovery(title: endpoints == nil ? "등록 목록을 읽을 수 없습니다" : "새로고침 실패 · 이전 목록입니다",
                               detail: issue) { retry += 1 }
                } else if endpoints?.isEmpty == true && !refreshing {
                    WBNotice(remote
                        ? "모델 관리에서 원격 서버에 연결하고 사용할 모델을 OMP에 추가하세요."
                        : "모델 관리에서 127.0.0.1과 포트로 연결한 뒤 사용할 모델을 OMP에 추가하세요.", symbol: "tray")
                }
            }.padding(.vertical, 6)
        } header: {
            EmptyView()
        } footer: {
            if endpoints?.isEmpty == false {
                Text("상태 확인은 선택한 서버의 모델 목록과 지표만 조회합니다. 벤치마크를 승인할 때만 질문을 보냅니다.")
            }
        }.task(id: [refresh, retry, remote ? 1 : 0]) { await load() }
        .task(id: [refresh, scanRetry, remote ? 1 : 0]) {
            guard !remote else { return }
            let budget = EnergyBudget.shared
            let automatic = !requestedScan
            requestedScan = true
            scanSkipped = false
            if automatic {
                if !budget.available {
                    await LocalInstallState.shared.discoverForLaunch()
                }
                guard await budget.admit(.localModels) else {
                    if !Task.isCancelled { scanSkipped = true }
                    return
                }
            } else {
                budget.cancel(.localModels)
            }
            defer { if automatic { budget.finish(.localModels) } }
            guard !Task.isCancelled else { return }
            scanning = true
            await LocalInstallState.shared.scan()
            if !Task.isCancelled { scanning = false }
        }
        .task(id: remote) {
            if !remote { await LocalEngines.shared.monitor() }
        }
        if !remote { EnergyBudgetSection() }
        if let endpoints {
            ForEach(endpoints) { endpoint in
                EndpointStatus(endpoint: endpoint).disabled(refreshing || !issue.isEmpty)
            }
        }
        if remote {
            Section {
                HStack {
                    GatewayAccessButton()
                    Button("원격 SSH 점검 열기", systemImage: "cpu") { navigate(WorkPage.llm.rawValue) }
                    Button("저장된 점검 기록", systemImage: "clock") { navigate(WorkPage.llmLog.rawValue) }
                }
            } header: {
                WBSectionTitle("서버 진단", symbol: "stethoscope", tint: .teal)
            } footer: {
                Text("모델 등록과 별개로 점검 대상 서버에만 SSH로 연결합니다.")
            }
        } else {
            MacInferenceInventory()
        }
    }

    private func load() async {
        refreshing = true
        defer { if !Task.isCancelled { refreshing = false } }
        issue = ""
        do {
            let rows = try await Task.detached {
                try JSONDecoder().decode([LLMEndpoint].self, from: queryData("ai", ["environments"]))
            }.value
            if !Task.isCancelled { registered = rows }
        } catch {
            if !Task.isCancelled { issue = error.localizedDescription }
        }
    }
}

// One writer across page changes and windows. A refresh never starts a server or download.
@MainActor private final class LocalInstallState: ObservableObject {
    static let shared = LocalInstallState()
    enum Action {
        case runtime(LocalLLMRuntime), pull(String), list, studioProtection(Bool)
        case remove(LocalLLMRuntime, LocalLLMRuntime.Installation)

        var destructive: Bool {
            if case .remove = self { return true }
            return false
        }
        var title: String {
            switch self {
            case .runtime(let runtime): return "\(runtime.title) 설치"
            case .remove(let runtime, _): return "\(runtime.title) 삭제"
            case .studioProtection(let enable): return enable ? "외부 lms 보호 켜기" : "외부 lms 보호 끄기"
            case .pull(let name): return "\(name) 다운로드"
            case .list: return "Ollama 모델 조회"
            }
        }
        var detail: String {
            switch self {
            case .runtime(.splash): return "\(LocalLLMRuntime.splash.command)\n공식 incoai/tap에서 Splash CLI를 설치합니다. 이 설치에만 해당 패키지를 신뢰하며 모델은 별도로 받습니다."
            case .remove(let runtime, let installation):
                let command = runtime.packageSteps(removing: true).map { "brew " + $0.joined(separator: " ") }.joined(separator: "\n")
                return "\(runtime.title) \(installation.version) · Homebrew 설치본만 삭제합니다.\n\(command)\n\n이 Mac의 다른 프로그램에서도 이 엔진을 사용할 수 없게 됩니다. 모델 파일, 캐시, 설정, OMP 등록은 남습니다. 다시 사용하려면 엔진을 재설치하세요."
            case .studioProtection(let enable):
                if !enable { return "~/.zshenv에서 WorkBench가 추가한 서명 보호 설정과 lms 시작 대기 함수만 제거합니다. 새 터미널부터 적용됩니다." }
                return "~/.zshenv에 서명 보호 설정과 lms 시작 대기 함수를 추가합니다. 새 zsh에서 WorkBench가 LM Studio를 시작할 때 최대 25초 대기하며 명령을 재전송하지 않습니다. 기존 터미널과 Finder에는 적용되지 않습니다."
            case .runtime(let runtime): return "\(runtime.command)\nHomebrew가 이 Mac에 프로그램과 필요한 의존성을 설치합니다. 모델은 별도로 받습니다."
            case .pull(let name): return "이 Mac의 Ollama(127.0.0.1:11434)에서 \(name) 모델을 받습니다. 예상 용량 \(Self.size(name)). 실제 용량은 버전에 따라 다릅니다."
            case .list: return ""
            }
        }
        static func size(_ name: String) -> String {
            switch name {
            case "qwen3:0.6b": return "약 523 MB"
            case "llama3.2:1b": return "약 1.3 GB"
            case "gemma3:4b": return "약 3.3 GB"
            default: return "미확인"
            }
        }
    }
    @Published var installed: Set<LocalLLMRuntime>?
    @Published var managed = [LocalLLMRuntime: LocalLLMRuntime.Installation]()
    @Published private(set) var receiptsPending = false
    @Published var studioProtected = false
    @Published var studioProfileIssue = ""
    @Published var hasBrew = false
    @Published var models: [String]?
    @Published var operation: Action?
    @Published var status = ""
    @Published var failure = ""

    // Do not hide manual launch controls while the ownership audit is deferred.
    func discoverForLaunch() async {
        let result = await Task.detached {
            (LocalLLMRuntime.hasBrew, Set(LocalLLMRuntime.allCases.filter(\.installed)))
        }.value
        guard !Task.isCancelled else { return }
        receiptsPending = true
        hasBrew = result.0
        installed = result.1
    }

    func scan() async {
        let result = await Task.detached {
            let installed = Set(LocalLLMRuntime.allCases.filter(\.installed))
            let profile = Result { try StudioShellProtection.enabled(home: FileManager.default.homeDirectoryForCurrentUser) }
            var managed = [LocalLLMRuntime: LocalLLMRuntime.Installation]()
            for runtime in installed { managed[runtime] = runtime.managedInstallation }
            return (LocalLLMRuntime.hasBrew, installed, profile, managed)
        }.value
        guard !Task.isCancelled else { return }
        hasBrew = result.0; installed = result.1
        managed = result.3
        receiptsPending = false
        do {
            studioProtected = try result.2.get()
            studioProfileIssue = ""
        } catch {
            studioProtected = false
            studioProfileIssue = error.localizedDescription
        }
    }

    func perform(_ action: Action) {
        guard operation == nil else { return }
        operation = action; failure = ""; status = ""
        EnergyBudget.shared.beginInteraction()
        Task {
            defer { operation = nil; EnergyBudget.shared.endInteraction() }
            do {
                switch action {
                case .studioProtection(let enable):
                    try await Task.detached {
                        let home = FileManager.default.homeDirectoryForCurrentUser
                        if enable {
                            try StudioResources.prepare(executable: LocalLLMRuntime.studio.executable(home: home), home: home)
                        }
                        try StudioShellProtection.set(enable, home: home)
                    }.value
                    await scan()
                case .remove(let runtime, let installation):
                    try await LocalEngines.shared.uninstall(runtime, installation: installation)
                    if runtime == .ollama { models = nil }
                    await scan()
                    if installed?.contains(runtime) == true {
                        status = "\(runtime.title) Homebrew 설치본 삭제 완료 · 다른 설치본이 감지되었습니다."
                        return
                    }
                case .runtime(let runtime):
                    try await Task.detached { try runtime.install() }.value
                    await scan()
                case .pull(let name):
                    let report: @Sendable (String) -> Void = { text in
                        Task { @MainActor in
                            if case .pull(name) = self.operation { self.status = text }
                        }
                    }
                    models = try await Task.detached {
                        try LocalOllama.pull(name, progress: report)
                    }.value
                case .list:
                    models = try await Task.detached { try LocalOllama.models() }.value
                }
                status = action.title + " 완료"
            } catch {
                switch action {
                case .runtime, .remove: await scan()
                case .list, .pull: models = nil
                case .studioProtection: break
                }
                status = ""; failure = error.localizedDescription
            }
        }
    }
}

private struct LocalEngineMetrics: View {
    @ObservedObject private var state = LocalInstallState.shared
    @ObservedObject private var engines = LocalEngines.shared

    var body: some View {
        let running = LocalLLMRuntime.allCases.lazy.filter {
            engines.running.contains($0) || engines.samples[$0]?.pids.isEmpty == false
        }.count
        WBMetric("설치 엔진", value: state.installed.map { "\($0.count)개" } ?? "확인 중",
                 symbol: "shippingbox", tint: .teal)
        WBMetric("실행 엔진", value: engines.samples.isEmpty ? "확인 중" : "\(running)개",
                 symbol: "waveform.path.ecg", tint: .teal)
    }
}

private struct MacInferenceInventory: View {
    typealias Action = LocalInstallState.Action
    private enum LibraryAction: Int, Identifiable {
        case browse, add
        var id: Int { rawValue }
    }
    @ViewState private var library: LibraryAction?
    @ObservedObject private var state = LocalInstallState.shared
    @ObservedObject private var engines = LocalEngines.shared
    @ViewState private var approval: Action?
    @ViewState private var selected = LocalOllama.catalog[0]

    private func engineInfo(_ runtime: LocalLLMRuntime) -> (symbol: String, purpose: String) {
        switch runtime {
        case .ollama: ("terminal", "명령줄 · 모델 다운로드와 로컬 API")
        case .studio: ("macwindow", "데스크톱 앱 · 모델 검색과 채팅")
        case .llama: ("doc", "llama-server · GGUF 파일 직접 실행")
        case .splash: ("cpu", "Apple Silicon · GGUF 및 MLX · splash serve")
        }
    }

    private var hardware: some View {
        let system = ProcessInfo.processInfo
        let os = system.operatingSystemVersion
        return HStack(spacing: 16) {
            WBMetric("메모리", value: "\(system.physicalMemory >> 30) GB", symbol: "memorychip")
            WBMetric("CPU 코어", value: "\(system.processorCount)개", symbol: "cpu")
            WBMetric("macOS", value: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)", symbol: "desktopcomputer")
        }.padding(.vertical, 4)
    }

    @ViewBuilder private func installation(_ runtime: LocalLLMRuntime, installed: Bool, external: Bool) -> some View {
        if installed {
            if state.receiptsPending {
                Text("설치 기록 미확인").font(.caption).foregroundStyle(.secondary)
            } else if let installation = state.managed[runtime] {
                Menu {
                    Button("\(runtime.title) 삭제…", role: .destructive) { approval = .remove(runtime, installation) }
                        .disabled(state.operation != nil || !engines.canRemove(runtime))
                } label: {
                    Label("엔진 관리", systemImage: "gearshape")
                }
                .fixedSize()
                .accessibilityLabel("\(runtime.title) 관리")
                .help("Homebrew \(installation.version) · 삭제하려면 먼저 엔진을 중지하세요.")
            } else {
                Text("직접 관리").font(.caption).foregroundStyle(.secondary)
                    .help("Homebrew 설치 기록과 실행 경로가 일치하지 않아 앱에서 삭제할 수 없습니다.")
            }
        } else if external {
            WBBadge("외부 실행", tint: .secondary)
        } else if let requirement = runtime.requirement {
            Text(requirement).font(.caption).foregroundStyle(.secondary)
        } else {
            Button("설치…", systemImage: "arrow.down.circle") { approval = .runtime(runtime) }
                .accessibilityLabel("\(runtime.title) 설치…")
                .disabled(!state.hasBrew || state.operation != nil)
        }
    }

    private func engineRow(_ runtime: LocalLLMRuntime, installed: Bool) -> some View {
        let info = engineInfo(runtime)
        let external = runtime == .splash && engines.samples[runtime]?.pids.isEmpty == false
        return VStack(alignment: .leading, spacing: 10) {
            HStack(spacing: 10) {
                WBIcon(info.symbol, tint: installed || external ? .indigo : .secondary)
                VStack(alignment: .leading, spacing: 3) {
                    HStack {
                        Text(runtime.title).font(.headline)
                        if installed {
                            WBBadge("설치됨", symbol: "checkmark.circle", tint: .teal)
                        }
                    }
                    Text(info.purpose).font(.caption).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 6)
                installation(runtime, installed: installed, external: external)
            }
            if installed || external {
                LocalEngineControls(runtime: runtime, disabled: state.operation != nil && runtime == .ollama,
                                    openLibrary: { library = .browse })
                    .controlSize(.small)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding(9)
                    .background(.quaternary.opacity(0.45), in: RoundedRectangle(cornerRadius: 8))
            }
            if runtime == .studio && !state.receiptsPending && (installed || state.studioProtected) {
                if !state.studioProfileIssue.isEmpty {
                    WBNotice(state.studioProfileIssue, symbol: "exclamationmark.triangle", tint: .orange)
                } else {
                    HStack {
                        Label(state.studioProtected ? "새 zsh 터미널 · 외부 lms 보호 켜짐" : "외부 lms 실행 시 앱 서명 보호",
                              systemImage: "lock.shield").font(.caption).foregroundStyle(.secondary)
                        Spacer()
                        let change = Action.studioProtection(!state.studioProtected)
                        Button(change.title + "…") { approval = change }
                            .controlSize(.small).disabled(state.operation != nil)
                    }
                }
            }
        }.padding(.vertical, 6)
    }

    var body: some View {
        Section {
            hardware
            if let operation = state.operation { WBInlineProgress(operation.title + " 중…") }
            if !state.status.isEmpty { Text(state.status).font(.callout).textSelection(.enabled) }
            if !state.failure.isEmpty { WBNotice(state.failure, symbol: "exclamationmark.triangle", tint: .orange) }
            if let installed = state.installed {
                ForEach(LocalLLMRuntime.allCases) { runtime in
                    engineRow(runtime, installed: installed.contains(runtime))
                }
                if !state.hasBrew && installed.count < LocalLLMRuntime.allCases.count {
                    Link("설치에 필요한 Homebrew 안내", destination: URL(string: "https://brew.sh/ko/")!)
                }
            }
        } header: {
            WBSectionTitle("로컬 추론 엔진", symbol: "cpu")
        } footer: {
            Text("WorkBench가 시작한 엔진만 중지하거나 재시작할 수 있으며 앱 종료 시 함께 중지됩니다. RSS는 자식 프로세스를 포함한 메모리 합계로 공유 메모리가 중복될 수 있습니다.")
        }
        .confirmationDialog("이 Mac에서 진행할까요?", isPresented: Binding(
            get: { approval != nil }, set: { if !$0 { approval = nil } }
        ), titleVisibility: .visible, presenting: approval) { action in
            Button(action.title, role: action.destructive ? .destructive : nil) { state.perform(action) }
            Button("취소", role: .cancel) {}
        } message: { action in Text(action.detail) }

        Section {
            HStack {
                Button("GGUF 파일 추가…", systemImage: "plus") { library = .add }
                Button("GGUF · LoRA 보관함 열기", systemImage: "folder") { library = .browse }
            }
        } header: {
            WBSectionTitle("모델 파일", symbol: "folder")
        } footer: {
            Text("GGUF 파일을 이 Mac의 보관함에 복사합니다. 원본은 유지되며 Ollama 또는 에이전트에 자동 등록되지 않습니다.")
        }.sheet(item: $library) { action in ModelLibrarySheet(initialImport: action == .add) }

        Section {
            ViewThatFits(in: .horizontal) {
                HStack { modelPicker; Spacer(); downloadActions }.fixedSize(horizontal: false, vertical: true)
                VStack(alignment: .leading, spacing: 8) { modelPicker; downloadActions }
            }.disabled(state.operation != nil)
            if let models = state.models {
                Text(models.isEmpty ? "설치한 모델이 없습니다." : models.joined(separator: " · ")).textSelection(.enabled)
            } else {
                Text("설치 모델 조회로 실행 중인 Ollama의 모델 목록을 확인하세요.").foregroundStyle(.secondary)
            }
        } header: {
            WBSectionTitle("Ollama 모델", symbol: "arrow.down.circle")
        } footer: {
            Text("이 Mac의 127.0.0.1:11434만 사용합니다. 다운로드한 모델은 모델 관리에서 별도로 등록하세요.")
        }

        if state.installed?.contains(.splash) == true { SplashDownloads() }
    }

    private var modelPicker: some View {
        Picker("모델", selection: $selected) {
            ForEach(LocalOllama.catalog, id: \.self) { name in
                Text("\(name) · \(Action.size(name))").tag(name)
            }
        }.fixedSize()
    }

    private var downloadActions: some View {
        HStack {
            if state.models?.contains(selected) == true {
                WBBadge("다운로드됨", symbol: "checkmark.circle", tint: .green)
            } else {
                Button("모델 다운로드…", systemImage: "arrow.down.circle") { approval = .pull(selected) }
            }
            Button("설치 모델 조회") { state.perform(.list) }
        }.fixedSize()
    }
}

private struct EndpointStatus: View {
    struct Response: Decodable {
        let models: Set<String>
        let device: String
        let auth: Bool
        let metrics: [String: LLMRuntimeMetrics]?
        var usage: [String: LLMTokenUsage]?
    }
    let endpoint: LLMEndpoint
    @ObservedObject private var engines = LocalEngines.shared
    @ViewState private var running: String?
    @ViewState private var benchmarks: [String: LLMBenchmark] = [:]
    @ViewState private var failure: (model: String, message: String)?
    @ViewState private var result: Response?
    @ViewState private var checkedAt: Date?
    @ViewState private var busy = false
    @ViewState private var issue = ""

    private var preparing: Bool {
        !endpoint.remote && endpoint.base == "http://127.0.0.1:8000/v1" && engines.splashPreparing
    }

    var body: some View {
        Section {
            HStack(spacing: 12) {
                WBIcon(endpoint.remote ? "network" : "desktopcomputer", tint: endpoint.remote ? .teal : .indigo)
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(endpoint.transport.title).font(.headline)
                        Text("등록 모델 \(endpoint.models.count)개").font(.caption).foregroundStyle(.secondary)
                        if result == nil && !busy && !preparing && issue.isEmpty {
                            WBBadge("미확인")
                        }
                    }
                    Text(verbatim: endpoint.base).font(.callout.monospaced()).textSelection(.enabled)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                if busy { ProgressView().controlSize(.small) }
                Button(issue.isEmpty ? "상태 확인" : "다시 확인", systemImage: "arrow.clockwise") {
                    Task { await inspect() }
                }.disabled(busy || running != nil || preparing).fixedSize()
            }.padding(.vertical, 5)
            if preparing {
                WBNotice("Splash API 준비 중 · 포트 8000 수신을 시작한 뒤 상태를 확인하세요.", symbol: "hourglass", tint: .blue)
            }
            if !issue.isEmpty && !(preparing && issue.contains("Splash API 준비 중")) {
                requestNotice(issue).textSelection(.enabled)
            }
            if let result {
                HStack {
                    WBBadge("API 응답", symbol: "checkmark.circle", tint: .teal)
                    if let checkedAt {
                        Text(checkedAt, style: .time).monospacedDigit().foregroundStyle(.secondary)
                            .help(checkedAt.formatted())
                    }
                    Text(endpoint.transport == .tunnel ? "SSH 터널" : result.device)
                        .fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    Text("\(result.auth ? "키 인증" : "키 불필요") · 서버 모델 \(result.models.count)개")
                        .foregroundStyle(.secondary).fixedSize()
                }.font(.callout)
            }
            ForEach(endpoint.models, id: \.self) { model in
                VStack(alignment: .leading, spacing: 9) {
                    HStack {
                        Text(verbatim: model).font(.body.weight(.medium))
                            .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                        Spacer()
                        if let result {
                            let found = result.models.contains(model)
                            WBBadge(found ? "목록에 있음" : "목록에 없음", tint: found ? .teal : .orange).fixedSize()
                        }
                    }
                    if let result, result.models.contains(model) {
                        LLMModelReport(metrics: result.metrics?[model], usage: result.usage?[model],
                                       benchmark: benchmarks[model])
                        if let metrics = result.metrics?[model], metrics.original != nil || metrics.aliases != nil {
                            VStack(alignment: .leading, spacing: 4) {
                                Text("같은 모델의 다른 ID · 사용량은 ID별로 집계합니다.").font(.caption)
                                if let original = metrics.original {
                                    relatedUsage("원본", id: original, usage: result.usage?[original])
                                }
                                ForEach(metrics.aliases ?? [], id: \.self) { alias in
                                    relatedUsage("실행 별칭", id: alias, usage: result.usage?[alias])
                                }
                            }
                        }
                        if running == model {
                            ProgressView("벤치마크 측정 중 · 순차 요청 3회…").controlSize(.small)
                        } else {
                            BenchmarkButton(base: endpoint.base, model: model) {
                                Task { await benchmark(model) }
                            }.disabled(running != nil || preparing)
                        }
                        if let failure, failure.model == model, !(preparing && failure.message.contains("Splash API 준비 중")) {
                            requestNotice(failure.message, prefix: "벤치마크 실패 · ")
                        }
                    }
                }
            }
        }
        .onChange(of: preparing) { _, active in
            if active {
                result = nil
                benchmarks.removeAll()
                if issue.contains("모델 API 연결 실패") { issue = "" }
            } else {
                if issue.contains("Splash API 준비 중") { issue = "" }
                if failure?.message.contains("Splash API 준비 중") == true { failure = nil }
            }
        }
    }

    private func requestNotice(_ message: String, prefix: String = "") -> some View {
        let loading = message.contains("모델 로딩 중 · HTTP 503") || message.contains("Splash API 준비 중")
        return WBNotice(loading ? message : prefix + message,
                        symbol: loading ? "hourglass" : "exclamationmark.triangle",
                        tint: loading ? .blue : .orange)
    }

    private func benchmark(_ model: String) async {
        guard running == nil, !busy, !preparing, result?.models.contains(model) == true else { return }
        running = model
        if !endpoint.remote { EnergyBudget.shared.beginInteraction() }
        defer {
            running = nil
            if !endpoint.remote { EnergyBudget.shared.endInteraction() }
        }
        failure = nil
        benchmarks[model] = nil
        let base = endpoint.base
        do {
            let report = try await Task.detached {
                try JSONDecoder().decode(LLMBenchmark.self, from: queryData("ai", ["benchmark", base, model]))
            }.value
            benchmarks[model] = report
            result?.usage?[model] = report.usage
        } catch { failure = (model, error.localizedDescription) }
    }

    private func relatedUsage(_ kind: String, id: String, usage: LLMTokenUsage?) -> some View {
        let counts = usage.map { "\($0.requests)회 · 입력 \($0.input) · 출력 \($0.output) 토큰" } ?? "집계 내역 없음"
        return Text(verbatim: "\(kind) \(id) · \(counts)").font(.callout).textSelection(.enabled)
    }

    private func inspect() async {
        guard !busy, running == nil, !preparing else { return }
        busy = true
        defer { busy = false }
        issue = ""
        failure = nil
        result = nil
        let base = endpoint.base
        do {
            result = try await Task.detached {
                try JSONDecoder().decode(Response.self, from: queryData("ai", ["inspect", base]))
            }.value
            checkedAt = Date()
        } catch { issue = error.localizedDescription }
    }
}

private struct BenchmarkButton: View {
    let base: String
    let model: String
    let run: () -> Void
    @ViewState private var confirming = false

    var body: some View {
        Button("벤치마크…", systemImage: "speedometer") { confirming = true }
            .alert("벤치마크를 실행할까요?", isPresented: $confirming) {
                Button("취소", role: .cancel) {}
                Button("3회 실행", action: run)
            } message: {
                Text(verbatim: """
                \(base)
                모델: \(model)

                다음 문장을 3회 순서대로 보냅니다. 응답은 회당 최대 64토큰입니다.

                List the integers from 1 to 100 separated by spaces.

                프로젝트 데이터는 보내지 않습니다. 모델이 로드될 수 있으며 서버 자원과 유료 토큰을 사용할 수 있습니다.
                """)
            }
    }
}

struct LLMRuntimeMetrics: Decodable {
    var original: String?
    var aliases: [String]?
    var disk: Int?
    let loaded: Bool?
    let parameters, quantization: String?
    let context, memory, input, output: Int?
    let tps: Double?
    let active: Int?
    let source: String?
}

struct LLMTokenUsage: Decodable {
    let requests, input, output: Int
}

struct LLMBenchmark: Decodable {
    struct Sample: Decodable {
        let input, output: Int?
        let seconds: Double
        let tps, decodeTPS: Double?
    }
    let samples: [Sample]
    let usage: LLMTokenUsage?

    func average(_ value: (Sample) -> Double?) -> Double? {
        var sum = 0.0, count = 0
        for sample in samples {
            if let number = value(sample) {
                sum += number
                count += 1
            }
        }
        return count == 0 ? nil : sum / Double(count)
    }
}

struct LLMModelReport: View {
    let metrics: LLMRuntimeMetrics?
    let usage: LLMTokenUsage?
    let benchmark: LLMBenchmark?

    private func number(_ value: Double?) -> String {
        value?.formatted(.number.precision(.fractionLength(2))) ?? "—"
    }

    private func count(_ value: Int?) -> String {
        value?.formatted() ?? "—"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 7) {
            if let metrics {
                HStack {
                    WBBadge(metrics.loaded.map { $0 ? "로드됨" : "로드 안 됨" } ?? "로드 여부 미제공",
                            tint: metrics.loaded == true ? .green : .secondary)
                    Text("상태 확인 시점 · \(metrics.source ?? "서버")").foregroundStyle(.secondary)
                }
                let memory = metrics.memory.map {
                    ByteCountFormatter.string(fromByteCount: Int64($0), countStyle: .memory)
                } ?? "—"
                Text("파라미터 \(metrics.parameters ?? "—") · 양자화 \(metrics.quantization ?? "—")")
                if let disk = metrics.disk {
                    Text("모델 파일 \(ByteCountFormatter.string(fromByteCount: Int64(disk), countStyle: .file))")
                }
                if metrics.loaded == false {
                    if let context = metrics.context { Text("최대 컨텍스트 \(count(context)) 토큰") }
                    Text("실행 지표는 모델을 로드한 뒤 상태를 다시 확인하세요.").font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("컨텍스트 \(count(metrics.context)) 토큰 · 메모리 \(memory)")
                    Text("처리 중 \(count(metrics.active)) · 서버 TPS \(number(metrics.tps))")
                }
                if metrics.input != nil || metrics.output != nil {
                    Text("서버 누적 토큰 · 입력 \(count(metrics.input)) · 출력 \(count(metrics.output))")
                }
                Text("— 서버가 제공하지 않은 값").font(.caption).foregroundStyle(.secondary)
            } else {
                WBNotice("서버가 이 모델의 로드 상태와 실행 지표를 제공하지 않습니다.")
            }
            if let usage {
                Text("WorkBench 누적 토큰 · 입력 \(count(usage.input)) · 출력 \(count(usage.output))")
                Text("이 주소와 모델에서 입력·출력 수를 모두 확인한 질문 및 벤치마크 \(usage.requests)회입니다. 다른 앱의 요청은 제외됩니다.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if let metrics, metrics.input == nil, metrics.output == nil,
                      metrics.source == "LM Studio" || metrics.source == "Ollama" {
                Text("서버 누적 토큰 미제공 · 이 Mac의 로컬 모델은 질문 또는 벤치마크 후 사용량을 확인하세요.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let benchmark {
                Divider()
                Label("최근 벤치마크 · \(benchmark.samples.count)회", systemImage: "speedometer").font(.headline)
                Grid(alignment: .trailing, horizontalSpacing: 12, verticalSpacing: 6) {
                    GridRow {
                        Text("회차")
                        Text("입력")
                        Text("출력")
                        Text("시간(초)")
                        Text("실효 TPS")
                        Text("생성 TPS")
                    }.foregroundStyle(.secondary)
                    ForEach(benchmark.samples.indices, id: \.self) { index in
                        let sample = benchmark.samples[index]
                        GridRow {
                            Text("\(index + 1)회")
                            Text(count(sample.input))
                            Text(count(sample.output))
                            Text(number(sample.seconds))
                            Text(number(sample.tps))
                            Text(number(sample.decodeTPS))
                        }
                    }
                    GridRow {
                        Text("평균")
                        Text(number(benchmark.average { $0.input.map { Double($0) } }))
                        Text(number(benchmark.average { $0.output.map { Double($0) } }))
                        Text(number(benchmark.average { $0.seconds }))
                        Text(number(benchmark.average(\.tps)))
                        Text(number(benchmark.average(\.decodeTPS)))
                    }.fontWeight(.semibold)
                }
                Text("입력·출력은 요청별 토큰 수입니다. 실효 TPS는 출력 토큰 수를 전체 요청 시간으로 나눈 값이고, 생성 TPS는 서버가 보고한 생성 속도입니다. 평균은 미제공 값(—)을 제외합니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }.font(.callout).monospacedDigit().fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
    }
}
