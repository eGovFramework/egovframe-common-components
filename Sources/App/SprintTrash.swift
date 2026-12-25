import Foundation

struct SprintSelection: Equatable {
    var sprints = Set<UUID>()
    var tasks = Set<UUID>()
    var blocks = Set<UUID>()
    var count: Int { sprints.count + tasks.count + blocks.count }
}

struct SprintTrashEntry: Codable, Equatable, Identifiable {
    let id: UUID
    let deleted: Date
    let sprints: [Sprint]
    var tasks: [SprintTask]
    let blocks: [SprintBlock]
    let links: [SprintCalendarLink]
    let retainedTasks: [UUID: UUID]
    let notes: [UUID: UUID]
    let drafts: [UUID: UUID]
    let label: String
    // `notes` tracks detached sprint memberships, not the contents of a deleted note.
    var deletedNote: SprintNote?
    var expires: Date { deleted.addingTimeInterval(30 * 86400) }
    var summary: String {
        if let deletedNote { return "공유 자료 1개 · 버전 \(deletedNote.revisions.count)개" }
        return "스프린트 \(sprints.count)개 · 작업 \(tasks.count)개 · 예약 \(blocks.count)개"
    }
}

struct SprintDeletion {
    let selection: SprintSelection
    let includeTasks: Bool
    let wholeSeries: Bool
    let entry: SprintTrashEntry

    init(_ selection: SprintSelection, in data: SprintData, includeTasks: Bool = false,
         wholeSeries: Bool = false, now: Date = Date(), id: UUID = UUID()) throws {
        self.selection = selection
        self.includeTasks = includeTasks
        self.wholeSeries = wholeSeries
        let sprints = data.sprints.filter { selection.sprints.contains($0.id) }
        let selected = data.blocks.filter { selection.blocks.contains($0.id) }
        let explicit = data.tasks.filter { selection.tasks.contains($0.id) }
        guard selection.count > 0, sprints.count + explicit.count + selected.count == selection.count else {
            throw SprintIssue("선택한 항목이 변경됐습니다. 다시 선택하세요.")
        }
        let series = wholeSeries ? Set(selected.compactMap(\.seriesID)) : []
        var taskIDs = selection.tasks
        var retained = [UUID: UUID]()
        for task in data.tasks {
            guard let sprint = task.sprintID, selection.sprints.contains(sprint) else { continue }
            if includeTasks { taskIDs.insert(task.id) }
            else if !taskIDs.contains(task.id) { retained[task.id] = sprint }
        }
        let tasks = data.tasks.filter { taskIDs.contains($0.id) }
        let blocks = data.blocks.filter {
            taskIDs.contains($0.taskID) || selection.blocks.contains($0.id) || $0.seriesID.map(series.contains) == true
        }
        let affected = taskIDs.union(retained.keys).union(blocks.map(\.taskID))
        let busy = data.tasks.contains { affected.contains($0.id) && ["진행 중", "승인 대기"].contains($0.status) }
        guard !busy, !data.blocks.contains(where: { affected.contains($0.taskID) && ["진행 중", "승인 대기"].contains($0.status) }) else {
            throw SprintIssue("진행 중이거나 승인을 기다리는 작업이 있습니다. 먼저 일시 중지하거나 승인 대기를 해제하세요.")
        }
        func detached<T: Identifiable>(_ items: [T], _ key: KeyPath<T, UUID?>) -> [UUID: UUID] where T.ID == UUID {
            guard !selection.sprints.isEmpty else { return [:] }
            var result = [UUID: UUID]()
            for item in items {
                if let parent = item[keyPath: key], selection.sprints.contains(parent) { result[item.id] = parent }
            }
            return result
        }
        let ids = Set(blocks.map(\.id))
        let label = sprints.first?.title ?? tasks.first?.title ?? data.tasks.first { $0.id == blocks.first?.taskID }?.title ?? "예약"
        entry = SprintTrashEntry(id: id, deleted: now, sprints: sprints, tasks: tasks, blocks: blocks,
            links: data.calendarLinks.filter { ids.contains($0.blockID) }, retainedTasks: retained,
            notes: detached(data.notes, \.sprintID), drafts: detached(data.drafts, \.sprintID), label: label)
    }

    func commit(to data: inout SprintData) throws {
        let current = try SprintDeletion(selection, in: data, includeTasks: includeTasks, wholeSeries: wholeSeries,
                                         now: entry.deleted, id: entry.id)
        guard current.entry == entry else { throw SprintIssue("삭제 범위가 변경됐습니다. 다시 검토하세요.") }
        let taskIDs = Set(entry.tasks.map(\.id)), blockIDs = Set(entry.blocks.map(\.id))
        data.sprints.removeAll { selection.sprints.contains($0.id) }
        data.tasks.removeAll { taskIDs.contains($0.id) }
        data.blocks.removeAll { blockIDs.contains($0.id) }
        data.calendarLinks.removeAll { blockIDs.contains($0.blockID) }
        for i in data.tasks.indices where entry.retainedTasks[data.tasks[i].id] != nil { data.tasks[i].sprintID = nil }
        for i in data.notes.indices where entry.notes[data.notes[i].id] != nil { data.notes[i].sprintID = nil }
        for i in data.drafts.indices where entry.drafts[data.drafts[i].id] != nil { data.drafts[i].sprintID = nil }
        data.trash.append(entry)
    }
}

