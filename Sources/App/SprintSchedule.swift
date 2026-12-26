import Foundation

// The picker works in a fixed-offset calendar. Resolve the typed wall time only
// after the user has chosen a zone, so a DST gap cannot silently become 03:00.
struct SprintWallTime: Equatable {
    static let utc = TimeZone(secondsFromGMT: 0)!
    var clock: Date
    var occurrence: Int?

    init(_ instant: Date, in zone: TimeZone) {
        clock = instant.addingTimeInterval(TimeInterval(zone.secondsFromGMT(for: instant)))
        let options = candidates(in: zone)
        if options.count > 1 { occurrence = options.firstIndex(of: instant) }
    }

    func candidates(in zone: TimeZone) -> [Date] {
        // Both offsets around the transition, including fractional-hour changes.
        let before = zone.secondsFromGMT(for: clock.addingTimeInterval(-86400))
        let after = zone.secondsFromGMT(for: clock.addingTimeInterval(86400))
        let offsets = before == after ? [before] : [max(before, after), min(before, after)]
        return offsets.compactMap { offset in
            let instant = clock.addingTimeInterval(-TimeInterval(offset))
            return zone.secondsFromGMT(for: instant) == offset ? instant : nil
        }
    }

    func resolved(in zone: TimeZone) throws -> Date {
        let options = candidates(in: zone)
        guard !options.isEmpty else { throw SprintIssue("서머타임으로 없는 시각입니다. 다른 시각을 선택하세요.") }
        if options.count == 1 { return options[0] }
        guard let occurrence, options.indices.contains(occurrence) else {
            throw SprintIssue("두 번 나타나는 시각입니다. 첫 번째 또는 두 번째를 선택하세요.")
        }
        return options[occurrence]
    }
}

struct SprintSlot: Identifiable, Equatable {
    var id: UUID
    var start: SprintWallTime
    var end: SprintWallTime
    var lead: Int
    var seriesID: UUID?

    init(_ block: SprintBlock) {
        let zone = TimeZone(identifier: block.zone) ?? .current
        id = block.id
        start = SprintWallTime(block.start, in: zone)
        end = SprintWallTime(block.end, in: zone)
        lead = max(0, Int(block.start.timeIntervalSince(block.reminder) / 60))
        seriesID = block.seriesID
    }

    func shifted(days: Int, series: UUID?) -> SprintSlot {
        // Shift the calendar labels, not the instants; 09:00 stays 09:00.
        var copy = self
        copy.id = UUID()
        copy.seriesID = series
        copy.start.clock.addTimeInterval(TimeInterval(days) * 86400)
        copy.end.clock.addTimeInterval(TimeInterval(days) * 86400)
        copy.start.occurrence = nil
        copy.end.occurrence = nil
        return copy
    }

    func block(taskID: UUID, zone: TimeZone, version: Int) throws -> SprintBlock {
        let from = try start.resolved(in: zone)
        let to = try end.resolved(in: zone)
        guard from < to else { throw SprintIssue("종료는 시작보다 늦어야 합니다.") }
        return SprintBlock(id: id, taskID: taskID, start: from, end: to, zone: zone.identifier,
                           reminder: from.addingTimeInterval(-TimeInterval(lead) * 60), seriesID: seriesID, version: version)
    }
}

enum SprintSchedule {
    static func interval(_ start: Date, _ end: Date, in zone: TimeZone = .current) -> String {
        let style = Date.FormatStyle(date: .abbreviated, time: .shortened, timeZone: zone).timeZone(.iso8601(.long))
        return "\(start.formatted(style)) – \(end.formatted(style))"
    }
    struct Conflict: Equatable {
        let first: SprintBlock
        let second: SprintBlock
        var start: Date { max(first.start, second.start) }
        var end: Date { min(first.end, second.end) }
    }

