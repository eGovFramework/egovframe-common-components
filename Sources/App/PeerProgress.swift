import Foundation

struct PeerProgress {
    struct Direction {
        private var started: ContinuousClock.Instant?
        private var batch: UUID?
        private var lastFinished: UUID?
        private var count = 0
        private(set) var completed = 0
        private(set) var total: Int?
        private(set) var itemsPerSecond: Double?

        var active: Bool { batch != nil }
        var remaining: Int? { total.map { $0 - completed } }

        fileprivate mutating func start(_ id: UUID, count: Int, remaining: Int?, at now: ContinuousClock.Instant) {
            // The protocol allows one outstanding batch and can replay the latest receipt.
            guard id != lastFinished, count > 0 else { return }
            if started == nil || self.remaining == 0 {
                started = now
                completed = 0
                itemsPerSecond = nil
            }
            if batch != id {
                batch = id
                self.count = count
            }
            // The peer reports its queue AFTER this batch. Even a retry can have a new tail.
            let committedAndPending = completed + self.count
            total = remaining.flatMap { queued in
                guard queued >= 0, queued <= Int.max - committedAndPending else { return nil }
                return committedAndPending + queued
            }
        }

        fileprivate mutating func finish(_ id: UUID, at now: ContinuousClock.Instant) {
            guard batch == id, let started else { return }
            batch = nil
            lastFinished = id
            completed += count
            let seconds = started.duration(to: now) / Duration.seconds(1)
            itemsPerSecond = seconds > 0 ? Double(completed) / seconds : nil
        }
    }

    private(set) var send = Direction()
    private(set) var receive = Direction()

    mutating func start(sending: Bool, batch: UUID, count: Int, remaining: Int?, at now: ContinuousClock.Instant = .now) {
        if sending { send.start(batch, count: count, remaining: remaining, at: now) }
        else { receive.start(batch, count: count, remaining: remaining, at: now) }
    }

    mutating func finish(sending: Bool, batch: UUID, at now: ContinuousClock.Instant = .now) {
        if sending { send.finish(batch, at: now) }
        else { receive.finish(batch, at: now) }
    }
}
