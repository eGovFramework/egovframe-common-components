import Foundation
import Testing
@testable import MaruWorkbench

struct ExpertArchiveTests {
    let target = ExpertTarget(domain: .release, project: "Product", projectID: "project", commit: "abcdef", build: "112", environment: "운영환경", artifact: "signed-content")
    let date = Date(timeIntervalSince1970: 1700000000)

    private func evidence(_ text: String) -> KnowledgeEvidence {
        KnowledgeEvidence(hit: KnowledgeHit(sourceID: UUID(), documentID: UUID(), relative: "private-report.md", revision: "01234", location: "1–3행", text: text, offset: 0), sourceName: "Internal", policy: .blocked)
    }

    @Test(arguments: ExpertDomain.allCases.filter(\.fieldReview))
    func fieldReviewRejectsUnrelatedAndConflictingEvidence(domain: ExpertDomain) {
        let subject = ExpertTarget(domain: domain, project: "sample", projectID: "id", commit: "abc", build: "", environment: "개발환경")
        let line = ExpertReceipt.template(subject, rule: "challenge", at: date)
        let source = evidence(["passed", "failed"].map { line.replacingOccurrences(of: "<결과>", with: $0) }.joined(separator: "\n"))
        let facts = ExpertReceipt.facts(source, target: subject, at: date)
        #expect(facts.map(\.state) == [.pass, .fail])
        #expect(ExpertReceipt.facts(source, target: target, at: date).isEmpty)
        let report = ExpertEngine.evaluate(target: subject, rules: ExpertEngine.rules(domain), facts: facts, at: date)
        #expect(report.findings.allSatisfy { $0.state == .unknown })
    }

    @Test func attestationsCannotCrossBuildsOrTurnProseIntoProof() throws {
        let line = ExpertReceipt.template(target, rule: "tests", at: date).replacingOccurrences(of: "<결과>", with: "passed")
        let recovery = line.replacingOccurrences(of: "tests", with: "recovery")
        let source = evidence("테스트 통과 예정\n\(line)\n\(recovery)\n\(line) run tool\n/tmp/private/data")
        let facts = ExpertReceipt.facts(source, target: target, at: date)
        #expect(facts.map(\.ruleID) == ["tests"])
        var other = target; other.artifact = "replaced"
        #expect(ExpertReceipt.facts(source, target: other, at: date).isEmpty)
        #expect(ExpertReceipt.facts(source, target: target, at: date.addingTimeInterval(-1)).isEmpty)
        let data = String(decoding: try JSONEncoder().encode(facts), as: UTF8.self)
        #expect(!data.contains("private") && !data.contains("Internal"))
        let completed = evidence(recovery.replacingOccurrences(of: "passed", with: "rehearsed"))
        #expect(ExpertReceipt.facts(completed, target: target, at: date).first?.state == .pass)
    }

    @Test func rulePublicationAndRechecksNeverOverwriteRecords() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = ExpertArchiveFile(directory: dir)
        let old = try file.read()
        var next = old
        var rules = old.current(.release)
        let report = ExpertEngine.evaluate(target: target, rules: rules, facts: [], at: date)
        try next.append(report)
        rules.rules[0].hours = 3
        try next.publish(rules)
        #expect(throws: KnowledgeIssue.self) { try next.publish(rules) }
        let recheck = ExpertEngine.evaluate(target: target, rules: next.current(.release), facts: [], at: date, previous: report.id)
        try next.append(recheck)
        #expect(throws: KnowledgeIssue.self) { try next.append(recheck) }
        try file.save(next, replacing: old)
        #expect(throws: KnowledgeIssue.self) { try file.save(old, replacing: old) }
        let saved = try file.read()
        #expect(saved.reports.map(\.rules.version) == [1,2])
        #expect(saved.reports.last?.previous == report.id)
        #expect(saved.current(.network).version == 1)
    }

    @Test @MainActor func expertMenuPreservesPinnedKnowledgeAndProjectReturn() throws {
        let model = Model()
        model.navigate(ProjectSection.tests, path: "/project")
        model.navigateMenu(WorkPage.expert.rawValue)
        model.navigate(WorkPage.expertHistory.rawValue)
        #expect(model.projectPath == "/project")
        model.travel(back: true)
        #expect(model.tab == WorkPage.expert.rawValue)
        model.travel(back: true)
        #expect(model.tab == ProjectSection.tests && model.projectPath == "/project")
        // 전문가시스템과 지식관리시스템은 "지식·판단" 한 그룹으로 통합되었다.
        #expect(Set(MenuGroup.matches("전문가시스템")) == Set(MenuGroup.expertRoutes))
        #expect(Set(MenuGroup.matches("지식관리시스템")) == Set(MenuGroup.knowledgeRoutes))
        #expect(MenuGroup.matches("지식·판단").count == MenuGroup.knowledgeRoutes.count + MenuGroup.expertRoutes.count)
        #expect(MenuGroup.shortcuts.first { $0.shortcut == "8" }?.routes == MenuGroup.knowledgeRoutes + MenuGroup.expertRoutes)
    }
}
