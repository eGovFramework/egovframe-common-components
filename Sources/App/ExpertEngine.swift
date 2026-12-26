import Foundation

enum ExpertEngine {
    private static let release = ExpertRules(domain: .release, rules: [
        ExpertRule(id: "signature", title: "앱 서명",
                   expected: "대상 빌드 번호 일치, codesign 엄격 검증 통과, 실행 중인 앱과 동일한 서명 인증서",
                   action: "앱의 빌드 번호와 서명 인증서를 확인하고 해당 앱을 다시 선택해 서명을 검사하세요."),
        ExpertRule(id: "tests", title: "테스트 결과",
                   expected: "같은 프로젝트·커밋·빌드·환경에서 실행한 테스트 통과 기록",
                   action: "해당 빌드의 테스트를 실행하고 대상과 통과 여부가 명시된 결과를 연결하세요."),
        ExpertRule(id: "recovery", title: "복구 검증",
                   expected: "해당 대상의 복구 절차 검증과 복구 리허설 성공 기록 모두 확인",
                   action: "복구 절차를 검증하고 리허설을 수행한 뒤 두 결과가 담긴 기록을 연결하세요.")
    ])
    private static let development = ExpertRules(domain: .development, rules: [
        ExpertRule(id: "git", title: "Git 작업 트리",
                   expected: "선택한 프로젝트의 HEAD가 대상 커밋과 일치하고 작업 트리에 변경 사항 없음",
                   action: "git status로 변경 사항을 검토하고 대상 커밋을 체크아웃한 뒤 다시 검사하세요."),
        ExpertRule(id: "swift", title: "Swift 실행 파일",
                   expected: "이 Mac에 실행 가능한 Swift 도구 설치",
                   action: "Xcode 또는 명령어 라인 도구를 설치하고 활성 개발자 경로를 확인한 뒤 다시 검사하세요."),
        ExpertRule(id: "manifest", title: "Swift 패키지 명세",
                   expected: "프로젝트 루트에 Package.swift 파일 존재",
                   action: "Package.swift가 있는 패키지 루트를 선택한 뒤 다시 검사하세요.")
    ])
    private static let network = ExpertRules(domain: .network, rules: [
        ExpertRule(id: "interface", title: "네트워크 인터페이스",
                   expected: "루프백 이외의 활성 네트워크 인터페이스가 하나 이상 있음",
                   action: "Wi-Fi 또는 유선 연결을 활성화한 뒤 인터페이스를 다시 검사하세요."),
        ExpertRule(id: "dns", title: "DNS 설정",
                   expected: "시스템에 DNS 확인 서버가 하나 이상 설정됨",
                   action: "네트워크 설정에서 DNS 서버 또는 DHCP 구성을 확인한 뒤 다시 검사하세요.")
    ])
    private static let model = ExpertRules(domain: .model, rules: [
        ExpertRule(id: "runtime", title: "모델 엔진 응답",
                   expected: "선택한 로컬 엔진 또는 등록된 원격 엔진이 검사 요청에 응답",
                   action: "선택한 엔진의 실행 상태와 연결 설정을 확인한 뒤 응답을 다시 검사하세요."),
        ExpertRule(id: "inventory", title: "제공 모델",
                   expected: "선택한 엔진이 제공하는 모델 목록에 모델이 하나 이상 있음",
                   action: "엔진의 모델 등록·로드 상태를 확인한 뒤 제공 모델 목록을 다시 검사하세요.")
    ])

    static func rules(_ domain: ExpertDomain) -> ExpertRules {
        var result = original(domain)
        if domain.trial {
            result.version = 2
            result.rules += ExpertMeasurement.catalog(domain).map(\.rule)
        }
        return result
    }

