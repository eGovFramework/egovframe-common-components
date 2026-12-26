import SwiftUI

struct EnergyBudgetSection: View {
    @ObservedObject private var budget = EnergyBudget.shared
    private enum Target: Hashable { case setting, run(UUID), cancel(UUID) }
    @FocusState private var keyboard: Target?
    @AccessibilityFocusState private var voice: Target?

    var body: some View {
        Section {
            Toggle("전원·열 상태에 따라 자동 작업 조절", isOn: Binding(
                get: { budget.enabled }, set: { budget.enable($0) }
            )).focused($keyboard, equals: .setting).accessibilityFocused($voice, equals: .setting)
            if let reading = budget.reading {
                Text(reading.description)
            } else {
                Button("전원·열 상태 다시 확인") { budget.refresh() }
            }
            Text(budget.summary).fixedSize(horizontal: false, vertical: true)
            if budget.enabled {
                Text("자동 작업 실행 중 \(budget.running.count)개 · 대기 \(budget.pending.count)개")
                    .font(.callout).monospacedDigit()
                ForEach(budget.pending) { item in
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: item.title).font(.headline).fixedSize(horizontal: false, vertical: true)
                        Text("대기 만료 \(item.expires.formatted(date: .omitted, time: .shortened))").foregroundStyle(.secondary)
                        ViewThatFits(in: .horizontal) {
                            HStack { actions(item) }.fixedSize()
                            VStack(alignment: .leading) { actions(item) }
                        }
                    }
                }
                if !budget.activity.isEmpty { Text(budget.activity).foregroundStyle(.secondary) }
            }
        } header: {
            WBSectionTitle("작업 예산", symbol: "battery.75percent")
        } footer: {
            Text("자동 색인·점검·이 Mac 모델 추천만 조절합니다. 직접 시작한 작업과 감시·보안 알림은 기다리지 않습니다. 대기 취소는 이번 요청에만 적용됩니다.")
        }
        .onAppear { budget.refresh() }
    }

    @ViewBuilder private func actions(_ item: EnergyBudget.Item) -> some View {
        Button("지금 실행") {
            moveFocus(after: item.id)
            budget.runNow(id: item.id)
        }
        .accessibilityLabel("\(item.title) 지금 실행")
        .focused($keyboard, equals: .run(item.id)).accessibilityFocused($voice, equals: .run(item.id))
        Button("대기 취소") {
            moveFocus(after: item.id)
            budget.cancel(id: item.id)
        }
        .accessibilityLabel("\(item.title) 대기 취소")
        .focused($keyboard, equals: .cancel(item.id)).accessibilityFocused($voice, equals: .cancel(item.id))
    }

    private func moveFocus(after id: UUID) {
        let next = budget.pending.first { $0.id != id }.map { Target.run($0.id) } ?? .setting
        keyboard = next
        voice = next
    }
}

struct LocalEngineControls: View {
    let runtime: LocalLLMRuntime
    let disabled: Bool
    let openLibrary: () -> Void
    @ViewState private var confirmPID: Int32?
    @ObservedObject private var engines = LocalEngines.shared

