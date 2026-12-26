import SwiftUI

// Kept outside SprintTask: an existing task may already have external links and
// several independent findings can refer to it. Never include evidence in sync.
struct ExpertTaskLink: Codable, Equatable, Identifiable {
    let id: UUID
    let reportID: UUID
    let ruleID: String
    let taskID: UUID
}

extension SprintData {
    func expertTaskID(reportID: UUID, ruleID: String) -> UUID? {
        expertLinks?.first { $0.reportID == reportID && $0.ruleID == ruleID }?.taskID
    }
}

@MainActor struct ExpertWorkDraft {
    let reportID: UUID
    let rule: ExpertRule
    let project: String
    let snapshot: SprintData
    let revision: Int64
    var sprintID: UUID?
    var existingID: UUID?

    init(report: ExpertReport, ruleID: String, project: String, store: SprintStore) throws {
        guard let finding = report.findings.first(where: { $0.id == ruleID && $0.state != .pass }),
              (project.isEmpty ? "" : ExpertTarget.digest(project)) == report.target.projectID else {
            throw SprintIssue("진단 대상과 조치를 다시 확인하세요.")
        }
        guard let revision = store.revision else { throw SprintIssue("스프린트 저장소를 다시 여세요.") }
        self.revision = revision
        reportID = report.id
        rule = finding.rule
        self.project = project
        snapshot = store.data
        sprintID = store.selectedSprint
    }

    var existing: SprintTask? { snapshot.tasks.first { $0.id == existingID && $0.project == project } }
    var destination: UUID? { existingID == nil ? sprintID : existing?.sprintID }
    var sprint: Sprint? { snapshot.sprints.first { $0.id == destination } }

    private func checkRevision(_ store: SprintStore) throws {
        guard revision == store.revision else {
            throw SprintIssue("검토 중 스프린트가 변경됐습니다. 변경 내용을 확인하고 다시 승인하세요.")
        }
    }

    func accept(in store: SprintStore, validate: @MainActor () async throws -> Void) async throws {
        try checkRevision(store)
        try await validate()
        try Task.checkCancellation()
        try checkRevision(store)
        // No suspension between this fence and SQLite's cross-window generation check.
        let saved = store.update { data in
            guard data.expertTaskID(reportID: reportID, ruleID: rule.id) == nil else {
                throw SprintIssue("이미 작업에 연결된 조치입니다.")
            }
            let taskID: UUID
            if let existingID {
                guard existing != nil else { throw SprintIssue("연결할 작업과 프로젝트를 다시 확인하세요.") }
                taskID = existingID
            } else {
                let task = SprintTask(sprintID: sprintID, project: project, title: rule.title, next: rule.action)
                try SprintSchedule.saveTask(task, replacing: nil, in: &data)
                taskID = task.id
            }
            if data.expertLinks == nil { data.expertLinks = [] }
            data.expertLinks?.append(ExpertTaskLink(id: UUID(), reportID: reportID, ruleID: rule.id, taskID: taskID))
        }
        if !saved {
            let issue = SprintIssue(store.error)
            store.reload()
            throw issue
        }
    }
}

