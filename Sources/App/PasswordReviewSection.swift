import SwiftUI
import AppKit
import UserNotifications

enum PasswordReview {
    static let intervals = [30, 60, 90, 180, 365]
    static let identifier = "local.maru.workbench.password-review"
    /// Calendar-day based due date; nil when the interval is not an allowed option.
    static func next(last: Date, days: Int, calendar: Calendar) -> Date? {
        guard intervals.contains(days) else { return nil }
        return calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: last))
    }

    static func reminder(last: Date, days: Int, calendar: Calendar, now: Date) -> UNNotificationRequest? {
        guard let due = next(last: last, days: days, calendar: calendar),
              let morning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: due),
              morning > now else { return nil }
        let content = UNMutableNotificationContent()
        content.title = "암호 점검이 필요합니다"
        let date = calendar.dateComponents([.year, .month, .day, .hour, .minute], from: morning)
        return UNNotificationRequest(identifier: identifier, content: content,
                                     trigger: UNCalendarNotificationTrigger(dateMatching: date, repeats: false))
    }
}

struct PasswordReviewSection: View {
    @AppStorage("passwordReview.lastTimestamp") private var last: Double?
    @AppStorage("passwordReview.days") private var days = 0
    @AppStorage("passwordReview.remind") private var remind = false
    @ViewState private var busy = false
    @ViewState private var message = ""
    var body: some View {
        Section("사이트 암호") {
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Passwords") {
                Button("Apple 암호 열기", systemImage: "key") { NSWorkspace.shared.open(app) }
            } else {
                Link("시스템 설정에서 암호 관리", destination: URL(string: "x-apple.systempreferences:com.apple.Passwords")!)
            }
            Text("Apple 암호에서 재사용·노출 경고를 확인하세요. 의심되는 암호는 즉시 변경하고 패스키나 다단계 인증을 설정하세요.")
                .foregroundStyle(.secondary)
            Picker("정기 점검", selection: $days) {
                Text("사용 안 함").tag(0)
                ForEach(PasswordReview.intervals, id: \.self) { Text("\($0)일마다").tag($0) }
            }.onChange(of: days) {
                if days == 0 { last = nil; remind = false; updateReminder(false) }
                else if remind { updateReminder(true) }
            }
            if days != 0 {
                if let last, let due = PasswordReview.next(last: Date(timeIntervalSince1970: last), days: days, calendar: .current) {
                    LabeledContent("마지막 점검", value: Date(timeIntervalSince1970: last).formatted(date: .numeric, time: .omitted))
                    LabeledContent(due <= Date() ? "점검 필요" : "다음 점검", value: due.formatted(date: .numeric, time: .omitted))
                } else { Text("점검 기록 없음") }
                Button("직접 점검 완료") {
                    last = Date().timeIntervalSince1970
                    if remind { updateReminder(true) }
                }
                Toggle("다음 점검일 오전 9시에 이 Mac에서 알림", isOn: Binding(
                    get: { remind }, set: { updateReminder($0) }
                )).disabled(last == nil)
                if !message.isEmpty { Text(message).font(.callout) }
            }
            Text("사이트·ID·암호를 수집하거나 변경하지 않습니다. 직접 점검한 날짜를 기준으로 한 번만 알립니다. 주기를 끄면 날짜와 알림을 지웁니다.")
                .font(.caption).foregroundStyle(.secondary)
        }.disabled(busy)
    }

    private func updateReminder(_ enabled: Bool) {
        guard Bundle.main.bundleURL.pathExtension == "app" else {
            message = "설치된 앱에서 알림을 설정하세요."
            return
        }
        let center = UNUserNotificationCenter.current()
        let ids = [PasswordReview.identifier]
        center.removePendingNotificationRequests(withIdentifiers: ids)
        center.removeDeliveredNotifications(withIdentifiers: ids)
        remind = false
        message = ""
        guard enabled, let last else { return }
        guard let request = PasswordReview.reminder(last: Date(timeIntervalSince1970: last), days: days,
                                                    calendar: .current, now: Date()) else {
            message = "점검 시각이 지났습니다. 직접 점검을 마친 뒤 알림을 켜세요."
            return
        }
        busy = true
        Task {
            defer { busy = false }
            do {
                guard try await center.requestAuthorization(options: [.alert]) else {
                    message = "시스템 설정에서 알림을 허용하세요."
                    return
                }
                try await center.add(request)
                remind = true
            } catch { message = error.localizedDescription }
        }
    }
}
