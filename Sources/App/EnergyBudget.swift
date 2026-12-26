import AppKit
import Combine
import IOKit.ps
import os

struct EnergyReading: Equatable {
    enum Supply: String { case ac = "전원 연결(AC)", battery = "배터리", ups = "무정전 전원(UPS)" }
    let supply: Supply
    let lowPower: Bool
    let thermal: ProcessInfo.ThermalState

    static func current() -> EnergyReading? {
        guard let info = IOPSCopyPowerSourcesInfo()?.takeRetainedValue(),
              let type = IOPSGetProvidingPowerSourceType(info)?.takeUnretainedValue() as String? else { return nil }
        let supply: Supply
        switch type {
        case kIOPSACPowerValue: supply = .ac
        case kIOPSBatteryPowerValue: supply = .battery
        case kIOPSUPSType: supply = .ups
        default: return nil
        }
        let process = ProcessInfo.processInfo
        let thermal = process.thermalState
        switch thermal {
        case .nominal, .fair, .serious, .critical: break
        @unknown default: return nil
        }
        return EnergyReading(supply: supply, lowPower: process.isLowPowerModeEnabled, thermal: thermal)
    }

    var description: String {
        let heat: String
        switch thermal {
        case .nominal: heat = "정상"
        case .fair: heat = "약간 높음"
        case .serious: heat = "높음"
        case .critical: heat = "매우 높음"
        @unknown default: heat = "확인 불가"
        }
        return "\(supply.rawValue) · 저전력 \(lowPower ? "켬" : "끔") · 열 상태 \(heat)"
    }
}

/// Only deferrable automatic work enters this queue. No commands, credentials or
/// approvals are saved; callers must revalidate the live target after admission.
@MainActor final class EnergyBudget: ObservableObject {
    enum Work: Hashable {
        case index(UUID), service(profile: String, category: String), localModels, diagnostics, suggestion(UUID)

        var title: String {
            switch self {
            case .index: return "자동 색인"
            case .service(_, let category):
                switch category {
                case "database": return "데이터베이스 점검"
                case "containers": return "컨테이너 점검"
                case "backup": return "백업 상태 점검"
                default: return "웹 서비스 점검"
                }
            case .localModels: return "로컬 LLM 설치 기록·보호 설정 확인"
            case .suggestion: return "이 Mac 모델 · 다음 대화 추천"
            case .diagnostics: return "이 Mac 자동 점검"
            }
        }

        // Visible inventory reads precede batch work. Equal priorities stay FIFO.
        var priority: Int {
            switch self {
            case .suggestion: return 0
            case .service, .localModels: return 1
            case .diagnostics: return 2
            case .index: return 3
            }
        }

        var lifetime: TimeInterval {
            if case .suggestion = self { return 60 }
            return 3600
        }
    }

    struct Item: Identifiable {
        let id: UUID
        let work: Work
        let title: String
        let expires: Date
        fileprivate let order: UInt64
        fileprivate let continuation: CheckedContinuation<Bool, Never>
    }

    private static let preference = "workbench.energyBudget.enabled"
    static let shared: EnergyBudget = {
        let defaults = UserDefaults.standard
        let budget = EnergyBudget(enabled: defaults.bool(forKey: preference), reading: nil, defaults: defaults)
        budget.observe()
        return budget
    }()

    @Published private(set) var enabled: Bool
    @Published private(set) var reading: EnergyReading?
    @Published private(set) var pending: [Item] = []
    @Published private(set) var activity = ""
    @Published private(set) var interactions = 0
    @Published private(set) var running: Set<Work> = []
    private let defaults: UserDefaults?
    private let now: () -> Date
    private var powerSource: CFRunLoopSource?
    private var observers: [NSObjectProtocol] = []
    // Reservations cover the gap between resuming a waiter and its actor turn.
    private var reservations: [Work: UUID] = [:]
    private var sequence: UInt64 = 0
    private var overrides: Set<Work> = []
    private let pause = OSAllocatedUnfairLock(initialState: false)

    init(enabled: Bool, reading: EnergyReading?, defaults: UserDefaults? = nil, now: @escaping () -> Date = Date.init) {
        self.enabled = enabled
        self.reading = reading
        self.defaults = defaults
        self.now = now
        reconsider()
    }

    private func observe() {
        let changed: @Sendable (Notification) -> Void = { [weak self] _ in
            Task { @MainActor in self?.refresh() }
        }
        for event in [ProcessInfo.thermalStateDidChangeNotification, Notification.Name.NSProcessInfoPowerStateDidChange] {
            observers.append(NotificationCenter.default.addObserver(forName: event, object: nil, queue: .main, using: changed))
        }
        observers.append(NSWorkspace.shared.notificationCenter.addObserver(forName: NSWorkspace.didWakeNotification,
                                                                         object: nil, queue: .main, using: changed))
        refresh()
    }

    func refresh() {
        if powerSource == nil {
            powerSource = IOPSNotificationCreateRunLoopSource({ _ in
                Task { @MainActor in EnergyBudget.shared.refresh() }
            }, nil)?.takeRetainedValue()
            if let powerSource { CFRunLoopAddSource(CFRunLoopGetMain(), powerSource, .commonModes) }
        }
        receive(powerSource == nil ? nil : EnergyReading.current())
    }

