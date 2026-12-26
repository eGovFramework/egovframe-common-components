import Foundation
import Testing
@testable import MaruWorkbench

struct PrincipleEngineTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let target = ExpertTarget(domain: .model, project: "공개 시험", projectID: "project", commit: "A", build: "1", environment: "사본")

    private func report(_ state: ExpertState = .pass, rules: ExpertRules = ExpertEngine.rules(.model)) -> ExpertReport {
        let facts = rules.rules.map {
            ExpertFact(target: target, ruleID: $0.id, state: state, observed: state.rawValue, date: now)
        }
        return ExpertEngine.evaluate(target: target, rules: rules, facts: facts, at: now)
    }

    private func observation(_ index: Int, outcome: PrincipleOutcome = .success) -> PrincipleCase {
        let hit = KnowledgeHit(sourceID: UUID(), documentID: UUID(), relative: "case-\(index)",
                               revision: ExpertTarget.digest("case-\(index)"), location: "§1", text: "공개 작업 묶음", offset: 0)
        var item = PrincipleCase(KnowledgeEvidence(hit: hit, sourceName: "시험", policy: .blocked))
        item.conditions = outcome == .success ? "독립 파일" : "공유 파일"
        item.action = "4개에서 6개로 증가"
        item.outcome = outcome
        item.result = outcome == .success ? "6건/시간" : "4건/시간"
        item.comparison = "4개 동시 실행"
        item.confounders = "캐시 상태"
        item.observed = now
        item.basis = .measurement
        return item
    }

    private func study(_ report: ExpertReport) -> PrincipleStudy {
        var study = PrincipleStudy(projectID: target.projectID)
        study.problem = PrincipleProblem(domain: target.domain, goal: "검토 통과 처리량", target: target.project,
            revision: target.fingerprint, environment: target.environment, baseline: "4", objective: "6", unit: "건/시간",
            period: "1시간", constraints: "공개 사본", exclusions: "파일 충돌", reportID: report.id)
        study.cases = [observation(1), observation(2), observation(3, outcome: .neutral)]
        study.hypothesis = PrincipleEngine.suggest(study)
        study.hypothesis.author = "Editor"
        study.hypothesis.reviewer = "Reviewer"
        study.hypothesis.differences = "없음"
        return study
    }

    private func assess(_ study: PrincipleStudy, _ report: ExpertReport?, unavailable: Set<UUID> = []) -> PrincipleAssessment {
        PrincipleEngine.assess(study, report: report, unavailable: unavailable, at: now)
    }

    @Test func trialIsDeterministicAndRemainsSeparateFromExpertVerdict() {
        let report = report()
        var study = study(report)
        let result = assess(study, report)
        #expect(result.decision == .trial)
        #expect(assess(study, report) == result)
        #expect(result.independent == 3)
        #expect(study.hypothesis.alternative.contains("캐시 상태"))
        #expect(study.hypothesis.alternative.contains("모델 한도"))
        #expect(study.hypothesis.failure.contains("공유 파일"))
        study.hypothesis.declined = true
        #expect(assess(study, report).decision == .hold)
        #expect(report.verdict == .satisfied)
    }

    @Test func requiredFailurePrecedesMissingAndDifferentConditions() {
        let failed = report(.fail)
        var study = study(failed)
        study.hypothesis.differences = "다른 모델"
        study.cases = []
        #expect(assess(study, failed).decision == .hold)
        #expect(assess(study, nil).decision == .insufficient)
    }

    @Test func sameOriginCannotManufactureIndependentObservations() {
        let report = report()
        var study = study(report)
        let original = study.cases[0]
        study.cases[1].lineage = original.lineage
        #expect(assess(study, report).independent == 2)
        #expect(assess(study, report).decision == .insufficient)
        study.cases[1].lineage = "다른 이름"
        study.cases[1].reference = original.reference
        #expect(assess(study, report).decision == .insufficient)
    }

    @Test func proxyMetricAndUnverifiedSummariesCannotSupportThroughput() {
        let report = report()
        var study = study(report)
        study.cases[0].result = "RPC 세션 8개 유지 성공"
        #expect(assess(study, report).decision == .insufficient)
        study.cases[0].result = "6건/시간"
        study.hypothesis.action = "다른 작업으로 대체"
        #expect(assess(study, report).decision == .insufficient)
        study.hypothesis.action = study.cases[0].action
        study.cases[0].basis = .hypothesis
        #expect(assess(study, report).decision == .insufficient)
        #expect(!PrincipleEngine.suggest(study).supporting.contains(study.cases[0].id))
    }

    @Test func ambiguityPrecedesTransferAndRejectionCannotBeHidden() {
        let report = report()
        var study = study(report)
        study.hypothesis.differences = "검토 여력 부족"
        #expect(assess(study, report).decision == .revise)
        #expect(assess(study, report, unavailable: [study.cases[0].id]).decision == .insufficient)
        study.hypothesis.differences = "없음"
        study.cases[2].conditions = "독립 파일"
        #expect(assess(study, report).decision == .revise)
        study.hypothesis.opposing = []
        #expect(assess(study, report).decision == .insufficient)
    }

    @Test func reviewRequiresDistinctPeopleAndObservationsAtAssessmentTime() {
        let report = report()
        var study = study(report)
        study.hypothesis.reviewer = "  EDITOR\n"
        #expect(assess(study, report).decision == .insufficient)
        study.hypothesis.reviewer = "Reviewer"
        study.cases[1].observed = now.addingTimeInterval(1)
        #expect(assess(study, report).decision == .insufficient)
    }

    @Test func cannotReuseAStaleOrMismatchedExpertPass() {
        let pass = report()
        var study = study(pass)
        let later = now.addingTimeInterval(25 * 3600)
        #expect(PrincipleEngine.assess(study, report: pass, unavailable: [], at: later).decision == .insufficient)
        #expect(assess(study, report()).decision == .insufficient)
        study.problem.revision = target.commit
        #expect(assess(study, pass).decision == .insufficient)
        study.problem.revision = target.fingerprint
        study.projectID = "other"
        #expect(assess(study, pass).decision == .insufficient)
        study.projectID = target.projectID
        var rules = pass.rules
        rules.rules.removeLast()
        let incomplete = report(rules: rules)
        study.problem.reportID = incomplete.id
        #expect(incomplete.verdict == .satisfied)
        #expect(assess(study, incomplete).decision == .insufficient)
    }
}
