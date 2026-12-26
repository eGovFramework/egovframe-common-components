import SwiftUI
import UniformTypeIdentifiers

extension ExpertDomain {
    var symbol: String {
        switch self {
        case .release: return "shippingbox"
        case .development: return "hammer"
        case .network: return "network"
        case .model: return "cpu"
        case .video: return "film"
        case .image: return "photo"
        case .embedded: return "memorychip"
        case .reversing: return "magnifyingglass"
        case .legal: return "book.closed"
        case .publicData: return "tablecells"
        }
    }
    var scope: String {
        switch self {
        case .release: return "선택한 앱의 서명·빌드 번호와 선택한 검사 기록을 읽습니다. 배포하지 않습니다."
        case .development: return "시범 · Git 상태와 Swift 설치, Package.swift 존재 여부 및 선택한 CI·리뷰 측정값을 확인합니다. 프로젝트 코드는 실행하지 않습니다."
        case .network: return "활성 인터페이스와 DNS 설정만 읽습니다. 외부 접속이나 설정 변경은 없습니다."
        case .model: return "선택한 서버에 모델 목록과 상태를 요청합니다. 질문이나 프로젝트 파일은 보내지 않습니다."
        default: return "시범 분야 · 선택한 판본의 WB1 측정값을 로컬 규칙으로 계산하고 검토 기록과 대조합니다. 원본을 직접 측정하지 않으며 전문 자격자의 판단을 대체하지 않습니다."
        }
    }
}

