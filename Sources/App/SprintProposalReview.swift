import SwiftUI

struct SprintProposalReview: View {
    @ObservedObject var store: SprintStore
    let proposal: SprintProposal
    let projects: [Inventory.Project]
    @ViewState private var selected = Set<Int>()
    @ViewState private var editing: SprintProposal.Change?
    @ViewState private var confirmation: Confirmation?
    @ViewState private var notice = ""

    private struct Confirmation: Identifiable {
        let id = UUID()
        let proposal: SprintProposal
        let ids: Set<Int>
        var undo: UUID?
    }

    private var context: SprintProposalContext { proposal.context }
    private var project: String? {
        context.project.isEmpty ? "개인 수신함" : projects.first(where: { $0.path == context.project })?.name
    }
    private var readable: Bool {
        project != nil && context.excerpts.allSatisfy { $0.canRead(in: store.data, project: context.project) }
    }
    private var stale: String? {
        do { try context.validate(store.data, review: proposal.review); return nil }
        catch { return error.localizedDescription }
    }
    private var selectionError: String? {
        do { _ = try proposal.selected(selected); return nil }
        catch { return error.localizedDescription }
    }

    var body: some View {
        Section {
            Text("\(project ?? "등록 해제됨") · \(context.purpose) · \(context.target.location) · \(context.target.label)")
            if !readable { Text("프로젝트·원문·연결 권한을 확인할 수 없어 파생 내용도 숨겼습니다.") }
            else if let stale, proposal.pending {
                Text("충돌 · " + stale)
                comparison
                Button("현재본 비교 완료 · 기존 인용 유지하고 다시 검토") {
                    if store.update({ data in
                        guard let i = data.proposals.firstIndex(of: proposal) else { throw SprintIssue("다른 창에서 검토 중입니다.") }
                        let reviewed = try proposal.comparingCurrent(data)
                        data.proposals[i].review = reviewed
                    }) { selected.removeAll() }
                }
                Button("원문 다시 선택") { store.evidenceIDs = proposal.noteIDs; store.section = .notes }
            } else if proposal.review != nil {
                Text("현재본과 비교 완료 · 인용은 생성 당시 버전입니다. 변경 전 내용이 다른 수정은 반영할 수 없습니다.")
            }
        }
        if readable {
            ForEach(proposal.changes) { change in
                Section("#\(change.id) · \(change.patch.kind.title) · \(change.status.rawValue)") {
                    changeView(change)
                }
            }
            Section("최종 확인") {
                Text(summary(selected))
                if let selectionError, !selected.isEmpty { Text(selectionError) }
                Button("선택 항목 반영…") { confirmation = Confirmation(proposal: proposal, ids: selected) }
                    .disabled(selectionError != nil || stale != nil)
                if !notice.isEmpty { Text(notice) }
            }
            .sheet(item: $editing) { change in
                ProposalEditor(change: change, proposal: proposal, store: store) { save($0) }
            }
            .alert(confirmation?.undo == nil ? "로컬에 반영할까요?" : "승인을 되돌릴까요?",
                   isPresented: Binding(get: { confirmation != nil }, set: { if !$0 { confirmation = nil } }), presenting: confirmation) { action in
                Button("취소", role: .cancel) {}
                if action.undo != nil {
                    Button("진행 작업 연결 유지") { commit(action, unlink: false) }
                    Button("진행 작업 연결 해제", role: .destructive) { commit(action, unlink: true) }
                } else { Button("승인하고 반영") { commit(action) } }
            } message: { action in
                if action.undo != nil {
                    Text("이전 문서를 새 버전으로 복원합니다. 생성 후 바뀌지 않은 미예약 대기 작업만 삭제합니다. 변경·진행된 작업은 보존합니다. 외부 게시와 일정은 취소하지 않습니다.")
                } else {
                    Text("\(project ?? "")\n\(summary(action.ids))\n이 Mac에만 저장합니다. 예약·실행·외부 쓰기는 별도 승인이 필요합니다.")
                }
            }
            ForEach(proposal.history.reversed()) { decision in history(decision) }
        }
    }

    @ViewBuilder private var comparison: some View {
        ForEach(context.excerpts) { item in
            if let note = store.data.notes.first(where: { $0.id == item.noteID }), note.latest.id != item.revision {
                DisclosureGroup("#\(item.id) · 기준 발췌와 현재본") {
                    Text(verbatim: "기준 · " + item.text).textSelection(.enabled)
                    Text(verbatim: "현재 · " + note.latest.body).textSelection(.enabled)
                }
            }
        }
        if let prior = context.task, let task = store.data.tasks.first(where: { $0.id == prior.id && $0.project == prior.project }), task != prior {
            Text(verbatim: "현재 작업 · \(task.title) · \(task.criteria)")
        }
    }

