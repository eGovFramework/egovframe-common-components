import Foundation

enum FolderViewSelection {
    struct Column: Codable, Equatable {
        let name: String
        let position: Int
        let visible: Bool
        let width: Int
    }

    enum Failure: Error, Equatable, LocalizedError {
        case invalidName, duplicateName, invalidWidth(String), invalidPositions
        case columnSetMismatch, emptySelection, unknownSelection(String), hiddenNameColumn

        var errorDescription: String? {
            switch self {
            case .invalidName: return "열 이름이 비어 있거나 제어 문자를 포함하고 있습니다."
            case .duplicateName: return "중복된 열 이름이 있습니다."
            case .invalidWidth(let n): return "'\(n)' 열의 너비가 허용 범위(16~3000)를 벗어났습니다."
            case .invalidPositions: return "열 위치는 0부터 시작하는 연속된 값이어야 합니다."
            case .columnSetMismatch: return "현재 열과 저장된 열의 구성이 서로 다릅니다."
            case .emptySelection: return "선택된 열이 없습니다."
            case .unknownSelection(let n): return "알 수 없는 열이 선택되었습니다: \(n)"
            case .hiddenNameColumn: return "이름 열은 숨길 수 없습니다."
            }
        }
    }

    private static func validated(_ cols: [Column]) throws -> [Column] {
        var seen = Set<String>()
        for c in cols {
            if c.name.isEmpty || c.name.unicodeScalars.contains(where: { CharacterSet.controlCharacters.contains($0) }) {
                throw Failure.invalidName
            }
            if !seen.insert(c.name).inserted { throw Failure.duplicateName }
            if !(16...3000).contains(c.width) { throw Failure.invalidWidth(c.name) }
        }
        let sorted = cols.sorted { $0.position < $1.position }
        guard sorted.enumerated().allSatisfy({ $0.offset == $0.element.position }) else { throw Failure.invalidPositions }
        if !sorted.contains(where: { $0.name == "name column" && $0.visible }) { throw Failure.hiddenNameColumn }
        return sorted
    }

    static func restore(live: [Column], saved: [Column], selected: Set<String>) throws -> [Column] {
        let liveSorted = try validated(live)
        let savedSorted = try validated(saved)
        guard Set(liveSorted.map(\.name)) == Set(savedSorted.map(\.name)) else { throw Failure.columnSetMismatch }
        guard !selected.isEmpty else { throw Failure.emptySelection }
        if let unknown = selected.subtracting(liveSorted.map(\.name)).sorted().first {
            throw Failure.unknownSelection(unknown)
        }
        var result = liveSorted
        let slots = liveSorted.indices.filter { selected.contains(liveSorted[$0].name) }
        let incoming = savedSorted.filter { selected.contains($0.name) }
        for (slot, col) in zip(slots, incoming) {
            result[slot] = Column(name: col.name, position: slot, visible: col.visible, width: col.width)
        }
        return result
    }
}
