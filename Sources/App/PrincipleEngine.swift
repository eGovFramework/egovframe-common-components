import Foundation

enum PrincipleEngine {
    // The caller resolves current source access and the published report snapshot. Never
    // publish a new expert verdict or treat an experiment proposal as authorization.
    static func assess(_ study: PrincipleStudy, report: ExpertReport?, unavailable: Set<UUID>, at date: Date) -> PrincipleAssessment {
        let problem = study.problem, hypothesis = study.hypothesis
        var holds: [String] = [], missing: [String] = [], revisions: [String] = []
        let selected = study.selected
        let accessible = selected.filter { !unavailable.contains($0.id) }
        if accessible.count != selected.count {
            missing.append("원문 접근 권한·정정 여부와 현재 판본을 다시 확인하세요.")
        }
        let observations = accessible.filter { isObservation($0) && $0.observed <= date }
        if observations.count != accessible.count {
            missing.append("사례마다 관측 사실 또는 검사 결과, 원문 위치·판본, 계보, 관측일과 비교군을 확인하고 교란 요인까지 기록하세요. 진술·가설은 근거로 세지 않습니다.")
        }
        let groups = PrincipleCases.groups(observations)
        if groups.contains(where: { group in group.contains { $0.outcome != group.first?.outcome } }) {
            missing.append("같은 원출처의 결과가 충돌합니다. 원문과 재인용을 대조하세요.")
        }
        if groups.filter({ $0.first?.outcome == .success }).count < 2 {
            missing.append("공통 행동을 확인할 독립적인 성공 관측이 두 건 이상 필요합니다.")
        }
        if !groups.contains(where: { $0.first?.outcome == .failure || $0.first?.outcome == .neutral }) {
            missing.append("독립적인 실패 또는 변화 없음 사례를 찾으세요. 찾지 못했다고 반례가 없는 것은 아닙니다.")
        }
        let evidence = links(observations)
        if hypothesis.supporting != evidence.supporting || hypothesis.opposing != evidence.opposing || Set(selected.map(\.id)).count != selected.count {
            missing.append("선택한 성공은 지지로, 실패·변화 없음은 반박으로 연결하고 이전 참조를 정리하세요.")
        }
        if !problem.complete { missing.append("목표와 제약의 빈 항목을 채우세요.") }
        if !hypothesis.complete { missing.append("원리, 경쟁 설명, 반증 기준, 조건 차이와 검토 정보를 모두 기록하세요.") }
        if !hypothesis.reviewer.isEmpty && !PrincipleHypothesis.independent(reviewer: hypothesis.reviewer, author: hypothesis.author) {
            missing.append("작성자와 다른 검토자가 확인해야 합니다.")
        }
        if !key(hypothesis.mechanism).isEmpty && key(hypothesis.mechanism) == key(hypothesis.alternative) {
            missing.append("같은 결과를 설명할 다른 원인을 기록하세요.")
        }
        if hypothesis.declined == true { holds.append("적용하지 않음을 선택했습니다.") }
        if let report {
            check(report, for: study, at: date, holds: &holds, missing: &missing)
        } else {
            missing.append("현재 대상의 유효한 전문가 판정을 연결하세요.")
        }
        let unit = problem.unit.trimmingCharacters(in: .whitespacesAndNewlines)
        if !unit.isEmpty && observations.contains(where: { !hasUnit(unit, in: $0.result) }) {
            missing.append("각 결과에 같은 지표의 단위(\(problem.unit))를 명시하세요. 대리 지표는 목표 달성의 근거가 아닙니다.")
        }
        let action = key(hypothesis.action)
        var successConditions = Set<String>()
        for item in observations where item.outcome == .success {
            if key(item.action) != action {
                missing.append("성공 사례와 가설의 행동이 다릅니다. 같은 행동의 효과를 비교하세요.")
                break
            }
            successConditions.insert(key(item.conditions))
        }
        if observations.contains(where: { other in
            other.outcome != .success && key(other.action) == action && successConditions.contains(key(other.conditions))
        }) {
            revisions.append("같은 조건·행동에서도 실패하거나 변화가 없었습니다. 적용 범위를 더 좁히세요.")
        }
        if !key(hypothesis.differences).isEmpty && key(hypothesis.differences) != "없음" {
            revisions.append("대상과 사례의 차이를 해소하고 수정한 조건에서 다시 비교하세요.")
        }
        let decision: PrincipleDecision = !holds.isEmpty ? .hold : !missing.isEmpty ? .insufficient : !revisions.isEmpty ? .revise : .trial
        return PrincipleAssessment(decision: decision, reasons: decision == .trial
            ? ["독립 관측과 반례를 대조했습니다. 인과관계는 미확정입니다. 승인 전에 대조군과 중단 기준을 확인하세요."]
            : holds + missing + revisions, independent: groups.count, ruleVersion: report?.rules.version ?? 0)
    }

