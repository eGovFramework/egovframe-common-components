import Foundation

extension ProjectTaskRow {
    var isGitHub: Bool { source == "Issue" || source == "PR" }
    var isExcerpt: Bool { id.hasPrefix("line:") }

    // Even two identical TODOs can exchange positions. A location is unique only
    // inside one file version, not a durable ID across scans.
    var excerptKey: String {
        "line:\(fileRevision ?? ""):\(contextHash ?? ""):\(detail)"
    }
}

struct SprintSource: Identifiable {
    let project: String
    let row: ProjectTaskRow
    let list: ProjectTaskList

    var id: String {
        if row.isExcerpt { return row.excerptKey }
        return "project-task:" + (row.isGitHub ? list.repo.lowercased() + ":" : "") + row.id
    }

    var body: String { [row.status, row.detail].filter { !$0.isEmpty }.joined(separator: "\n") }

    func matches(_ revision: SprintRevision) -> Bool {
        revision.title == row.title && revision.body == body && revision.author == row.source
    }

    func check(_ fresh: ProjectTaskList) throws {
        guard !project.isEmpty, list.rows.contains(row) else { throw SprintIssue("출처를 다시 선택하세요.") }
        if row.isGitHub {
            // The user approved a GitHub *snapshot*. Never refresh it over the network here.
            guard !list.repo.isEmpty, fresh.repo == list.repo else {
                throw SprintIssue("GitHub origin이 변경됐습니다. 다시 조회하세요.")
            }
        } else {
            guard fresh.rows.contains(row), !row.isExcerpt || (row.fileRevision != nil && row.contextHash != nil) else {
                throw SprintIssue("원본이 이동했거나 변경됐습니다. 갱신된 목록에서 다시 비교하세요.")
            }
        }
    }

    func linked(in data: SprintData) -> SprintWorkspaceLink? {
        let key = id
        return data.workspaceLinks?.first { $0.kind == "source" && $0.project == project && $0.key == key }
    }

    // No title or line-number heuristic is allowed to pick an earlier excerpt.
    // Include renamed files and simultaneous title edits, excluding still-live rows.
    func candidates(in data: SprintData) -> [SprintWorkspaceLink] {
        guard row.isExcerpt, linked(in: data) == nil else { return [] }
        let previous = (data.workspaceLinks ?? []).filter {
            $0.kind == "source" && $0.project == project && $0.key.hasPrefix("line:")
        }
        guard !previous.isEmpty else { return [] }
        let live = Set(list.rows.lazy.filter(\.isExcerpt).map(\.excerptKey))
        let active = Set(data.tasks.lazy.filter { $0.project == project }.map(\.id))
        let visible = Set(data.notes.lazy.filter { $0.project == project && $0.accessible }.map(\.id))
        let pattern = ":\(row.contextHash ?? ""):"
        return previous.filter {
            !live.contains($0.key) && active.contains($0.taskID) && $0.noteID.map(visible.contains) == true
        }.sorted { $0.key.contains(pattern) && !$1.key.contains(pattern) }
    }

    func notebook(in data: SprintData) -> SprintNote? {
        guard !row.isExcerpt else { return nil }
        return data.notes.first { $0.project == project && sameReference($0.externalID) }
    }

    private func sameReference(_ reference: String?) -> Bool {
        if row.isGitHub { return reference?.caseInsensitiveCompare(id) == .orderedSame }
        return reference == id
    }

    func owners(in data: SprintData) -> [SprintTask] {
        let noteID = notebook(in: data)?.id
        let taskID = linked(in: data)?.taskID
        return data.tasks.filter { task in
            task.project == project && (task.id == taskID || sameReference(task.externalID) ||
                noteID.map { task.sourceIDs.contains($0) } == true)
        }
    }

