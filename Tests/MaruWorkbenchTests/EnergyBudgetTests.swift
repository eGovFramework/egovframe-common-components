import Combine
import Foundation
import Testing
@testable import MaruWorkbench

@MainActor struct EnergyBudgetTests {
    private let ac = EnergyReading(supply: .ac, lowPower: false, thermal: .nominal)
    private let battery = EnergyReading(supply: .battery, lowPower: false, thermal: .nominal)
    private let low = EnergyReading(supply: .ac, lowPower: true, thermal: .fair)
    private let hot = EnergyReading(supply: .ac, lowPower: false, thermal: .serious)
    private let service = EnergyBudget.Work.service(profile: "personal", category: "database")

    private func enqueue(_ work: EnergyBudget.Work, on budget: EnergyBudget) async throws -> (UUID, Task<Bool, Never>) {
        let task = Task { await budget.admit(work) }
        let queued = budget.$pending.compactMap { items in items.first { $0.work == work }?.id }
            .first().timeout(.seconds(2), scheduler: DispatchQueue.main)
        let id = await queued.values.first { _ in true }
        guard let id else { task.cancel(); throw KnowledgeIssue("예산 대기 항목이 없습니다.") }
        return (id, task)
    }

    @Test func serviceAndModelReadsPrecedeBatchAndResumeOnlyWhenAllConstraintsClear() async throws {
        let budget = EnergyBudget(enabled: true, reading: battery)
        let work = EnergyBudget.Work.index(UUID())
        let (_, index) = try await enqueue(work, on: budget)
        let (_, report) = try await enqueue(.diagnostics, on: budget)
        let (_, check) = try await enqueue(service, on: budget)
        let (_, models) = try await enqueue(.localModels, on: budget)
        budget.receive(low)
        budget.receive(hot)
        budget.beginInteraction()
        budget.receive(ac)
        #expect(budget.pending.map(\.work) == [service, .localModels, .diagnostics, work])
        budget.endInteraction()
        #expect(await check.value)
        #expect(budget.running == [service])
        budget.finish(service)
        #expect(await models.value)
        #expect(budget.running == [.localModels])
        budget.finish(.localModels)
        #expect(await report.value)
        #expect(budget.running == [.diagnostics])
        budget.finish(.diagnostics)
        #expect(await index.value)
        #expect(budget.running == [work])
        budget.finish(work)
    }

    @Test func overrideIsOneItemAndNeverStopsConcurrentConversations() async throws {
        let budget = EnergyBudget(enabled: true, reading: ac)
        let work = EnergyBudget.Work.index(UUID())
        budget.beginInteraction()
        budget.beginInteraction()
        let (ticket, index) = try await enqueue(work, on: budget)
        let (_, check) = try await enqueue(service, on: budget)
        let duplicate = await budget.admit(work)
        #expect(!duplicate)
        budget.runNow(id: ticket)
        budget.runNow(id: ticket)
        #expect(await index.value)
        #expect(budget.interactions == 2)
        budget.receive(hot)
        #expect(budget.checkpoint(for: work) == nil)
        let racing = await budget.admit(work)
        #expect(!racing)
        budget.finish(work)
        budget.receive(ac)
        budget.endInteraction()
        #expect(budget.pending.map(\.work) == [service])
        budget.endInteraction()
        #expect(await check.value)
        budget.finish(service)
    }

    @Test func expiryCancellationAndRevocationInvalidateTheExactGeneration() async throws {
        var now = Date(timeIntervalSince1970: 10)
        let budget = EnergyBudget(enabled: true, reading: low, now: { now })
        let (expired, first) = try await enqueue(service, on: budget)
        now = try #require(budget.pending.first?.expires)
        budget.runNow(id: expired)
        #expect(await first.value == false)
        let (cancelled, second) = try await enqueue(service, on: budget)
        budget.cancel(id: cancelled)
        #expect(await second.value == false)
        let (current, third) = try await enqueue(service, on: budget)
        budget.runNow(id: cancelled)
        #expect(budget.pending.map(\.id) == [current])
        budget.runNow(id: current)
        budget.cancel(service) // Revoke after release, before the continuation gets an actor turn.
        #expect(await third.value == false)
        let (_, view) = try await enqueue(service, on: budget)
        view.cancel()
        budget.receive(ac)
        #expect(await view.value == false)
        #expect(budget.pending.isEmpty && budget.running.isEmpty)
    }

    @Test func replacedAndStaleSuggestionsCannotRunAfterAConversation() async throws {
        var now = Date(timeIntervalSince1970: 42)
        let budget = EnergyBudget(enabled: true, reading: ac, now: { now })
        budget.beginInteraction()
        let original = EnergyBudget.Work.suggestion(UUID())
        let (old, prior) = try await enqueue(original, on: budget)
        budget.cancel(original)
        let (_, index) = try await enqueue(.index(UUID()), on: budget)
        let latest = EnergyBudget.Work.suggestion(UUID())
        let (_, suggestion) = try await enqueue(latest, on: budget)
        budget.runNow(id: old)
        #expect(await prior.value == false)
        #expect(budget.pending.first?.work == latest)
        now.addTimeInterval(61)
        budget.endInteraction()
        #expect(await suggestion.value == false)
        #expect(await index.value)
        #expect(!budget.running.contains(latest))
        if let work = budget.running.first { budget.finish(work) }
    }

    @Test func sensorFailureAndOptOutRestoreExistingConcurrency() async throws {
        let budget = EnergyBudget(enabled: true, reading: hot)
        let (_, models) = try await enqueue(.localModels, on: budget)
        let (_, check) = try await enqueue(service, on: budget)
        budget.receive(nil)
        #expect(await models.value)
        #expect(await check.value)
        #expect(budget.running == [service, .localModels])
        #expect(budget.summary.contains("감지 실패"))
        budget.receive(low)
        let (_, report) = try await enqueue(.diagnostics, on: budget)
        budget.enable(false)
        #expect(await report.value)
        #expect(budget.running == [service, .localModels, .diagnostics])
        budget.finish(.diagnostics)
        budget.finish(service)
        budget.finish(.localModels)
    }

    @Test func failedInteractiveRequestReleasesPausedIndex() async throws {
        let budget = EnergyBudget(enabled: true, reading: ac)
        let work = EnergyBudget.Work.index(UUID())
        #expect(await budget.admit(work))
        let checkpoint = try #require(budget.checkpoint(for: work))
        do {
            try await budget.withInteraction {
                #expect(throws: EnergyBudget.Paused.self) { try checkpoint() }
                throw CancellationError()
            }
        } catch is CancellationError {}
        #expect(budget.interactions == 0)
        budget.receive(hot)
        #expect(throws: EnergyBudget.Paused.self) { try checkpoint() }
        budget.receive(nil)
        try checkpoint()
        budget.finish(work)
    }
}