struct ExpertPanel: View {
    let route: Int
    @ObservedObject var session: ExpertSession
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]
    let initialPath: String?
    let navigate: (Int) -> Void
    @ObservedObject private var library = KnowledgeStore.shared
    @ViewState private var approval: ExpertApproval?
    @ViewState private var source: KnowledgeEvidence?
    @ViewState private var showingReceipt = false
    @ViewState private var editingTarget = false

    private struct ExpertApproval: Identifiable {
        let id = UUID()
        let input: ExpertInput
        let target: ExpertTarget
        let items: [KnowledgeEvidence]
        let rules: ExpertRules
    }

    var body: some View {
        Group {
            if !session.readError.isEmpty {
                WBRecovery(title: "판정 기록을 열 수 없습니다", detail: session.readError, reload: session.reload)
            } else if route == WorkPage.expertRules.rawValue {
                ExpertRulePanel(session: session)
            } else if route == WorkPage.expertHistory.rawValue {
                ExpertHistoryPanel(session: session, projects: projects, navigate: navigate, open: open)
            } else {
                HStack {
                    PrincipleButton(store: store, projects: projects, label: "적용 검토", initial: .problem)
                    Spacer()
                    ModelAccessButton()
                }
                diagnosis
            }
            if !session.message.isEmpty { WBNotice(session.message, symbol: "exclamationmark.triangle", tint: .orange) }
        }
        .onAppear {
            if route == WorkPage.expert.rawValue, let path = initialPath, session.input.path != path,
               !(session.input.standalone && !session.input.subject.isEmpty) {
                session.input.path = path; session.input.commit = ""
            }
        }
        .onChange(of: library.evidence, initial: true) {
            session.reconcileEvidence(library.evidence)
            if let plan = approval, plan.input.domain.usesEvidence,
               !session.matchesSelection(plan.items, in: library.evidence) {
                approval = nil
                session.message = "승인 전에 근거가 변경되었습니다. 검사 범위를 다시 검토하세요."
            }
        }
        .onDisappear { session.cancel() }
        .sheet(item: $approval) { plan in review(plan) }
        .sheet(item: $source) { item in
            VStack(alignment: .leading, spacing: 12) {
                Text(item.hit.relative).font(.title2.bold()).lineLimit(2)
                Text("\(item.sourceName) · \(item.hit.location) · \(item.hit.revision.prefix(12))").foregroundStyle(.secondary)
                ScrollView { Text(verbatim: item.hit.text).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                HStack {
                    Button("Finder에서 원문 보기") {
                        source = nil
                        session.perform {
                            let url = try await library.validatedURL(item.hit)
                            try Task.checkCancellation()
                            NSWorkspace.shared.activateFileViewerSelecting([url])
                        }
                    }
                    Spacer(); Button("닫기") { source = nil }.keyboardShortcut(.cancelAction)
                }
            }.padding(20).frame(width: 520, height: 360)
        }
    }

    private func open(_ ref: ExpertReference) {
        session.perform {
            let resolved = try await ref.resolve(in: library)
            try Task.checkCancellation()
            source = resolved
        }
    }

    @ViewBuilder private var diagnosis: some View {
        let input = session.input
        let rules = session.archive.current(input.domain)
        if session.active != nil {
            Section {
                HStack {
                    Label(input.domain.displayTitle, systemImage: input.domain.symbol).font(.headline)
                    Spacer()
                    Button(editingTarget ? "대상 접기" : "대상 변경") { editingTarget.toggle() }
                    if !editingTarget {
                        Button("재검사") { prepare(input, rules) }.disabled(session.loading)
                    }
                }
                if session.loading { WBInlineProgress("재검사 중…"); Button("취소") { session.cancel() } }
            }
        }
        if session.active == nil || editingTarget {
        Section {
            Picker("진단 분야", selection: $session.input.domain) {
                ForEach(ExpertDomain.allCases, id: \.self) { domain in
                    Label(domain.displayTitle, systemImage: domain.symbol).tag(domain)
                }
            }.pickerStyle(.menu)
            if input.domain.trial {
                Text("시범 분야 · 독립 검증 전").foregroundStyle(.orange)
                ForEach(ExpertEngine.rules(input.domain).rules) { rule in
                    LabeledContent(rule.title, value: rule.expected)
                }
            }
            if input.needsProject { projectFields }
            if input.domain == .release { releaseFields }
            if input.domain == .model { endpointFields }
            Picker("대상 환경", selection: $session.input.environment) {
                ForEach(["개발환경", "실행환경", "운영환경"], id: \.self) { Text($0) }
            }.pickerStyle(.segmented)
        } header: { WBSectionTitle("진단 대상", symbol: "scope") }
        .disabled(session.loading)
        if input.domain.usesEvidence { receipts.disabled(session.loading) }
        Section {
            HStack {
                VStack(alignment: .leading, spacing: 5) {
                    Text("규칙 v\(rules.version) · 필수 \(rules.rules.filter(\.required).count)개").font(.headline)
                    Text(rules.rules.map(\.title).joined(separator: " · ")).foregroundStyle(.secondary).font(.callout)
                }
                Spacer()
                if session.loading {
                    ProgressView().controlSize(.small); Button("취소") { session.cancel() }
                } else {
                    Button(session.active == nil ? "검사 범위 검토" : "재검사") { prepare(input, rules) }
                        .buttonStyle(.borderedProminent).disabled(!input.ready)
                }
            }
            WBNotice(input.domain.scope)
        }
        }
        if let report = session.active {
            ExpertReportView(report: report, archive: session.archive, open: open)
            let project = projects.first { $0.personalAllowed && ExpertTarget.digest($0.path) == report.target.projectID }
            let validate: @MainActor () async throws -> Void = { try await session.validate(report, library: library) }
            Group {
                if report.target.projectID.isEmpty || project != nil {
                    ExpertExplanation(report: report, library: library, project: project?.path ?? "", validate: validate)
                }
                ExpertWork(report: report, store: store, projects: projects, validate: validate, navigate: navigate)
            }.id(report.id)
        }
    }

    private func prepare(_ input: ExpertInput, _ rules: ExpertRules) {
        do {
            session.reconcileEvidence(library.evidence)
            let items = input.domain.usesEvidence ? library.evidence.filter { session.selectedEvidence.contains(ExpertReference($0)) } : []
            approval = ExpertApproval(input: input, target: try input.target(), items: items, rules: rules)
        } catch { session.message = error.localizedDescription }
    }

    @ViewBuilder private var projectFields: some View {
        Picker("프로젝트", selection: Binding(get: { session.input.path }, set: { path in
            session.input.path = path; session.input.commit = ""
        })) {
            Text(session.input.domain.fieldReview ? "Git 없이 자료·판본 지정" : session.input.domain == .release ? "앱만 선택 · 커밋 직접 입력" : "프로젝트 선택").tag("")
            ForEach(projects) { project in Text(verbatim: project.name).tag(project.path) }
            if !session.input.path.isEmpty && !projects.contains(where: { $0.path == session.input.path }) {
                Text(session.input.project.lastPathComponent).tag(session.input.path)
            }
        }
        if session.input.standalone {
            TextField("자료 식별자", text: $session.input.subject, prompt: Text("파일 경로 대신 비민감 식별자"))
            TextField("판본·기준일", text: $session.input.edition, prompt: Text("개정 번호, 빌드 ID 또는 기준일"))
        } else {
            commitFields
        }
    }

    private var commitFields: some View {
        HStack {
            TextField("대상 커밋", text: $session.input.commit, prompt: Text("전체 Git 커밋 ID"))
                .textFieldStyle(.roundedBorder).font(.body.monospaced())
            if !session.input.path.isEmpty {
                Button("HEAD 읽기") {
                    let project = session.input.project
                    session.perform {
                        let head = try await ExpertProbe.head(project)
                        try Task.checkCancellation()
                        session.input.commit = head
                    }
                }
            }
        }
    }

    @ViewBuilder private var releaseFields: some View {
        HStack {
            Text(verbatim: session.input.app.path).lineLimit(1).truncationMode(.middle).help(session.input.app.path)
            Spacer()
            Button("앱 선택…") {
                let panel = NSOpenPanel()
                panel.allowedContentTypes = [.applicationBundle]
                panel.allowsMultipleSelection = false
                if panel.runModal() == .OK, let app = panel.url {
                    session.input.app = app
                    session.input.build = Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleVersion") as? String ?? ""
                }
            }
        }
        TextField("빌드 번호", text: $session.input.build).textFieldStyle(.roundedBorder)
    }

    @ViewBuilder private var endpointFields: some View {
        Button("등록 서버 불러오기") {
            session.perform {
                let list = try await ExpertProbe.endpoints()
                try Task.checkCancellation()
                session.endpoints = list; session.input.endpoint = ""
                if list.isEmpty { session.message = "등록된 서버가 없습니다. LLM 환경에서 모델을 연결하세요." }
            }
        }
        if session.endpoints.isEmpty {
            Button("LLM 환경 열기") { navigate(WorkPage.macLLM.rawValue) }
        } else {
            Picker("검사할 서버", selection: $session.input.endpoint) {
                Text("선택하세요").tag("")
                ForEach(session.endpoints) { endpoint in Text(endpoint.transport.title + " · " + endpoint.base).tag(endpoint.base) }
            }
        }
    }

    private var receipts: some View {
        Section {
            HStack {
                Text("선택 \(session.selectedEvidence.count)개").foregroundStyle(.secondary)
                Spacer()
                if !session.selectedEvidence.isEmpty || !session.unavailableEvidence.isEmpty {
                    Button("선택 초기화") { session.clearEvidence() }
                }
                Button("지식 검색") { navigate(WorkPage.knowledgeSearch.rawValue) }
                Button(showingReceipt ? "형식 닫기" : "검사 기록 형식") { showingReceipt.toggle() }
            }
            if showingReceipt {
                WBNotice(session.input.domain.trial ? "실제 측정 시각(UTC)과 쉼표로 구분한 값으로 꺾쇠 부분을 교체하세요. 공백 없이 정수·문자·점·밑줄·붙임표만 사용합니다. 기준(basis)과 반례(challenge)는 담당자가 passed 또는 failed로 기록합니다." : "실제 검사 담당자가 확인한 WB1 기록만 선택하세요. 테스트는 passed 또는 failed, 복구 절차 검토와 리허설은 rehearsed 또는 failed입니다. 시각은 실제 검사 시각(UTC)으로 바꾸세요. 문서의 사실 여부를 자동 검증하지 않습니다.")
                if let target = try? session.input.target() {
                    let stamp = Date()
                    let ids = (target.domain.fieldReview ? ["basis", "challenge"] : target.domain == .release ? ["tests", "recovery"] : []) + ExpertMeasurement.catalog(target.domain).map(\.rule.id)
                    let text = ids.map { ExpertReceipt.template(target, rule: $0, at: stamp) }.joined(separator: "\n")
                    Text(verbatim: text).font(.caption.monospaced()).textSelection(.enabled)
                    Button("기록 양식 복사") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string) }
                } else { Text("대상과 판본을 지정하면 기록 양식이 표시됩니다.") }
            }
            if !session.unavailableEvidence.isEmpty {
                WBNotice("바구니에서 빠지거나 판본이 바뀐 근거 \(session.unavailableEvidence.count)개를 검사에서 제외했습니다. 지식 검색에서 새 구절을 담고 다시 선택하세요.", symbol: "exclamationmark.triangle", tint: .orange)
            }
            if library.evidence.isEmpty { WBNotice("근거 바구니가 비었습니다. 검사 기록 없이 진행하면 해당 항목은 미확인입니다.") }
            let fingerprint = session.input.domain.trial ? (try? session.input.target().fingerprint) : nil
            let candidates = library.evidence.filter { item in
                guard let fingerprint, !session.selectedEvidence.contains(ExpertReference(item)) else { return true }
                return item.hit.text.contains(fingerprint)
            }
            if let fingerprint {
                Text("바구니 중 이 분야·대상·판본과 일치하거나 이미 선택한 구절 \(candidates.count)개 · 검색어 WB1 \(fingerprint)").textSelection(.enabled)
            }
            ForEach(candidates) { item in
                let title = "\(item.sourceName) · \(item.hit.relative) · \(item.hit.location) · \(item.hit.revision.prefix(12))"
                if let old = session.replacement(for: item) {
                    VStack(alignment: .leading, spacing: 6) {
                        Text(verbatim: title).font(.headline)
                        Text(verbatim: item.hit.text).textSelection(.enabled)
                        HStack {
                            Text("이전 판본 \(old.revision.prefix(12))").foregroundStyle(.secondary)
                            Spacer()
                            Button("새 판본으로 교체") { session.select(item, enabled: true) }
                        }
                    }
                } else {
                    Toggle(title, isOn: Binding(get: { session.selectedEvidence.contains(ExpertReference(item)) },
                                                set: { session.select(item, enabled: $0) }))
                }
            }
        } header: { WBSectionTitle(session.input.domain.trial ? "측정·검토 근거" : "테스트·복구 근거", symbol: "doc.text.magnifyingglass") }
    }

    private func review(_ plan: ExpertApproval) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("\(plan.target.domain.displayTitle) 검사 승인").font(.title2.bold())
            Text("\(plan.target.project) · \(plan.target.environment) · 규칙 v\(plan.rules.version)")
            ScrollView {
                VStack(alignment: .leading, spacing: 10) {
                    if plan.input.needsProject {
                        Text(verbatim: plan.input.path).textSelection(.enabled)
                        Text(verbatim: plan.target.commit).font(.callout.monospaced())
                    }
                    if plan.target.domain == .release { Text("\(plan.input.app.path) · 빌드 \(plan.target.build)") }
                    if plan.target.domain == .model { Text(verbatim: plan.input.endpoint) }
                    WBNotice(plan.target.domain.scope)
                    ForEach(plan.rules.rules) { rule in Text("\(rule.required ? "필수" : "권고") · \(rule.expected)") }
                    ForEach(plan.items) { item in
                        Divider(); Text(item.hit.relative).bold(); Text(verbatim: item.hit.text).textSelection(.enabled)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
            Text("검사 결과와 근거 참조를 이 Mac에 기록합니다. 모델 설명과 작업 저장은 별도 승인입니다.").foregroundStyle(.secondary)
            HStack { Spacer(); Button("취소") { approval = nil }.keyboardShortcut(.cancelAction)
                Button("승인하고 검사") {
                    approval = nil
                    session.perform {
                        guard try plan.input.target() == plan.target, session.archive.current(plan.target.domain) == plan.rules else {
                            throw KnowledgeIssue("대상 또는 규칙이 변경되었습니다. 다시 검토하세요.")
                        }
                        if plan.input.domain.usesEvidence {
                            guard session.matchesSelection(plan.items, in: library.evidence) else {
                                throw KnowledgeIssue("선택한 근거가 변경되었습니다. 다시 검토하세요.")
                            }
                            try await library.validate(plan.items)
                        }
                        try await session.evaluate(plan.input, items: plan.items, library: library)
                        editingTarget = false
                    }
                }.buttonStyle(.borderedProminent)
            }
        }.padding(20).frame(width: 520, height: 440)
    }
}
