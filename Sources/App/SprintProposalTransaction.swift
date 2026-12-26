import Foundation

extension SprintProposal {
    func references() -> [SprintExcerpt] {
        var seen = Set<UUID>()
        return context.excerpts.filter { $0.externalID != nil && seen.insert($0.noteID).inserted }
    }

    private func applyTask(_ change: Change, to task: inout SprintTask) throws {
        if change.patch.kind == .criteria { task.criteria = change.patch.after }
        var links = change.patch.citations.compactMap { source($0)?.noteID }
        if let id = change.reference {
            guard let key = references().first(where: { $0.noteID == id })?.externalID,
                  task.externalID == nil || task.externalID == key else { throw SprintIssue("기존 작업 연결과 충돌합니다.") }
            task.externalID = key
            links.append(id)
        }
        for link in links where !task.sourceIDs.contains(link) { task.sourceIDs.append(link) }
    }

    // Build patches first. No mutation, even of the caller's temporary value, on a failed precondition.
    func apply(_ ids: Set<Int>, request: UUID, to data: inout SprintData, now: Date = Date()) throws {
        guard let index = data.proposals.firstIndex(where: { $0.id == id }) else { throw SprintIssue("삭제된 제안입니다.") }
        if let prior = data.proposals[index].history.first(where: { $0.id == request }) {
            guard prior.changes == ids else { throw SprintIssue("승인 범위가 변경됐습니다.") }
            return
        }
        guard data.proposals[index] == self else { throw SprintIssue("검토 내용이 변경됐습니다. 다시 확인하세요.") }
        try context.validate(data, review: review)
        let chosen = try selected(ids)
        var approval = Approval(id: request, date: now, changes: ids, review: review)
        var edits: [UUID: [(SprintExcerpt, String)]] = [:]
        var existing = currentTask
        for change in chosen {
            switch change.patch.kind {
            case .plan:
                guard let item = source(change.patch.target), item.plan, item.text == change.patch.before else { throw SprintIssue("수정 대상 오류") }
                edits[item.noteID, default: []].append((item, change.patch.after))
            case .create:
                if let sprint = change.sprintID, !data.sprints.contains(where: { $0.id == sprint }) { throw SprintIssue("스프린트가 삭제됐습니다.") }
                if let taskID = change.creationID,
                   data.tasks.contains(where: { $0.id == taskID }) ||
                   data.trash.contains(where: { $0.tasks.contains(where: { $0.id == taskID }) }) ||
                   approval.tasks.contains(where: { $0.after.id == taskID }) {
                    throw SprintIssue("이미 생성한 작업입니다. 작업 목록과 휴지통을 확인하세요.")
                }
                var task = SprintTask(id: change.creationID ?? UUID(), sprintID: change.sprintID, project: context.project, title: change.patch.after,
                                      criteria: change.patch.criteria, updated: now)
                try applyTask(change, to: &task)
                approval.tasks.append(TaskPair(before: nil, after: task))
            case .criteria, .link:
                guard var task = existing,
                      (change.patch.kind == .link ? task.title : task.criteria) == change.patch.before else {
                    throw SprintIssue("작업 기준이 변경되어 반영할 수 없습니다.")
                }
                try applyTask(change, to: &task)
                guard task != currentTask else { throw SprintIssue("#\(change.id) · 이미 반영된 작업입니다.") }
                existing = task
            }
        }
        if var task = existing, task != currentTask {
            task.updated = now
            approval.tasks.append(TaskPair(before: currentTask, after: task))
        }
        var revisions: [(Int, SprintRevision)] = []
        for (noteID, replacements) in edits {
            guard let i = data.notes.firstIndex(where: { $0.id == noteID }) else { throw SprintIssue("계획서가 없습니다.") }
            let base = data.notes[i].latest
            var bytes = Data(base.body.utf8)
            for (item, text) in replacements.sorted(by: { $0.0.start > $1.0.start }) {
                _ = try item.range(in: base.body)
                bytes.replaceSubrange(item.start..<(item.start + item.length), with: text.utf8)
            }
            let revision = SprintRevision(title: base.title, body: String(decoding: bytes, as: UTF8.self), author: "사용자 승인 · 개선안", created: now)
            revisions.append((i, revision))
            approval.revisions.append(RevisionPair(noteID: noteID, before: base.id, after: revision.id))
        }
        for (i, revision) in revisions { data.notes[i].revisions.append(revision) }
        for pair in approval.tasks {
            if let i = data.tasks.firstIndex(where: { $0.id == pair.after.id }) { data.tasks[i] = pair.after }
            else { data.tasks.append(pair.after) }
        }
        data.proposals[index].history.append(approval)
        for i in changes.indices where ids.contains(changes[i].id) { data.proposals[index].changes[i].status = .applied }
    }

