import Foundation
import Testing
@testable import MaruWorkbench

@MainActor
final class FakeIncidentTransport: IncidentRecoveryTransport {
    struct Call {
        let action: String
        let input: [String: Any]
    }

    private(set) var calls: [Call] = []
    private var queue: [String: [Result<String, Error>]] = [:]

    func enqueue(_ action: String, _ json: String) { queue[action, default: []].append(.success(json)) }
    func enqueueFailure(_ action: String) { queue[action, default: []].append(.failure(URLError(.timedOut))) }
    func count(_ action: String) -> Int { calls.filter { $0.action == action }.count }

    func call(_ action: String, _ input: [String: Any]) async throws -> Data {
        calls.append(Call(action: action, input: input))
        guard var list = queue[action], !list.isEmpty else { throw URLError(.cannotConnectToHost) }
        let next = list.removeFirst()
        queue[action] = list
        return Data(try next.get().utf8)
    }
}

/// 첫 호출을 붙잡아 두었다가 나중에 풀어, 이전 요청의 늦은 응답을 재현한다.
@MainActor
final class GatedIncidentTransport: IncidentRecoveryTransport {
    var gate: CheckedContinuation<Void, Never>?
    private var first = true
    private let slow: String
    private let fast: String

    init(slow: String, fast: String) {
        self.slow = slow
        self.fast = fast
    }

    func call(_ action: String, _ input: [String: Any]) async throws -> Data {
        if first {
            first = false
            await withCheckedContinuation { (continuation: CheckedContinuation<Void, Never>) in gate = continuation }
            return Data(slow.utf8)
        }
        return Data(fast.utf8)
    }
}

enum IncidentSample {
    static let offer = IncidentRecoveryOffer(kind: "delivery-retry", route: "ntfy", available: true, reasons: [])

    static func report(_ observed: String = "t", causes: String = "[]") -> String {
        """
        {"observedAt":1,"observedText":"\(observed)","collector":{"lastCheck":1,"lastCheckText":"t","worker":"앱","stale":false},
         "causes":\(causes),"receipts":[],"notes":["n"]}
        """
    }

    static func plan(status: String = "ready", ticket: String = "t1", blockers: String = "[]") -> String {
        """
        {"status":"\(status)","message":"m","kind":"delivery-retry","route":"ntfy","role":"local","ticket":"\(ticket)",
         "revision":"r1","scopeHash":"s1","expiresAt":1800000300,"expiresText":"만료","observedText":"x","count":1,
         "diff":[{"event":"service.error","title":"오류","route":"ntfy","routeText":"ntfy","before":"시도 3회","after":"재시도"}],
         "omitted":0,"blockers":\(blockers),
         "rehearsal":{"target":"알림 전달 실패 1건","change":"c","before":"b","after":"a","recovery":"r"}}
        """
    }

    static func receipt(_ state: String, ticket: String = "t1") -> String {
        """
        {"ticket":"\(ticket)","kind":"delivery-retry","state":"\(state)","stateText":"상태","scopeHash":"s1","createdText":"c",
         "updatedText":"u","expiresText":"e","count":1,"route":"ntfy","message":"m",
         "checks":[{"name":"보류 해제 확인","ok":true,"text":"ok"}]}
        """
    }

    static func outcome(_ status: String, message: String = "ok", receipt: String? = nil, plan: String? = nil) -> String {
        var parts = ["\"status\":\"\(status)\"", "\"message\":\"\(message)\""]
        if let receipt { parts.append("\"receipt\":\(receipt)") }
        if let plan { parts.append("\"plan\":\(plan)") }
        return "{" + parts.joined(separator: ",") + "}"
    }
}

@MainActor
@Suite struct IncidentRecoveryTests {
    private func reviewing(_ fake: FakeIncidentTransport, plan: String = IncidentSample.plan()) async -> IncidentRecoveryModel {
        fake.enqueue("recovery-plan", plan)
        let model = IncidentRecoveryModel(transport: fake)
        await model.review(IncidentSample.offer)
        return model
    }

