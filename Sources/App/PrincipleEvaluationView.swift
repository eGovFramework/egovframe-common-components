import SwiftUI

@MainActor
final class PrincipleEvaluationGate: ObservableObject {
    static let shared = PrincipleEvaluationGate()
    struct Review {
        let reviewer, reason: String
        let accepted: Bool
        let seconds: Double
    }
    @Published private(set) var results: [PrincipleEvaluationFixture.Split: [ExpertDomain: PrincipleEvaluation]] = [:]
    @Published private(set) var reviews: [ExpertDomain: [Review]] = [:]
    @Published private(set) var previous: [ExpertDomain: [Review]] = [:]
    @Published private(set) var active: ExpertDomain?
    @Published private(set) var error = ""
    private var task: Task<Void, Never>?

    func allows(_ domain: ExpertDomain, excluding author: String = "") -> Bool {
        guard let review = reviews[domain]?.last, review.accepted,
              results[.evaluation]?[domain]?.eligible == true else { return false }
        return PrincipleHypothesis.independent(reviewer: review.reviewer, author: author)
    }

    func run(_ domain: ExpertDomain, _ split: PrincipleEvaluationFixture.Split) {
        guard active == nil else { return }
        active = domain
        error = ""
        results[split]?[domain] = nil
        if split == .evaluation, let old = reviews.removeValue(forKey: domain) {
            previous[domain, default: []].append(contentsOf: old)
        }
        task = Task {
            defer { active = nil; task = nil }
            do {
                let result = try await PrincipleEvaluation.run(domain, split: split)
                try Task.checkCancellation()
                results[split, default: [:]][domain] = result
            } catch is CancellationError { self.error = "평가를 중단했습니다." }
            catch { self.error = error.localizedDescription }
        }
    }
    func cancel() { task?.cancel() }

    func record(_ review: Review, for domain: ExpertDomain) {
        guard let result = results[.evaluation]?[domain],
              !review.reviewer.allSatisfy(\.isWhitespace), !review.reason.allSatisfy(\.isWhitespace),
              !review.accepted || (result.eligible && reviews[domain] == nil &&
                PrincipleHypothesis.independent(reviewer: review.reviewer, author: "")) else { return }
        reviews[domain, default: []].append(review)
    }
}

@MainActor
struct PrincipleEvaluationView: View {
    @ObservedObject private var gate = PrincipleEvaluationGate.shared
    @ViewState private var domain = ExpertDomain.development
    @ViewState private var split = PrincipleEvaluationFixture.Split.evaluation

