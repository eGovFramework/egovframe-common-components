import Foundation
import UserNotifications
import Testing
@testable import MaruWorkbench

struct PasswordReviewTests {
    private func day(_ y: Int, _ m: Int, _ d: Int, _ cal: Calendar) -> Date {
        cal.date(from: DateComponents(year: y, month: m, day: d, hour: 12))!
    }

    @Test func leapDayPlus365() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "UTC")!
        let due = PasswordReview.next(last: day(2024, 2, 29, cal), days: 365, calendar: cal)!
        let c = cal.dateComponents([.year, .month, .day], from: due)
        #expect(c.year == 2025 && c.month == 2 && c.day == 28)
        #expect(PasswordReview.next(last: due, days: 45, calendar: cal) == nil)
    }

    @Test func reminderFollowsLocalCalendarAndDoesNotReplayOverdueChecks() throws {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        let last = day(2024, 2, 1, cal)
        let request = try #require(PasswordReview.reminder(last: last, days: 60, calendar: cal, now: last))
        let trigger = try #require(request.trigger as? UNCalendarNotificationTrigger)
        let date = try #require(cal.date(from: trigger.dateComponents))
        #expect(date == cal.date(from: DateComponents(year: 2024, month: 4, day: 1, hour: 9)))
        #expect(!trigger.repeats && request.content.userInfo.isEmpty)
        #expect(PasswordReview.reminder(last: last, days: 60, calendar: cal, now: date) == nil)
        #expect(PasswordReview.reminder(last: last, days: 0, calendar: cal, now: last) == nil)
    }

    @Test func dstEndKeepsCalendarDay() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/New_York")!
        let due = PasswordReview.next(last: day(2024, 10, 10, cal), days: 30, calendar: cal)!
        let c = cal.dateComponents([.year, .month, .day, .hour], from: due)
        #expect(c.year == 2024 && c.month == 11 && c.day == 9 && c.hour == 0)
    }
}
