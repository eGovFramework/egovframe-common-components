import Foundation
import Testing
@testable import MaruWorkbench

struct NodeRestoreViewTests {
    private let backup = NodeRestoreFlow.Selection(kind: .backup, rehearsal: false, source: "/export", destination: "/media")

    private func reply(token: String? = nil, path: String? = nil, verified: Bool? = nil) -> NodeRestoreFlow.Result {
        .init(message: "", rows: [], token: token, backupID: "generation", path: path, verified: verified, rehearsal: false)
    }

    private func begin(_ flow: inout NodeRestoreFlow, applying: Bool = false) throws -> NodeRestoreFlow.Request {
        let request = flow.begin(applying: applying)
        return try #require(request)
    }

    @Test func cancelledPlanCannotApproveAnotherDestination() throws {
        var flow = NodeRestoreFlow()
        flow.select(backup)
        let cancelled = try begin(&flow)
        flow.cancelReview()
        var replacement = backup
        replacement.destination = "/new-media"
        flow.select(replacement)
        let current = try begin(&flow)
        flow.finish(cancelled, reply(token: "old"))
        #expect(flow.result == nil)
        flow.finish(current, reply(token: "current"))
        flow.acknowledged = true
        let apply = try begin(&flow, applying: true)
        #expect(apply.fields["token"] as? String == "current")
        #expect(apply.fields["destination"] as? String == replacement.destination)
    }

    @Test func changingSelectionDropsReviewedApproval() throws {
        var flow = NodeRestoreFlow()
        flow.select(backup)
        let plan = try begin(&flow)
        flow.finish(plan, reply(token: "first"))
        flow.acknowledged = true
        var updated = backup
        updated.rehearsal = true
        flow.select(updated)
        #expect(!flow.canApply)
        let newPlan = try begin(&flow)
        flow.finish(newPlan, reply(token: "second"))
        #expect(!flow.canApply)
        flow.acknowledged = true
        flow.cancelReview()
        #expect(!flow.canApply)
    }

    @Test func lostApplyResponseBlocksReplayButAllowsReadOnlyComparison() throws {
        var flow = NodeRestoreFlow()
        flow.select(backup)
        let plan = try begin(&flow)
        flow.finish(plan, reply(token: "one-use"))
        flow.acknowledged = true
        let apply = try begin(&flow, applying: true)
        flow.cancelReview()
        let duplicate = flow.begin(applying: true)
        #expect(duplicate == nil)
        flow.finish(apply, nil, error: NSError(domain: "transport", code: 1, userInfo: [NSLocalizedDescriptionKey: "/private/data"]))
        #expect(flow.unknown)
        #expect(flow.issue?.contains("/private/data") == false)
        #expect(!flow.canReview && !flow.canApply)
        flow.select(.init(kind: .compare, source: "/media/copy", destination: "/export"))
        let compare = try begin(&flow)
        #expect(compare.action == .compare)
        #expect(Set(compare.fields.keys) == ["source", "destination"])
        flow.finish(compare, reply(verified: true))
        flow.select(backup)
        #expect(!flow.canReview)
    }

    @Test func verifiedChildrenCarryBackupAndModeIntoIsolatedRestoreAndComparison() throws {
        var flow = NodeRestoreFlow()
        flow.select(backup)
        for path in ["/media/generation", "/isolated/restored"] {
            let plan = try begin(&flow)
            flow.finish(plan, reply(token: "review"))
            flow.acknowledged = true
            let apply = try begin(&flow, applying: true)
            #expect(apply.fields["rehearsal"] as? Bool == false)
            #expect(apply.fields["confirmed"] as? Bool == true)
            flow.finish(apply, reply(path: path, verified: true))
            var next = try #require(flow.nextSelection)
            #expect(next.source == "/media/generation")
            if next.kind == .restore {
                #expect(next.destination == nil)
                next.destination = "/isolated"
            }
            flow.select(next)
        }
        let compare = try begin(&flow)
        #expect(compare.action == .compare)
        #expect(compare.fields["destination"] as? String == "/isolated/restored")
    }
}