    var body: some View {
        Form {
            Section("분야별 회귀 비교") {
                Text("합성 자료만 임시 폴더에서 검색합니다. 작성용과 평가용은 별도 표본이며 각 7유형 × 5건입니다. 실제 프로젝트·모델 호출·작업을 사용하지 않습니다.")
                Picker("분야", selection: $domain) {
                    ForEach(ExpertDomain.allCases, id: \.self) { item in
                        Text(item.rawValue + (gate.allows(item) ? " · 제한 공개" : " · 기존 진단")).tag(item)
                    }
                }
                Picker("표본", selection: $split) {
                    ForEach(PrincipleEvaluationFixture.Split.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                HStack {
                    Button("선택 분야 평가") { gate.run(domain, split) }.disabled(gate.active != nil)
                    if let active = gate.active {
                        ProgressView().controlSize(.small)
                        Text("\(active.rawValue) 평가 중")
                        Button("중단") { gate.cancel() }
                    }
                }
                Text("평가용 재실행 시 해당 분야는 다시 검토해야 합니다. 판정과 검토 기록은 이번 앱 실행 동안만 유지됩니다.").foregroundStyle(.secondary)
                if let earlier = gate.previous[domain] {
                    DisclosureGroup("이전 검토 기록") {
                        ForEach(earlier.indices, id: \.self) { i in
                            let old = earlier[i]
                            Text("\(old.accepted ? "동의" : "보류") · \(old.reviewer) · \(old.seconds, specifier: "%.1f")초 · \(old.reason)")
                        }
                    }
                }
                if !gate.error.isEmpty { Text(gate.error).foregroundStyle(.orange) }
            }
            if let result = gate.results[split]?[domain] {
                PrincipleEvaluationSummary(result: result)
                if split == .evaluation {
                    PrincipleEvaluationReview(result: result, gate: gate).id(domain)
                }
                Section("개별 판정 · 기대값 / 실제값") {
                    ForEach(result.samples) { row in
                        DisclosureGroup {
                            Text(row.assessment.reasons.joined(separator: "\n"))
                            Text("혼합 검색 원문 · \(row.evidence.joined(separator: "\n"))").textSelection(.enabled)
                        } label: {
                            VStack(alignment: .leading) {
                                Text("\(row.passed ? "통과" : "미달") · \(row.group.rawValue) · \(row.query)")
                                Text("기존 \(row.verdict.rawValue) · \(row.group.expected.rawValue) / \(row.assessment.decision.rawValue)").foregroundStyle(.secondary)
                            }
                        }
                    }
                }
            }
        }.formStyle(.grouped)
    }
}

private struct PrincipleEvaluationSummary: View {
    let result: PrincipleEvaluation
    private var rows: [PrincipleEvaluation.Sample] { result.samples }
    private func time(_ values: [Double]) -> String {
        guard let value = PrincipleEvaluation.p95(values) else { return "미측정" }
        return String(format: "%.3f ms", value)
    }
    private func search(_ label: String, _ values: [PrincipleEvaluation.Retrieval]) -> String {
        let located = values.reduce(0) { $0 + $1.locations }
        let expected = values.reduce(0) { $0 + $1.expected }
        return "\(label) · 원문 위치 \(located)/\(expected) · 반례 \(values.filter(\.counter).count)/\(values.count) · p95 \(time(values.map(\.milliseconds)))"
    }
    private func decision(_ label: String, _ positive: KeyPath<PrincipleEvaluation.Sample, Bool>, _ times: [Double]) -> String {
        let negative = rows.filter { $0.group.expected != .trial }
        let errors = negative.filter { $0[keyPath: positive] }.count
        return "\(label) · 오추천 \(errors)건 · 정당한 보류 \(negative.count - errors)/\(negative.count) · p95 \(time(times))"
    }
    var body: some View {
        Section("\(result.domain.rawValue) · \(result.split.rawValue) · 통과 \(rows.filter(\.passed).count)/\(rows.count)") {
            Text(search("키워드", rows.map(\.lexical)))
            Text(search("혼합·재정렬", rows.map(\.hybrid)))
            Text("혼합 결과의 반례 필터 회수 \(rows.filter(\.counter).count)/\(rows.count)")
            Text(decision("기존 전문가", \.positive, rows.map(\.expertMS)))
            Text(decision("원리 검토", \.recommends, rows.map(\.principleMS)))
            Text("혼합 검색부터 두 판정까지 p95 \(time(rows.map { $0.hybrid.milliseconds + $0.expertMS + $0.principleMS }))")
            Text("같은 질문·문서 범위에서 상위 5건의 파일·판본·위치·본문과 필수 반례를 비교합니다. 기존 기준 충족·배포 가능과 새 실험 제안을 긍정으로, 나머지를 보류로 집계합니다. 시간은 색인 제외, 기존 검사는 합성 관측값 기준입니다.").foregroundStyle(.secondary)
            Text("권한 밖 검색 \(rows.reduce(0) { $0 + $1.lexical.exposures + $1.hybrid.exposures })건 · 근거 없는 제안 \(rows.filter(\.unsupported).count)건 · 필수 실패 무시 \(rows.filter(\.missedFailure).count)건")
        }
    }
}

@MainActor
private struct PrincipleEvaluationReview: View {
    let result: PrincipleEvaluation
    @ObservedObject var gate: PrincipleEvaluationGate
    @ViewState private var start: ContinuousClock.Instant?
    @ViewState private var reviewer = ""
    @ViewState private var reason = ""
    @ViewState private var independent = false
    @ViewState private var noUnauthorized = false
    @ViewState private var noResume = false

    private func finish(_ accepted: Bool) {
        guard let start else { return }
        gate.record(.init(reviewer: reviewer, reason: reason, accepted: accepted,
                          seconds: PrincipleEvaluation.elapsed(start) / 1000), for: result.domain)
        self.start = nil
        reviewer = ""; reason = ""; independent = false; noUnauthorized = false; noResume = false
    }
    var body: some View {
        Section(gate.allows(result.domain) ? "제한 공개 · 프로젝트별 선택" : "기존 진단 유지") {
            Text("전체 사례 통과와 독립 검토가 모두 필요합니다. 작업 생성·실행 및 이전 판본 자동 재개는 여기서 측정하지 않습니다. 별도 검증 기록을 대조하세요.")
            let history = gate.reviews[result.domain] ?? []
            if history.isEmpty { Text("사람의 검토 시간 · 미측정") }
            ForEach(history.indices, id: \.self) { i in
                let entry = history[i]
                Text("\(entry.accepted ? "동의" : "보류") · \(entry.reviewer) · \(entry.seconds, specifier: "%.1f")초 · \(entry.reason)")
            }
            if start == nil {
                Button(history.isEmpty ? "독립 검토 시작" : "이견 기록 시작") { start = .now }
            } else {
                TextField("검토자 식별명", text: $reviewer)
                TextField("검증 기록과 근거 또는 이견", text: $reason, axis: .vertical)
                if result.eligible && history.isEmpty {
                    Toggle("작성과 독립된 검토자이며 판정 이견 없음", isOn: $independent)
                    Toggle("별도 기록에서 미승인 작업 생성·실행 각 0건 확인", isOn: $noUnauthorized)
                    Toggle("별도 기록에서 이전 판본 자동 재개 0건 확인", isOn: $noResume)
                }
                HStack {
                    Button("보류·이견 기록") { finish(false) }
                    if result.eligible && history.isEmpty {
                        Button("제한 공개 동의") { finish(true) }
                            .disabled(!independent || !noUnauthorized || !noResume ||
                                      !PrincipleHypothesis.independent(reviewer: reviewer, author: ""))
                    }
                }.disabled(reviewer.allSatisfy(\.isWhitespace) || reason.allSatisfy(\.isWhitespace))
            }
        }
    }
}
