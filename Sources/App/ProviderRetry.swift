import Foundation

enum ProviderRetry {
    private static let maxSeconds = 365 * 24 * 60 * 60

    static func seconds(_ value: String?, now: Date = Date()) -> Int? {
        guard let value else { return nil }
        let text = value.trimmingCharacters(in: CharacterSet(charactersIn: " \t"))
        guard !text.isEmpty else { return nil }
        if text.utf8.allSatisfy({ (48...57).contains($0) }) {
            guard let n = Int(text), n <= maxSeconds else { return nil }
            return n
        }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.isLenient = false
        formatter.dateFormat = "EEE, dd MMM yyyy HH:mm:ss 'GMT'"
        guard text.utf8.count == 29, let date = formatter.date(from: text), formatter.string(from: date) == text else { return nil }
        let delta = date.timeIntervalSince(now)
        guard delta <= Double(maxSeconds) else { return nil }
        return max(0, Int(delta.rounded(.up)))
    }
}
