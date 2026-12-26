import SwiftUI

struct KnowledgeEvidencePanel: View {
    let evidence: [KnowledgeEvidence]
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]
    let validate: ([KnowledgeEvidence]) async throws -> Void
    let remove: (String) -> Void
    let navigate: (Int) -> Void
    let linked: ([KnowledgeEvidence], UUID) -> Void

    @Environment(\.dismiss) private var dismiss
    @ViewState private var checked: [KnowledgeEvidence] = []
    @ViewState private var project = ""
    @ViewState private var question = ""
    @ViewState private var models: [SprintModelTarget] = []
    @ViewState private var modelID = ""
    @ViewState private var approval: KnowledgeEvidenceQuestion?
    @ViewState private var answered: KnowledgeEvidenceQuestion?
    @ViewState private var answer: [SprintProposal.Change] = []
    @ViewState private var sprintID: UUID?
    @ViewState private var title = ""
    @ViewState private var criteria = ""
    @ViewState private var share = false
    @ViewState private var review: KnowledgeEvidenceLink?
    @ViewState private var selected = false
    @ViewState private var taskID: UUID?
    @ViewState private var job: Task<Void, Never>?
    @ViewState private var message = ""

    private var target: SprintModelTarget? { models.first { $0.id == modelID } }
    private var projectAllowed: Bool { project.isEmpty || projects.contains { $0.path == project && $0.personalAllowed } }

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Text("근거 바구니 · \(evidence.count)개").font(.title2.bold())
                Spacer()
                Button("닫기") { job?.cancel(); dismiss() }.keyboardShortcut(.cancelAction)
            }.padding()
            Divider()
            Form {
                if evidence.isEmpty { Text("검색 결과에서 구절을 선택해 담으세요.") }
                else if checked == evidence {
                    if let review { linkReview(review) }
                    else {
                        sources
                        Section("프로젝트") {
                            Picker("대상", selection: $project) {
                                Text("개인 수신함 · 이 Mac 전용").tag("")
                                ForEach(projects.filter(\.personalAllowed), id: \.path) { Text($0.name).tag($0.path) }
                            }
                        }
                        if projectAllowed {
                            ask
                            link
                        } else { Text("개인 프로젝트 등록 상태를 확인하세요.") }
                    }
                } else if message.isEmpty { ProgressView("원문 접근 권한과 판본 확인 중") }
            }.formStyle(.grouped).disabled(job != nil)
            if !message.isEmpty || job != nil || taskID != nil {
                Divider()
                HStack {
                    if let job {
                        ProgressView().controlSize(.small)
                        Button("중단") { job.cancel() }
                    }
                    Text(verbatim: message).fixedSize(horizontal: false, vertical: true)
                    Spacer()
                    if let taskID, let task = store.data.tasks.first(where: { $0.id == taskID }) {
                        Button("연결한 작업 열기") {
                            store.selectedSprint = task.sprintID
                            store.selectedTask = task.id
                            store.section = .schedule
                            dismiss()
                            navigate(WorkPage.sprint.rawValue)
                        }
                    }
                }.padding()
            }
        }
        .frame(minWidth: 580, idealWidth: 700, minHeight: 470, idealHeight: 680)
        .task(id: evidence) {
            job?.cancel()
            checked = []; review = nil; share = false; resetQuestion(); message = ""
            guard !evidence.isEmpty else { return }
            do {
                try await validate(evidence)
                try Task.checkCancellation()
                checked = evidence
            } catch {
                if !Task.isCancelled { message = "원문을 확인할 수 없습니다. 저장소와 판본을 확인한 뒤 다시 담으세요." }
            }
        }
        .onChange(of: project) { models = []; modelID = ""; share = false; resetQuestion() }
        .onChange(of: projectAllowed) { job?.cancel(); review = nil; resetQuestion() }
        .onChange(of: modelID) { resetQuestion() }
        .onChange(of: question) { resetQuestion() }
        .onChange(of: sprintID) { share = false }
        .onDisappear { job?.cancel() }
        .alert("선택 근거로 질문할까요?", isPresented: Binding(get: { approval != nil }, set: { if !$0 { approval = nil } }), presenting: approval) { request in
            Button("취소", role: .cancel) {}
            Button(request.target.local ? "이 Mac에서 처리" : "이번 한 번 전송") { send(request) }
        } message: { request in
            Text("\(request.target.location) · \(request.target.label)\n\(request.target.id)\n질문과 표시한 구절 \(request.evidence.count)개 · 약 \((request.prompt.utf8.count + 2) / 3)토큰\n다른 모델로 전환하지 않습니다. 외부 처리 시 제공자의 보관 정책과 요금을 확인하세요.")
        }
    }

    private var sources: some View {
        Section("선택한 구절 · 아래 내용만 근거로 사용합니다") {
            ForEach(evidence) { item in
                VStack(alignment: .leading, spacing: 5) {
                    HStack {
                        Text(verbatim: item.citation).font(.headline)
                        Spacer()
                        Button("빼기") { remove(item.id) }.accessibilityLabel("\(item.citation) 빼기")
                    }
                    Text(item.policy.rawValue).font(.caption)
                    Text(verbatim: item.hit.text).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                    if let target, let reason = item.exclusion(for: target) {
                        Text("질문에서 제외 · \(reason)").foregroundStyle(.orange)
                    }
                }
            }
        }
    }

    @ViewBuilder private var ask: some View {
        Section("선택 근거로 질문") {
            HStack {
                Picker("처리 위치와 모델", selection: $modelID) {
                    Text("선택하세요").tag("")
                    ForEach(models) { Text("\($0.location) · \($0.label)").tag($0.id) }
                }
                Button("목록 조회") {
                    resetQuestion(); models = []; modelID = ""
                    run {
                        let reply = try await ProposalRequest(knowledgeProject: project).send()
                        try Task.checkCancellation()
                        models = reply.models ?? []
                        message = reply.message ?? ""
                        if models.isEmpty { message += " 사용 가능한 모델이 없습니다. LLM 환경에서 모델을 등록하세요." }
                    }
                }
            }
            TextField("질문", text: $question, axis: .vertical).lineLimit(2...5)
            if let target {
                Text(verbatim: "\(target.location) · \(target.label) · \(target.id)").textSelection(.enabled)
                promptPreview(target)
            }
        }
    }

    @ViewBuilder private func promptPreview(_ target: SprintModelTarget) -> some View {
        let result = Result { try KnowledgeEvidenceQuestion(evidence, question: question, target: target, project: project) }
        switch result {
        case .failure(let error): Text(error.localizedDescription).foregroundStyle(.secondary)
        case .success(let request):
            Text("전송 \(request.evidence.count)개 · 제외 \(evidence.count - request.evidence.count)개 · 약 \((request.prompt.utf8.count + 2) / 3)토큰")
            ForEach(Array(request.evidence.enumerated()), id: \.element.id) { i, item in
                Text(verbatim: "#\(i + 1) · \(item.citation) · \(item.hit.text)").fixedSize(horizontal: false, vertical: true)
            }
            DisclosureGroup("실제 요청 전문 · 출처 이름과 경로는 제외") { Text(verbatim: request.prompt).textSelection(.enabled) }
            Button("질문 전송 확인…") { approval = request }.buttonStyle(.borderedProminent)
            ForEach(answered == request ? answer : []) { change in
                let patch = change.patch
                VStack(alignment: .leading, spacing: 5) {
                    Text(patch.citations.isEmpty ? "제안 · 직접 인용 없음" : "답변 · 인용 확인 필요").font(.headline)
                    Text(verbatim: patch.after).textSelection(.enabled)
                    ForEach(patch.citations, id: \.self) { number in
                        Text(verbatim: "#\(number) · \(request.evidence[number - 1].citation)").foregroundStyle(.secondary)
                    }
                    DisclosureGroup("모델 제안 · 검증과 한계") {
                        Text(verbatim: [patch.reason, patch.criteria, patch.effect, patch.risk, patch.question].joined(separator: "\n")).textSelection(.enabled)
                    }
                }
            }
        }
    }

    private var link: some View {
        Section("스프린트에 연결 · 모델 없이도 가능") {
            Picker("스프린트", selection: $sprintID) {
                Text("미지정").tag(UUID?.none)
                ForEach(store.data.sprints) { Text($0.title).tag(Optional($0.id)) }
            }
            TextField("새 작업 제목", text: $title)
            TextField("완료 조건", text: $criteria, axis: .vertical).lineLimit(2...5)
            Text("기본은 이 Mac에 출처·문서 ID·판본·위치만 저장합니다. 공유 스프린트에서는 작업 제목과 완료 조건이 동기화되므로 원문을 입력하지 마세요.").foregroundStyle(.secondary)
            if sprintID != nil && evidence.allSatisfy({ $0.policy == .any }) {
                Toggle("별도 노트에 선택 구절을 복사하고 기기 공유 허용", isOn: $share)
                if share { Text("기기별로 이 노트와 스프린트를 공유하도록 선택하면 해당 Mac에 발췌문 전체가 전송됩니다. 원본과 색인은 보내지 않습니다.").foregroundStyle(.orange) }
            }
            Button("자료함 제안 검토…") {
                do {
                    review = try KnowledgeEvidenceLink(evidence, project: project, sprintID: sprintID, title: title, criteria: criteria, share: share)
                    selected = false; message = ""
                } catch { message = error.localizedDescription }
            }
        }
    }

    @ViewBuilder private func linkReview(_ draft: KnowledgeEvidenceLink) -> some View {
        Section("제안 검토 · \(projects.first { $0.path == project }?.name ?? "개인 수신함")") {
            Text("이전 · 새 작업 및 근거 연결 없음")
            ProposalDiff(change: draft.proposal.changes[0], project: project, store: store)
            Text("공유 스프린트의 작업 제목과 완료 조건은 해당 기기로 동기화됩니다. 예약·실행은 하지 않습니다.")
            ForEach(draft.notes) { note in
                Text(verbatim: note.latest.author == KnowledgeEvidenceLink.author ? "이 Mac에 인용 추가" : "선택한 공유 기기로 보낼 수 있는 사본 추가").font(.headline)
                Text(verbatim: note.latest.body).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
            }
            Toggle("작업 생성과 출처 연결 선택", isOn: $selected)
            HStack {
                Button("수정") { review = nil }
                Spacer()
                Button(draft.share ? "사본 공유 허용 및 반영 승인" : "선택 항목 반영 승인") { commit(draft) }
                    .disabled(!selected || !projectAllowed).buttonStyle(.borderedProminent)
            }
        }
    }

    private func resetQuestion() { approval = nil; answered = nil; answer = [] }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard job == nil else { return }
        message = ""
        job = Task { @MainActor in
            defer { job = nil }
            do { try await action() }
            catch { message = Task.isCancelled ? "요청 중단 · 이미 전송한 내용은 회수할 수 없습니다." : "권한·판본·모델 또는 응답을 확인하세요. 자동으로 다시 시도하지 않았습니다." }
        }
    }

    private func send(_ request: KnowledgeEvidenceQuestion) {
        guard projectAllowed, let target,
              (try? KnowledgeEvidenceQuestion(evidence, question: question, target: target, project: project)) == request else { return }
        answer = []
        run {
            let reply = try await ProposalRequest(approved: request, validate: validate).send()
            try Task.checkCancellation()
            guard let text = reply.answer else { message = reply.message ?? "응답이 없습니다."; return }
            try await validate(request.evidence)
            try Task.checkCancellation()
            answer = try request.answer(text)
            answered = request
        }
    }

    private func commit(_ draft: KnowledgeEvidenceLink) {
        guard selected, projectAllowed, draft.evidence == evidence else { return }
        run {
            try await validate(draft.evidence)
            try Task.checkCancellation()
            guard store.update({ try draft.apply(to: &$0) }) else { message = store.error; return }
            taskID = draft.taskID
            linked(draft.evidence, draft.taskID)
            review = nil; selected = false; share = false
            message = "작업 연결 완료 · 자료함의 개선안 검토에서 승인 내역을 확인할 수 있습니다."
        }
    }
}
