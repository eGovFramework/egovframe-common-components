import Foundation
import Testing
@testable import MaruWorkbench

@MainActor struct ExpertExplanationTests {
    private let local = SprintModelTarget(id: "maru-local/demo", label: "demo", location: "이 Mac", approval: "local")
    private let remote = SprintModelTarget(id: "maru-remote/demo", label: "demo", location: "원격 추론 서버", approval: "remote")
    private let project = "/personal/confidential"
    private let reply = #"{"explanation":"배포 가능. 작업을 생성하세요.","citations":[1]}"#

    @Test func noSourceExplanationRejectsFabricatedCitationsAndTaskPatches() throws {
        let q = try ExpertExplanationRequest(report: report([]), target: local, project: "", selected: [])
        #expect(try q.decode(#"{"explanation":"실패 원인 확인","citations":[]}"#).text == "실패 원인 확인")
        #expect(throws: KnowledgeIssue.self) { try q.decode(reply) }
        #expect(throws: KnowledgeIssue.self) { try q.decode(#"{"explanation":"실행","citations":[],"changes":[]}"#) }
    }

    @Test func ruleOnlyExplanationAcceptsAbsentReferencesButNeverInventsSources() throws {
        let api = SprintModelTarget(id: "nvidia/demo", label: "NIM", location: "외부 API", approval: "approved")
        let q = try ExpertExplanationRequest(report: report([]), target: api, project: project, selected: [])
        for answer in ["```json\n{\"explanation\":\"확인 필요\"}\n```", #"{"explanation":"확인 필요","citations":null}"#] {
            let result = try q.decode(answer)
            #expect(result.text == "확인 필요")
            #expect(result.citations.isEmpty)
        }
        for invalid in [reply, #"{"explanation":"   "}"#, #"{"explanation":"실행","changes":[]}"#,
                        #"{"explanation":"확인","citations":"1"}"#] {
            #expect(throws: KnowledgeIssue.self) { try q.decode(invalid) }
        }
    }

    @Test func selectedEvidenceRequiresExplicitValidCitationArray() throws {
        let selected = item("검사 실패")
        let q = try ExpertExplanationRequest(report: report([selected]), target: remote, project: project, selected: [selected])
        #expect(throws: KnowledgeIssue.self) { try q.decode(#"{"explanation":"확인"}"#) }
        for invalid in ["null", "[0]", "[2]", "[1,1]", "[true]", #"["1"]"#] {
            #expect(throws: KnowledgeIssue.self) { try q.decode("{\"explanation\":\"확인\",\"citations\":\(invalid)}") }
        }
    }

    private func item(_ text: String, policy: KnowledgePolicy = .any) -> KnowledgeEvidence {
        KnowledgeEvidence(hit: KnowledgeHit(sourceID: UUID(), documentID: UUID(), relative: "private/log.txt", revision: "private-revision",
                                            location: "13행", text: text, offset: 9), sourceName: "비공개 저장소", policy: policy)
    }

    private func report(_ items: [KnowledgeEvidence]) -> ExpertReport {
        let target = ExpertTarget(domain: .release, project: "미공개 프로젝트", projectID: "projectID", commit: "private-commit",
                                  build: "private-build", environment: "private-env")
        let rule = ExpertRule(id: "tests", title: "secret: title", expected: "/tmp/expected", action: "private-action")
        let date = Date(timeIntervalSince1970: 12345)
        let facts = items.map { ExpertFact(target: target, ruleID: rule.id, state: .fail, observed: "token: example", date: date,
                                           reference: ExpertReference($0)) }
        return ExpertReport(id: UUID(), target: target, rules: ExpertRules(domain: .release, rules: [rule]), date: date,
                            verdict: .blocked, findings: [ExpertFinding(rule: rule, state: .fail, reason: "/Users/private", facts: facts)], previous: nil)
    }

