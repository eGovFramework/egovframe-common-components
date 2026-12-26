import Foundation
import Testing
@testable import MaruWorkbench

struct ExpertEngineTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let release = ExpertEngine.rules(.release)

    private func target(_ domain: ExpertDomain = .release, projectID: String = "project-a",
                        commit: String = "abc123", build: String = "42", environment: String = "prod") -> ExpertTarget {
        ExpertTarget(domain: domain, project: "Example", projectID: projectID, commit: commit,
                     build: build, environment: environment)
    }

    private func fact(_ id: String, _ state: ExpertState = .pass, age: TimeInterval = 0,
                      for subject: ExpertTarget? = nil) -> ExpertFact {
        ExpertFact(target: subject ?? target(), ruleID: id, state: state,
                   observed: state.rawValue, date: now.addingTimeInterval(-age))
    }

    private func decide(_ facts: [ExpertFact], using rules: ExpertRules? = nil) -> ExpertReport {
        ExpertEngine.evaluate(target: target(), rules: rules ?? release, facts: facts, at: now)
    }

    @Test func failureWinsWithoutHidingMissingOrConflictingChecks() {
        let report = decide([fact("signature", .fail), fact("tests"), fact("tests", .fail)])
        #expect(report.verdict == .blocked)
        #expect(report.findings.map(\.state) == [.fail, .unknown, .unknown])
        #expect(report.findings[1].reason.contains("충돌"))
        #expect(report.findings[2].facts.isEmpty)
        let disputed = decide([fact("signature"), fact("tests", .fail), fact("tests"), fact("recovery")])
        #expect(disputed.verdict == .insufficient)
    }

    @Test func foreignEvidenceCannotBlockPassOrLeakIntoHistory() {
        let foreign = [target(projectID: "project-b"), target(commit: "other"), target(build: "41"),
                       target(environment: "stage"), target(.development)]
        for other in foreign {
            let facts = [fact("signature"), fact("tests", for: other), fact("recovery")]
            let report = decide(facts)
            #expect(report.verdict == .insufficient)
            #expect(report.findings[1].facts.isEmpty)
            let accepted = decide(facts + [fact("tests"), fact("tests", .fail, for: other)])
            #expect(accepted.verdict == .ready)
            #expect(accepted.findings[1].facts == [fact("tests")])
        }
    }

    @Test func expiredFutureAndUnavailableInputsCannotAuthorizeRelease() {
        var rules = release
        rules.rules[1].hours = 1
        let others = [fact("signature"), fact("recovery")]
        for excluded in [fact("tests", age: 3601), fact("tests", .fail, age: 3601),
                         fact("tests", age: -1), fact("tests", .unknown)] {
            let report = decide(others + [excluded], using: rules)
            #expect(report.verdict == .insufficient)
            #expect(report.findings[1].state == .unknown)
        }
        let refreshed = others + [fact("tests", .fail, age: 3601), fact("tests", age: 3600)]
        #expect(decide(refreshed, using: rules).verdict == .ready)
    }

    @Test func historicalPreviewUsesOriginalObservationTimeAndLeavesOriginalDecisionIntact() {
        var rules = release
        rules.rules[1].hours = 1
        var tests = fact("tests", age: 7200)
        tests.reference = ExpertReference(sourceID: UUID(), documentID: UUID(), revision: "v1", offset: 18, location: "3행")
        let facts = [fact("signature"), tests, fact("recovery")]
        let original = decide(facts, using: rules)
        var changed = rules
        changed.version += 1
        changed.rules[1].hours = 3
        let preview = ExpertEngine.preview(report: original, rules: changed, at: now)
        #expect(original.verdict == .insufficient)
        #expect(preview.verdict == .ready)
        #expect(preview.previous == original.id)
        #expect(preview.rules == changed)
        #expect(preview.findings == decide(facts, using: changed).findings)
        #expect(preview.findings[1].facts == [tests])
        let later = ExpertEngine.preview(report: original, rules: changed, at: now.addingTimeInterval(3601))
        #expect(later.verdict == .insufficient)
    }

    @Test func optionalResultsAreVisibleButCannotDecideOnTheirOwn() {
        var rules = release
        rules.rules[0].required = false
        let facts = [fact("signature", .fail), fact("tests"), fact("recovery")]
        let ready = decide(facts, using: rules)
        #expect(ready.verdict == .ready)
        #expect(ready.findings[0].state == .fail)
        for index in rules.rules.indices { rules.rules[index].required = false }
        #expect(decide(facts, using: rules).verdict == .insufficient)
        #expect(throws: (any Error).self) { try ExpertEngine.validate(rules) }
        rules.rules.removeAll()
        #expect(decide(facts, using: rules).verdict == .insufficient)
    }

    @Test func onlyReleaseCanReturnReady() throws {
        for domain in ExpertDomain.allCases {
            let subject = target(domain)
            let rules = ExpertEngine.rules(domain)
            try ExpertEngine.validate(rules)
            let facts = rules.rules.map { fact($0.id, for: subject) }
            let report = ExpertEngine.evaluate(target: subject, rules: rules, facts: facts, at: now)
            let expected: ExpertVerdict = domain == .release ? .ready : .satisfied
            #expect(report.verdict == expected)
            if domain != .release {
                let wrongDomain = rules.rules.map { fact($0.id) }
                #expect(decide(wrongDomain, using: rules).verdict == .insufficient)
            }
        }
    }

    @Test func publicationOnlyAllowsBoundedLifetimesAndRequiredFlags() throws {
        var valid = release
        valid.rules[0].hours = 1
        valid.rules[1].hours = 8760
        valid.rules[2].required = false
        try ExpertEngine.validate(valid)
        let mutations: [(inout ExpertRules) -> Void] = [
            { $0.rules[0].hours = 0 }, { $0.rules[2].hours = 8761 }, { $0.version = 0 },
            { $0.rules.swapAt(0, 1) }, { $0.rules.removeLast() }, { $0.rules[0] = $0.rules[1] },
            { $0.rules[0] = ExpertRule(id: "signature", title: "앱 서명", expected: "항상 통과", action: "생략") }
        ]
        for mutate in mutations {
            var invalid = valid
            mutate(&invalid)
            #expect(throws: (any Error).self) { try ExpertEngine.validate(invalid) }
        }
    }
}
