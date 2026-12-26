import Foundation
import Testing
@testable import MaruWorkbench

@Suite struct ManualDispatchHandoffTests {
    func make() -> AgencyRelease {
        AgencyRelease(id: UUID(), draft: AgencyDraft(), files: [], date: Date(timeIntervalSince1970: 0))
    }
    func uncertain() throws -> AgencyRelease {
        var r = make()
        try r.record(.uncertain, note: "awaiting manual confirmation")
        return r
    }

    @Test func uncertainResolvesToSentOrNotSent() throws {
        var a = try uncertain(); try a.record(.sent, note: "confirmed by phone")
        var b = try uncertain(); try b.record(.notSent, note: "agency never got it")
        #expect(a.stage == .sent)
        #expect(b.stage == .notSent)
    }
    @Test func uncertainRejectsInvalidNextAndKeepsState() throws {
        var r = try uncertain()
        #expect(throws: AgencyError.self) { try r.record(.received, note: "x") }
        #expect(throws: AgencyError.self) { try r.record(.uncertain, note: "x") }
        #expect(throws: AgencyError.self) { try r.record(.sent, note: "") }
        #expect(throws: AgencyError.self) { try r.record(.notSent, note: "") }
        #expect(r.stage == .uncertain)
        #expect(r.history.count == 1)
    }
    @Test func notSentPermitsSentOrUncertain() throws {
        var a = try uncertain(); try a.record(.notSent, note: "failed")
        var b = a
        try a.record(.sent, note: "resent by hand")
        try b.record(.uncertain, note: "retry pending")
        #expect(a.stage == .sent)
        #expect(b.stage == .uncertain)
    }
    @Test func evidenceRetainedInOrder() throws {
        var r = try uncertain()
        try r.record(.notSent, note: "failed")
        try r.record(.sent, note: "resent")
        #expect(r.history.map(\.note) == ["awaiting manual confirmation", "failed", "resent"])
    }
    @Test func jsonRoundTripPreservesStageAndHistory() throws {
        var r = try uncertain()
        let pending = try JSONDecoder().decode(AgencyRelease.self, from: JSONEncoder().encode(r))
        #expect(pending.stage == .uncertain)
        try r.record(.sent, note: "confirmed")
        let decoded = try JSONDecoder().decode(AgencyRelease.self, from: JSONEncoder().encode(r))
        #expect(decoded.id == r.id)
        #expect(decoded.stage == .sent)
        #expect(decoded.history.map(\.note) == r.history.map(\.note))
    }
}
