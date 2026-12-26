import Testing
@testable import MaruWorkbench

struct CapabilityReviewTests {
    private func result(_ status: String, _ names: [String], version: String = "1") -> CapabilityResult {
        CapabilityResult(status: status, version: version, protocol: "2025-06-18", reason: "", pages: 1,
                         tools: names.map { CapabilityTool(name: $0, summary: "", shape: "object", revision: version,
                                                           fields: [], tags: []) })
    }

    @Test func partialNeverReplacesCompleteAndRevocationInvalidatesIt() {
        var history = CapabilityHistory()
        history.record(result("complete", ["a", "b"]))
        let observed = history.observed
        history.record(result("partial", ["a"]))
        #expect(history.cached?.tools.map(\.name) == ["a", "b"])
        #expect(history.observed == observed)
        #expect(history.latest?.tools.map(\.name) == ["a"])
        history.record(result("complete", ["a", "c"], version: "2"))
        #expect(history.changed == ["a", "c"])
        #expect(history.removed == ["b"])
        for status in ["restricted", "changed"] {
            history.record(result("complete", ["private-search"]))
            history.record(result(status, []))
            #expect(history.cached == nil)
            #expect(history.observed == nil)
            #expect(history.changed.isEmpty)
        }
    }

    @Test func differenceKeepsUnmatchedAndAmbiguousNames() {
        let diff = CapabilityDifference(expected: ["ctx_index", "ctx_search"],
                                        observed: ["mcp__context_mode_ctx_search", "mcp__context_mode_ctx_purge"],
                                        server: "context-mode")
        #expect(diff.missing == ["ctx_index"])
        #expect(diff.added == ["mcp__context_mode_ctx_purge"])
        let ambiguous = CapabilityDifference(expected: ["codegraph_explore", "explore"],
                                             observed: ["mcp__codegraph_explore"], server: "codegraph")
        #expect(ambiguous.missing == ["codegraph_explore", "explore"])
        #expect(ambiguous.added == ["mcp__codegraph_explore"])
        let other = CapabilityDifference(expected: ["mcp__qmd_query"], observed: [])
        #expect(other.missing == ["mcp__qmd_query"])
    }

    @Test func partialIsNotAComparisonBaselineAndWithdrawalDropsSessionEvidence() {
        var history = CapabilityHistory()
        history.observations[.omp] = CapabilityObservation("name: qmd\nstatus: connected\ntools: mcp__qmd_get", server: "qmd")
        history.record(result("complete", ["get"]))
        #expect(history.completeNames == ["get"])
        history.record(result("partial", []))
        #expect(history.completeNames == nil)
        #expect(history.observations[.omp]?.names == ["mcp__qmd_get"])
        history.record(result("restricted", []))
        #expect(history.observations.isEmpty)
    }

    @Test func statusSnapshotBindsOnlyToSelectedServer() {
        let status = "name: qmd\norigin: config\ntransport: stdio\nstatus: connected\nruntime: idle\ntools: mcp__qmd_query, mcp__qmd_get\nresources: 0"
        #expect(CapabilityObservation(status, server: "qmd")?.names == ["mcp__qmd_query", "mcp__qmd_get"])
        #expect(CapabilityObservation(status, server: "context-mode") == nil)
        #expect(CapabilityObservation(status + "\nname: qmd", server: "qmd") == nil)
        #expect(CapabilityObservation("name: qmd\nstatus: connected\ntools: token=private", server: "qmd") == nil)
        #expect(CapabilityObservation("name: qmd\nstatus: disconnected", server: "qmd")?.connected == false)
    }
}
