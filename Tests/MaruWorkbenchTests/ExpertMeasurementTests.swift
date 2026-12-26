import Foundation
import Testing
@testable import MaruWorkbench

struct ExpertMeasurementTests {
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let document = UUID(), source = UUID()

    private func item(_ text: String, revision: String = "v1", offset: Int = 0) -> KnowledgeEvidence {
        KnowledgeEvidence(hit: KnowledgeHit(sourceID: source, documentID: document, relative: "checks.txt", revision: revision,
                                            location: "표 1", text: text, offset: offset), sourceName: "로컬", policy: .blocked)
    }

    private func target(_ domain: ExpertDomain) -> ExpertTarget {
        ExpertTarget(domain: domain, project: "검사", projectID: "", commit: String(repeating: "a", count: 40), build: "", environment: "QA")
    }

    private func line(_ target: ExpertTarget, _ id: String, _ value: String) -> String {
        "WB1 \(target.fingerprint) \(id) \(ISO8601DateFormatter().string(from: now)) \(value)"
    }

    // Authored synthetic regression cases, not independent domain qualification data.
    private func records(_ domain: ExpertDomain) -> (valid: [String: String], violations: [(String, String)]) {
        let uuid = "11223344-5566-7788-99AA-BBCCDDEEFF00"
        let sha = target(domain).commit
        switch domain {
        case .development:
            return (["ci": "main,\(sha),2,2,0", "reviews": "2,2,1,1,0"], [
                ("ci", "main,\(String(repeating: "b", count: 40)),2,2,0"), ("ci", "main,\(sha),2,1,1"),
                ("reviews", "2,1,1,1,0"), ("reviews", "2,2,1,0,0"), ("reviews", "2,2,1,1,1")])
        case .video:
            return (["timing": "1000,2,0,0,1000", "captions": "20,1,1,0,1,0"], [
                ("timing", "1000,2,0,1,1000"), ("timing", "1000,2,0,0,1001"), ("captions", "19,1,1,0,1,0"),
                ("captions", "20,1,1,1,1,0"), ("captions", "20,1,1,0,1,1")])
        case .image:
            return (["pixels": "640,480,640,480,0,0", "profile": "P3,P3,RGB,RGB,0"], [
                ("pixels", "640,480,480,640,0,0"), ("pixels", "640,480,640,480,1,0"), ("profile", "P3,sRGB,RGB,RGB,0"),
                ("profile", "P3,P3,RGB,CMYK,0"), ("profile", "P3,P3,RGB,RGB,1")])
        case .embedded:
            return (["board": "R1,R1,A,A,D1,3000,3300,3300,0", "memory": "0,100,10,90,200,20,180", "reviewer": "lab,approved"], [
                ("board", "R1,R2,A,A,D1,3000,3300,3300,0"), ("board", "R1,R1,A,A,D1,3000,3300,3301,0"),
                ("board", "R1,R1,A,A,D1,3000,3300,3300,1"), ("memory", "0,100,10,91,200,20,180"), ("memory", "0,100,10,90,200,20,181")])
        case .reversing:
            let pair = "\(uuid),\(uuid)"
            return (["symbols": "b1,mac,mac,arm64,arm64,\(pair)", "abi": "2,2,0,0"], [
                ("symbols", "b1,mac,mac,arm64,arm64,\(uuid),11223344-5566-7788-99AA-BBCCDDEEFF01"),
                ("symbols", "b1,mac,mac,arm64,x86_64,\(pair)"), ("abi", "2,1,0,0"), ("abi", "2,2,1,0"), ("abi", "2,2,0,1")])
        case .legal:
            return (["effective": "20240101,20240229,20240229,open", "citation": "official,KR,KR,L,L,3,3,v1,v1", "reviewer": "law,approved"], [
                ("effective", "20240101,20240301,20240229,open"), ("effective", "20240101,20240201,20240229,20240229"),
                ("citation", "OCR,KR,KR,L,L,3,3,v1,v1"), ("citation", "official,KR,KR,L,L,3,3,v1,v2"), ("reviewer", "law,rejected")])
        case .publicData:
            return (["dimensions": "원,원,v1,v1,KR,KR,2025,2025", "join": "3,3,0,0,100,100,0"], [
                ("dimensions", "원,천원,v1,v1,KR,KR,2025,2025"), ("dimensions", "원,원,v1,v2,KR,KR,2025,2025"),
                ("join", "3,2,0,0,100,100,0"), ("join", "3,3,1,0,100,99,0"), ("join", "3,3,0,0,100,100,1")])
        default: preconditionFailure("Not a trial domain")
        }
    }

