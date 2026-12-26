import Foundation

enum AgencyDeliveryCheck {
    private static let reserved: Set<String> = Set(["CON", "PRN", "AUX", "NUL"] + (1...9).flatMap { ["LPT\($0)", "COM\($0)"] })
    private static let trim = CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "."))
    private static let bad: CharacterSet = {
        var s = CharacterSet(charactersIn: "/\\:*?\"<>|").union(.controlCharacters)
        for r in ["\u{202A}"..."\u{202E}", "\u{2066}"..."\u{2069}", "\u{200E}"..."\u{200F}", "\u{061C}"..."\u{061C}"] as [ClosedRange<Unicode.Scalar>] {
            s.formUnion(CharacterSet(charactersIn: r))
        }
        return s
    }()

    static func collisions(_ names: [String]) -> [String] {
        var seen = [String:Int](), rejected = IndexSet()
        for (i, name) in names.enumerated() {
            let normalized = name.precomposedStringWithCompatibilityMapping
            let key = normalized.trimmingCharacters(in: trim).lowercased()
            let stem = key.prefix { $0 != "." }.trimmingCharacters(in: .whitespaces)
            if key.isEmpty || name.utf8.count > 255 || normalized.rangeOfCharacter(from: bad) != nil ||
                reserved.contains(stem.uppercased()) || normalized.hasSuffix(".") || normalized.last?.isWhitespace == true {
                rejected.insert(i)
            }
            if let prior = seen.updateValue(i, forKey: key) { rejected.insert(prior); rejected.insert(i) }
        }
        return rejected.map { names[$0] }
    }
}
