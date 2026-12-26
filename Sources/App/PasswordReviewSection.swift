import SwiftUI
import AppKit

enum PasswordReview {
    static let intervals = [30, 90, 180, 365]
    /// Calendar-day based due date; nil when the interval is not an allowed option.
    static func next(last: Date, days: Int, calendar: Calendar) -> Date? {
        guard intervals.contains(days) else { return nil }
        return calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: last))
    }
}

struct PasswordReviewSection: View {
    @AppStorage("passwordReview.lastTimestamp") private var last: Double?
    @AppStorage("passwordReview.days") private var days = 0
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
            }.onChange(of: days) { if days == 0 { last = nil } }
            if days != 0 {
                if let last, let due = PasswordReview.next(last: Date(timeIntervalSince1970: last), days: days, calendar: .current) {
                    LabeledContent("마지막 점검", value: Date(timeIntervalSince1970: last).formatted(date: .numeric, time: .omitted))
                    LabeledContent(due <= Date() ? "점검 필요" : "다음 점검", value: due.formatted(date: .numeric, time: .omitted))
                } else { Text("점검 기록 없음") }
                Button("직접 점검 완료") { last = Date().timeIntervalSince1970 }
            }
            Text("사이트·ID·암호는 수집하지 않습니다. 직접 확인한 날짜와 주기만 이 Mac에 기록하며 자동 변경이나 알림은 없습니다. 주기를 끄면 날짜도 지웁니다.")
                .font(.caption).foregroundStyle(.secondary)
        }
    }
}