    @ViewBuilder private func changeView(_ item: SprintProposal.Change) -> some View {
        let p = item.patch
        if item.status.editable {
            HStack {
                Toggle("반영 선택", isOn: Binding(get: { selected.contains(p.id) }, set: { value in
                    if value { selected.insert(p.id) } else { selected.remove(p.id) }
                })).disabled(item.status != .review || stale != nil)
                Spacer()
                Button("수정…") { editing = item }
                ForEach(SprintProposal.Status.allCases.filter { $0.editable && $0 != item.status }, id: \.self) { status in
                    Button(status.rawValue) { var copy = item; copy.status = status; save(copy) }
                }
            }
        }
        if p.kind == .plan, let target = proposal.source(p.target) { citation(target, label: "수정할 계획서") }
        if p.kind == .link || p.kind == .criteria, let task = context.task {
            Button("대상 작업 · \(task.title)") { openTask(task.id) }
        }
        ProposalDiff(change: item, project: context.project, store: store)
        if let reference = item.reference, let note = store.data.notes.first(where: { $0.id == reference }) {
            Text("연결 · \(note.proposalLabel)")
        }
        if !item.schedule.isEmpty { Text("일정 후보 · \(item.schedule) (미예약)") }
        if p.citations.isEmpty { Label("가설 · 인용한 근거 없음", systemImage: "questionmark.circle") }
        ForEach(p.citations, id: \.self) { id in
            if let source = proposal.source(id) { citation(source, label: "근거") }
        }
        if !p.dependencies.isEmpty {
            Text("의존 · " + p.dependencies.map { id in "#\(id) \(proposal.changes.first { $0.id == id }?.status.rawValue ?? "")" }.joined(separator: ", "))
        }
        Text(verbatim: "이유 · \(p.reason)\n기대 효과 · \(p.effect)\n위험 · \(p.risk)\n확인 질문 · \(p.question)").textSelection(.enabled)
    }