    private static func check(_ report: ExpertReport, for study: PrincipleStudy, at date: Date,
                              holds: inout [String], missing: inout [String]) {
        let target = report.target, problem = study.problem
        if report.verdict == .blocked || report.findings.contains(where: { $0.rule.required && $0.state == .fail }) {
            holds.append("필수 검사 실패를 해결하고 전문가 진단을 다시 받으세요.")
        }
        guard report.id == problem.reportID, target.domain == problem.domain,
              target.projectID.isEmpty || target.projectID == study.projectID,
              target.project == problem.target, target.environment == problem.environment,
              target.fingerprint == problem.revision else {
            missing.append("판정의 분야·프로젝트·대상 판본·환경이 일치하지 않습니다. 새 대상에서 다시 진단하세요.")
            return
        }
        guard target.domain == report.rules.domain, (try? ExpertEngine.validate(report.rules)) != nil,
              report.findings.map(\.rule) == report.rules.rules else {
            missing.append("판정의 규칙 판본과 검사 항목을 확인하세요.")
            return
        }
        let expected: ExpertVerdict = target.domain == .release ? .ready : .satisfied
        let current = ExpertEngine.preview(report: report, rules: report.rules, at: date)
        if current.verdict == .blocked && holds.isEmpty { holds.append("유효한 필수 검사에 실패 기록이 있습니다.") }
        guard report.date <= date, report.verdict == expected, current.verdict == expected,
              report.findings.allSatisfy({ finding in
                  !finding.rule.required || (finding.state == .pass && finding.facts.allSatisfy {
                      $0.target == target && $0.ruleID == finding.rule.id && $0.date <= report.date
                  })
              }) else {
            if report.verdict != .blocked { missing.append("필수 검사에 미확인·충돌·만료 또는 미래 기록이 있습니다. 현재 판본을 재검사하세요.") }
            return
        }
    }

    private static func key(_ value: String) -> String {
        value.precomposedStringWithCompatibilityMapping.lowercased().split(whereSeparator: \.isWhitespace).joined(separator: " ")
    }

    // Preserve case (e.g. Mb vs MB) and don't count a unit embedded in a word or rate.
    private static func hasUnit(_ unit: String, in result: String) -> Bool {
        var remainder = result[...]
        while let range = remainder.range(of: unit) {
            let before = result[..<range.lowerBound].last
            let after = result[range.upperBound...].first
            if before?.isLetter != true && before != "/" && after?.isLetter != true && after != "/" { return true }
            remainder = result[range.upperBound...]
        }
        return false
    }

    private static func isObservation(_ item: PrincipleCase) -> Bool {
        (item.basis == .observation || item.basis == .measurement) && item.outcome != .unknown &&
        item.reference.offset >= 0 && [item.lineage, item.reference.revision, item.reference.location,
            item.conditions, item.action, item.result, item.comparison, item.confounders].allSatisfy { !$0.allSatisfy(\.isWhitespace) }
    }

    private static func links(_ observations: [PrincipleCase]) -> (supporting: Set<UUID>, opposing: Set<UUID>) {
        var supporting = Set<UUID>(), opposing = Set<UUID>()
        for item in observations {
            if item.outcome == .success { supporting.insert(item.id) } else { opposing.insert(item.id) }
        }
        return (supporting, opposing)
    }

    static func suggest(_ study: PrincipleStudy) -> PrincipleHypothesis {
        let observations = study.selected.filter(isObservation)
        var draft = PrincipleHypothesis()
        (draft.supporting, draft.opposing) = links(observations)
        let examples = PrincipleCases.groups(observations).compactMap(\.first)
        let successes = examples.filter { $0.outcome == .success }
        if let counter = examples.first(where: { $0.outcome != .success }) {
            draft.failure = "\(counter.conditions) · \(counter.action) → \(counter.result) (\(counter.outcome.rawValue))"
        }
        guard let first = successes.first else { return draft }
        let problem = study.problem
        let contrast = explanation(problem.domain)
        var conditions = Set<String>()
        draft.condition = successes.compactMap { conditions.insert(key($0.conditions)).inserted ? $0.conditions : nil }.joined(separator: " / ")
        if successes.allSatisfy({ key($0.action) == key(first.action) }) { draft.action = first.action }
        draft.effect = "\(first.comparison) 대비 \(first.result) 재현 가능성"
        draft.mechanism = "‘\(first.action)’으로 \(contrast.mechanism) 가능성"
        draft.alternative = "행동 대신 \(contrast.other) 차이로 ‘\(first.result)’가 나타났을 수 있습니다. 관측 교란 요인: \(first.confounders)"
        draft.mitigation = "\(contrast.other) 조건을 맞추고 ‘\(first.comparison)’ 대조군과 같은 방식으로 측정하세요."
        if problem.complete {
            draft.falsifier = "\(problem.period) 동안 대조군과 비교해 \(problem.goal) 목표(\(problem.objective) \(problem.unit)) 미달 또는 제외 조건(\(problem.exclusions)) 발생 시 기각"
        }
        return draft
    }

    private static func explanation(_ domain: ExpertDomain) -> (mechanism: String, other: String) {
        switch domain {
        case .development: return ("독립 작업의 대기 시간이 줄었을", "작업 난이도·캐시·검토 여력")
        case .model: return ("추론 병목이 줄었을", "입력 길이·모델 한도·세션 재사용")
        case .release: return ("배포 오류를 일찍 발견했을", "빌드·검사 범위·복구 환경")
        case .network: return ("접속 지연이 줄었을", "시간대·회선 부하·DNS 캐시")
        case .video: return ("도입부 이탈이 줄었을", "시청자층·광고·게시 시각")
        case .image: return ("시선 흐름이 개선됐을", "독자층·화면 크기·노출 위치")
        case .embedded: return ("허용오차 밖의 동작이 줄었을", "부품 판본·전압·검사 장비")
        case .reversing: return ("대상 동작을 더 정확히 식별했을", "빌드·최적화·백포트")
        case .legal: return ("예외 조항 누락을 줄였을", "관할·시행일·공식 원문 판본")
        case .publicData: return ("집계 오류를 줄였을", "표본 편향·모집단·기준일")
        }
    }
}