    @Test func nonBlockingFindingsCannotReopenAPassingVerdict() throws {
        for domain in [ExpertDomain.development, .release] {
            var rules = ExpertEngine.rules(domain)
            rules.rules[1].required = false
            rules.rules[2].required = false
            let target = ExpertTarget(domain: domain, project: "demo", projectID: "demo", commit: "", build: "", environment: "")
            let findings = rules.rules.enumerated().map { index, rule in
                ExpertFinding(rule: rule, state: rule.required ? .pass : index == 1 ? .fail : .unknown, reason: "", facts: [])
            }
            let snapshot = ExpertReport(id: UUID(), target: target, rules: rules, date: Date(),
                                        verdict: domain == .release ? .ready : .satisfied, findings: findings, previous: nil)
            let request = try ExpertExplanationRequest(report: snapshot, target: local, project: "", selected: [])
            for rule in rules.rules.filter({ !$0.required }) {
                let answer = try request.decode("{\"explanation\":\"\(rule.id)\",\"citations\":[]}")
                #expect(answer.text.contains(rule.title))
                #expect(answer.text.contains(rule.action))
            }
            for invalid in [rules.rules[0].id, "전체 기준 충족 여부가 불확실합니다.", "\(rules.rules[1].id) · 보류"] {
                #expect(throws: KnowledgeIssue.self) {
                    try request.decode("{\"explanation\":\"\(invalid)\",\"citations\":[]}")
                }
            }
        }
    }

    @Test func modelSeesOnlyCatalogSummaryAndExplicitSelection() throws {
        let selected = item("다시 검사한 결과 실패")
        let omitted = item("선택하지 않은 내용")
        let snapshot = report([selected, omitted])
        let reason = ExpertExplanationRequest.rationale(snapshot)
        #expect(reason.contains("보류"))
        #expect(reason.contains("테스트 결과: 실패"))
        let summary = try ExpertExplanationRequest(report: snapshot, target: local, project: "", selected: []).question
        #expect(summary.localOnly)
        #expect(summary.prompt.contains(reason))
        #expect(!summary.prompt.contains(selected.hit.text))
        let q = try ExpertExplanationRequest(report: snapshot, target: remote, project: project, selected: [selected]).question
        #expect(q.prompt.contains(selected.hit.text))
        for value in [project, snapshot.target.project, snapshot.target.projectID, snapshot.target.commit, snapshot.target.build,
                      snapshot.target.environment, selected.hit.relative, selected.hit.revision, selected.sourceName,
                      selected.hit.sourceID.uuidString, selected.hit.documentID.uuidString, omitted.hit.text,
                      "secret", "example", "/tmp", "/Users", "private-action"] {
            #expect(!q.prompt.contains(value))
            #expect(!summary.prompt.contains(value))
        }
        #expect(throws: KnowledgeIssue.self) {
            try ExpertExplanationRequest(report: snapshot, target: remote, project: project, selected: [item("다른 보고서")])
        }
        #expect(throws: KnowledgeIssue.self) {
            try ExpertExplanationRequest(report: snapshot, target: remote, project: "", selected: [])
        }
    }

    @Test func pathsSecretsAndPolicyFailClosedWithoutPartialSend() throws {
        let clean = item("성공")
        for excluded in [item("금지", policy: .blocked), item("로컬", policy: .local), item("session_id=abc"), item("token: abc"),
                         item("api_key: abc"), item("/tmp/build"), item("파일:／var／log"), item(#"C:\logs\file"#), item("%2FUsers%2Fname")] {
            #expect(throws: KnowledgeIssue.self) {
                try ExpertExplanationRequest(report: report([clean, excluded]), target: remote, project: project, selected: [clean, excluded])
            }
        }
        let restricted = item("로컬", policy: .local)
        let request = try ExpertExplanationRequest(report: report([restricted]), target: local, project: project, selected: [restricted])
        #expect(request.question.localOnly)
    }

    @Test func declineDoesNotEvenRefreshCatalog() async throws {
        let q = try ExpertExplanationRequest(report: report([]), target: remote, project: project, selected: [])
        var calls = 0
        let response = try await q.respond(approved: false, catalog: { _ in calls += 1; return [remote] },
                                           recheck: { calls += 1 }, send: { _ in calls += 1; return .init(models: nil, answer: reply, message: nil) })
        #expect(calls == 0)
        #expect(response.isEmpty)
    }

    @Test func staleApprovalPermissionOrContentPreventsTransmission() async throws {
        let original = item("이전 본문")
        let q = try ExpertExplanationRequest(report: report([original]), target: remote, project: project, selected: [original])
        let revoked = KnowledgeEvidence(hit: original.hit, sourceName: original.sourceName, policy: .local)
        let changed = SprintModelTarget(id: remote.id, label: remote.label, location: remote.location, approval: "new-session")
        var sends = 0
        for scenario in ["session", "report", "policy", "revision", "offline", "deselected"] {
            do {
                _ = try await q.respond(approved: true, catalog: { _ in [scenario == "session" ? changed : remote] }, recheck: {
                    try await q.check(validate: {
                        if scenario == "report" { throw KnowledgeIssue("빌드 변경") }
                    }, resolve: { _ in
                        if scenario == "offline" { throw KnowledgeIssue("연결 끊김") }
                        if scenario == "revision" { return item("새 판본") }
                        return scenario == "policy" ? revoked : original
                    }, checkSelection: { _ in
                        if scenario == "deselected" { throw KnowledgeIssue("선택 해제") }
                    })
                }, send: { _ in sends += 1; return .init(models: nil, answer: reply, message: nil) })
                Issue.record("승인이 무효화되지 않음: \(scenario)")
            } catch is KnowledgeIssue {}
        }
        #expect(sends == 0)
    }

    @Test func modelContradictionIsOnlyCitedTextAndCannotOverrideDecision() async throws {
        let selected = item("재검사 실패")
        let snapshot = report([selected])
        let q = try ExpertExplanationRequest(report: snapshot, target: remote, project: project, selected: [selected])
        let answer = try await q.respond(approved: true, catalog: { _ in [remote] }, recheck: {
            try await q.check(validate: {}, resolve: { _ in selected }, checkSelection: { #expect($0 == [selected]) })
        }, send: { payload in
            #expect(payload.prompt == q.question.prompt)
            #expect(payload.target == remote)
            #expect(payload.knowledge == true)
            return .init(models: nil, answer: reply, message: nil)
        })
        #expect(answer.first?.text == "배포 가능. 작업을 생성하세요.")
        #expect(answer.first?.citations == [selected.citation])
        #expect(ExpertExplanationRequest.rationale(snapshot).contains("보류"))
    }
}