    @Test func reportKeepsCausesSeparateAndDiagnosisOnlyHasNoRecovery() async throws {
        let causes = """
        [{"id":"quiet.a","category":"quiet","label":"조용함","observedAt":1,"observedText":"t","evidence":["e"],"basis":"b","related":[],
          "recovery":null,"diagnosisOnly":true,"reason":"r"},
         {"id":"delivery.ntfy","category":"delivery","label":"전달","observedAt":1,"observedText":"t","evidence":["e"],"basis":"b",
          "related":["x"],"recovery":{"kind":"delivery-retry","route":"ntfy","available":true,"reasons":[]},"diagnosisOnly":false,"reason":""}]
        """
        let fake = FakeIncidentTransport()
        fake.enqueue("incident-report", IncidentSample.report(causes: causes))
        let model = IncidentRecoveryModel(transport: fake)
        await model.refreshReport()
        let report = try #require(model.report)
        #expect(report.causes.map(\.category) == ["quiet", "delivery"])
        #expect(report.causes[0].recovery == nil)
        #expect(report.causes[0].diagnosisOnly)
        #expect(report.causes[1].recovery?.available == true)
        #expect(IncidentCategory.title("collector") != IncidentCategory.title("quiet"))
        #expect(IncidentCategory.symbol("delivery") != IncidentCategory.symbol("service"))
    }

    @Test func reportFailureIsShownAndNeverReplacedByTheOldReport() async {
        let fake = FakeIncidentTransport()
        fake.enqueue("incident-report", IncidentSample.report("처음"))
        let model = IncidentRecoveryModel(transport: fake)
        await model.refreshReport()
        #expect(model.report?.observedText == "처음")
        await model.refreshReport()
        #expect(model.report == nil)
        #expect(!model.reportError.isEmpty)
    }

    @Test func lateReportFromAnEarlierRequestIsDiscarded() async {
        let transport = GatedIncidentTransport(slow: IncidentSample.report("old"), fast: IncidentSample.report("new"))
        let model = IncidentRecoveryModel(transport: transport)
        let early = Task { await model.refreshReport() }
        while transport.gate == nil { await Task.yield() }
        await model.refreshReport()
        transport.gate?.resume()
        await early.value
        #expect(model.report?.observedText == "new")
        #expect(!model.loadingReport)
    }

    @Test func reviewReadsThePlanAndAppliesNothing() async throws {
        let fake = FakeIncidentTransport()
        let model = await reviewing(fake)
        guard case .reviewing(let plan) = model.phase else {
            Issue.record("검토 단계여야 합니다.")
            return
        }
        #expect(plan.ticket == "t1")
        #expect(plan.rehearsal.target.contains("전달 실패"))
        #expect(fake.calls.map(\.action) == ["recovery-plan"])
        #expect(fake.calls.first?.input["role"] as? String == "local")
    }

    @Test func nothingIsSentWithoutSeparateApproval() async {
        let fake = FakeIncidentTransport()
        let model = await reviewing(fake)
        await model.approve(confirmed: false)
        #expect(fake.count("recovery-apply") == 0)
        if case .reviewing = model.phase {} else { Issue.record("승인 전에는 검토 단계에 머물러야 합니다.") }
    }

    @Test func approvalSendsTheBindingAndFinishesWithAnOpenReceipt() async throws {
        let fake = FakeIncidentTransport()
        let model = await reviewing(fake)
        fake.enqueue("recovery-apply", IncidentSample.outcome("applied", receipt: IncidentSample.receipt("applied")))
        await model.approve(confirmed: true)
        let input = try #require(fake.calls.first { $0.action == "recovery-apply" }?.input)
        #expect(input["ticket"] as? String == "t1")
        #expect(input["revision"] as? String == "r1")
        #expect(input["scopeHash"] as? String == "s1")
        #expect(input["expiresAt"] as? Int == 1_800_000_300)
        let approval = input["approval"] as? [String: Any]
        #expect(approval?["confirmed"] as? Bool == true)
        #expect(approval?["scope"] as? String == "s1")
        guard case .finished(let outcome) = model.phase else {
            Issue.record("결과 단계여야 합니다.")
            return
        }
        #expect(outcome.receipt?.state == "applied")
        #expect(RecoveryStateStyle.symbol("applied") != RecoveryStateStyle.symbol("resolved"))
    }

    @Test func aStalePlanReplacesTheReviewAndNeedsANewApproval() async throws {
        let fake = FakeIncidentTransport()
        let model = await reviewing(fake)
        fake.enqueue("recovery-apply", IncidentSample.outcome("stale", message: "상태가 바뀌었습니다.", plan: IncidentSample.plan(ticket: "t2")))
        await model.approve(confirmed: true)
        #expect(fake.count("recovery-apply") == 1)
        #expect(model.notice == "상태가 바뀌었습니다.")
        guard case .reviewing(let fresh) = model.phase else {
            Issue.record("새 차이를 다시 검토해야 합니다.")
            return
        }
        #expect(fresh.ticket == "t2")
        await model.approve(confirmed: false)
        #expect(fake.count("recovery-apply") == 1)
        fake.enqueue("recovery-apply", IncidentSample.outcome("applied", receipt: IncidentSample.receipt("applied", ticket: "t2")))
        await model.approve(confirmed: true)
        #expect(fake.calls.last { $0.action == "recovery-apply" }?.input["ticket"] as? String == "t2")
    }

