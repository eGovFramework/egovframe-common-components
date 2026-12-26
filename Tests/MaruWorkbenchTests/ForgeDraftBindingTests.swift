import Testing
@testable import MaruWorkbench

struct ForgeDraftBindingTests {
    @Test func userFacingChangesInvalidate() {
        let base = ForgeRequest()
        func differs(_ edit: (inout ForgeRequest) -> Void) -> Bool {
            var r = base; edit(&r)
            return ForgeDraftBinding(r) != ForgeDraftBinding(base)
        }
        #expect(differs { $0.title = "New" })
        #expect(differs { $0.body = "New" })
        #expect(differs { $0.close = true })
        #expect(differs { $0.remote = "origin/feature" })
        #expect(differs { $0.path = "/tmp/worktree" })
        #expect(differs { $0.title = "\u{E9}" } && ForgeDraftBinding(ForgeRequest(title: "\u{E9}")) != ForgeDraftBinding(ForgeRequest(title: "e\u{301}")))
    }

    @Test func reviewedAndTicketAreIgnored() {
        var r = ForgeRequest(); r.title = "Same"
        var s = r; s.reviewed = true; s.ticket = "T-1"
        #expect(ForgeDraftBinding(r) == ForgeDraftBinding(s))
    }
}
