import Foundation
import Testing
@testable import MaruWorkbench

struct ManagementTests {
    static func sample() throws -> InstallPlan {
        try JSONDecoder().decode(InstallPlan.self, from: Data(#"""
        {"profile":"personal","token":"private-token","repos":[
          {"id":"maru-workbench","head":"a","remote":"b","status":"로컬 +0 · 원격 +1","update":true,"build":false},
          {"id":"agent-workbench","head":"a","remote":"a","status":"로컬 +0 · 원격 +0","update":false,"build":false}],
         "batches":[{"id":"20260102-134020-123000","status":"일부 성공","summary":"private-output","pending":"uv","undo":false,"retry":["uv"],"owned":[]}],
         "backups":["20260103-104000-000000"],"errors":["chezmoi-dotfiles · origin 불일치"],
         "rows":[{"id":"uv","kind":"CLI","status":"설치 가능","presence":"missing","target":"/private/path","install":true,"remove":false}],
         "selections":[{"id":"20260101-091012-000000","total":1,"missing":["uv"],"skipped":[],"packages":["uv"]}]}
        """#.utf8))
    }

    @Test func failureOrderAndUnknownStates() throws {
        let denied = SettingObservation(value: "거절됨", source: "알림", state: .needsPermission)
        let plan = try Self.sample()
        let result = ManagementAssessment(plan: plan, stale: false, accounts: .denied, notifications: denied, reminders: true,
                                          remoteFailures: 0, remoteUnchecked: 1, backupsKnown: false)
        #expect(result.findings.prefix(3).map(\.id) == [.dotfiles, .accounts, .notification])
        #expect(result.findings.last?.id == .update)
        #expect(result.findings.first?.evidence.contains("origin") == true)
        #expect(result.findings.contains { $0.focus == .batch("20260102-134020-123000") })
        #expect(result.result(.remote) == "재확인 필요")
        let stale = ManagementAssessment(plan: plan, stale: true, accounts: .unknown, notifications: denied, reminders: false,
                                         remoteFailures: 0, remoteUnchecked: 2, backupsKnown: false)
        #expect(stale.findings.isEmpty && stale.checked.isEmpty)
        #expect(stale.result(.configuration) == "재확인 필요")
        #expect(stale.result(.accounts) == "재확인 필요")
    }

    @Test func sourceEvidenceDistinguishesLocalUnlinkedAndFailedFetch() throws {
        let local = try Self.sample()
        #expect(local.sourceCheck.contains("로컬 기록"))
        let json = #"{"profile":"personal","token":"","rows":[],"batches":[],"selections":[],"backups":[],"fetchRequested":true,"observed":100,"unlinked":["chezmoi-dotfiles"],"errors":["maru-workbench · Git 작업 실패"],"repos":[]}"#
        let failed = try JSONDecoder().decode(InstallPlan.self, from: Data(json.utf8))
        #expect(failed.sourceCheck.contains("실패"))
        let result = ManagementAssessment(plan: failed, stale: false, accounts: .unknown, notifications: nil, reminders: false,
                                          remoteFailures: 0, remoteUnchecked: 0, backupsKnown: true)
        #expect(result.findings.first { $0.id == .dotfiles }?.evidence.contains("미연결") == true)
        #expect(result.findings.first { $0.id == .workbench }?.evidence.contains("Git 조회 실패") == true)
        let success = json.replacingOccurrences(of: #""repos":[]"#, with: #""repos":[{"id":"maru-workbench","head":"a","remote":"a","status":"","update":false,"build":true}]"#)
        let fetched = try JSONDecoder().decode(InstallPlan.self, from: Data(success.utf8))
        #expect(fetched.sourceCheck.contains("원격 확인 완료"))
        #expect(!fetched.sourceCheck.contains("갱신하세요"))
    }

    @Test func sprintRegistrationKeepsOnlyTitleAndSafeLink() throws {
        var data = SprintData()
        let check = ManagementCheck.configuration
        let id = try check.register(in: &data)
        let task = try #require(data.tasks.first)
        #expect(task.id == id && task.project.isEmpty && task.title == check.title)
        #expect(task.next.isEmpty && task.criteria.isEmpty && data.blocks.isEmpty)
        #expect(ManagementCheck.resolve(task.externalID ?? "") == check)
        #expect(ManagementCheck.resolve(check.link + "?apply=1") == nil)
        #expect(throws: SprintIssue.self) { try check.register(in: &data) }
        data.tasks[0].status = "완료"
        #expect(throws: SprintIssue.self) { try check.register(in: &data) }
        #expect(data.tasks.count == 1)
        let result = ManagementAssessment(plan: try Self.sample(), stale: false, accounts: .unknown, notifications: nil, reminders: false,
                                          remoteFailures: 0, remoteUnchecked: 2, backupsKnown: true)
        #expect(result.result(check) == "조치 필요")
    }

    @Test func historyUsesLiveReferencesAndDiagnosticsRespectPeriodAndPrivacy() throws {
        let plan = try Self.sample()
        let first = try #require(ManagementEvent.date("20260102-134020-123000"))
        let date = try #require(ManagementEvent.date("20260103-110000"))
        let now = date.addingTimeInterval(3600)
        let change = MacChange(setting: .dock, before: .flag(false), after: .flag(true), result: .verified, checked: first)
        let events = ManagementEvent.recent(plan: plan, apps: ["20260103-110000"], settings: [.init(changes: [change])], observations: [:])
        #expect(events.first?.focus == .app("20260103-110000"))
        #expect(events.contains { $0.source == .setting && $0.explanation.contains("복원할 수 없습니다") })
        #expect(!ManagementEvent.recent(plan: plan, apps: [], settings: [], observations: [:]).contains { $0.source == .app })
        let assessment = ManagementAssessment(plan: plan, stale: false, accounts: .unknown, notifications: nil, reminders: false,
                                              remoteFailures: 0, remoteUnchecked: 1, backupsKnown: true)
        let report = ManagementDiagnostics(assessment: assessment, events: events, inspected: first, launch: 42, generated: now)
        let text = report.preview(days: 1, checks: false, history: true, performance: false)
        #expect(text.contains("일부 성공") && !text.contains("private") && !text.contains("42 ms"))
        #expect(!text.contains("환경 점검") && !text.contains("20260102-134020-123000"))
        let later = ManagementDiagnostics(assessment: assessment, events: events, inspected: first, launch: nil, generated: now.addingTimeInterval(172800))
        #expect(!later.preview(days: 1, checks: true, history: true, performance: false).contains("일부 성공"))
    }
}
