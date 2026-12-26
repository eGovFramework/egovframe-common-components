import SwiftUI

struct ProposalRequest: Encodable {
    let knowledge: Bool?
    private(set) var expert: Bool?
    let catalog: Bool?
    let target: SprintModelTarget?
    let project, prompt: String?
    let confirmed, localOnly: Bool?
    let hasPlan, hasTask: Bool?

    init(_ context: SprintProposalContext?) throws {
        knowledge = nil
        catalog = context == nil ? true : nil
        target = context?.target
        project = context?.project
        prompt = try context?.prompt
        confirmed = context == nil ? nil : true
        localOnly = context?.localOnly
        hasPlan = context?.excerpts.contains(where: \.plan)
        hasTask = context.map { $0.task != nil }
    }

    init(knowledgeProject: String, expert: Bool = false) {
        self.init(knowledgeProject: knowledgeProject, approved: nil)
        if expert { self.expert = true }
    }

    init(approved: KnowledgeEvidenceQuestion, validate: ([KnowledgeEvidence]) async throws -> Void) async throws {
        try await validate(approved.evidence)
        try Task.checkCancellation()
        self.init(knowledgeProject: approved.project, approved: approved)
    }

    private init(knowledgeProject: String, approved: KnowledgeEvidenceQuestion?) {
        knowledge = true
        catalog = approved == nil ? true : nil
        target = approved?.target
        project = knowledgeProject
        prompt = approved?.prompt
        confirmed = approved == nil ? nil : true
        localOnly = approved?.localOnly
        hasPlan = nil
        hasTask = nil
    }

    struct Reply: Decodable {
        let models: [SprintModelTarget]?
        let answer, message: String?
    }

    func send() async throws -> Reply {
        guard target?.local == true else { return try await request() }
        return try await EnergyBudget.shared.withInteraction { try await request() }
    }

    private func request() async throws -> Reply {
        let process = Process()
        return try await withTaskCancellationHandler {
            try Task.checkCancellation()
            let input = String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
            let result = try runCommand(process, "sprint-proposal", [], input: input, progress: nil)
            try Task.checkCancellation()
            return try JSONDecoder().decode(Reply.self, from: result)
        } onCancel: {
            if process.isRunning { process.terminate() }
        }
    }
}

