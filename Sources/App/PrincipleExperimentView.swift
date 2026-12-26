import SwiftUI

@MainActor struct PrincipleExperimentView: View {
    let study: PrincipleStudy
    let assessment: PrincipleAssessment
    @ObservedObject var store: SprintStore
    let project: String
    let authorize: () async throws -> Void
    let recorded: (UUID, String, String) -> Void
    var reviewTools = false

    @ViewState private var plan = PrincipleExperiment.Plan()
    @ViewState private var result = PrincipleExperiment.Result()
    @ViewState private var stopReason = ""
    @ViewState private var recovery = ""
    @ViewState private var issue = ""
    @ViewState private var job: Task<Void, Never>?

    private var flow: PrincipleExperimentFlow {
        PrincipleExperimentFlow(study: study, assessment: assessment, store: store, project: project)
    }
    private var eligible: Bool { assessment.decision == .trial && flow.matchesProject }

    private func submit(_ action: PrincipleExperimentFlow.Action) {
        issue = ""
        job = Task { @MainActor in
            defer { job = nil }
            do { try await flow.apply(action, authorize: authorize, recorded: recorded) }
            catch { if !Task.isCancelled { issue = error.localizedDescription } }
        }
    }

    var body: some View {
        let item = flow.current
        VStack(spacing: 6) {
            if !issue.isEmpty { Text(issue).foregroundStyle(.red).textSelection(.enabled) }
            if job != nil { ProgressView("승인 범위와 저장 상태 확인 중") }
            Form {
                Section("실험 · 원리 v\(study.version)") {
                    Text("이 Mac에만 저장합니다. 외부 전송·예약·자동 실행·설정 변경은 없습니다. 작업 완료는 실험 성공이 아닙니다.")
                    if !eligible { Text("실험 승인·시작·판정을 보류합니다. 적용 검토와 접근 권한을 확인하세요.") }
                    if let item {
                        Text("규칙 v\(item.ruleVersion) · 승인 \(item.approved.formatted()) · 기한 \(item.plan.deadline.formatted())")
                        if let started = item.started { Text("시험 시작 \(started.formatted())") }
                        if let end = item.ended { Text("종료 \(end.formatted())") }
                        if let id = item.taskID {
                            if eligible, let task = store.data.tasks.first(where: { $0.id == id && $0.project == project }) {
                                Text("연결 작업 · \(task.title) · \(task.status)")
                            } else { Text("작업 연결 기록 유지 · 현재 작업을 확인할 수 없습니다.") }
                        }
                    }
                }
                if eligible { scope }
                if let item {
                    if eligible { approved(item.plan) }
                    if let outcome = item.outcome {
                        Section("\(outcome.rawValue) · 당시 판정") {
                            Text(item.summary)
                            if eligible, let saved = item.result {
                                Text("관측값 · \(saved.value.isEmpty ? "미측정" : saved.value) · 비교 조건 \(saved.comparable.rawValue) · 필수 검사와 제약 \(saved.safeguards.rawValue)")
                                Text("부작용 · \(saved.sideEffects)\n복구 · \(saved.recovery)\n근거 · \(saved.reason)")
                            }
                            if outcome == .stopped { recoveryForm(item) }
                            Text("이 실험은 재개할 수 없습니다. 재시험은 새 판본에서 검토하세요.")
                        }
                        if reviewTools {
                            PrincipleRetrospectiveView(study: study, experiment: item, store: store, project: project,
                                                       eligible: eligible, authorize: authorize)
                        }
                    } else {
                        TimelineView(.explicit([item.approved, item.plan.deadline])) { tick in
                            if tick.date >= item.plan.deadline { Text("승인 만료 · 실험을 중단하고 복구 내역을 남기세요.") }
                            else if eligible, item.taskID == nil {
                                Button(item.plan.existingID == nil ? "작업 생성 후 수동 시험 시작" : "기존 작업 연결 후 수동 시험 시작") { submit(.start(item)) }
                            } else if eligible { Text("시험 중 · 승인한 범위 안에서 직접 측정하세요.") }
                        }
                        if eligible && item.taskID != nil { measurements(item) }
                        Section("중단 · 기존 작업과 예약은 그대로 유지") {
                            TextField("중단 사유 (선택)", text: $stopReason, axis: .vertical)
                            Button("실험 중단", role: .destructive) { submit(.stop(item, stopReason)) }
                        }
                    }
                } else if eligible { draft }
            }
            .formStyle(.grouped)
            .disabled(job != nil)
        }
        .onDisappear { job?.cancel() }
        .onChange(of: study.key) { _, _ in
            job?.cancel()
            plan = .init(); result = .init(); stopReason = ""; recovery = ""; issue = ""
        }
    }

