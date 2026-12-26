import Foundation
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

    @Test func dstEndKeepsCalendarDay() {
        var cal = Calendar(identifier: .gregorian); cal.timeZone = TimeZone(identifier: "America/New_York")!
        let due = PasswordReview.next(last: day(2024, 10, 10, cal), days: 30, calendar: cal)!
        let c = cal.dateComponents([.year, .month, .day, .hour], from: due)
        #expect(c.year == 2024 && c.month == 11 && c.day == 9 && c.hour == 0)
    }
}
