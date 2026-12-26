import SwiftUI

struct ExpertRulePanel: View {
    @ObservedObject var session: ExpertSession
    @ViewState private var draft: ExpertRules?
    @ViewState private var reviewing = false
    @ViewState private var feedback = ""

    var body: some View {
        let current = session.archive.current(session.input.domain)
        let proposal = draft ?? current
        Section {
            Picker("규칙 분야", selection: $session.input.domain) {
                ForEach(ExpertDomain.allCases, id: \.self) { Text($0.displayTitle).tag($0) }
            }.pickerStyle(.menu).disabled(draft != nil)
            WBNotice("필수 검사 실패는 보류, 필수 근거 누락·충돌·만료는 근거 부족입니다. 권고 검사는 통과 조건에서 제외됩니다. 발행 전 변경 영향을 확인하세요.")
        } header: { WBSectionTitle("적용 중 · v\(current.version)", symbol: "slider.horizontal.3") }
        ForEach(proposal.rules.indices, id: \.self) { index in
            let rule = proposal.rules[index]
            Section {
                Text(rule.expected).fixedSize(horizontal: false, vertical: true)
                let measured = ExpertMeasurement.catalog(proposal.domain).contains { $0.rule.id == rule.id }
                Text("출처 · " + (measured ? "선택한 WB1 측정값의 로컬 계산" : ["basis", "challenge", "tests", "recovery"].contains(rule.id) ? "직접 선택한 WB1 검사 기록" : "이 Mac의 승인된 검사")).font(.callout).foregroundStyle(.secondary)
                WBNotice(rule.action, symbol: "arrow.clockwise")
                Toggle("필수 검사 · " + rule.title, isOn: binding(proposal, index, \.required))
                    .disabled(measured || proposal.domain.fieldReview)
                Stepper("유효 기간 \(rule.hours)시간", value: binding(proposal, index, \.hours), in: 1...8760)
            } header: { WBSectionTitle(rule.title, symbol: rule.required ? "checkmark.seal" : "info.circle") }
            .disabled(reviewing)
        }
        Section {
            if reviewing {
                Text("v\(current.version) → v\(current.version + 1) 변경 검토").font(.headline)
                ForEach(proposal.rules.indices, id: \.self) { index in
                    let old = current.rules[index], new = proposal.rules[index]
                    if old != new { Text("\(old.title) · \(summary(old)) → \(summary(new))") }
                }
                if let report = session.archive.reports.last(where: { $0.target.domain == proposal.domain }) {
                    let before = ExpertEngine.preview(report: report, rules: current, at: report.date)
                    let after = ExpertEngine.preview(report: report, rules: proposal, at: report.date)
                    Text("최근 기록의 검사 시각 기준 · \(report.target.project) · \(before.verdict.rawValue) → \(after.verdict.rawValue)")
                } else {
                    WBNotice("비교할 기존 판정이 없습니다. 필수 검사 \(current.rules.filter(\.required).count)개 → \(proposal.rules.filter(\.required).count)개. 변경 전후 모두 관측값이 없으면 근거 부족입니다.")
                }
                Text("이 Mac에서 다음 검사부터 적용합니다. 과거 판정은 바뀌지 않습니다.").foregroundStyle(.secondary)
                HStack {
                    Button("수정으로 돌아가기") { reviewing = false }
                    Button("승인하고 발행") {
                        do {
                            try session.publish(proposal)
                            feedback = "규칙 v\(proposal.version + 1) 발행 완료"
                            draft = nil; reviewing = false
                        } catch { feedback = error.localizedDescription }
                    }.buttonStyle(.borderedProminent)
                }
            } else {
                HStack {
                    Button("변경 취소") { draft = nil; feedback = "" }.disabled(draft == nil)
                    Button("기본값 불러오기") {
                        var original = ExpertEngine.rules(current.domain)
                        original.version = current.version; draft = original; feedback = ""
                    }
                    Spacer()
                    Button("변경 영향 검토") {
                        do { try ExpertEngine.validate(proposal); feedback = ""; reviewing = true }
                        catch { feedback = error.localizedDescription }
                    }.buttonStyle(.borderedProminent).disabled(proposal == current)
                }
            }
            if !feedback.isEmpty { Text(feedback) }
        }
    }

    private func summary(_ rule: ExpertRule) -> String { (rule.required ? "필수" : "권고") + " · \(rule.hours)시간" }

    private func binding<T>(_ proposal: ExpertRules, _ index: Int, _ key: WritableKeyPath<ExpertRule, T>) -> Binding<T> {
        Binding(get: { proposal.rules[index][keyPath: key] }, set: { value in
            var next = draft ?? proposal
            next.rules[index][keyPath: key] = value
            draft = next; feedback = ""
        })
    }
}
