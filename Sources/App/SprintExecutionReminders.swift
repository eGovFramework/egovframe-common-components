import AppKit
import SwiftUI
import UserNotifications

struct SprintReminder: Equatable {
    static let prefix = "maru.sprint."
    let id: String
    let date: Date
    let ending: Bool

    init(_ block: SprintBlock, ending: Bool) {
        self.ending = ending
        date = ending ? block.end : block.reminder
        id = Self.prefix + block.id.uuidString + ".\(block.version)." + (ending ? "end" : "start")
    }

    static func schedule(_ data: SprintData, now: Date) -> [Self] {
        let done = Set(data.tasks.lazy.filter { $0.status == "완료" }.map(\.id))
        var result = [Self]()
        for block in data.blocks where !done.contains(block.taskID) && block.end > now {
            if block.status == "예약" && block.reminder > now && block.reminder < block.end {
                result.append(Self(block, ending: false))
            }
            if ["예약", "승인 대기", "진행 중"].contains(block.status) { result.append(Self(block, ending: true)) }
        }
        return result.sorted { ($0.date, $0.id) < ($1.date, $1.id) }
    }

    static func destination(_ id: String, data: SprintData) -> SprintTask? {
        guard let block = data.blocks.first(where: { block in
            (block.status == "예약" && Self(block, ending: false).id == id) ||
            (["예약", "진행 중", "승인 대기"].contains(block.status) && Self(block, ending: true).id == id)
        }) else { return nil }
        return data.tasks.first { $0.id == block.taskID && $0.status != "완료" }
    }

    var request: UNNotificationRequest {
        let content = UNMutableNotificationContent()
        content.title = "스프린트"
        content.body = ending ? "예약 종료 시각입니다. 진행 상황과 다음 행동을 정리하세요." : "예정된 작업이 있습니다. 오늘 일정을 확인하세요."
        content.sound = .default
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0)!
        let parts = calendar.dateComponents([.timeZone, .year, .month, .day, .hour, .minute, .second], from: date)
        return UNNotificationRequest(identifier: id, content: content, trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false))
    }
}

// One delegate and one writer for all windows. Delivery never invokes the relay.
@MainActor
private final class SprintNotifications: NSObject, ObservableObject, UNUserNotificationCenterDelegate {
    static let shared = SprintNotifications()
    @Published var state = ""
    @Published var opened: String?
    @Published var requesting = false
    private var latest: (SprintData, Bool)?
    private var working = false
    private var center: UNUserNotificationCenter? {
        guard Bundle.main.bundleURL.pathExtension == "app" else { return nil }
        return .current()
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification,
                                            withCompletionHandler completionHandler: @escaping (UNNotificationPresentationOptions) -> Void) {
        completionHandler([.banner, .sound])
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse,
                                            withCompletionHandler completionHandler: @escaping () -> Void) {
        let id = response.notification.request.identifier
        if response.actionIdentifier == UNNotificationDefaultActionIdentifier && id.hasPrefix(SprintReminder.prefix) {
            Task { @MainActor in self.opened = id }
        }
        completionHandler()
    }

    func installDelegate() { center?.delegate = self }

    func allow() async -> Bool {
        guard let center, !requesting else { return false }
        requesting = true
        defer { requesting = false }
        do {
            let granted = try await center.requestAuthorization(options: [.alert, .sound])
            if !granted { state = "알림 권한이 꺼져 있습니다. 시스템 설정에서 허용하세요." }
            return granted
        } catch { state = error.localizedDescription; return false }
    }

