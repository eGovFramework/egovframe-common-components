import SwiftUI

enum PrinciplePage: String, CaseIterable {
    case problem = "목표와 제약", cases = "사례 비교", hypothesis = "원리 후보", experiment = "실험", inbox = "재검토함", evaluation = "분야 평가"
}

struct PrincipleButton: View {
    let store: SprintStore
    let projects: [Inventory.Project]
    let label: String
    let initial: PrinciplePage
    var seed: KnowledgeHit?
    @ViewState private var open = false
    var body: some View {
        Button(label, systemImage: "rectangle.split.3x1") { open = true }
            .sheet(isPresented: $open) {
                PrinciplePanel(store: store, projects: projects, seed: seed, page: initial)
            }
    }
}

private struct PrinciplePanel: View {
    @AppStorage("principleReviewTools") private var reviewTools = false
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]
    let seed: KnowledgeHit?
    @ViewState var page: PrinciplePage
    @StateObject private var model = PrincipleWorkspace()
    @ObservedObject private var library = KnowledgeStore.shared
    @ObservedObject private var gate = PrincipleEvaluationGate.shared
    @EnvironmentObject private var expert: ExpertSession
    @Environment(\.dismiss) private var dismiss
    @ViewState private var requested: (() -> Void)?
    @ViewState private var first = true
    @ViewState private var refreshID = UUID()
    @ViewState private var saving = false
    @ViewState private var showReasons = false

    private var id: String { model.study.projectID }
    private var project: Inventory.Project? { projects.first { ExpertTarget.digest($0.path) == id } }
    private var available: Bool { id == "local" || project != nil }
    private var reports: [ExpertReport] {
        expert.archive.reports.reversed().filter { $0.target.projectID.isEmpty || $0.target.projectID == id }
    }
    private var history: [PrincipleArchive.Entry] {
        model.archive.history.reversed().filter { $0.study.projectID == id }
    }
    private func change(_ action: @escaping () -> Void) {
        if model.dirty { requested = action } else { action() }
    }
    private func choose(_ next: String) {
        let active = expert.active
        if let latest = model.archive.heads.first(where: { $0.study.projectID == next }),
           page != .problem || active == nil || latest.study.problem.reportID == active?.id {
            model.load(latest.study)
        } else { model.new(next, report: active) }
        refreshID = UUID()
    }
    private func refresh() async {
        if first {
            expert.reload()
            let scope = page == .problem ? expert.active?.target.projectID : nil
            let start = projects.first { ExpertTarget.digest($0.path) == scope || (scope == nil && $0.path == library.searchFilter.project) }
            first = false
            choose(start.map { ExpertTarget.digest($0.path) } ?? "local")
            return
        }
        guard model.enabled else { return }
        if let seed, library.preview == seed, !library.evidence.contains(where: { $0.hit == seed }) {
            do { try await library.addEvidence(seed) } catch { model.issue = error.localizedDescription }
        }
        model.reconcile(store.data)
        await model.refresh(expert, library, all: true)
    }
    var body: some View {
        VStack(spacing: 10) {
            HStack {
                Text("사례에서 원리로").font(.title3.bold())
                Spacer()
                Picker("범위", selection: Binding(get: { id }, set: { next in change { choose(next) } })) {
                    Text("이 Mac · 독립 검토").tag("local")
                    ForEach(projects) { item in Text(item.name).tag(ExpertTarget.digest(item.path)) }
                }.frame(maxWidth: 300)
                Button("닫기") { change { dismiss() } }.keyboardShortcut(.cancelAction)
            }
            if !model.readError.isEmpty {
                WBRecovery(title: "검토 기록을 변경하지 않았습니다", detail: model.readError, reload: model.reload)
            } else if !model.enabled || !available {
                ContentUnavailableView {
                    Label("사례 비교와 적용 검토", systemImage: "rectangle.split.3x1")
                } description: {
                    Text("목표와 다른 점부터 찾아보세요. 원문은 복사하지 않고 판본과 직접 작성한 메모를 이 Mac에 저장합니다. 외부 모델 호출이나 자동 실행은 없습니다.")
                } actions: {
                    Button("이 범위에서 사용") {
                        model.update { $0.enable(id, true) }; refreshID = UUID()
                    }.buttonStyle(.borderedProminent).disabled(!available)
                }
            } else {
                controls
                Toggle("충돌 조정·분류 제안·실험 회고 표시", isOn: $reviewTools)
                    .toggleStyle(.checkbox).frame(maxWidth: .infinity, alignment: .leading)
                Picker("검토 단계", selection: $page) {
                    ForEach(PrinciplePage.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented).labelsHidden()
                if model.checking { ProgressView("판본과 권한 확인 중").controlSize(.small) }
                else if model.historical || model.entry?.expired == true || !model.unavailable.isEmpty {
                    Text("재검토 필요 · 이전 판본은 실험을 승인할 수 없습니다. 근거와 진단을 확인한 뒤 새 판본을 저장하세요.").font(.callout).foregroundStyle(.orange)
                }
                bodyPage.frame(maxWidth: .infinity, maxHeight: .infinity).id(model.study.key)
                Divider()
                HStack {
                    Button("다시 검사") { refreshID = UUID() }.disabled(model.checking)
                    Text(model.assessment.decision.rawValue).font(.headline)
                    Spacer()
                    if model.dirty { Text("저장 전").foregroundStyle(.secondary) }
                    Button("판본 저장") {
                        saving = true
                        Task { await model.save(expert, library); saving = false }
                    }.keyboardShortcut("s").buttonStyle(.borderedProminent)
                        .disabled(model.checking || saving || model.historical || (model.entry != nil && !model.dirty && model.entry?.expired != true))
                }
            }
            if !model.issue.isEmpty { Text(model.issue).font(.callout).textSelection(.enabled) }
        }
        .padding(16).frame(minWidth: 680, idealWidth: 840, minHeight: 480, idealHeight: 620)
        .interactiveDismissDisabled(model.dirty)
        .confirmationDialog("저장하지 않은 변경을 버리시겠습니까?", isPresented: Binding(get: { requested != nil }, set: { if !$0 { requested = nil } })) {
            Button("변경 버리기", role: .destructive) { requested?(); requested = nil }
        }
        .task(id: refreshID) { await refresh() }
        .onChange(of: model.study.cases.map(\.reference)) { refreshID = UUID() }
        .onChange(of: library.catalog) { refreshID = UUID() }
        .onChange(of: library.connected) { refreshID = UUID() }
        .onReceive(library.$results.dropFirst()) { _ in
            if !model.study.cases.isEmpty { refreshID = UUID() }
        }
        .onChange(of: store.data.principleExperiments) { model.reconcile(store.data) }
        .onChange(of: expert.archive) { refreshID = UUID() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refreshID = UUID() }
    }
    private var controls: some View {
        HStack {
            Menu("판본 기록") {
                ForEach(history, id: \.study.key) { entry in
                    Button("\(entry.study.problem.goal.prefix(42)) · v\(entry.study.version) · \(entry.study.updated.formatted())") {
                        change { model.load(entry.study); refreshID = UUID() }
                    }
                }
            }.fixedSize().disabled(history.isEmpty)
            Button("새 검토") { change { model.new(id, report: expert.active); page = .problem; refreshID = UUID() } }
            Spacer()
            Text(model.entry == nil ? "초안" : "v\(model.study.version)").foregroundStyle(.secondary)
            Menu {
                Button("이 범위에서 끄기 · 승인 중지", role: .destructive) {
                    change { model.update { $0.enable(id, false) }; model.new(id, report: nil) }
                }
            } label: { Label("검토 설정", systemImage: "ellipsis.circle") }.fixedSize()
        }
    }
    @ViewBuilder private var bodyPage: some View {
        let snapshot = model.study
        switch page {
        case .problem: problem.disabled(model.historical)
        case .cases:
            PrincipleCasesView(study: $model.study, library: library, unavailable: model.unavailable,
                               reviewTools: reviewTools && !model.checking).disabled(model.historical)
        case .hypothesis:
            if model.validation == nil || !model.unavailable.isDisjoint(with: snapshot.cases.map(\.id)) {
                ContentUnavailableView("원문 확인 필요", systemImage: "doc.badge.clock", description: Text("사례 비교에서 만료된 근거를 교체하세요."))
            } else {
                PrincipleReasoningView(study: $model.study, assessment: model.assessment).disabled(model.historical)
            }
        case .experiment:
            if model.entry?.study == snapshot {
                if !gate.allows(snapshot.problem.domain, excluding: snapshot.hypothesis.author) {
                    Text("분야 평가와 작성자 외 독립 검토가 완료되기 전에는 실험을 승인할 수 없습니다.").font(.callout)
                }
                PrincipleExperimentView(study: snapshot, assessment: model.assessment, store: store, project: project?.path ?? "", authorize: {
                    try await model.authorize(snapshot, project: project?.path ?? "", expert: expert, library: library) {
                        gate.allows(snapshot.problem.domain, excluding: snapshot.hypothesis.author)
                    }
                }, recorded: { task, outcome, reason in
                    model.update { $0.queue.record(snapshot, taskID: task, outcome: outcome, reason: reason, at: Date()) }
                }, reviewTools: reviewTools && !model.checking)
            } else { ContentUnavailableView("판본을 먼저 저장하세요", systemImage: "doc.badge.plus") }
        case .inbox:
            PrincipleQueueView(queue: Binding(get: { model.archive.queue }, set: { value in model.update { $0.queue = value } }), study: model.entry?.study ?? snapshot, select: { key in
                if let head = model.archive.head(key), head.study.projectID == id {
                    change { model.load(head.study); page = .problem; refreshID = UUID() }
                }
            })
        case .evaluation: PrincipleEvaluationView()
        }
    }
    private var problem: some View {
        Form {
            Section("적용 검토 · \(model.assessment.decision.rawValue)") {
                TextField("목표", text: $model.study.problem.goal, axis: .vertical)
                let reasons = model.assessment.reasons
                if let first = reasons.first { Text(first).textSelection(.enabled) }
                if reasons.count > 1 {
                    DisclosureGroup("나머지 확인 항목 \(reasons.count - 1)개", isExpanded: $showReasons) {
                        ForEach(reasons.dropFirst(), id: \.self) { Text($0).textSelection(.enabled) }
                    }
                }
                Picker("기존 진단", selection: Binding(get: { model.study.problem.reportID }, set: { key in
                    model.attach(reports.first { $0.id == key }); refreshID = UUID()
                })) {
                    Text("연결하지 않음").tag(UUID?.none)
                    ForEach(reports) { report in
                        Text("\(report.target.domain.rawValue) · \(report.target.project) · \(report.verdict.rawValue) · \(report.date.formatted())").tag(Optional(report.id))
                    }
                }
                if model.study.problem.reportID != nil {
                    Text("\(model.study.problem.environment) · 대상 판본 \(model.study.problem.revision.prefix(16))").font(.caption)
                } else {
                    Picker("분야", selection: $model.study.problem.domain) {
                        ForEach(ExpertDomain.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    Text("실험에는 같은 대상의 최신 진단이 필요합니다. 전문가시스템에서 먼저 진단한 뒤 연결하세요.").font(.callout)
                }
            }
            Section("측정 조건") {
                TextField("현재값", text: $model.study.problem.baseline)
                TextField("목표값", text: $model.study.problem.objective)
                TextField("단위 · 각 사례 결과에도 표시", text: $model.study.problem.unit)
                TextField("측정 기간", text: $model.study.problem.period)
                TextField("허용 범위·비용", text: $model.study.problem.constraints, axis: .vertical)
                TextField("제외·금지 조건", text: $model.study.problem.exclusions, axis: .vertical)
            }
        }.formStyle(.grouped)
    }
}