    @Test func aBlockedPlanCanOnlyBeObserved() async {
        let fake = FakeIncidentTransport()
        let blockers = #"[{"code":"backup-missing","message":"이전 값을 보관할 수 없습니다."}]"#
        let model = await reviewing(fake, plan: IncidentSample.plan(status: "blocked", blockers: blockers))
        if case .blocked(let plan) = model.phase { #expect(plan.blockers.first?.code == "backup-missing") }
        else { Issue.record("차단 단계여야 합니다.") }
        await model.approve(confirmed: true)
        #expect(fake.count("recovery-apply") == 0)
    }

    @Test func aLostApplyResponseIsNeverSentAgainAndIsFencedOnLookup() async throws {
        let fake = FakeIncidentTransport()
        let model = await reviewing(fake)
        fake.enqueueFailure("recovery-apply")
        await model.approve(confirmed: true)
        guard case .unconfirmed = model.phase else {
            Issue.record("결과 미확인 단계여야 합니다.")
            return
        }
        #expect(model.unresolved?.ticket == "t1")
        await model.approve(confirmed: true)
        #expect(fake.count("recovery-apply") == 1)
        model.dismiss()
        #expect(model.phase == .idle)
        #expect(model.unresolved != nil)
        await model.review(IncidentSample.offer)
        #expect(fake.count("recovery-plan") == 1)
        #expect(!model.notice.isEmpty)
        fake.enqueueFailure("recovery-lookup")
        await model.resumeLookup()
        if case .unconfirmed = model.phase {} else { Issue.record("조회가 실패해도 미확인으로 남아야 합니다.") }
        fake.enqueue("recovery-lookup", IncidentSample.outcome("fenced", receipt: IncidentSample.receipt("cancelled")))
        await model.lookup()
        let input = try #require(fake.calls.last { $0.action == "recovery-lookup" }?.input)
        #expect(input["fence"] as? Bool == true)
        #expect(input["ticket"] as? String == "t1")
        #expect(input["expiresAt"] as? Int == 1_800_000_300)
        #expect(model.unresolved == nil)
        if case .finished(let outcome) = model.phase { #expect(outcome.receipt?.state == "cancelled") }
        else { Issue.record("조회 후에는 결과 단계여야 합니다.") }
        #expect(fake.count("recovery-apply") == 1)
    }

    @Test func anUnknownServerResultIsTreatedAsUnconfirmed() async {
        let fake = FakeIncidentTransport()
        let model = await reviewing(fake)
        fake.enqueue("recovery-apply", IncidentSample.outcome("unknown", message: "결과를 확인하지 못했습니다."))
        await model.approve(confirmed: true)
        if case .unconfirmed = model.phase {} else { Issue.record("결과 미확인 단계여야 합니다.") }
        #expect(model.unresolved != nil)
    }

    @Test func rollbackNeedsItsOwnApprovalAndOnlyAppliesToAnOpenReceipt() async throws {
        let fake = FakeIncidentTransport()
        let model = await reviewing(fake)
        fake.enqueue("recovery-apply", IncidentSample.outcome("applied", receipt: IncidentSample.receipt("applied")))
        await model.approve(confirmed: true)
        await model.rollback(confirmed: false)
        #expect(fake.count("recovery-rollback") == 0)
        fake.enqueue("recovery-rollback", IncidentSample.outcome("rolled_back", receipt: IncidentSample.receipt("rolled_back")))
        await model.rollback(confirmed: true)
        let input = try #require(fake.calls.first { $0.action == "recovery-rollback" }?.input)
        #expect(input["ticket"] as? String == "t1")
        #expect((input["approval"] as? [String: Any])?["scope"] as? String == "s1")
        await model.rollback(confirmed: true)
        #expect(fake.count("recovery-rollback") == 1)
    }

    @Test func requestBodyIsDeterministicAndRejectsInvalidJSON() throws {
        #expect(try IncidentRecoveryCodec.body(["b": 1, "a": true]) == #"{"a":true,"b":1}"#)
        #expect(throws: IncidentRecoveryError.self) { try IncidentRecoveryCodec.body(["x": Double.nan]) }
    }
}