    static func conflicts(_ proposed: [SprintBlock], with existing: [SprintBlock]) -> [Conflict] {
        func occupiesTime(_ block: SprintBlock) -> Bool {
            block.status != "완료" && block.status != "취소" && block.status != "건너뜀"
        }
        var result = [Conflict]()
        for (index, block) in proposed.enumerated() where occupiesTime(block) {
            func check(_ other: SprintBlock) {
                if block.id != other.id, block.start < other.end, block.end > other.start, occupiesTime(other) {
                    result.append(Conflict(first: block, second: other))
                }
            }
            existing.forEach(check)
            proposed.prefix(index).forEach(check)
        }
        return result
    }

    static func imported(_ reference: String?) -> Bool {
        guard let reference, let colon = reference.firstIndex(of: ":") else { return false }
        return UUID(uuidString: String(reference[..<colon])) != nil
    }

    static func canEdit(_ task: SprintTask, in data: SprintData) -> Bool {
        task.status != "진행 중" && !data.blocks.contains {
            $0.taskID == task.id && ($0.status == "승인 대기" || $0.status == "진행 중")
        }
    }

    static func saveTask(_ draft: SprintTask, replacing original: SprintTask?, in data: inout SprintData) throws {
        var task = draft
        task.title = task.title.trimmingCharacters(in: .whitespacesAndNewlines)
        task.updated = Date()
        if imported(task.externalID), task.externalID != original?.externalID {
            throw SprintIssue("외부 연결 ID는 자료 가져오기로 연결하세요.")
        }
        if let id = task.sprintID, !data.sprints.contains(where: { $0.id == id }) {
            throw SprintIssue("스프린트를 다시 선택하세요.")
        }
        for id in task.sourceIDs {
            guard let note = data.notes.first(where: { $0.id == id }), note.project == task.project,
                  note.accessible || original?.sourceIDs.contains(id) == true else {
                throw SprintIssue("작업과 자료의 소속 및 접근 권한을 확인하세요.")
            }
        }
        if let original {
            guard let index = data.tasks.firstIndex(of: original), canEdit(original, in: data) else {
                throw SprintIssue("승인 중이거나 변경된 작업입니다. 최신 상태에서 다시 열어 주세요.")
            }
            if original.project != task.project {
                guard data.links(for: original).isEmpty else {
                    throw SprintIssue("프로젝트를 변경하기 전에 작업 공간 연결을 해제하세요.")
                }
                guard task.externalID == nil || task.externalID != original.externalID else {
                    throw SprintIssue("프로젝트를 바꾸기 전에 기존 작업 참조를 해제하세요.")
                }
                task.checkpoint = nil
            }
            data.tasks[index] = task
        } else { data.tasks.append(task) }
    }

    static func editable(_ block: SprintBlock) -> Bool {
        block.status == "예약" || block.status == "일시 중지"
    }

    static func change(_ original: SprintBlock, in data: inout SprintData,
                       apply: (inout SprintBlock) -> Void) throws {
        guard editable(original), let index = data.blocks.firstIndex(of: original) else {
            throw SprintIssue("이미 변경된 일정입니다. 최신 상태에서 다시 선택하세요.")
        }
        apply(&data.blocks[index])
        data.blocks[index].version = original.version + 1
    }

    static func save(_ proposed: [SprintBlock], replacing original: SprintBlock?,
                     accepted: [Conflict], in data: inout SprintData) throws {
        guard let first = proposed.first, proposed.allSatisfy({ $0.taskID == first.taskID }),
              original == nil || (original?.taskID == first.taskID && original?.id == first.id && proposed.count == 1),
              let task = data.tasks.first(where: { $0.id == first.taskID }) else {
            throw SprintIssue("작업을 다시 선택하세요.")
        }
        guard task.status != "완료" else { throw SprintIssue("완료된 작업에는 시간을 예약할 수 없습니다.") }
        guard conflicts(proposed, with: data.blocks) == accepted else {
            throw SprintIssue("겹치는 일정이 달라졌습니다. 시간을 다시 확인하세요.")
        }
        if let original {
            try change(original, in: &data) { $0 = first }
        } else {
            guard !data.blocks.contains(where: { block in proposed.contains { $0.id == block.id } }) else {
                throw SprintIssue("이미 추가된 일정입니다.")
            }
            data.blocks.append(contentsOf: proposed)
        }
    }
}
