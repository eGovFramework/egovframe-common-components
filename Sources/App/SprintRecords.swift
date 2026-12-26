import Foundation

struct Sprint: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var goal: String
    var start: Date
    var end: Date
    var zone = TimeZone.current.identifier
}

struct SprintTask: Codable, Identifiable, Equatable {
    var id = UUID()
    var sprintID: UUID?
    var project: String // absolute registered project path, empty for inbox
    var title: String
    var criteria = ""
    var assignee: String?
    var next = ""
    var status = "대기"
    var checkpoint: String?
    var sourceIDs: [UUID] = []
    var externalID: String?
    var updated = Date()
}

struct SprintBlock: Codable, Identifiable, Equatable {
    var id = UUID()
    var taskID: UUID
    var start: Date
    var end: Date
    var zone = TimeZone.current.identifier
    var reminder: Date
    var seriesID: UUID?
    var status = "예약"
    var version = 1
}

struct SprintRevision: Codable, Identifiable, Equatable {
    var id = UUID()
    var title: String
    var body: String
    var author = "사용자"
    var created = Date()
}

struct SprintNote: Codable, Identifiable, Equatable {
    var id = UUID()
    var project: String
    var sprintID: UUID?
    var kind = "메모"
    var tags: [String] = []
    var revisions: [SprintRevision]
    var origin: String?
    var externalID: String?
    var accessible = true
    var localOnly = true
    var latest: SprintRevision { revisions[revisions.count - 1] }
}

struct SprintData: Codable, Equatable {
    var sprints: [Sprint] = []
    var tasks: [SprintTask] = []
    var blocks: [SprintBlock] = []
    var notes: [SprintNote] = []
    var drafts: [SprintNoteDraft] = []
    var proposals: [SprintProposal] = []
    var connections: [SprintConnection] = []
    var publications: [SprintPublication] = []
    var calendarLinks: [SprintCalendarLink] = []
    var trash: [SprintTrashEntry] = []
    var peer: PeerLedger?
    // Local approval receipts survive task edits and deletion. Older snapshots omit them.
    var expertLinks: [ExpertTaskLink]?
    var workspaceLinks: [SprintWorkspaceLink]?
    var principleExperiments: [PrincipleExperiment]?

    @discardableResult
    mutating func cancelRemainingBlocks(for taskIDs: Set<UUID>) -> Bool {
        guard !taskIDs.isEmpty else { return false }
        var changed = false
        for i in blocks.indices where taskIDs.contains(blocks[i].taskID) && SprintSchedule.editable(blocks[i]) {
            blocks[i].status = "취소"
            blocks[i].version += 1
            changed = true
        }
        return changed
    }

    mutating func removeNote(_ id: UUID) {
        purgePublications(for: id)
        proposals.removeAll { $0.noteIDs.contains(id) }
        drafts.removeAll { $0.noteID == id }
        guard let note = notes.first(where: { $0.id == id }) else { return }
        notes.removeAll { $0.id == id }
        func unlink(_ rows: inout [SprintTask]) {
            for i in rows.indices {
                let external = note.externalID != nil && rows[i].project == note.project && rows[i].externalID == note.externalID
                guard external || rows[i].sourceIDs.contains(id) else { continue }
                rows[i].sourceIDs.removeAll { $0 == id }
                if external { rows[i].externalID = nil }
                rows[i].updated = Date()
            }
        }
        unlink(&tasks)
        for i in trash.indices { unlink(&trash[i].tasks) }
    }
}

struct SprintIssue: LocalizedError {
    let errorDescription: String?
    init(_ text: String) { errorDescription = text }
}