    private static func original(_ domain: ExpertDomain) -> ExpertRules {
        switch domain {
        case .release: return release
        case .development: return development
        case .network: return network
        case .model: return model
        case .video:
            return review(domain, "재생 규격", "납품 기준과 실제 코덱·프레임률·해상도·색공간·음량의 일치", "대상 재생기에서 시작과 끝, 장면 전환의 싱크 및 프레임 누락을 확인하세요.")
        case .image:
            return review(domain, "출력 색상", "제출 매체의 픽셀 크기·ICC 프로필·알파 채널 및 사용권 일치", "다른 뷰어와 배경색에서 색상·투명 영역 및 민감 메타데이터 잔존 여부를 대조하세요.")
        case .embedded:
            return review(domain, "보드 호환성", "보드 리비전과 핀맵·전압·전류 한도, 펌웨어 판본 일치", "허가된 시험 보드에서 전원 중단 후 안전 상태와 복구 기록을 검토하세요.")
        case .reversing:
            return review(domain, "분석 범위", "분석 권한·대상 파일 식별값·플랫폼·정적 분석 범위 일치", "서로 다른 정적 도구의 형식 판독 결과를 대조하고 추측과 직접 관찰을 구분하세요.")
        case .legal:
            return review(domain, "적용 근거", "관할·시행일·사실관계에 맞는 공식 법령 원문과 조문 판본 확인", "예외 조항·경과 규정과 상반된 판례를 검토하고 자격 있는 담당자에게 판단을 의뢰하세요.")
        case .publicData:
            return review(domain, "공개·이용 조건", "원 제공 기관·갱신일·라이선스·필드 정의와 이용 목적의 일치", "결측·중복과 단위 변경, 다른 자료 결합 시 재식별 위험을 검토하세요.")
        }
    }

    private static func review(_ domain: ExpertDomain, _ title: String, _ expected: String, _ challenge: String) -> ExpertRules {
        ExpertRules(domain: domain, rules: [
            ExpertRule(id: "basis", title: title, expected: expected, action: "원문과 대상 판본을 대조해 검토 기록을 연결하세요."),
            ExpertRule(id: "challenge", title: "반례 검토", expected: challenge, action: "반례와 재현 조건을 기록하고 미해결 항목이 있으면 실패로 남기세요.")
        ])
    }

    private enum PublicationError: LocalizedError {
        case version, definition, hours, required

        var errorDescription: String? {
            switch self {
            case .version: return "규칙 버전은 양수여야 합니다."
            case .definition: return "기본 검사 항목과 순서는 변경할 수 없습니다."
            case .hours: return "근거 유효 기간은 1~8,760시간이어야 합니다."
            case .required: return "필수 검사를 하나 이상 지정하세요."
            }
        }
    }

    // Validate the historical catalog before extending it. Never rewrite its archived snapshots.
    static func upgraded(_ stored: ExpertRules) throws -> ExpertRules {
        let base = original(stored.domain)
        guard stored.domain.trial, stored.rules.count == base.rules.count else {
            try validate(stored)
            return stored
        }
        try validate(stored, against: base)
        var next = rules(stored.domain)
        next.version = stored.version + 1
        for i in stored.rules.indices {
            next.rules[i].hours = stored.rules[i].hours
            if !stored.domain.fieldReview { next.rules[i].required = stored.rules[i].required }
        }
        return next
    }

    static func validate(_ proposed: ExpertRules) throws {
        try validate(proposed, against: rules(proposed.domain))
    }

    private static func validate(_ proposed: ExpertRules, against catalog: ExpertRules) throws {
        guard proposed.version >= catalog.version, proposed.version < Int.max else { throw PublicationError.version }
        let defaults = catalog.rules
        guard proposed.rules.count == defaults.count else { throw PublicationError.definition }
        for (rule, fixed) in zip(proposed.rules, defaults) {
            guard rule.id == fixed.id, rule.title == fixed.title,
                  rule.expected == fixed.expected, rule.action == fixed.action else {
                throw PublicationError.definition
            }
            guard (1...8760).contains(rule.hours) else { throw PublicationError.hours }
            if catalog.version >= 2, proposed.domain.trial,
               proposed.domain.fieldReview || !["git", "swift", "manifest"].contains(rule.id) {
                guard rule.required else { throw PublicationError.required }
            }
        }
        guard proposed.rules.contains(where: \.required) else { throw PublicationError.required }
    }

