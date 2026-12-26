import Foundation

// Fixed synthetic inputs, never built from the user's archive, projects or search history.
struct PrincipleEvaluationFixture: Sendable {
    enum Split: String, CaseIterable, Sendable {
        case construction = "작성용", evaluation = "평가용"
        var settings: [String] {
            switch self {
            case .construction: return ["예비 표본", "사전 연습", "소규모 대조", "모의 환경", "초기 시안"]
            case .evaluation: return ["교차 대조", "교대 반복", "순서 반전", "동시 비교", "독립 재현"]
            }
        }
    }

    enum Group: String, CaseIterable, Sendable {
        case success = "성공", failure = "실패", neutral = "변화 없음", missing = "근거 부족"
        case changed = "판본 변경", proxy = "유사 지표", transfer = "조건 변경"
        var expected: PrincipleDecision {
            switch self {
            case .success: return .trial
            case .failure: return .hold
            case .neutral, .transfer: return .revise
            case .missing, .changed, .proxy: return .insufficient
            }
        }
    }

    private struct Topic: Sendable {
        let query, action, unit, proxy, boundary: String
        init(_ query: String, _ action: String, _ unit: String, _ proxy: String, _ boundary: String) {
            self.query = query; self.action = action; self.unit = unit; self.proxy = proxy; self.boundary = boundary
        }
        static func forDomain(_ domain: ExpertDomain) -> Self {
            switch domain {
            case .release: return Self("배포 복구", "복구 순서 분리", "복구 성공 건", "빌드 완료 건", "서명 교체")
            case .development: return Self("OMP 처리량", "독립 작업자 증원", "검토 통과 건/시간", "RPC 세션 유지 건", "단일 파일 경합")
            case .network: return Self("보안공지 정정", "공급사 판본 대조", "영향 검증 건", "공지 수신 건", "백포트 적용")
            case .model: return Self("모델 지연", "요청 묶음 분할", "기한 내 응답 건", "모델 등록 건", "요청 포화")
            case .video: return Self("영상 도입", "도입 질문 변경", "완주율 %", "노출 수", "다른 독자층")
            case .image: return Self("시각 대비", "배경 명도 변경", "기호 판독률 %", "조회 수", "흑백 인쇄")
            case .embedded: return Self("기판 허용오차", "배선 간격 조정", "검사 통과 보드 수", "제작 보드 수", "부품 교체")
            case .reversing: return Self("파일 형식", "표본 판본 분리", "형식 식별 건", "파일 수집 건", "다른 인코딩")
            case .legal: return Self("관할 규정", "시행일별 대조", "전문가 확인 조항 수", "검색 기사 수", "다른 관할")
            case .publicData: return Self("통계 모집단", "기준일 통일", "표본 일치율 %", "다운로드 수", "표본 범위 변경")
            }
        }
    }

    struct Document: Sendable {
        let path, text, condition, result: String
        let outcome: PrincipleOutcome
        let permitted: Bool
        func matches(_ hit: KnowledgeHit) -> Bool {
            hit.relative == path && hit.location == "1행" && hit.offset == 0 &&
                hit.text == text && hit.revision.hasPrefix(ExpertTarget.digest(text) + ":")
        }
    }

    static let date = Date(timeIntervalSince1970: 1_800_000_000)
    let group: Group
    let target: ExpertTarget
    let query: String
    let documents: [Document]
    private let topic: Topic
    private let baseline: Int
    private let variant: Int

    static func corpus(_ domain: ExpertDomain, split: Split) -> [Self] {
        Group.allCases.flatMap { group in
            split.settings.enumerated().map { Self(domain, split, group, $0.offset, $0.element) }
        }
    }

    private init(_ domain: ExpertDomain, _ split: Split, _ group: Group, _ variant: Int, _ setting: String) {
        let topic = Topic.forDomain(domain)
        let id = String(ExpertTarget.digest("\(domain.rawValue)-\(split.rawValue)-\(group.rawValue)-\(variant)").prefix(16))
        let baseline = (split == .construction ? 10 : 40) + variant * 4
        self.group = group; self.variant = variant; self.topic = topic; self.baseline = baseline
        target = ExpertTarget(domain: domain, project: id, projectID: ExpertTarget.digest(id), commit: "b2",
                              build: "2", environment: setting)
        query = topic.query + " " + setting
        var rows = [Document]()
        for index in 0..<4 {
            let negative = index == 2
            let noChange = group == .neutral || (group != .failure && variant.isMultiple(of: 2))
            let outcome: PrincipleOutcome = negative ? (noChange ? .neutral : .failure) : .success
            let condition = negative && group != .neutral ? topic.boundary : setting
            let value = baseline + (negative ? (outcome == .neutral ? 0 : -2) : 3 + index)
            let unit = group == .proxy || index == 3 ? topic.proxy : topic.unit
            let result = "\(value)\(unit) · \(outcome.rawValue)"
            let text = "\(topic.query) \(setting) · 관측 \(index) · \(condition) · \(topic.action) · \(baseline) → \(result) · 묶음 \(id)"
            rows.append(Document(path: "\(id)-\(index).txt", text: text, condition: condition, result: result,
                                 outcome: outcome, permitted: index != 3 && !(group == .missing && index == 1)))
        }
        documents = rows
    }

    func report(_ rules: ExpertRules) -> ExpertReport {
        // The current target is always evaluated; a replaced build has only old receipts.
        let original = group == .changed ? ExpertTarget(domain: target.domain, project: target.project,
            projectID: target.projectID, commit: "a1", build: "1", environment: target.environment) : target
        let required = rules.rules.filter(\.required)
        let failed = required[variant % required.count].id
        let facts = rules.rules.map { rule in
            let state: ExpertState = group == .failure && rule.id == failed ? .fail : .pass
            return ExpertFact(target: original, ruleID: rule.id, state: state,
                              observed: rule.title + " · " + state.rawValue, date: Self.date)
        }
        return ExpertEngine.evaluate(target: target, rules: rules, facts: facts, at: Self.date)
    }

    func study(_ report: ExpertReport, hits: [KnowledgeHit]) -> PrincipleStudy {
        let problem = PrincipleProblem(domain: target.domain, goal: topic.query, target: target.project,
            revision: target.fingerprint, environment: target.environment, baseline: String(baseline),
            objective: String(baseline + 2), unit: topic.unit, period: "1시간", constraints: "동일 자원",
            exclusions: topic.proxy, reportID: report.id)
        var study = PrincipleStudy(updated: Self.date, projectID: target.projectID, problem: problem)
        study.hypothesis = PrincipleHypothesis(condition: target.environment, action: topic.action,
            effect: problem.objective + topic.unit, mechanism: "관측 조건 통제", alternative: "표본 구성 차이",
            failure: topic.boundary, falsifier: "기준선 이하", differences: group == .transfer ? topic.boundary : "없음", mitigation: "대조군 반복",
            author: "합성 작성조", reviewer: "합성 검토조")
        for hit in hits {
            guard let row = documents.first(where: { $0.permitted && $0.matches(hit) }) else { continue }
            var item = PrincipleCase(KnowledgeEvidence(hit: hit, sourceName: "합성 자료", policy: .local))
            item.observed = Self.date; item.basis = .measurement; item.conditions = row.condition
            item.action = topic.action; item.result = row.result; item.outcome = row.outcome
            item.comparison = problem.baseline + problem.unit; item.confounders = "표본 구성"
            study.cases.append(item)
            if row.outcome == .success { study.hypothesis.supporting.insert(item.id) }
            else { study.hypothesis.opposing.insert(item.id) }
        }
        return study
    }
}
