import SwiftUI

/// 끝난 실험의 회고. 예측과 결과를 나란히 보고 다음 시험을 하나만 고른다.
/// 스프린트 작업에는 아무것도 쓰지 않으며, 작업 완료를 실험 성공으로 바꾸지 않는다.
@MainActor struct PrincipleRetrospectiveView: View {
    typealias Record = PrincipleRetrospectiveRecord
    let study: PrincipleStudy
    let experiment: PrincipleExperiment
    @ObservedObject var store: SprintStore
    let project: String
    /// 실험 화면이 이미 계산한 열람 자격(적용 검토 통과·프로젝트 일치). false이면 파생 내용을 숨긴다.
    let eligible: Bool
    /// 실험 승인과 같은 기존 재확인(저장된 판본·권한·판정). 회고 쓰기 직전에 다시 부른다.
    let authorize: () async throws -> Void
    var library: KnowledgeStore = .shared
    var file = PrincipleAdjustmentFile()

    private struct Review: Equatable {
        let action: PrincipleRetrospective.Action
        let summary, note: String
        let contract: PrincipleContract
    }

    @ViewState private var log = PrincipleAdjustmentLog()
    @ViewState private var loadError = ""
    @ViewState private var next: Record.Next?
    @ViewState private var note = ""
    @ViewState private var review: Review?
    @ViewState private var job: Task<Void, Never>?
    @ViewState private var notice = ""

    private var task: SprintTask? {
        experiment.taskID.flatMap { id in store.data.tasks.first { $0.id == id && $0.project == project } }
    }
    private var history: [Record] {
        log.retrospectives.filter { $0.projectID == study.projectID && $0.studyID == study.id && $0.experiment == experiment.id }
    }
    private var current: Record? { PrincipleRetrospective.effective(history) }