    func receive(_ value: EnergyReading?) {
        if reading != value { reading = value }
        reconsider()
    }

    func enable(_ value: Bool) {
        guard enabled != value else { return }
        defaults?.set(value, forKey: Self.preference)
        enabled = value
        reconsider()
    }

    func beginInteraction() { interactions += 1; reconsider() }
    func endInteraction() {
        guard interactions > 0 else { return }
        interactions -= 1
        reconsider()
    }

    func withInteraction<T>(_ request: () async throws -> T) async rethrows -> T {
        beginInteraction()
        defer { endInteraction() }
        return try await request()
    }

    private var regulated: Bool { enabled && reading != nil }
    var automaticPriority: TaskPriority? { regulated ? .utility : nil }
    private var reason: String? {
        guard enabled, let reading else { return nil }
        if reading.thermal == .critical || reading.thermal == .serious { return "발열" }
        if reading.lowPower { return "저전력 모드" }
        if reading.supply != .ac { return reading.supply.rawValue + " 사용" }
        if interactions > 0 { return "대화·직접 실행 작업 우선" }
        return nil
    }
    var summary: String {
        if reading == nil { return "전원·열 상태 감지 실패 · 기존 방식으로 실행합니다." }
        if !enabled { return "조절 끔 · 기존 방식으로 실행합니다." }
        if let reason { return "\(reason) · 자동 작업 대기, 조건 해제 시 순서대로 재개합니다." }
        return "자동 작업 한 번에 1개 · 대화 추천, 화면 점검, Mac 점검, 색인 순으로 실행합니다."
    }

    var available: Bool {
        !regulated || (reason == nil && running.isEmpty && reservations.isEmpty)
    }

    private func reconsider() {
        let suspended = reason != nil
        pause.withLock { $0 = suspended }
        expire()
        while !pending.isEmpty && available { release(at: 0, forced: false) }
    }

    private func expire() {
        guard !pending.isEmpty else { return }
        let date = now()
        for i in pending.indices.reversed() where pending[i].expires <= date {
            reject(at: i, message: "대기 만료 · 해당 화면에서 다시 확인하세요.")
        }
    }

    func admit(_ work: Work, title: String? = nil) async -> Bool {
        expire()
        guard !Task.isCancelled, !running.contains(work), reservations[work] == nil,
              !pending.contains(where: { $0.work == work }) else { return false }
        if available { running.insert(work); return true }
        let id = UUID(), expires = now().addingTimeInterval(work.lifetime)
        let label = title ?? work.title
        sequence += 1
        let order = sequence
        while true {
            let forced: Bool = await withTaskCancellationHandler {
                await withCheckedContinuation { continuation in
                    let item = Item(id: id, work: work, title: label, expires: expires, order: order, continuation: continuation)
                    let position = pending.firstIndex { ($0.work.priority, $0.order) > (work.priority, order) } ?? pending.endIndex
                    pending.insert(item, at: position)
                }
            } onCancel: {
                Task { @MainActor in self.cancel(id: id) }
            }
            guard reservations[work] == id else { return false }
            reservations[work] = nil
            guard !Task.isCancelled, expires > now() else { reconsider(); return false }
            // Power or foreground load may have changed during suspension.
            if forced || available {
                running.insert(work)
                if forced { overrides.insert(work) }
                return true
            }
        }
    }

    func finish(_ work: Work) {
        overrides.remove(work)
        if running.remove(work) != nil { reconsider() }
    }

    func runNow(id: UUID) {
        expire()
        guard let index = pending.firstIndex(where: { $0.id == id }) else { return }
        release(at: index, forced: true)
    }

    private func release(at index: Int, forced: Bool) {
        let item = pending.remove(at: index)
        reservations[item.work] = item.id
        activity = item.work.title + (forced ? " · 이 항목만 지금 실행 요청" : " · 대기 해제")
        item.continuation.resume(returning: forced)
    }

    private func reject(at index: Int, message: String) {
        let item = pending.remove(at: index)
        activity = item.work.title + " · " + message
        item.continuation.resume(returning: false)
    }

    func cancel(id: UUID) {
        if let index = pending.firstIndex(where: { $0.id == id }) {
            reject(at: index, message: "이번 대기 취소")
        } else if let work = reservations.first(where: { $0.value == id })?.key {
            reservations[work] = nil
            reconsider()
        }
    }

    func cancel(_ work: Work) {
        if let id = reservations[work] ?? pending.first(where: { $0.work == work })?.id { cancel(id: id) }
    }

    struct Paused: Error {}
    // File-boundary checks use the event-updated flag, never a system poll or
    // a hop to the main actor. Explicit overrides hold for the whole scan.
    func checkpoint(for work: Work) -> (@Sendable () throws -> Void)? {
        guard !overrides.contains(work) else { return nil }
        return { [pause] in if pause.withLock({ $0 }) { throw Paused() } }
    }
}
