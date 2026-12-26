import Foundation

extension PeerMerge {
    private static let privateMaterial = try! NSRegularExpression(pattern: #"(?i)-----BEGIN|(?:ssh-(?:rsa|ed25519)|ecdsa-sha2-\S+)\s|(?:https?|ssh)://[^/\s]+@|(?:^|\s)(?:~/|/Volumes/|/private/)|(?:auth|credential|passphrase|client[_-]?secret|session[_-]?id)\s*[:=]"#)

    static func sensitive(_ string: String) -> Bool {
        !string.isEmpty && (string.utf8.contains(0) || SprintProposalPreview.restricted(string) ||
            privateMaterial.firstMatch(in: string, range: NSRange(string.startIndex..., in: string)) != nil)
    }

    static func strings(_ value: String) throws -> Set<String> {
        guard value.utf8.count <= 16_384,
              let rows = try? JSONDecoder().decode([String].self, from: Data(value.utf8)), rows.count <= 128,
              rows.allSatisfy({ !$0.isEmpty && $0.utf8.count <= 256 && !$0.allSatisfy(\.isWhitespace) && !sensitive($0) })
        else { throw SprintIssue("태그 형식 또는 내용이 올바르지 않습니다.") }
        let unique = Set(rows)
        guard unique.count == rows.count else { throw SprintIssue("태그가 중복됩니다.") }
        return unique
    }

    static func encoded(_ values: Set<String>) throws -> String {
        String(decoding: try JSONEncoder().encode(values.sorted()), as: UTF8.self)
    }

    static func date(_ value: String?) throws -> Date {
        guard let value, let seconds = Double(value), (-62_135_596_800..<253_402_300_800).contains(seconds),
              String(seconds) == value else { throw SprintIssue("공유 시각이 올바르지 않습니다.") }
        return Date(timeIntervalSince1970: seconds)
    }

    static func uuid(_ value: String?) throws -> UUID {
        guard let value, let id = UUID(uuidString: value), value == id.uuidString else {
            throw SprintIssue("공유 참조가 올바르지 않습니다.")
        }
        return id
    }

    static let terminal: Set<String> = ["완료", "취소", "건너뜀"]

    // Keep the wire format closed: even ignored fields could carry paths or execution state.
    static func validate(_ record: PeerRecord) throws {
        let fields = record.fields
        let invalid = SprintIssue("공유 항목의 필드 또는 값이 올바르지 않습니다.")
        func require(_ keys: Set<String>) throws {
            guard fields.count == keys.count, fields.keys.allSatisfy(keys.contains) else { throw invalid }
        }
        func text(_ key: String, required: Bool = false) throws {
            guard let value = fields[key], value.utf8.count <= (key == "body" ? 524_288 : 65_536),
                  !required || !value.allSatisfy(\.isWhitespace) else { throw invalid }
            guard !sensitive(value) else { throw SprintIssue("민감한 내용이 있어 공유할 수 없습니다.") }
        }
        func interval() throws {
            guard let zone = fields["zone"], zone.utf8.count <= 128, TimeZone(identifier: zone) != nil,
                  try date(fields["start"]) < date(fields["end"]) else {
                throw SprintIssue("기간 또는 시간대가 올바르지 않습니다.")
            }
        }
        if record.kind == .task || record.kind == .note {
            if fields["project"] != "" { _ = try uuid(fields["project"]) }
        }
        guard (record.kind == .sprint || record.kind == .device) == (record.id == record.scope) else { throw invalid }
        switch record.kind {
        case .sprint:
            try require(["title", "goal", "start", "end", "zone"])
            try text("title", required: true)
            try text("goal")
            try interval()
        case .task:
            try require(["title", "criteria", "next", "status", "project"])
            try text("title", required: true)
            try text("criteria")
            try text("next")
            guard let title = fields["title"], title == title.trimmingCharacters(in: .whitespacesAndNewlines),
                  fields["status"] == "대기" || fields["status"] == "완료" else { throw invalid }
        case .note:
            try require(["title", "body", "kind", "tags", "project"])
            try text("title")
            try text("body")
            guard let kind = fields["kind"], ["메모", "계획서", "결정", "질문"].contains(kind),
                  let tags = fields["tags"] else { throw invalid }
            _ = try strings(tags)
        case .block:
            var keys: Set<String> = ["taskID", "start", "end", "zone", "status"]
            if let series = fields["seriesID"] {
                _ = try uuid(series)
                keys.insert("seriesID")
            }
            try require(keys)
            try interval()
            let task = try uuid(fields["taskID"])
            guard task != record.id, task != record.scope, let status = fields["status"],
                  status == "예약" || terminal.contains(status) else { throw invalid }
        case .device:
            _ = try PeerProfile.decode(record)
        }
    }

    private static func projectID(_ path: String, scope: PeerScope) -> String? {
        if path.isEmpty { return "" }
        guard path.hasPrefix("/"), let pair = scope.projects.first(where: { $0.value == path }),
              !scope.projects.contains(where: { $0.key != pair.key && $0.value == path }) else { return nil }
        return pair.key.uuidString
    }

    static func project(_ value: String?, scope: PeerScope) throws -> String {
        if value == "" { return "" }
        let id = try uuid(value)
        guard let path = scope.projects[id], projectID(path, scope: scope) == value else {
            throw SprintIssue("이 Mac에서 공유 프로젝트에 연결할 개인 저장소를 선택하세요.")
        }
        return path
    }

    private static func valid(_ record: PeerRecord) -> PeerRecord? {
        do { try validate(record); return record } catch { return nil }
    }

    private static func interval(_ start: Date, _ end: Date, _ zone: String) -> [String:String] {
        ["start": String(start.timeIntervalSince1970), "end": String(end.timeIntervalSince1970), "zone": zone]
    }

    private static func sprintRecord(_ sprint: Sprint) -> PeerRecord? {
        var fields = interval(sprint.start, sprint.end, sprint.zone)
        fields["title"] = sprint.title
        fields["goal"] = sprint.goal
        return valid(PeerRecord(id: sprint.id, kind: .sprint, scope: sprint.id, fields: fields))
    }

    private static func taskRecord(_ task: SprintTask, scope: PeerScope) -> PeerRecord? {
        guard let parent = task.sprintID, scope.sprints.contains(parent), task.externalID == nil,
              let project = projectID(task.project, scope: scope) else { return nil }
        return valid(PeerRecord(id: task.id, kind: .task, scope: parent, fields: [
            "title": task.title, "criteria": task.criteria, "next": task.next, "project": project,
            "status": task.status == "완료" ? "완료" : "대기"
        ]))
    }

    private static func noteRecord(_ note: SprintNote, scope: PeerScope) -> PeerRecord? {
        guard let parent = note.sprintID, scope.sprints.contains(parent), note.accessible, !note.isKnowledgeCitation,
              note.externalID == nil, note.origin == nil, let latest = note.revisions.last,
              ["사용자", "사용자 · 복원", "WorkBench 기기"].contains(latest.author),
              let project = projectID(note.project, scope: scope), let tags = try? encoded(Set(note.tags)) else { return nil }
        return valid(PeerRecord(id: note.id, kind: .note, scope: parent, fields: [
            "title": latest.title, "body": latest.body, "kind": note.kind, "tags": tags, "project": project
        ]))
    }

    private static func blockRecord(_ block: SprintBlock, parent: UUID) -> PeerRecord? {
        var fields = interval(block.start, block.end, block.zone)
        fields["taskID"] = block.taskID.uuidString
        fields["seriesID"] = block.seriesID?.uuidString
        fields["status"] = terminal.contains(block.status) ? block.status : "예약"
        return valid(PeerRecord(id: block.id, kind: .block, scope: parent, fields: fields))
    }

    static func eligible(_ sprint: Sprint) -> Bool { sprintRecord(sprint) != nil }
    static func eligible(_ note: SprintNote, scope: PeerScope) -> Bool { noteRecord(note, scope: scope) != nil }

    static func record(_ id: UUID, kind: PeerRecord.Kind, in data: SprintData, scope: PeerScope) throws -> PeerRecord? {
        switch kind {
        case .sprint:
            guard scope.sprints.contains(id) else { return nil }
            return data.sprints.first { $0.id == id }.flatMap(sprintRecord)
        case .task:
            guard let task = data.tasks.first(where: { $0.id == id }), let row = taskRecord(task, scope: scope),
                  try record(row.scope, kind: .sprint, in: data, scope: scope) != nil else { return nil }
            return row
        case .note:
            guard scope.notes.contains(id), let note = data.notes.first(where: { $0.id == id }),
                  let row = noteRecord(note, scope: scope), try record(row.scope, kind: .sprint, in: data, scope: scope) != nil else { return nil }
            return row
        case .block:
            guard scope.blocks, let block = data.blocks.first(where: { $0.id == id }),
                  let task = try record(block.taskID, kind: .task, in: data, scope: scope) else { return nil }
            return blockRecord(block, parent: task.scope)
        case .device: return nil
        }
    }

    static func offerIDs(_ data: SprintData, scope: PeerScope, origins: [UUID:String], peer: String) throws -> ([UUID],[UUID:UUID]) {
        guard !scope.sprints.isEmpty else { return ([],[:]) }
        var sprints = [UUID](), parents = Set<UUID>(), notes = [UUID:UUID]()
        let duplicate = SprintIssue("공유 항목의 식별자가 중복됩니다.")
        for sprint in data.sprints where scope.sprints.contains(sprint.id) && eligible(sprint) {
            guard parents.insert(sprint.id).inserted else { throw duplicate }
            if (origins[sprint.id] ?? peer) == peer { sprints.append(sprint.id) }
        }
        if !scope.notes.isEmpty {
            for note in data.notes where scope.notes.contains(note.id) {
                guard let parent = note.sprintID, parents.contains(parent), eligible(note, scope:scope) else { continue }
                guard !parents.contains(note.id), notes.updateValue(parent, forKey:note.id) == nil else { throw duplicate }
            }
            if !origins.isEmpty {
                notes = notes.filter { (origins[$0.key] ?? peer) == peer && (origins[$0.value] ?? peer) == peer }
            }
        }
        return (sprints,notes)
    }

    static func export(_ data: SprintData, scope: PeerScope, changed: Set<UUID>? = nil) throws -> [PeerRecord] {
        guard !scope.sprints.isEmpty else { return [] }
        // A selected child still requires an eligible parent, even when the parent wasn't edited.
        var rows = [PeerRecord](), parents = [UUID:Bool]()
        func eligibleParent(_ id: UUID?) -> Bool {
            guard let id, scope.sprints.contains(id) else { return false }
            if let cached = parents[id] { return cached }
            let valid = data.sprints.contains { $0.id == id && eligible($0) }
            parents[id] = valid
            return valid
        }
        for sprint in data.sprints where scope.sprints.contains(sprint.id) && changed?.contains(sprint.id) != false {
            guard let row = sprintRecord(sprint) else { continue }
            parents[row.id] = true
            rows.append(row)
        }
        var taskParents = [UUID: UUID](), requiredTasks = Set<UUID>()
        if let changed, scope.blocks {
            for block in data.blocks where changed.contains(block.id) { requiredTasks.insert(block.taskID) }
        }
        for task in data.tasks {
            let selected = changed?.contains(task.id) != false
            guard selected || requiredTasks.contains(task.id), eligibleParent(task.sprintID),
                  let row = taskRecord(task, scope: scope) else { continue }
            if selected { rows.append(row) }
            if scope.blocks { taskParents[row.id] = row.scope }
        }
        for note in data.notes where scope.notes.contains(note.id) && changed?.contains(note.id) != false {
            if eligibleParent(note.sprintID), let row = noteRecord(note, scope: scope) { rows.append(row) }
        }
        if scope.blocks {
            for block in data.blocks where changed?.contains(block.id) != false {
                if let parent = taskParents[block.taskID], let row = blockRecord(block, parent: parent) { rows.append(row) }
            }
        }
        guard Set(rows.lazy.map(\.id)).count == rows.count else { throw SprintIssue("공유 항목의 식별자가 중복됩니다.") }
        return rows
    }
}