    func refresh(_ data: SprintData, enabled: Bool) {
        guard let center else { state = "설치된 앱에서 알림을 설정할 수 있습니다."; return }
        center.delegate = self
        latest = (data, enabled)
        guard !working else { return }
        working = true
        Task {
            defer { working = false }
            while let (data, enabled) = latest {
                latest = nil
                let status = await center.notificationSettings().authorizationStatus
                let allowed = enabled && (status == .authorized || status == .provisional)
                let pending = await center.pendingNotificationRequests()
                let existing = Set(pending.map(\.identifier).filter { $0.hasPrefix(SprintReminder.prefix) })
                let capacity = max(0, 64 - (pending.count - existing.count))
                let reminders = allowed ? SprintReminder.schedule(data, now: Date()) : []
                let upcoming = reminders.prefix(capacity)
                let obsolete = existing.subtracting(upcoming.map(\.id))
                if !obsolete.isEmpty { center.removePendingNotificationRequests(withIdentifiers: Array(obsolete)) }
                let expired = await center.deliveredNotifications().compactMap { delivered -> String? in
                    let id = delivered.request.identifier
                    guard id.hasPrefix(SprintReminder.prefix) else { return nil }
                    return !allowed || SprintReminder.destination(id, data: data) == nil ? id : nil
                }
                if !expired.isEmpty { center.removeDeliveredNotifications(withIdentifiers: expired) }
                if !enabled { state = status == .denied ? "시스템 설정에서 알림을 허용하세요." : "알림 꺼짐" }
                else if !allowed { state = "알림 권한을 확인하세요." }
                else { state = "예약한 알림 \(upcoming.count)개" + (reminders.count > capacity ? " · 가까운 일정부터 예약합니다." : "") }
                for item in upcoming where !existing.contains(item.id) {
                    if latest != nil { break }
                    do { try await center.add(item.request) }
                    catch { state = "알림 예약 실패 · " + error.localizedDescription; break }
                }
            }
        }
    }
}

struct SprintReminderHost: View {
    @MainActor static func installDelegate() { SprintNotifications.shared.installDelegate() }

    @ObservedObject var store: SprintStore
    let navigate: () -> Void
    @ObservedObject private var notifications = SprintNotifications.shared
    @AppStorage("sprintRemindersEnabled") private var enabled = false

    var body: some View {
        Color.clear.frame(width: 0, height: 0).accessibilityHidden(true)
            .task(id: store.data.trash.map(\.expires).min()) {
                guard let deadline = store.data.trash.map(\.expires).min() else { return }
                do { try await Task.sleep(for: .seconds(max(0, deadline.timeIntervalSinceNow))) }
                catch { return }
                store.reload()
            }
            .onChange(of: enabled, initial: true) { refresh() }
            .onChange(of: store.data.blocks) { refresh() }
            .onChange(of: store.data.tasks) { refresh() }
            .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in refresh() }
            .onReceive(NotificationCenter.default.publisher(for: .NSSystemTimeZoneDidChange)) { _ in refresh() }
            .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didWakeNotification)) { _ in refresh() }
            .onChange(of: notifications.opened, initial: true) {
                guard let id = notifications.opened else { return }
                notifications.opened = nil
                guard enabled, let task = SprintReminder.destination(id, data: store.data) else { return }
                store.selectedTask = task.id
                store.selectedSprint = task.sprintID
                navigate()
            }
    }

    private func refresh() { notifications.refresh(store.data, enabled: enabled) }
}

struct SprintReminderControls: View {
    @ObservedObject var store: SprintStore
    @ObservedObject private var notifications = SprintNotifications.shared
    @AppStorage("sprintRemindersEnabled") private var enabled = false
    @Environment(\.openURL) private var openURL

    var body: some View {
        Section("예약 알림") {
            HStack {
                Text(notifications.state)
                Spacer()
                Button(enabled ? "알림 끄기" : "알림 허용 및 켜기") {
                    if enabled { enabled = false }
                    else { Task { enabled = await notifications.allow() } }
                }.disabled(notifications.requesting)
                Button("시스템 설정") { openURL(URL(string: "x-apple.systempreferences:com.apple.Notifications-Settings.extension")!) }
            }
            Text("프로젝트와 작업 내용은 알림에 표시하지 않습니다. 집중 모드나 잠자기 중에는 알림이 늦어질 수 있습니다. 놓친 예약은 오늘에서 직접 시작하세요.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