    private func citation(_ item: SprintExcerpt, label: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Button("\(label) #\(item.id) · 버전 \(item.revision.uuidString.prefix(8)) · \(item.start)..<\(item.start + item.length) B 열기") {
                store.selectedNote = item.noteID; store.section = .notes
            }
            Text(verbatim: item.text).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    private func history(_ decision: SprintProposal.Approval) -> some View {
        Section("사용자 승인 · \(decision.date.formatted())") {
            Text("적용 ID · \(decision.id.uuidString)\n변경 · \(decision.changes.sorted().map { "#\($0)" }.joined(separator: ", "))").textSelection(.enabled)
            ForEach(decision.revisions, id: \.noteID) { pair in
                Button("계획서 · \(pair.before.uuidString.prefix(8)) → \(pair.after.uuidString.prefix(8))") {
                    store.selectedNote = pair.noteID; store.section = .notes
                }
            }
            ForEach(decision.tasks, id: \.after.id) { pair in
                if store.data.tasks.contains(where: { $0.id == pair.after.id }) {
                    Button("작업 열기 · \(pair.after.title)") { openTask(pair.after.id) }
                }
            }
            if let date = decision.undone { Text("복원 · \(date.formatted())") }
            else { Button("이 승인 되돌리기…") { confirmation = Confirmation(proposal: proposal, ids: decision.changes, undo: decision.id) } }
        }
    }

    private func openTask(_ id: UUID) {
        guard let task = store.data.tasks.first(where: { $0.id == id }) else { return }
        store.selectedSprint = task.sprintID; store.selectedTask = id; store.section = .schedule
    }

    private func summary(_ ids: Set<Int>) -> String {
        let items = proposal.changes.filter { ids.contains($0.id) }
        let notes = Set(items.filter { $0.patch.kind == .plan }.compactMap { proposal.source($0.patch.target)?.noteID })
        let created = items.filter { $0.patch.kind == .create }.count
        let existing = items.contains { $0.patch.kind == .link || $0.patch.kind == .criteria } ? 1 : 0
        var links = Set<UUID>()
        var count = 0
        for item in items where item.patch.kind != .plan {
            var sources = Set(item.patch.citations.compactMap { proposal.source($0)?.noteID })
            if let id = item.reference { sources.insert(id) }
            if item.patch.kind == .create { count += sources.count } else { links.formUnion(sources) }
        }
        count += links.subtracting(proposal.currentTask?.sourceIDs ?? []).count
        let excluded = proposal.changes.filter { !ids.contains($0.id) }.map { "#\($0.id) \($0.status.rawValue)" }
        return "문서 \(notes.count)개 · 작업 생성 \(created)개 · 기존 작업 \(existing)개 · 출처 연결 \(count)개\n제외 · " + (excluded.isEmpty ? "없음" : excluded.joined(separator: ", "))
    }

    @discardableResult private func save(_ change: SprintProposal.Change) -> Bool {
        let ok = store.update { data in
            guard let i = data.proposals.firstIndex(of: proposal), let j = proposal.changes.firstIndex(where: { $0.id == change.id }),
                  proposal.changes[j].status.editable else { throw SprintIssue("검토 내용이 바뀌었습니다.") }
            data.proposals[i].changes[j] = change
        }
        if ok { selected.remove(change.id); notice = "" }
        return ok
    }

    private func commit(_ action: Confirmation, unlink: Bool = false) {
        guard action.proposal == proposal, readable else { notice = "권한·선택이 바뀌어 중단했습니다."; return }
        if store.update({ data in
            if let undo = action.undo { try action.proposal.undo(undo, unlink: unlink, in: &data) }
            else { try action.proposal.apply(action.ids, request: action.id, to: &data) }
        }) {
            selected.removeAll()
            notice = action.undo == nil ? "로컬 반영 완료 · 외부 전송·예약·실행 없음" : "로컬 승인 복원 완료"
        }
    }
}

private struct ProposalDiff: View {
    let change: SprintProposal.Change
    let project: String
    @ObservedObject var store: SprintStore
    var body: some View {
        let p = change.patch
        if p.kind == .create {
            Text(verbatim: "추가 · \(p.after)\n완료 조건 · \(p.criteria)").textSelection(.enabled)
            Text("스프린트 · \(store.data.sprints.first { $0.id == change.sprintID }?.title ?? "미지정")")
            ForEach(store.data.tasks.filter { $0.project == project && !$0.title.isEmpty && !p.after.isEmpty && ($0.title.localizedStandardContains(p.after) || p.after.localizedStandardContains($0.title)) }) { task in
                Text("중복 후보 · \(task.title) · \(task.status)")
            }
        } else if p.kind == .link { Text("추가 · 선택 작업에 근거 연결") }
        else {
            Text(verbatim: "이전 · " + (p.before.isEmpty ? "없음" : p.before)).foregroundStyle(.secondary).textSelection(.enabled)
            Text(verbatim: p.after.isEmpty ? "삭제" : "변경 · " + p.after).textSelection(.enabled)
        }
    }
}

private struct ProposalEditor: View {
    @ViewState var change: SprintProposal.Change
    let proposal: SprintProposal
    @ObservedObject var store: SprintStore
    let save: (SprintProposal.Change) -> Bool
    @Environment(\.dismiss) private var dismiss

    var body: some View {
        VStack {
            Form {
                Section(change.patch.kind.title) {
                    if change.patch.kind != .link {
                        TextField(change.patch.kind == .create ? "제목" : "변경 내용", text: $change.patch.after, axis: .vertical)
                    }
                    if change.patch.kind == .create {
                        TextField("완료 조건", text: $change.patch.criteria, axis: .vertical)
                        Picker("스프린트", selection: $change.sprintID) {
                            Text("미지정").tag(UUID?.none)
                            ForEach(store.data.sprints) { Text($0.title).tag(Optional($0.id)) }
                        }
                    }
                    if change.patch.kind != .plan {
                        Picker("기존 자료·이슈 연결", selection: $change.reference) {
                            Text("추가 연결 없음").tag(UUID?.none)
                            ForEach(proposal.references()) { item in
                                Text(verbatim: store.data.notes.first { $0.id == item.noteID }?.proposalLabel ?? "원본 확인 불가").tag(Optional(item.noteID))
                            }
                        }
                        TextField("일정 후보 (자동 예약 안 함)", text: $change.schedule)
                    }
                }
                Section("변경 비교") { ProposalDiff(change: change, project: proposal.context.project, store: store) }
                if !store.error.isEmpty { Text(store.error) }
            }.formStyle(.grouped)
            HStack {
                Button("취소") { dismiss() }.keyboardShortcut(.cancelAction)
                Spacer()
                Button("초안 저장") { if save(change) { dismiss() } }.keyboardShortcut(.defaultAction)
                    .disabled((try? change.validateEdit()) == nil)
            }.padding()
        }.frame(width: 540, height: 510)
    }
}
