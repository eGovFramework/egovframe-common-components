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
    @ViewState private var issue = ""
    @ViewState private var retry = 0
    @ViewState private var library = false

    private var navigation: some View {
        Group {
            Button("모델 관리", systemImage: "slider.horizontal.3") { navigate(20) }
            Button("에이전트 실행", systemImage: "terminal") { navigate(7) }
            Button(remote ? "로컬 LLM" : "원격 LLM", systemImage: remote ? "desktopcomputer" : "server.rack") {
                navigate(remote ? WorkPage.macLLM.rawValue : WorkPage.remoteLLM.rawValue)
            }
        }
    }

    var body: some View {
        let endpoints = registered?.filter { $0.remote == remote }
        if !remote {
            MacInferenceInventory().id(refresh)
        }
        Section {
            ViewThatFits(in: .horizontal) {
                HStack { navigation }.fixedSize()
                VStack(alignment: .leading, spacing: 8) { navigation }
            }
            if !issue.isEmpty {
                WBRecovery(title: endpoints == nil ? "등록 목록을 읽을 수 없습니다" : "새로고침 실패 · 이전 목록입니다",
                           detail: issue) { retry += 1 }
            }
            if let endpoints {
                if endpoints.isEmpty {
                    WBNotice(remote ? "등록된 원격 LLM이 없습니다. 모델 관리에서 원격 서버에 연결하고 모델을 OMP에 추가하세요." : "등록된 로컬 모델이 없습니다. 모델 관리에서 127.0.0.1과 포트로 연결한 뒤 OMP에 추가하세요.", symbol: "tray")
                } else {
                    WBNotice("서버 \(endpoints.count)대 · 등록 모델 \(endpoints.reduce(0) { $0 + $1.models.count })개. 상태 확인을 누른 서버에만 모델 목록을 요청합니다. 질문은 보내지 않습니다.")
                }
            }
            if refreshing || (registered == nil && issue.isEmpty) {
                ProgressView(registered == nil ? "등록 목록 읽는 중…" : "등록 목록 새로고침 중…").controlSize(.small)
            }
        } header: {
            WBSectionTitle(remote ? "등록된 원격 서버" : "등록된 로컬 서버", symbol: remote ? "server.rack" : "desktopcomputer")
        }.task(id: [refresh, retry, remote ? 1 : 0]) { await load() }
        if let endpoints {
            ForEach(endpoints) { endpoint in
                EndpointStatus(endpoint: endpoint).disabled(refreshing || !issue.isEmpty)
            }
        }
        if remote {
            Section("원격 SSH 도구") {
                WBNotice("모델 등록과 별개로 지정한 원격 추론 서버에 SSH로 연결합니다. 다른 서버에는 적용되지 않습니다.")
                HStack {
                    Button("원격 SSH 점검 열기", systemImage: "cpu") { navigate(WorkPage.llm.rawValue) }
                    Button("저장된 점검 기록", systemImage: "clock") { navigate(WorkPage.llmLog.rawValue) }
                }
            }
        } else {
            Section("모델 파일") {
                Button("GGUF · LoRA 보관함 열기", systemImage: "folder") { library = true }
                    .sheet(isPresented: $library) { ModelLibrarySheet() }
                WBNotice("이 Mac에 저장한 파일입니다. 파일을 보관해도 서버가 실행되거나 에이전트에 등록되지는 않습니다.")
            }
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

private struct MacInferenceInventory: View {
    @ViewState private var installed: [String]?
    var body: some View {
        Section("로컬 추론 환경") {
            HStack {
                let system = ProcessInfo.processInfo
                let os = system.operatingSystemVersion
                WBMetric("메모리", value: "\(system.physicalMemory >> 30) GB", symbol: "memorychip")
                WBMetric("CPU 코어", value: "\(system.processorCount)개", symbol: "cpu")
                WBMetric("macOS", value: "\(os.majorVersion).\(os.minorVersion).\(os.patchVersion)", symbol: "desktopcomputer")
            }
            if let installed {
                LabeledContent("설치 감지", value: installed.isEmpty ? "기본 경로에서 찾지 못함" : installed.joined(separator: " · "))
                WBNotice("응용 프로그램 폴더와 기본 명령어 경로에서 Ollama, LM Studio, llama-server를 확인합니다. 실행 상태는 별도로 확인하세요.")
            }
        }.task {
            installed = await Task.detached {
                let fm = FileManager.default
                let dirs = ["/Applications", fm.homeDirectoryForCurrentUser.appendingPathComponent("Applications").path]
                let bins = ["/opt/homebrew/bin", "/usr/local/bin", fm.homeDirectoryForCurrentUser.appendingPathComponent(".local/bin").path]
                func command(_ name: String) -> Bool { bins.contains { fm.isExecutableFile(atPath: $0 + "/" + name) } }
                func app(_ name: String) -> Bool { dirs.contains { fm.fileExists(atPath: $0 + "/" + name + ".app") } }
                var names = [String]()
                if app("Ollama") || command("ollama") { names.append("Ollama") }
                if app("LM Studio") || command("lms") { names.append("LM Studio") }
                if command("llama-server") { names.append("llama-server") }
                return names
            }.value
        }
    }
}

private struct EndpointStatus: View {
    struct Response: Decodable {
        let models: Set<String>
        let device: String
        let auth: Bool
    }
    let endpoint: LLMEndpoint
    @ViewState private var result: Response?
    @ViewState private var busy = false
    @ViewState private var issue = ""

    var body: some View {
        Section {
            HStack {
                Text(endpoint.transport.title).font(.headline)
                Spacer()
                if busy { ProgressView().controlSize(.small) }
                Button(issue.isEmpty ? "상태 확인" : "다시 확인", systemImage: "arrow.clockwise") {
                    Task { await inspect() }
                }.disabled(busy).fixedSize()
            }
            Text(verbatim: endpoint.base).font(.callout.monospaced()).textSelection(.enabled)
                .fixedSize(horizontal: false, vertical: true)
            if !issue.isEmpty {
                WBNotice(issue, symbol: "exclamationmark.triangle", tint: .orange).textSelection(.enabled)
            }
            if let result {
                LabeledContent(endpoint.transport == .tunnel ? "SSH 터널" : result.device,
                               value: "API 응답 · \(result.auth ? "키 인증" : "키 불필요") · 모델 \(result.models.count)개")
            }
            ForEach(endpoint.models, id: \.self) { model in
                HStack {
                    Text(verbatim: model).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if let result {
                        let found = result.models.contains(model)
                        WBBadge(found ? "목록에 있음" : "목록에 없음", tint: found ? .teal : .orange).fixedSize()
                    } else {
                        Text(busy ? "확인 중" : "등록됨 · 미확인").font(.callout).foregroundStyle(.secondary).fixedSize()
                    }
                }
            }
        }
    }

    private func inspect() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        issue = ""
        result = nil
        let base = endpoint.base
        do {
            result = try await Task.detached {
                try JSONDecoder().decode(Response.self, from: queryData("ai", ["inspect", base]))
            }.value
        } catch { issue = error.localizedDescription }
    }
}