@MainActor struct ExpertWork: View {
    let report: ExpertReport
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]
    let validate: @MainActor () async throws -> Void
    let navigate: (Int) -> Void

    @ViewState private var draft: ExpertWorkDraft?
    @ViewState private var issue = ""
    @ViewState private var job: Task<Void, Never>?

    private func begin(_ finding: ExpertFinding) {
        do {
            let id = report.target.projectID
            let path = id.isEmpty ? "" : projects.first { $0.personalAllowed && ExpertTarget.digest($0.path) == id }?.path
            guard let path else { throw SprintIssue("대상 프로젝트의 등록 상태와 개인 작업 권한을 확인하세요.") }
            draft = try ExpertWorkDraft(report: report, ruleID: finding.id, project: path, store: store)
            issue = ""
        } catch { issue = error.localizedDescription }
    }

    private func approve(_ preview: ExpertWorkDraft) {
        issue = ""
        job = Task { @MainActor in
            defer { job = nil }
            do {
                try await preview.accept(in: store, validate: validate)
                draft = nil
            } catch {
                if !Task.isCancelled { issue = error.localizedDescription }
            }
        }
    }

    private func schedule(_ sprint: Sprint?) -> String {
        guard let sprint else { return "스프린트 미지정" }
        return sprint.title + " · " + SprintSchedule.interval(sprint.start, sprint.end, in: TimeZone(identifier: sprint.zone) ?? .current)
    }

    @ViewBuilder private func preview(_ plan: ExpertWorkDraft, finding: ExpertFinding) -> some View {
        let target = report.target
        Text("대상 · \(target.project) · \(target.environment) · \(target.commit) · \(target.build)")
        Text("저장 위치 · \(plan.project.isEmpty ? "개인 수신함" : target.project)")
        Picker("작업", selection: Binding(get: { plan.existingID }, set: { draft?.existingID = $0 })) {
            Text("새 작업 만들기").tag(UUID?.none)
            ForEach(plan.snapshot.tasks.filter { $0.project == plan.project }) { task in
                Text("\(task.title) · \(task.status)").tag(Optional(task.id))
            }
        }
        if let task = plan.existing {
            Text("기존 작업 유지 · \(task.title) · \(task.status) · 담당 변경 없음")
            Text("일정 · \(schedule(plan.sprint))")
            ForEach(plan.snapshot.blocks.filter { $0.taskID == task.id && SprintSchedule.editable($0) }) { block in
                Text(SprintSchedule.interval(block.start, block.end, in: TimeZone(identifier: block.zone) ?? .current))
            }
            Text("이 Mac에 판정·조치·작업 ID만 연결합니다. 기존 작업과 예약을 수정하거나 새로 공유하지 않습니다.")
        } else {
            Picker("스프린트", selection: Binding(get: { plan.sprintID }, set: { draft?.sprintID = $0 })) {
                Text("미지정").tag(UUID?.none)
                ForEach(plan.snapshot.sprints) { Text($0.title).tag(Optional($0.id)) }
            }
            Text("일정 · \(schedule(plan.sprint)) · 별도 예약 없음")
            Text("담당 · 나 (별도 배정 없음) · 상태 · 대기")
            Text("제목 · \(plan.rule.title)\n다음 행동 · \(plan.rule.action)").textSelection(.enabled)
            Text(plan.sprint == nil ? "개인 작업으로 저장합니다." : "동기화 설정에 따라 스프린트와 프로젝트 식별자, 작업 제목·다음 행동·상태가 연결된 Mac과 공유될 수 있습니다.")
            Text("판정 연결은 이 Mac에만 저장하며 근거 원문과 검사 결과는 포함하지 않습니다.")
        }
        if plan.revision != store.revision {
            Text("스프린트 수정 버전 변경 · \(plan.revision) → \(store.revision.map { String($0) } ?? "확인 불가")")
            if let id = plan.existingID {
                if let current = store.data.tasks.first(where: { $0.id == id }) {
                    Text("현재 작업 · \(current.title) · \(current.status) · \(current.updated.formatted())")
                    if let old = plan.existing {
                        if old.next != current.next { Text("다음 행동 · \(old.next) → \(current.next)") }
                        if old.criteria != current.criteria { Text("완료 조건 · \(old.criteria) → \(current.criteria)") }
                        if old.project != current.project { Text("작업의 소속 프로젝트가 변경됐습니다.") }
                    }
                    Text("현재 일정 · \(schedule(store.data.sprints.first { $0.id == current.sprintID }))")
                } else { Text("연결하려던 작업이 삭제됐습니다.") }
            } else if let id = plan.sprintID {
                if let current = store.data.sprints.first(where: { $0.id == id }) {
                    Text("현재 일정 · \(schedule(current))")
                } else { Text("선택한 스프린트가 삭제됐습니다.") }
            }
            Button("최신 내용으로 다시 검토") { begin(finding) }
        } else {
            Button(plan.existingID == nil ? "승인하고 작업 생성" : "승인하고 기존 작업 연결") { approve(plan) }
                .buttonStyle(.borderedProminent)
        }
        Button("취소") { draft = nil; issue = "" }
    }

    var body: some View {
        if report.findings.contains(where: { $0.state != .pass }) {
            Section("스프린트 조치 · 한 건씩 검토") {
                ForEach(report.findings.filter { $0.state != .pass }) { finding in
                    Text("\(finding.rule.title) · \(finding.rule.action)")
                    if let id = store.data.expertTaskID(reportID: report.id, ruleID: finding.id) {
                        if let task = store.data.tasks.first(where: { $0.id == id }) {
                            Button("연결 작업 열기 · \(task.title) · \(task.status)") {
                                store.selectedSprint = task.sprintID
                                store.selectedTask = task.id
                                store.section = .schedule
                                navigate(WorkPage.sprint.rawValue)
                            }
                        } else { Text("연결 작업이 삭제됐습니다. 스프린트 휴지통을 확인하세요.") }
                    } else if let draft, draft.reportID == report.id, draft.rule.id == finding.id {
                        preview(draft, finding: finding)
                    } else {
                        Button("조치 검토 · \(finding.rule.title)") { begin(finding) }
                    }
                }
                if job != nil { ProgressView("대상과 근거 재확인 중") }
                if !issue.isEmpty { Text(issue).foregroundStyle(.red).textSelection(.enabled) }
            }
            .disabled(job != nil)
            .onChange(of: report.id) { _, _ in job?.cancel(); draft = nil; issue = "" }
            .onDisappear { job?.cancel() }
        }
    }
}