    private func snapshot(previous: SprintNote?, in data: inout SprintData) throws -> UUID {
        if let previous {
            guard previous.localOnly, previous.accessible, let key = previous.externalID else {
                throw SprintIssue("이 Mac에서만 사용하는 접근 가능한 출처인지 확인하세요.")
            }
            return try SprintNotebook.snapshot(key: key, project: project, origin: previous.origin ?? row.source,
                                               kind: previous.kind, revision: SprintRevision(title: row.title, body: body, author: row.source), into: &data)
        }
        return try SprintNotebook.importTask(row, project: project, list: list, into: &data)
    }

    // Called inside a single SprintStore.update after a local list refresh.
    func approve(_ draft: SprintTask, replacing original: SprintTask?, previous: SprintWorkspaceLink?,
                 baseline: SprintData, fresh: ProjectTaskList, in data: inout SprintData) throws {
        try check(fresh)
        let stale = SprintIssue("연결·작업·자료가 변경됐습니다. 최신 상태에서 다시 비교하세요.")
        guard draft.project == project, let sprintID = draft.sprintID,
              let sprint = baseline.sprints.first(where: { $0.id == sprintID }), data.sprints.contains(sprint),
              !draft.title.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !(draft.assignee ?? "").trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              !draft.criteria.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            throw SprintIssue("스프린트·제목·담당자·완료 조건을 확인하세요.")
        }
        if let original {
            guard original.id == draft.id, original.project == project, baseline.tasks.contains(original),
                  data.tasks.contains(original), SprintSchedule.canEdit(original, in: data) else { throw stale }
        } else if data.tasks.contains(where: { $0.id == draft.id }) { throw stale }
        let exact = linked(in: data)
        guard exact == linked(in: baseline), exact == nil || previous == exact,
              notebook(in: data) == notebook(in: baseline) else { throw stale }
        let owners = owners(in: data)
        if let exact, !owners.contains(where: { $0.id == exact.taskID }) {
            throw SprintIssue("휴지통의 연결 작업을 먼저 복원하거나 영구 삭제하세요.")
        }
        guard owners.isEmpty || owners.contains(where: { $0.id == draft.id }) else {
            throw SprintIssue("이미 연결된 작업을 선택하세요.")
        }
        var note = notebook(in: data)
        if let previous {
            guard previous.taskID == draft.id, data.links(for: draft).contains(previous),
                  previous == exact || candidates(in: baseline).contains(previous),
                  let old = data.notes.first(where: { $0.id == previous.noteID }), baseline.notes.contains(old),
                  old.project == project, draft.sourceIDs.contains(old.id) else { throw stale }
            if row.isExcerpt, previous != exact, fresh.rows.contains(where: { $0.isExcerpt && $0.excerptKey == previous.key }) {
                throw stale
            }
            note = old
        }
        let noteID = try snapshot(previous: note, in: &data)
        guard let saved = data.notes.first(where: { $0.id == noteID }) else { throw stale }
        var task = draft
        if !task.sourceIDs.contains(noteID) { task.sourceIDs.append(noteID) }
        if task != original { try SprintSchedule.saveTask(task, replacing: original, in: &data) }
        if let previous, previous.key != id { data.unlinkWorkspace(previous.id) }
        var link = SprintWorkspaceLink(taskID: task.id, project: project, kind: "source", key: id,
                                       revision: saved.latest.id.uuidString, label: row.title, path: row.detail)
        link.noteID = noteID
        try data.linkWorkspace(link)
    }

    static func unlink(_ link: SprintWorkspaceLink, task: SprintTask, in data: inout SprintData) throws {
        guard link.kind == "source", data.tasks.contains(task), data.links(for: task).contains(link),
              let note = data.notes.first(where: { $0.id == link.noteID }) else {
            throw SprintIssue("출처 또는 작업이 변경됐습니다. 다시 확인하세요.")
        }
        try SprintNotebook.link(note, taskID: task.id, connected: false, in: &data)
        data.unlinkWorkspace(link.id)
    }
}