struct SprintReviewPanel: View {
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]
    private let purposes = ["핵심 결정 정리", "누락·모순 찾기", "대안 비교", "작업으로 분해", "진행 중인 계획 갱신"]
    @ViewState private var purpose = "핵심 결정 정리"
    @ViewState private var models: [SprintModelTarget] = []
    @ViewState private var modelID = ""
    @ViewState private var search = ""
    @ViewState private var omitted = Set<Int>()
    @ViewState private var includeTask = false
    @ViewState private var job: Task<Void, Never>?
    @ViewState private var message = ""
    @ViewState private var proposalID: UUID?
    @ViewState private var sending: SprintProposalContext?

    private var target: SprintModelTarget? { models.first { $0.id == modelID } }
    private var preview: SprintProposalPreview {
        SprintProposalPreview(data: store.data, ids: store.evidenceIDs, search: search, target: target, omitted: omitted)
    }

    var body: some View {
        let snapshot = preview
        Section("개선안 만들기") {
            HStack {
                Button("자료함에서 선택 · \(store.evidenceIDs.count)개") { store.section = .notes }
                if !store.evidenceIDs.isEmpty { Button("선택 해제") { store.evidenceIDs.removeAll() } }
            }
            Picker("목적", selection: $purpose) { ForEach(purposes, id: \.self) { Text($0) } }
            HStack {
                Picker("처리 위치와 모델", selection: $modelID) {
                    Text("선택하세요").tag("")
                    ForEach(models) { item in Text("\(item.location) · \(item.label)").tag(item.id) }
                }
                Button("목록 조회") { run(nil) }
            }
            if let issue = snapshot.issue { Text(issue).foregroundStyle(.secondary) }
            else { evidence(snapshot) }
        }
        .disabled(job != nil)
        .onChange(of: store.evidenceIDs) { omitted.removeAll() }
        .onChange(of: search) { omitted.removeAll() }
        .onChange(of: modelID) { omitted.removeAll(); includeTask = false }
        .onDisappear { job?.cancel() }
        .alert("선택한 발췌로 개선안을 만들까요?", isPresented: Binding(get: { sending != nil }, set: { if !$0 { sending = nil } }), presenting: sending) { context in
            Button("취소", role: .cancel) {}
            Button(context.target.local ? "이 Mac에서 생성" : "전송하고 생성") { run(context) }
        } message: { context in
            Text("\(context.target.location) · \(context.target.label)\n발췌 \(context.excerpts.count)개\(context.task == nil ? "" : " · 작업 1개") · \(context.purpose)\n다른 모델로 넘기지 않습니다. 외부 처리 시 제공자 보관 정책과 요금을 확인하세요.")
        }
        if let job {
            Section { HStack { ProgressView().controlSize(.small); Text("요청 처리 중"); Spacer(); Button("중단") { job.cancel() } } }
        }
        if !message.isEmpty { Section { Text(message) } }
        if let current = store.data.proposals.first(where: { $0.id == proposalID }) ?? store.data.proposals.last {
            Section("제안 검토 · 미선택으로 시작") {
                Picker("기록", selection: Binding(get: { current.id }, set: { proposalID = $0 })) {
                    ForEach(store.data.proposals.reversed()) { p in
                        Text("\(p.pending ? "대기" : "종료") · \(p.context.purpose) · \(p.id.uuidString.prefix(6))").tag(p.id)
                    }
                }
            }
            SprintProposalReview(store: store, proposal: current, projects: projects).id(current.id)
        }
    }

    @ViewBuilder private func evidence(_ snapshot: SprintProposalPreview) -> some View {
        let project = projects.first { $0.path == snapshot.project }
        let task = store.data.tasks.first { $0.id == store.selectedTask && $0.project == snapshot.project }
        TextField("발췌 검색", text: $search, prompt: Text("선택한 자료 안에서 검색"))
        HStack {
            Text("\(project?.name ?? (snapshot.project == "" ? "개인 수신함" : "등록 해제됨")) · 자료 \(Set(snapshot.items.map(\.noteID)).count)개 · 발췌 \(snapshot.items.count)개")
            Spacer()
            if !omitted.isEmpty { Button("제외 취소") { omitted.removeAll() } }
        }
        Text("검색과 민감정보 검사는 이 Mac에서 수행합니다. 문서당 최대 6개, 총 16개 구간만 포함합니다. 비밀·개인정보가 남지 않았는지 확인하세요.").font(.callout).foregroundStyle(.secondary)
        ForEach(snapshot.items) { item in
            HStack(alignment: .top) {
                VStack(alignment: .leading) {
                    let name = snapshot.labels[item.noteID] ?? "원본 확인 불가"
                    Text("#\(item.id) · \(name) · \(item.plan ? "수정 가능" : "근거") · \(item.localOnly ? "이 Mac 전용" : "외부 허용")").font(.caption)
                    Text(verbatim: item.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                Spacer()
                Button("제외") { omitted.insert(item.id) }
            }
        }
        if !snapshot.exclusions.isEmpty { Text("제외 · " + snapshot.exclusions.joined(separator: "\n")).foregroundStyle(.secondary) }
        if let target, let path = snapshot.project {
            if target.local, let task {
                Toggle("선택한 작업의 제목·완료 조건 포함 (이 Mac 전용)", isOn: $includeTask)
                if includeTask { Text(verbatim: task.title + "\n" + task.criteria).textSelection(.enabled) }
            }
            let context = SprintProposalContext(project: path, purpose: purpose, target: target, excerpts: snapshot.items,
                                                task: includeTask && target.local ? task : nil, sprintID: store.selectedSprint)
            let size = (try? context.prompt.utf8.count) ?? 0
            Text("\(target.location) · \(target.id) · 약 \((size + 2) / 3)토큰 · \(size) / 32,768 B")
            if let issue = problem(context) { Text(issue).foregroundStyle(.secondary) }
            else { Button("개선안 만들기…") { sending = context }.buttonStyle(.borderedProminent) }
        }
    }

    private func problem(_ context: SprintProposalContext) -> String? {
        if context.excerpts.isEmpty { return "포함할 자료가 없습니다. 검색어·권한·처리 위치를 확인하세요." }
        if !context.project.isEmpty {
            guard let p = projects.first(where: { $0.path == context.project }) else { return "등록된 프로젝트가 아닙니다." }
            if context.target.id.hasPrefix("maru-") && !p.personalAllowed { return "등록 서버에는 개인 프로젝트만 허용됩니다." }
        }
        if let task = context.task, SprintProposalPreview.restricted(task.title + "\n" + task.criteria) { return "작업에 민감정보가 의심됩니다. 작업을 제외하세요." }
        do {
            try context.validate(store.data)
            if try context.prompt.utf8.count > 32768 { return "발췌 범위를 줄이세요." }
        } catch { return error.localizedDescription }
        return nil
    }

    private func run(_ context: SprintProposalContext?) {
        guard job == nil else { return }
        if let context {
            store.reload()
            guard store.error.isEmpty else { return }
            if let issue = problem(context) { message = issue; return }
        }
        message = ""
        job = Task { @MainActor in
            defer { job = nil }
            do {
                let reply = try await ProposalRequest(context).send()
                try Task.checkCancellation()
                if let context, let answer = reply.answer {
                    let draft = try SprintProposal.decode(answer, context: context)
                    if store.update({ data in try context.validate(data); data.proposals.append(draft) }) {
                        proposalID = draft.id
                        message = "초안 저장 완료 · 승인 전에는 계획서와 작업이 바뀌지 않습니다."
                    }
                } else {
                    if context == nil { models = reply.models ?? []; modelID = "" }
                    message = reply.message ?? ""
                }
            } catch {
                message = Task.isCancelled ? "요청을 중단했습니다. 이미 전송한 자료는 회수할 수 없습니다." : error.localizedDescription
            }
        }
    }
}
