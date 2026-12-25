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
                    WBNotice("서버 \(endpoints.count)대 · 등록 모델 \(endpoints.reduce(0) { $0 + $1.models.count })개. 상태 확인은 선택한 서버의 모델 목록과 지표만 조회합니다. 벤치마크를 승인할 때만 질문을 보냅니다.")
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
        let metrics: [String: LLMRuntimeMetrics]?
    }
    let endpoint: LLMEndpoint
    @ViewState private var running: String?
    @ViewState private var benchmarks: [String: LLMBenchmark] = [:]
    @ViewState private var failure: (model: String, message: String)?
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
                }.disabled(busy || running != nil).fixedSize()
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
                VStack(alignment: .leading, spacing: 9) {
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
                    if let result, result.models.contains(model) {
                        LLMModelReport(metrics: result.metrics?[model], benchmark: benchmarks[model])
                        if running == model {
                            ProgressView("벤치마크 측정 중 · 순차 요청 3회…").controlSize(.small)
                        } else {
                            BenchmarkButton(base: endpoint.base, model: model) {
                                Task { await benchmark(model) }
                            }.disabled(running != nil)
                        }
                        if let failure, failure.model == model {
                            WBNotice("벤치마크 실패 · \(failure.message)", symbol: "exclamationmark.triangle", tint: .orange)
                        }
                    }
                }
            }
        }
    }

    private func benchmark(_ model: String) async {
        guard running == nil, !busy, result?.models.contains(model) == true else { return }
        running = model
        defer { running = nil }
        failure = nil
        benchmarks[model] = nil
        let base = endpoint.base
        do {
            benchmarks[model] = try await Task.detached {
                try JSONDecoder().decode(LLMBenchmark.self, from: queryData("ai", ["benchmark", base, model]))
            }.value
        } catch { failure = (model, error.localizedDescription) }
    }

    private func inspect() async {
        guard !busy, running == nil else { return }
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
    let loaded: Bool?
    let parameters, quantization: String?
    let context, memory, input, output: Int?
    let tps: Double?
    let active: Int?
    let source: String?
}

struct LLMBenchmark: Decodable {
    struct Sample: Decodable {
        let input, output: Int?
        let seconds: Double
        let tps, decodeTPS: Double?
    }
    let samples: [Sample]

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
                Text("파라미터 \(metrics.parameters ?? "—") · 양자화 \(metrics.quantization ?? "—") · 컨텍스트 \(count(metrics.context)) 토큰")
                Text("메모리 \(memory) · 처리 중 \(count(metrics.active)) · 서버 TPS \(number(metrics.tps))")
                Text("서버 누적 토큰 · 입력 \(count(metrics.input)) · 출력 \(count(metrics.output))")
                Text("— 서버가 제공하지 않은 값").font(.caption).foregroundStyle(.secondary)
            } else {
                WBNotice("서버가 이 모델의 로드 상태와 실행 지표를 제공하지 않습니다.")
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