    // Only typed probe results and revalidated, structured attestations enter this table.
    // A new history entry has its own identity even when the decision is unchanged.
    static func evaluate(target: ExpertTarget, rules: ExpertRules, facts: [ExpertFact],
                         at date: Date, previous: UUID? = nil) -> ExpertReport {
        var verdict = ExpertVerdict.insufficient
        // A document may contain several different rule results. A mixed edition is not a coherent snapshot.
        var revisions: [UUID: [UUID: String]] = [:]
        var conflicts = Set<ExpertReference>()
        for fact in facts where fact.target == target {
            guard let ref = fact.reference else { continue }
            if let revision = revisions[ref.sourceID]?[ref.documentID], revision != ref.revision {
                conflicts.insert(ref)
            } else {
                revisions[ref.sourceID, default: [:]][ref.documentID] = ref.revision
            }
        }
        let findings = rules.rules.map { rule in
            let result = finding(rule, target: target, facts: facts, at: date)
            guard result.state == .pass, !conflicts.isEmpty, result.facts.contains(where: { fact in
                guard let ref = fact.reference else { return false }
                return conflicts.contains { $0.sourceID == ref.sourceID && $0.documentID == ref.documentID }
            }) else { return result }
            return ExpertFinding(rule: rule, state: .unknown, reason: "같은 문서의 서로 다른 판본이 섞였습니다.", facts: result.facts)
        }
        if target.domain == rules.domain {
            if findings.contains(where: { $0.rule.required && $0.state == .fail }) {
                verdict = .blocked
            } else if findings.contains(where: { $0.rule.required }) &&
                        findings.allSatisfy({ !$0.rule.required || $0.state == .pass }) {
                verdict = target.domain == .release ? .ready : .satisfied
            }
        }
        return ExpertReport(id: UUID(), target: target, rules: rules, date: date, verdict: verdict,
                            findings: findings, previous: previous)
    }

    // Historical comparison only. Live decisions require renewed source access checks.
    static func preview(report: ExpertReport, rules: ExpertRules, at date: Date) -> ExpertReport {
        evaluate(target: report.target, rules: rules, facts: report.findings.flatMap(\.facts),
                 at: date, previous: report.id)
    }

    private static func finding(_ rule: ExpertRule, target: ExpertTarget,
                                facts: [ExpertFact], at date: Date) -> ExpertFinding {
        var matching: [ExpertFact] = []
        var mismatch = false, expired = false, future = false
        var passed = false, failed = false, unknown = false
        let lifetime = TimeInterval(rule.hours) * 3600
        for fact in facts where fact.ruleID == rule.id {
            guard fact.target == target else { mismatch = true; continue }
            matching.append(fact)
            let age = date.timeIntervalSince(fact.date)
            guard age >= 0 else { future = true; continue }
            guard age <= lifetime else { expired = true; continue }
            switch fact.state {
            case .pass: passed = true
            case .fail: failed = true
            case .unknown: unknown = true
            }
        }
        func result(_ state: ExpertState, _ reason: String) -> ExpertFinding {
            ExpertFinding(rule: rule, state: state, reason: reason, facts: matching)
        }
        if failed && ExpertMeasurement.catalog(target.domain).contains(where: { $0.rule.id == rule.id }) {
            return result(.fail, "측정값이 기준을 위반합니다. 다른 통과 기록으로 대체할 수 없습니다.")
        }
        if passed && failed { return result(.unknown, "유효한 출처 사이에 통과·실패 결과가 충돌합니다.") }
        if failed { return result(.fail, "유효한 검사 결과가 기준을 충족하지 않습니다.") }
        if unknown { return result(.unknown, "출처에 접근할 수 없거나 검사 결과가 확정되지 않았습니다.") }
        if passed { return result(.pass, "유효한 검사 결과가 기준을 충족합니다.") }
        if expired { return result(.unknown, "근거의 유효 기간이 만료되었습니다.") }
        if future { return result(.unknown, "검사 시각이 판정 시각보다 늦습니다.") }
        if mismatch { return result(.unknown, "근거의 대상이 선택한 대상과 일치하지 않습니다.") }
        return result(.unknown, "이 대상의 검사 근거가 없습니다.")
    }
}