    func undo(_ request: UUID, unlink: Bool, in data: inout SprintData, now: Date = Date()) throws {
        guard let index = data.proposals.firstIndex(where: { $0.id == id }), data.proposals[index] == self,
              let position = history.firstIndex(where: { $0.id == request && $0.undone == nil }) else { throw SprintIssue("이미 변경되거나 복원된 승인입니다.") }
        var approval = history[position]
        guard !changes.contains(where: { $0.status == .applied && !approval.changes.contains($0.id) && !approval.changes.isDisjoint(with: $0.patch.dependencies) }) else {
            throw SprintIssue("의존하는 승인부터 되돌리세요.")
        }
        var revisions: [(Int, SprintRevision)] = []
        for p in approval.revisions.indices {
            let pair = approval.revisions[p]
            guard let i = data.notes.firstIndex(where: { $0.id == pair.noteID }), data.notes[i].accessible,
                  data.notes[i].project == context.project, data.notes[i].latest.id == pair.after,
                  let old = data.notes[i].revisions.first(where: { $0.id == pair.before }) else { throw SprintIssue("계획서가 변경되어 복원을 중단했습니다.") }
            let restored = SprintRevision(title: old.title, body: old.body, author: "사용자 · 승인 되돌리기", created: now)
            revisions.append((i, restored))
            approval.revisions[p].restored = restored.id
        }
        var tasks: [(Int, SprintTask?)] = []
        for pair in approval.tasks {
            guard let i = data.tasks.firstIndex(where: { $0.id == pair.after.id }), data.tasks[i].project == context.project else {
                throw SprintIssue("작업이 이동 또는 삭제됐습니다.")
            }
            var task = data.tasks[i]
            if pair.before == nil && task == pair.after && task.status == "대기" && task.checkpoint == nil && !data.blocks.contains(where: { $0.taskID == task.id }) {
                tasks.append((i, nil)); continue
            }
            if let before = pair.before, before.criteria != pair.after.criteria {
                guard task.criteria == pair.after.criteria else { throw SprintIssue("완료 조건이 변경되었습니다. 작업을 확인하세요.") }
                task.criteria = before.criteria
            }
            if unlink || (task.status == "대기" && pair.before != nil) {
                let added = Set(pair.after.sourceIDs).subtracting(pair.before?.sourceIDs ?? [])
                task.sourceIDs.removeAll(where: added.contains)
                if task.externalID == pair.after.externalID { task.externalID = pair.before?.externalID }
            }
            if task != data.tasks[i] { task.updated = now; tasks.append((i, task)) }
        }
        for (i, revision) in revisions { data.notes[i].revisions.append(revision) }
        for (i, task) in tasks.sorted(by: { $0.0 > $1.0 }) {
            if let task { data.tasks[i] = task } else { data.tasks.remove(at: i) }
        }
        approval.undone = now
        approval.unlinked = unlink
        data.proposals[index].history[position] = approval
        for i in changes.indices where approval.changes.contains(changes[i].id) { data.proposals[index].changes[i].status = .undone }
    }
}