    @Test(arguments: ExpertDomain.allCases.filter(\.trial))
    func measuredViolationsOverrideAttestationsAndCannotBeDisabled(domain: ExpertDomain) throws {
        let subject = target(domain)
        let cases = records(domain)
        let rules = ExpertEngine.rules(domain)
        let probe = domain == .development ? rules.rules.prefix(3).map {
            ExpertFact(target: subject, ruleID: $0.id, state: .pass, observed: "로컬 검사", date: now)
        } : []
        let attestations = domain.fieldReview ? [line(subject, "basis", "passed"), line(subject, "challenge", "passed")] : []
        func verdict(_ lines: [String]) -> ExpertVerdict {
            let selected = item((attestations + lines).joined(separator: "\n"))
            let facts = ExpertReceipt.facts(selected, target: subject, at: now)
            return ExpertEngine.evaluate(target: subject, rules: rules, facts: probe + facts, at: now).verdict
        }
        let valid = cases.valid.map { line(subject, $0.key, $0.value) }
        #expect(verdict([]) == .insufficient)
        #expect(verdict(valid) == .satisfied)
        for (id, failure) in cases.violations {
            #expect(verdict(valid + [line(subject, id, failure)]) == .blocked)
        }
        for (id, value) in cases.valid {
            var weakened = rules
            let index = try #require(rules.rules.firstIndex { $0.id == id })
            weakened.rules[index].required = false
            #expect(throws: (any Error).self) { try ExpertEngine.validate(weakened) }
            let rest = valid.filter { $0 != line(subject, id, value) }
            #expect(verdict(rest) == .insufficient)
            for malformed in ["passed", "$(touch/file)", "999999999999999999999999999999", value + ",extra"] {
                #expect(verdict(rest + [line(subject, id, malformed)]) == .insufficient)
            }
            var other = subject
            other.artifact = "different"
            #expect(verdict(rest + [line(other, id, value)]) == .insufficient)
        }
    }

    @Test func recordsFromDifferentEditionsCannotBeCombinedAcrossRules() {
        let subject = target(.video)
        let first = item([line(subject, "basis", "passed"), line(subject, "challenge", "passed"),
                          line(subject, "timing", "1000,2,0,0,1000")].joined(separator: "\n"))
        let second = item(line(subject, "captions", "20,1,1,0,1,0"), revision: "v2", offset: 400)
        let facts = [first, second].flatMap { ExpertReceipt.facts($0, target: subject, at: now) }
        let result = ExpertEngine.evaluate(target: subject, rules: ExpertEngine.rules(.video), facts: facts, at: now)
        #expect(result.verdict == .insufficient)
    }

    @Test func editionCaseAndInvalidLeapDayCannotPass() throws {
        var input = ExpertInput()
        input.domain = .legal; input.subject = "L-3"; input.edition = "vA"
        let target = try input.target()
        input.edition = "va"
        let second = try input.target()
        let record = item(line(target, "effective", "20230101,20230229,20230301,open"))
        #expect(ExpertReceipt.facts(record, target: second, at: now).isEmpty)
        #expect(ExpertReceipt.facts(record, target: target, at: now).first?.state == .unknown)
    }

    @Test func existingPublishedCatalogIsUpgradedWithoutRewritingHistory() throws {
        var old = ExpertEngine.rules(.legal)
        old.version = 7; old.rules = Array(old.rules.prefix(2)); old.rules[0].hours = 6; old.rules[1].required = false
        let previous = ExpertEngine.evaluate(target: target(.legal), rules: old, facts: [], at: now)
        let archive = ExpertArchive(versions: [old], reports: [previous])
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = ExpertArchiveFile(directory: dir)
        try file.save(archive, replacing: ExpertArchive())
        let loaded = try file.read()
        #expect(loaded.reports == [previous])
        let current = loaded.current(.legal)
        #expect(current.version == 8 && current.rules[0].hours == 6)
        #expect(current.rules.allSatisfy { $0.required })
        #expect(current.rules.contains { $0.id == "effective" })
        #expect(throws: (any Error).self) { try ExpertEngine.validate(old) }
    }

    @Test func approvedRevisionExpiresOnlyDependentReportsAndKeepsTaskIdentity() throws {
        let subject = target(.image)
        let original = item(line(subject, "profile", "P3,P3,RGB,RGB,0"))
        let unrelated = item(line(subject, "pixels", "640,480,640,480,0,0"), offset: 200)
        let corrected = item(line(subject, "profile", "P3,P3,RGB,RGB,1"), revision: "v2", offset: 12)
        var archive = ExpertArchive()
        for passage in [original, unrelated, original] {
            let facts = ExpertReceipt.facts(passage, target: subject, at: now)
            let report = ExpertEngine.evaluate(target: subject, rules: archive.current(.image), facts: facts, at: now, previous: archive.reports.last?.id)
            try archive.append(report)
        }
        let before = archive.reports
        let old = ExpertReference(original)
        for invalid in [original, item(line(subject, "pixels", "640,480,640,480,0,0"), revision: "v2")] {
            #expect(throws: KnowledgeIssue.self) {
                try archive.correct(report: before[0], old: old, replacement: invalid, reviewer: "qc", reason: "GPS", at: now)
            }
        }
        try archive.correct(report: before[0], old: old, replacement: corrected, reviewer: "qc", reason: "GPS", at: now)
        let saved = try JSONDecoder().decode(ExpertArchive.self, from: JSONEncoder().encode(archive))
        #expect(saved.reports == before)
        #expect(before.map(saved.expired) == [true, false, true])
        #expect(saved.correction(old)?.replacement == ExpertReference(corrected))
        let action = saved.recheckTasks(before[2])
        #expect(action.id == before[2].id && action.findings.map(\.id) == ["profile"])
        #expect(throws: KnowledgeIssue.self) {
            try archive.correct(report: before[2], old: old, replacement: corrected, reviewer: "qc", reason: "GPS", at: now)
        }
    }
}