    var body: some View {
        let sample = engines.samples[runtime]
        let managed = engines.running.contains(runtime)
        let external = !managed && sample?.pids.isEmpty == false
        let running = managed || external
        let stopping = engines.stopping.contains(runtime)
        let source = engines.selected[runtime]
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                if let sample {
                    if running {
                        let memory = ByteCountFormatter.string(fromByteCount: Int64(sample.bytes), countStyle: .memory)
                        let phase = self.phase(sample, stopping: stopping)
                        Text("\(external ? "외부 실행 · " : "")\(phase) · RSS \(sample.pids.isEmpty ? "측정 중" : memory)")
                    } else if sample.occupied && runtime != .studio {
                        Text("다른 앱이 포트 \(String(runtime.port))를 사용 중입니다.").foregroundStyle(.orange)
                    } else { Text(engines.starting.contains(runtime) ? "시작 중…" : "중지됨") }
                    if runtime != .studio || sample.ready {
                        Text(verbatim: "127.0.0.1:\(runtime.port)").monospacedDigit().textSelection(.enabled)
                    }
                } else { Text("실행 상태 확인 중…") }
                Spacer()
                if runtime == .studio, let pid = engines.delayedStudio {
                    Button("종료 요청 취소") { engines.finishStudioStop(pid: pid, force: false) }
                    Button("강제 종료…", role: .destructive) { confirmPID = pid }
                } else if managed {
                    Button("\(runtime.title) 재시작") { engines.stop(runtime, restart: true) }
                        .disabled(stopping || disabled || (runtime == .splash && engines.downloading))
                    Button(stopping ? "중지 중…" : "\(runtime.title) 중지") { engines.stop(runtime) }
                        .disabled(stopping || disabled)
                } else if !external {
                    if runtime == .llama || runtime == .splash {
                        Button("보관함 선택", action: openLibrary).accessibilityLabel("\(runtime.title) 보관함 선택")
                    }
                    if let source = source ?? ([LocalLLMRuntime.ollama, .studio].contains(runtime) ? .standard : nil) {
                        Button("\(runtime.title) 실행") { engines.start(runtime, source: source) }
                            .disabled(!engines.available(runtime) || disabled)
                    }
                }
            }.font(.callout)
            if runtime == .studio, engines.delayedStudio != nil {
                WBNotice("LM Studio가 종료되지 않았습니다. 저장할 작업이나 확인 창이 있는지 살펴보세요. 재시작은 기존 앱이 종료된 뒤에만 진행됩니다.", symbol: "exclamationmark.triangle")
            }
            if let source, !source.title.isEmpty, !external {
                Text("\(managed ? "연결 모델" : "최근 선택") · \(source.title)").font(.caption).textSelection(.enabled)
            }
            if runtime == .splash, running, !stopping, let sample, !sample.ready, !engines.splashPreparing {
                WBNotice(sample.occupied ? "다른 프로세스가 포트 8000을 사용 중입니다." :
                    "Splash API가 포트 8000에서 응답하지 않습니다. 다운로드 진행 상황과 실행 포트를 확인하세요.",
                    symbol: "exclamationmark.triangle")
            }
            if let error = engines.messages[runtime] {
                WBNotice(error, symbol: "exclamationmark.triangle")
            }
        }
        .confirmationDialog("LM Studio를 강제로 종료할까요?", isPresented: Binding(
            get: { confirmPID != nil }, set: { if !$0 { confirmPID = nil } }
        ), titleVisibility: .visible, presenting: confirmPID) { pid in
            Button("강제 종료", role: .destructive) { engines.finishStudioStop(pid: pid, force: true) }
            Button("취소", role: .cancel) {}
        } message: { _ in Text("저장하지 않은 작업은 사라질 수 있습니다. WorkBench에서 실행한 LM Studio만 종료합니다.") }
    }

    private func phase(_ sample: LocalEngineSample, stopping: Bool) -> String {
        if stopping { return "중지 중" }
        if runtime == .studio && engines.waitingForStudioCLI { return "CLI 준비 중" }
        if sample.ready { return "API 수신 중" }
        if runtime == .studio { return "앱 실행 중" }
        if runtime == .splash && engines.splashPreparing {
            return engines.downloading ? "다운로드·API 준비 중" : "API 준비 중"
        }
        return "프로세스 실행 중"
    }
}

struct SplashDownloads: View {
    @ObservedObject private var engines = LocalEngines.shared
    @ViewState private var pending: SplashModel?
    var body: some View {
        SplashCatalogView(disabled: !engines.available(.splash), select: { pending = $0 }) { model in
            engines.start(.splash, source: .catalog(model))
        }
            .confirmationDialog("Splash 모델 다운로드 및 실행", isPresented: Binding(
                get: { pending != nil }, set: { if !$0 { pending = nil } }
            ), titleVisibility: .visible, presenting: pending) { model in
                Button("다운로드 후 실행") { engines.start(.splash, source: .catalog(model), download: true) }
                Button("취소", role: .cancel) {}
            } message: { model in
                Text("\(model.id) · 약 \(model.sizeGB) GB\nHugging Face에서 모델과 보조 가중치를 Splash 캐시에 받고 127.0.0.1:8000에서 실행합니다. 권장 메모리 \(model.memoryGB) GB 이상. 중지해도 캐시는 남습니다.")
            }
    }
}