    var body: some View {
        Section("회고 · 예측과 결과 · 다음 시험 하나") {
            Text("회고는 별도 이력으로만 추가되며 스프린트 작업·일정·규칙을 바꾸지 않습니다. 작업 완료는 실험 성공이 아닙니다. 기존 반례와 실패는 그대로 보존됩니다.")
                .font(.callout).foregroundStyle(.secondary)
            if !loadError.isEmpty {
                Label(loadError, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Button("회고 기록 다시 읽기") { load() }
            } else if !eligible {
                Label("적용 검토·접근 권한을 확인하는 동안 예측·결과 비교를 숨깁니다. 직접 남긴 회고 메모만 표시합니다.",
                      systemImage: "lock.slash").foregroundStyle(.secondary)
                if let current { Text(verbatim: "메모 · \(current.note)").textSelection(.enabled) }
                if current != nil { withdrawControls }
            } else {
                comparisonView
                if let current { saved(current) }
                form
            }
            if !notice.isEmpty { Text(notice).textSelection(.enabled) }
        }
        .onAppear { load() }
        .onChange(of: experiment.id) { review = nil; notice = ""; next = nil; note = ""; load() }
        .onDisappear { job?.cancel() }
    }

    @ViewBuilder private var comparisonView: some View {
        switch Result(catching: { try PrincipleRetrospective.comparison(experiment, study: study, task: task) }) {
        case .failure(let error):
            Label(error.localizedDescription, systemImage: "info.circle")
        case .success(let value):
            Text(verbatim: value.headline).fixedSize(horizontal: false, vertical: true)
            LabeledContent("예측") { Text(verbatim: value.predicted).multilineTextAlignment(.trailing) }
            LabeledContent("결과") { Text(verbatim: value.observed + (value.difference.map { " · " + $0 } ?? "")) }
            LabeledContent("기존 반례·실패") { Text("\(value.counterexamples)건 보존") }
        }
    }

    private func saved(_ record: Record) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("기록된 회고 · \(record.at.formatted())").font(.headline)
            Text(verbatim: "다음 시험 · \(record.next?.rawValue ?? "-")")
            if !record.note.isEmpty { Text(verbatim: "메모 · \(record.note)") }
            Text(verbatim: "당시 판정 ‘\(record.outcome ?? "-")’ · 작업 상태 ‘\(record.taskStatus ?? "확인 불가")’").font(.caption)
            if history.count > 1 { Text("이전 회고 \(history.count - 1)건은 이력에 보존됩니다.").font(.caption).foregroundStyle(.secondary) }
        }
    }

    @ViewBuilder private var form: some View {
        if let review {
            VStack(alignment: .leading, spacing: 6) {
                Text("검토한 차이 · " + review.summary).font(.callout.weight(.medium))
                if !review.note.isEmpty { Text(verbatim: review.note).textSelection(.enabled) }
                Text("승인 만료 \(review.contract.expires.formatted(date: .omitted, time: .shortened)) · 쓰기 직전에 실험·작업·권한을 다시 확인하며 달라졌으면 기록하지 않습니다.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("승인하고 기록") { commit(review) }
                        .keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent).disabled(job != nil)
                    Button("검토 취소") { self.review = nil }.keyboardShortcut(.cancelAction)
                    if job != nil { ProgressView().controlSize(.small) }
                }
            }
        } else {
            Picker("다음 시험 (하나만)", selection: $next) {
                Text("선택하세요").tag(Record.Next?.none)
                ForEach(Record.Next.allCases, id: \.self) { Text($0.rawValue).tag(Optional($0)) }
            }
            TextField("회고 메모 · 예측과 달랐던 점", text: $note, axis: .vertical).lineLimit(1...5)
            if let next {
                Button(current == nil ? "차이 검토" : "조정 추가 검토") {
                    prepare(current == nil ? .record(next) : .amend(next), summary: "다음 시험 → ‘\(next.rawValue)’")
                }.disabled(job != nil)
            }
            if current != nil { withdrawControls }
        }
    }

    @ViewBuilder private var withdrawControls: some View {
        if review == nil {
            Button("마지막 회고 취소 검토", role: .destructive) { prepare(.withdraw, summary: "마지막 회고를 취소하고 이전 회고 복원") }
                .disabled(job != nil)
        } else if !eligible, let review {
            Button("승인하고 취소", role: .destructive) { commit(review) }.disabled(job != nil)
            Button("검토 취소") { self.review = nil }
        }
    }

    private func prepare(_ action: PrincipleRetrospective.Action, summary: String) {
        notice = ""
        review = Review(action: action, summary: summary, note: action == .withdraw ? "" : note,
                        contract: PrincipleRetrospective.contract(experiment: experiment, study: study, taskStatus: task?.status,
                                                                  effective: current, action: action, now: Date()))
    }

    private func load() {
        do { log = try file.read(); loadError = "" }
        catch { loadError = "회고 기록을 읽을 수 없어 표시하지 않습니다. " + error.localizedDescription }
    }

    private func recheck() async throws -> Set<UUID> {
        try await authorize()
        var blocked = Set<UUID>()
        for item in study.selected {
            try Task.checkCancellation()
            do { _ = try await PrincipleCases.resolve(item.reference, policy: item.policy, in: library) }
            catch {
                try Task.checkCancellation()
                blocked.insert(item.id)
            }
        }
        return blocked
    }

    private func commit(_ review: Review) {
        guard job == nil else { return }
        notice = ""
        let text = review.note, snapshot = study, id = experiment.id
        job = Task { @MainActor in
            defer { job = nil }
            do {
                try await PrincipleRetrospective.apply(review.contract, action: review.action, note: text, experiment: id,
                                                       current: { snapshot },
                                                       lookup: {
                    (store.data.principleExperiments?.first { $0.id == id }, task)
                }, file: file, recheck: { try await recheck() })
                self.review = nil
                note = ""
                next = nil
                notice = "회고를 기록했습니다. 스프린트 작업은 바꾸지 않았습니다."
            } catch {
                if Task.isCancelled { return }
                if let failure = error as? PrincipleApplyError, failure == .unknown { self.review = nil }
                notice = error.localizedDescription
            }
            load()
        }
    }
}