    private var scope: some View {
        let problem = study.problem
        return Section("변경 대상과 사전 조건") {
            Text("\(problem.target) · \(problem.revision) · \(problem.environment)")
            Text("\(study.hypothesis.condition) → \(study.hypothesis.action)")
            Text("\(problem.goal) · 기준선 \(problem.baseline) → 목표 \(problem.objective) \(problem.unit) · \(problem.period)")
            Text("제약 · \(problem.constraints)\n제외 · \(problem.exclusions)\n반증 · \(study.hypothesis.falsifier)")
        }
    }

    @ViewBuilder private var draft: some View {
        Section("검증 계획 · 승인 후 수정 불가") {
            TextField("허용할 변경과 범위", text: $plan.scope, axis: .vertical)
            TextField("대조군과 고정 조건", text: $plan.control, axis: .vertical)
            TextField("측정법과 반복 횟수", text: $plan.method, axis: .vertical)
            TextField("성공 기준 (숫자) · \(study.problem.unit)", text: $plan.threshold)
            Picker("관측값", selection: $plan.direction) {
                ForEach(PrincipleExperiment.Direction.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            DatePicker("승인·시험 기한", selection: $plan.deadline)
            TextField("중단 조건", text: $plan.stop, axis: .vertical)
            TextField("복구 절차", text: $plan.rollback, axis: .vertical)
            Text("필수 검사·제약 위반 또는 중단 조건 발생 시 기각합니다. 비교 조건이 다르거나 확인이 부족하면 판단을 유보합니다.")
        }
        Section("스프린트 작업 초안") {
            Picker("연결 대상", selection: $plan.existingID) {
                Text("새 작업 · \(flow.title)").tag(UUID?.none)
                ForEach(store.data.tasks.filter { $0.project == project }) { task in
                    Text("\(task.title) · \(task.status)").tag(Optional(task.id))
                }
            }
            if let existing = flow.overlap(in: store.data), plan.existingID == nil {
                Button("중복 방지 · \(existing.title) 연결 선택") { plan.existingID = existing.id }
            }
            Text(plan.existingID == nil ? "스프린트 미지정 · 대기 · 제목만 저장합니다." : "기존 작업의 내용·상태·일정을 변경하지 않습니다.")
            Text("지금은 계획만 승인합니다. 작업 생성 또는 연결은 별도 확인이 필요합니다.")
            Button("검증 계획 승인") { submit(.approve(plan)) }.buttonStyle(.borderedProminent)
        }
    }

    private func approved(_ plan: PrincipleExperiment.Plan) -> some View {
        Section("승인한 계획") {
            Text("범위 · \(plan.scope)\n대조군 · \(plan.control)\n측정법 · \(plan.method)")
            Text("기준 · \(plan.threshold) \(study.problem.unit) \(plan.direction.rawValue)")
            Text("중단 조건 · \(plan.stop)\n복구 절차 · \(plan.rollback)")
            if let id = plan.existingID {
                Text("기존 작업 · \(store.data.tasks.first { $0.id == id && $0.project == project }?.title ?? "확인 불가")")
            } else { Text("새 작업 · \(flow.title) · 스프린트 미지정") }
        }
    }

    private func check(_ label: String, _ value: Binding<PrincipleExperiment.Check>) -> some View {
        Picker(label, selection: value) {
            ForEach(PrincipleExperiment.Check.allCases, id: \.self) { Text($0.rawValue).tag($0) }
        }
    }

    private func measurements(_ item: PrincipleExperiment) -> some View {
        Section("시험 결과 · 사용자 측정") {
            TextField("관측값 · \(study.problem.unit) (미측정 시 빈칸)", text: $result.value)
            check("대상·판본·환경·측정 조건 동일", $result.comparable)
            check("필수 검사 통과·제약 준수·중단 사유 없음", $result.safeguards)
            TextField("부작용 또는 없음", text: $result.sideEffects, axis: .vertical)
            TextField("복구 기록 또는 불필요 사유", text: $result.recovery, axis: .vertical)
            TextField("판정 근거와 관측 내역", text: $result.reason, axis: .vertical)
            if let outcome = try? result.evaluate(item.plan) { Text("예상 판정 · \(outcome.rawValue)") }
            TimelineView(.explicit([item.approved, item.plan.deadline])) { tick in
                Button("사전 기준으로 판정·기록") { submit(.finish(item, result)) }
                    .disabled(tick.date >= item.plan.deadline)
            }
        }
    }

    @ViewBuilder private func recoveryForm(_ item: PrincipleExperiment) -> some View {
        if eligible, let reason = item.stopReason { Text("중단 사유 · \(reason)") }
        if let date = item.recovered {
            Text("복구 기록 · \(date.formatted())")
            if eligible, let text = item.recovery { Text(text) }
        } else {
            TextField("수동 복구 결과 또는 불필요 사유", text: $recovery, axis: .vertical)
            Button("복구 내역 저장") { submit(.recover(item, recovery)) }
        }
    }
}