extension SprintData {
    mutating func trashSharedNote(_ id: UUID, resolving: Bool) throws {
        guard let note = notes.first(where: { $0.id == id }) else { throw SprintIssue("삭제할 자료가 없습니다.") }
        guard !drafts.contains(where: { $0.noteID == id }) else { throw SprintIssue("임시 저장본을 먼저 정리하세요.") }
        if !resolving && (tasks.contains { $0.sourceIDs.contains(id) } ||
            trash.contains { $0.tasks.contains { $0.sourceIDs.contains(id) } } ||
            proposals.contains { $0.noteIDs.contains(id) } || publications.contains { $0.noteID == id }) {
            throw SprintIssue("자료를 휴지통으로 이동하면 작업 연결과 제안 또는 발행 기록이 제거됩니다. 확인하세요.")
        }
        removeNote(id)
        trash.append(SprintTrashEntry(id: UUID(), deleted: Date(), sprints: [], tasks: [], blocks: [], links: [],
                                     retainedTasks: [:], notes: [:], drafts: [:], label: note.latest.title, deletedNote: note))
    }

    func restoredBlocks(for entry: SprintTrashEntry) -> [SprintBlock] {
        guard !entry.blocks.isEmpty else { return [] }
        let done = Set(tasks.lazy.filter { $0.status == "완료" }.map(\.id))
        var restored = entry.blocks
        for i in restored.indices {
            if done.contains(restored[i].taskID) && SprintSchedule.editable(restored[i]) { restored[i].status = "취소" }
            // An alert delivered before deletion must not open the restored booking.
            restored[i].version += 1
        }
        return restored
    }

    mutating func restore(_ entry: SprintTrashEntry, now: Date = Date(), acceptOverlaps: Bool = false) throws {
        guard let index = trash.firstIndex(of: entry), entry.expires > now else { throw SprintIssue("복원 기간이 끝났거나 이미 처리한 항목입니다.") }
        if var note = entry.deletedNote {
            guard !notes.contains(where: { $0.id == note.id }), !drafts.contains(where: { $0.noteID == note.id }),
                  !sprints.contains(where: { $0.id == note.id }), !tasks.contains(where: { $0.id == note.id }),
                  !blocks.contains(where: { $0.id == note.id }) else { throw SprintIssue("이미 사용 중인 항목입니다.") }
            if let parent = note.sprintID, !sprints.contains(where: { $0.id == parent }) { note.sprintID = nil }
            notes.append(note)
            trash.remove(at: index)
            return
        }
        let sprintIDs = Set(sprints.map(\.id)), taskIDs = Set(tasks.map(\.id)), blockIDs = Set(blocks.map(\.id))
        guard !entry.sprints.contains(where: { sprintIDs.contains($0.id) }),
              !entry.tasks.contains(where: { taskIDs.contains($0.id) }),
              !entry.blocks.contains(where: { blockIDs.contains($0.id) }) else { throw SprintIssue("이미 사용 중인 항목입니다.") }
        let available = taskIDs.union(entry.tasks.map(\.id))
        guard entry.blocks.allSatisfy({ available.contains($0.taskID) }) else {
            throw SprintIssue("예약의 원래 작업이 없습니다. 휴지통에서 작업을 먼저 복원하세요.")
        }
        let restored = restoredBlocks(for: entry)
        if !acceptOverlaps && !SprintSchedule.conflicts(restored, with: blocks).isEmpty {
            throw SprintIssue("겹치는 예약이 있습니다. 시간을 확인하고 겹침 허용을 선택하세요.")
        }
        let parents = sprintIDs.union(entry.sprints.map(\.id))
        let sources = Set(notes.filter(\.accessible).map(\.id))
        sprints.append(contentsOf: entry.sprints)
        for var task in entry.tasks {
            if let id = task.sprintID, !parents.contains(id) { task.sprintID = nil }
            task.sourceIDs.removeAll { !sources.contains($0) }
            tasks.append(task)
        }
        for i in tasks.indices where tasks[i].sprintID == nil && entry.retainedTasks[tasks[i].id] != nil {
            tasks[i].sprintID = entry.retainedTasks[tasks[i].id]
        }
        for i in notes.indices where notes[i].sprintID == nil && entry.notes[notes[i].id] != nil { notes[i].sprintID = entry.notes[notes[i].id] }
        for i in drafts.indices where drafts[i].sprintID == nil && entry.drafts[drafts[i].id] != nil { drafts[i].sprintID = entry.drafts[drafts[i].id] }
        blocks.append(contentsOf: restored)
        calendarLinks.append(contentsOf: entry.links)
        trash.remove(at: index)
    }

    mutating func purge(_ entries: [SprintTrashEntry]) throws {
        let ids = Set(entries.map(\.id))
        guard !entries.isEmpty, trash.filter({ ids.contains($0.id) }) == entries else {
            throw SprintIssue("휴지통이 변경됐습니다. 다시 확인하세요.")
        }
        let removedTasks = Set(entries.lazy.flatMap(\.tasks).map(\.id))
        for other in trash where !ids.contains(other.id) {
            if other.blocks.contains(where: { removedTasks.contains($0.taskID) }) {
                throw SprintIssue("이 작업의 예약이 다른 삭제 묶음에 있습니다. 작업을 복원하거나 ‘\(other.label)’ 예약 묶음을 먼저 영구 삭제하세요.")
            }
        }
        trash.removeAll { ids.contains($0.id) }
    }
}
