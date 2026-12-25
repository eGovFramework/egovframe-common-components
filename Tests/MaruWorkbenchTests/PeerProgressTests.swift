import Foundation
import Testing
@testable import MaruWorkbench

struct PeerProgressTests {
    @Test func retriesCountOnlyConfirmedItemsAndKeepOriginalStartTime() {
        let t = ContinuousClock.now
        let first = UUID(), next = UUID()
        var progress = PeerProgress()
        progress.start(sending: true, batch: first, count: 100, remaining: 950, at: t)
        progress.finish(sending: true, batch: next, at: t + .seconds(1))
        progress.start(sending: true, batch: first, count: 100, remaining: 1130, at: t + .seconds(3))
        #expect(progress.send.completed == 0)
        #expect(progress.send.remaining == 1230)
        #expect(progress.send.itemsPerSecond == nil)

        progress.finish(sending: true, batch: first, at: t + .seconds(4))
        progress.finish(sending: true, batch: first, at: t + .seconds(5))
        #expect(progress.send.completed == 100)
        #expect(progress.send.remaining == 1130)
        #expect(progress.send.itemsPerSecond == 25)

        // Coalescing edits can also shrink the queue. A late replay must not replace the new batch.
        progress.start(sending: true, batch: next, count: 80, remaining: 20, at: t + .seconds(5))
        progress.start(sending: true, batch: first, count: 100, remaining: 950, at: t + .seconds(5))
        progress.finish(sending: true, batch: first, at: t + .seconds(5))
        #expect(progress.send.total == 200)
        #expect(progress.send.remaining == 100)
        progress.finish(sending: true, batch: next, at: t + .seconds(6))
        #expect(progress.send.remaining == 20)
        #expect(progress.send.itemsPerSecond == 30)
    }

    @Test func simultaneousDirectionsHaveIndependentRatesAndLegacyTotalsStayUnknown() {
        let t = ContinuousClock.now
        let batch = UUID(), more = UUID()
        var progress = PeerProgress()
        progress.start(sending: true, batch: batch, count: 60, remaining: 0, at: t)
        progress.start(sending: false, batch: batch, count: 20, remaining: nil, at: t + .seconds(1))
        progress.finish(sending: false, batch: batch, at: t + .seconds(2))
        #expect(progress.send.active)
        #expect(progress.send.completed == 0)
        #expect(progress.receive.itemsPerSecond == 20)
        #expect(progress.receive.total == nil)
        progress.finish(sending: true, batch: batch, at: t + .seconds(3))
        progress.start(sending: false, batch: more, count: 10, remaining: nil, at: t + .seconds(3))
        progress.finish(sending: false, batch: more, at: t + .seconds(4))
        #expect(progress.receive.completed == 30)
        #expect(progress.receive.remaining == nil)
        #expect(progress.receive.itemsPerSecond == 10)
        #expect(progress.send.completed == 60)
        #expect(progress.send.remaining == 0)
    }

    @Test func completedSummarySurvivesReplayUntilNewWorkStarts() {
        let t = ContinuousClock.now
        let batch = UUID(), next = UUID()
        var progress = PeerProgress()
        progress.start(sending: false, batch: batch, count: 45, remaining: 0, at: t)
        progress.finish(sending: false, batch: batch, at: t + .milliseconds(500))
        progress.start(sending: false, batch: batch, count: 45, remaining: 0, at: t + .seconds(1))
        progress.finish(sending: false, batch: batch, at: t + .seconds(2))
        #expect(!progress.receive.active)
        #expect(progress.receive.completed == 45)
        #expect(progress.receive.itemsPerSecond == 90)
        progress.start(sending: false, batch: next, count: 3, remaining: 0, at: t + .seconds(20))
        #expect(progress.receive.completed == 0)
        #expect(progress.receive.total == 3)
        #expect(progress.receive.itemsPerSecond == nil)
        progress.finish(sending: false, batch: next, at: t + .seconds(20))
        #expect(progress.receive.completed == 3)
        #expect(progress.receive.itemsPerSecond == nil)
    }
}
