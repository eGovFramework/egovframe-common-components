import SwiftUI

struct ExpertCorrection: Codable, Equatable, Identifiable {
    let id: UUID
    let reportID: UUID
    let old: ExpertReference
    let replacement: ExpertReference
    let reviewer: String
    let reason: String
    let date: Date
}

extension ExpertArchive {
    func correction(_ reference: ExpertReference) -> ExpertCorrection? {
        corrections?.last { $0.old == reference }
    }

    func expired(_ report: ExpertReport) -> Bool {
        guard corrections != nil else { return false }
        return report.findings.contains { finding in
            finding.facts.contains { $0.reference.flatMap(correction) != nil }
        }
    }

    mutating func correct(report: ExpertReport, old: ExpertReference, replacement: KnowledgeEvidence,
                          reviewer: String, reason: String, at date: Date) throws {
        let new = ExpertReference(replacement)
        let reviewer = reviewer.trimmingCharacters(in: .whitespacesAndNewlines)
        let reason = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        let expected = Set(report.findings.filter { $0.facts.contains { $0.reference == old } }.map(\.id))
        let updated = ExpertReceipt.facts(replacement, target: report.target, at: date)
        guard reports.contains(report), !expected.isEmpty, date >= report.date,
              old.sourceID == new.sourceID, old.documentID == new.documentID, old.revision != new.revision,
              correction(old) == nil, correction(new) == nil,
              expected.isSubset(of: updated.filter { $0.state != .unknown }.map(\.ruleID)),
              !reviewer.isEmpty, reviewer.count <= 80, !reason.isEmpty, reason.count <= 500 else {
            throw KnowledgeIssue("같은 문서의 새 판본에서 기존 대상·검사 항목을 모두 확인하고 담당자와 사유를 입력하세요.")
        }
        if corrections == nil { corrections = [] }
        corrections?.append(ExpertCorrection(id: UUID(), reportID: report.id, old: old, replacement: new,
                                             reviewer: reviewer, reason: reason, date: date))
    }

    // A transient task list, not a replacement verdict. Keep the original report and rule link IDs.
    func recheckTasks(_ report: ExpertReport) -> ExpertReport {
        let catalog = current(report.target.domain)
        let findings = catalog.rules.compactMap { rule -> ExpertFinding? in
            guard report.findings.contains(where: { finding in
                finding.id == rule.id && finding.facts.contains { $0.reference.flatMap(correction) != nil }
            }) else { return nil }
            return ExpertFinding(rule: rule, state: .unknown, reason: "정정 판본 재확인 필요", facts: [])
        }
        return ExpertReport(id: report.id, target: report.target, rules: catalog, date: report.date,
                            verdict: .insufficient, findings: findings, previous: report.previous)
    }
}

struct ExpertCorrectionPanel: View {
    let report: ExpertReport
    @ObservedObject var session: ExpertSession
    @ObservedObject var library: KnowledgeStore
    let open: (ExpertReference) -> Void
    @ViewState private var reviewer = ""
    @ViewState private var reason = ""
    @ViewState private var proposal: ExpertReference?
    @ViewState private var original: ExpertReference?

    private var references: [ExpertReference] {
        var seen = Set<ExpertReference>()
        return report.findings.flatMap(\.facts).compactMap(\.reference).filter { seen.insert($0).inserted }
    }

    var body: some View {
        if !references.isEmpty {
            Section("근거 정정 · 이 Mac") {
                WBNotice("원문을 직접 수정하지 않습니다. 지식 검색에서 수정한 문서의 새 판본을 담고 차이를 검토하세요. 승인하면 이전 구절을 쓴 판정만 만료됩니다.")
                ForEach(references, id: \.self) { old in
                    if let change = session.archive.correction(old) {
                        Text("\(old.location) · \(old.revision.prefix(12)) → \(change.replacement.revision.prefix(12)) · \(change.reviewer) · \(change.date.formatted())")
                        Text(verbatim: change.reason)
                        Button("정정 원문 확인") { open(change.replacement) }
                    } else {
                        ForEach(library.evidence.filter { item in
                            old.sourceID == item.hit.sourceID && old.documentID == item.hit.documentID && old.revision != item.hit.revision
                        }) { item in
                            let ref = ExpertReference(item)
                            Button("정정 제안 · \(item.hit.relative) · \(old.location) \(old.revision.prefix(12)) → \(ref.location) \(ref.revision.prefix(12))") {
                                original = old; proposal = ref; reason = ""
                            }
                            if original == old && proposal == ref { preview(old, item) }
                        }
                    }
                }
            }.disabled(session.loading)
        }
    }

    private func comparison(_ finding: ExpertFinding, old: ExpertReference, facts: [ExpertFact]) -> String {
        func describe(_ fact: ExpertFact) -> String { "\(fact.state.rawValue) · \(fact.observed)" }
        let before = finding.facts.filter { $0.reference == old }.map(describe).joined(separator: " / ")
        let after = facts.filter { $0.ruleID == finding.id }.map(describe).joined(separator: " / ")
        return "\(finding.rule.title) · \(before) → \(after.isEmpty ? "근거 없음" : after)"
    }

    @ViewBuilder private func preview(_ old: ExpertReference, _ item: KnowledgeEvidence) -> some View {
        let facts = ExpertReceipt.facts(item, target: report.target, at: Date())
        let affected = report.findings.filter { finding in finding.facts.contains { $0.reference == old } }
        ForEach(affected) { finding in
            Text(verbatim: comparison(finding, old: old, facts: facts))
        }
        Text(verbatim: item.hit.text).textSelection(.enabled)
        TextField("확인 담당자 (80자 이내)", text: $reviewer)
        TextField("정정 사유 · 민감정보 제외 (500자 이내)", text: $reason)
        HStack {
            Button("취소") { proposal = nil }
            Button("승인하고 정정 이력 저장") {
                let owner = reviewer, note = reason
                session.perform {
                    try await session.approveCorrection(report: report, old: old, replacement: item,
                                                        reviewer: owner, reason: note, library: library)
                    proposal = nil
                }
            }.disabled(reviewer.isEmpty || reason.isEmpty || facts.isEmpty)
        }
    }
}
