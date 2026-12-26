import SwiftUI

struct PrincipleReasoningView: View {
    @Binding var study: PrincipleStudy
    let assessment: PrincipleAssessment
    @ViewState private var comparing = false

    var body: some View {
        let proposal = PrincipleEngine.suggest(study)
        Form {
            Section {
                ForEach(assessment.reasons, id: \.self) { reason in
                    Text(reason).fixedSize(horizontal: false, vertical: true)
                }
                HStack {
                    Button(comparing ? "설명 비교 닫기" : "다른 설명 비교") { comparing.toggle() }
                    Button(study.hypothesis.declined == true ? "적용 검토 재개" : "적용하지 않음") {
                        study.hypothesis.declined = study.hypothesis.declined != true
                    }
                }
                if comparing {
                    comparison("행동의 효과라면", study.hypothesis.mechanism, proposal.mechanism)
                    comparison("다른 원인이라면", study.hypothesis.alternative, proposal.alternative)
                    comparison("두 설명을 구분하려면", study.hypothesis.mitigation, proposal.mitigation)
                }
            } header: {
                WBSectionTitle("\(assessment.decision.rawValue) · 독립 출처 \(assessment.independent)건", symbol: "scale.3d")
            }

            Section {
                WBNotice("원문에서 확인한 관측만 연결하세요. 지지 두 출처와 반박 한 출처 이상이 필요합니다. 재인용은 한 번만 셉니다.")
                if study.selected.isEmpty {
                    Text("사례 비교에서 성공과 실패·변화 없음 사례를 선택하세요.")
                } else {
                    Button("관측 결과로 지지·반박 연결 갱신") {
                        var next = study.hypothesis
                        next.supporting = proposal.supporting
                        next.opposing = proposal.opposing
                        study.hypothesis = next
                    }
                    ForEach(study.selected) { item in
                        evidence(item, proposal: proposal)
                    }
                }
            } header: { WBSectionTitle("지지 · 반박 · 미확인", symbol: "text.book.closed") }

            Section {
                WBNotice("이 Mac에서 사례를 대조한 가설입니다. 인과관계는 미확정이며 표본 편향이 있을 수 있습니다. 원하는 항목만 채택하거나 직접 수정하세요.")
                field("적용 조건", \.condition, proposal)
                field("단계별 행동", \.action, proposal)
                field("기대 효과", \.effect, proposal)
                field("가능한 설명", \.mechanism, proposal)
                field("경쟁 설명", \.alternative, proposal)
            } header: { WBSectionTitle("왜 효과가 있었을까?", symbol: "lightbulb") }

            Section {
                field("실패 조건과 반례", \.failure, proposal)
                field("반증 기준", \.falsifier, proposal)
                Text("내 환경 · \(study.problem.environment)\n허용 범위 · \(study.problem.constraints)\n제외 조건 · \(study.problem.exclusions)")
                    .foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                field("사례와 내 조건의 차이", \.differences, proposal, prompt: "일치 여부를 확인한 뒤 차이가 없을 때만 ‘없음’ 입력")
                field("차이 해소와 대조 방법", \.mitigation, proposal)
                TextField("작성자", text: $study.hypothesis.author)
                TextField("독립 검토자", text: $study.hypothesis.reviewer)
            } header: { WBSectionTitle("내 조건과의 차이 · 반증", symbol: "arrow.left.arrow.right") }
        }
        .formStyle(.grouped)
    }

    private func comparison(_ label: String, _ current: String, _ suggestion: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.headline)
            if !current.isEmpty { Text(current) }
            if current != suggestion && !suggestion.isEmpty { Text("후보 · \(suggestion)").foregroundStyle(.secondary) }
            if current.isEmpty && suggestion.isEmpty { Text("관측 사례와 대조군을 먼저 확인하세요.") }
        }.fixedSize(horizontal: false, vertical: true)
    }

    private func field(_ title: String, _ key: WritableKeyPath<PrincipleHypothesis, String>,
                       _ proposal: PrincipleHypothesis, prompt: String = "직접 입력") -> some View {
        let text = $study.hypothesis[dynamicMember: key]
        let suggestion = proposal[keyPath: key]
        return VStack(alignment: .leading, spacing: 6) {
            HStack {
                Text(title).font(.headline)
                Spacer()
                if !suggestion.isEmpty && text.wrappedValue != suggestion {
                    Button(text.wrappedValue.isEmpty ? "이 항목 채택" : "후보로 교체") { text.wrappedValue = suggestion }
                        .accessibilityLabel("\(title) 후보 채택")
                }
            }
            if !suggestion.isEmpty && text.wrappedValue != suggestion {
                Text(suggestion).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            TextField(title, text: text, prompt: Text(prompt), axis: .vertical)
                .labelsHidden().textFieldStyle(.roundedBorder).lineLimit(1...8)
        }
    }

    private func evidence(_ item: PrincipleCase, proposal: PrincipleHypothesis) -> some View {
        let supports = study.hypothesis.supporting.contains(item.id)
        let opposes = study.hypothesis.opposing.contains(item.id)
        let status = supports && opposes ? "충돌" : supports ? "지지" : opposes ? "반박" : "미확인"
        let eligible = proposal.supporting.contains(item.id) || proposal.opposing.contains(item.id)
        return VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text("\(status) · \(item.outcome.rawValue) · \(item.basis.rawValue)").font(.headline)
                Spacer()
                if eligible || supports || opposes {
                    Button(supports || opposes ? "연결 해제" : proposal.supporting.contains(item.id) ? "지지 연결" : "반박 연결") {
                        var next = study.hypothesis
                        if supports || opposes {
                            next.supporting.remove(item.id)
                            next.opposing.remove(item.id)
                        } else if proposal.supporting.contains(item.id) {
                            next.supporting.insert(item.id)
                        } else {
                            next.opposing.insert(item.id)
                        }
                        study.hypothesis = next
                    }
                }
            }
            Text("\(item.conditions) → \(item.action) → \(item.result)")
            Text("비교 · \(item.comparison)\n교란 요인 · \(item.confounders)")
            Text("\(item.reference.location) · \(item.reference.revision.prefix(12)) · \(item.observed.formatted(date: .abbreviated, time: .omitted))")
                .font(.caption).foregroundStyle(.secondary)
        }.fixedSize(horizontal: false, vertical: true)
    }
}
