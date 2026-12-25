import Foundation

struct SprintNoteDraft: Codable, Equatable, Identifiable {
    var id = UUID()
    var stamp = UUID()
    var noteID = UUID()
    var base: UUID?
    var project = ""
    var sprintID: UUID?
    var kind = "메모"
    var title = ""
    var body = ""
    var tags = ""
    var origin = ""
    var localOnly = true
    var updated = Date()

    init(sprintID: UUID?, plan: Bool = false) {
        self.sprintID = sprintID
        if plan {
            kind = "계획서"
            body = ["목표", "근거", "대안", "결정", "작업", "완료 기준"].map { "## \($0)\n" }.joined(separator: "\n")
        }
    }

    init(_ note: SprintNote) {
        noteID = note.id
        base = note.latest.id
        project = note.project
        sprintID = note.sprintID
        kind = note.kind
        title = note.latest.title
        body = note.latest.body
        tags = note.tags.joined(separator: ", ")
        origin = note.origin ?? ""
        localOnly = note.localOnly
    }

    var label: String { SprintNotebook.label(title, body) }
}

enum SprintNotebook {
    static let kinds = ["메모", "계획서", "결정", "질문", "외부 링크", "발췌"]

    static func label(_ title: String, _ body: String) -> String {
        if !title.allSatisfy(\.isWhitespace) { return title }
        return String(firstLine(body).prefix(60))
    }

    static func firstLine(_ body: String) -> Substring {
        let content = body.drop(while: \.isWhitespace)
        return content.isEmpty ? "제목 없음" : content.prefix { !$0.isNewline }
    }

    static func link(_ string: String) -> URL? {
        guard let url = URL(string: string), url.scheme?.lowercased() == "https", url.host?.isEmpty == false,
              url.user == nil, url.password == nil else { return nil }
        return url
    }

    static func matches(_ note: SprintNote, query: String, source: String, tag: String, since: Date?) -> Bool {
        guard note.accessible else { return query.isEmpty && source.isEmpty && tag.isEmpty && since == nil }
        if let since, note.latest.created < since { return false }
        guard source.isEmpty || (note.origin ?? "직접 작성").localizedStandardContains(source),
              tag.isEmpty || note.tags.contains(where: { $0.localizedStandardContains(tag) }) else { return false }
        return query.isEmpty || note.latest.title.localizedStandardContains(query) || note.latest.body.localizedStandardContains(query)
            || note.tags.contains { $0.localizedStandardContains(query) }
    }

    // Two windows can resume the same saved draft. A stale writer gets a new branch,
    // never the right to replace the other writer's work.
    static func save(_ draft: SprintNoteDraft, expected: UUID?, in data: inout SprintData) throws -> SprintNoteDraft {
        if draft.base != nil { _ = try editable(draft.noteID, in: data) }
        var copy = draft
        copy.stamp = UUID()
        copy.updated = Date()
        if let index = data.drafts.firstIndex(where: { $0.id == draft.id }) {
            if data.drafts[index].stamp == expected {
                data.drafts[index] = copy
                return copy
            }
            copy.id = UUID()
        } else if expected != nil {
            copy.id = UUID()
        }
        data.drafts.append(copy)
        return copy
    }

    static func discard(_ draft: SprintNoteDraft, in data: inout SprintData) throws {
        guard let index = data.drafts.firstIndex(where: { $0.id == draft.id && $0.stamp == draft.stamp }) else {
            throw SprintIssue("다른 창에서 임시 저장본이 변경되었습니다. 다시 확인하세요.")
        }
        data.drafts.remove(at: index)
    }

    private static func editable(_ id: UUID, in data: SprintData) throws -> Int {
        guard let i = data.notes.firstIndex(where: { $0.id == id }), data.notes[i].accessible, data.notes[i].externalID == nil else {
            throw SprintIssue("삭제했거나 편집할 수 없는 원본입니다.")
        }
        return i
    }

    static func commit(_ draft: SprintNoteDraft, in data: inout SprintData) throws {
        let origin = draft.origin.trimmingCharacters(in: .whitespacesAndNewlines)
        guard origin.isEmpty ? draft.kind != "외부 링크" : link(origin) != nil else { throw SprintIssue("로그인 정보 없는 HTTPS 원본 주소를 입력하세요.") }
        let revision = SprintRevision(title: draft.title, body: draft.body)
        var note = SprintNote(id: draft.noteID, project: draft.project, sprintID: draft.sprintID, kind: draft.kind,
                              revisions: [], origin: origin.isEmpty ? nil : origin, localOnly: draft.project.isEmpty || draft.localOnly)
        for raw in draft.tags.split(separator: ",") {
            let tag = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if !tag.isEmpty, !note.tags.contains(tag) { note.tags.append(tag) }
        }
        let existing = data.notes.firstIndex { $0.id == draft.noteID }
        if let existing {
            _ = try editable(draft.noteID, in: data)
            let previous = data.notes[existing]
            guard previous.latest.id == draft.base else { throw SprintIssue("원본 변경 · 최신 버전과 임시 저장본을 비교하세요.") }
            guard previous.project == draft.project || (previous.project.isEmpty && !data.tasks.contains { $0.sourceIDs.contains(previous.id) }) else {
                throw SprintIssue("프로젝트를 지정하려면 수신함 작업 연결을 먼저 해제하세요.")
            }
            note.revisions = previous.revisions
        } else if draft.base != nil { throw SprintIssue("삭제한 자료입니다.") }
        note.revisions.append(revision)
        try discard(draft, in: &data)
        if let existing { data.notes[existing] = note } else { data.notes.append(note) }
    }

    static func restore(_ revision: SprintRevision, of note: SprintNote, unlink: Bool, in data: inout SprintData) throws {
        let i = try editable(note.id, in: data)
        guard note == data.notes[i], note.revisions.contains(revision) else { throw SprintIssue("원본이 변경되었습니다. 다시 비교하세요.") }
        data.notes[i].revisions.append(SprintRevision(title: revision.title, body: revision.body, author: "사용자 · 복원"))
        if unlink {
            for index in data.tasks.indices where data.tasks[index].sourceIDs.contains(note.id) {
                data.tasks[index].sourceIDs.removeAll { $0 == note.id }
                data.tasks[index].updated = Date()
            }
        }
    }

    static func link(_ note: SprintNote, taskID: UUID, connected: Bool, in data: inout SprintData) throws {
        guard note.accessible, data.notes.contains(note), let i = data.tasks.firstIndex(where: { $0.id == taskID }),
              data.tasks[i].project == note.project else { throw SprintIssue("작업과 자료의 소속 및 접근 권한을 확인하세요.") }
        guard connected != data.tasks[i].sourceIDs.contains(note.id) else { return }
        if connected {
            data.tasks[i].sourceIDs.append(note.id)
        } else {
            data.tasks[i].sourceIDs.removeAll { $0 == note.id }
            if let key = note.externalID, data.tasks[i].externalID == key { data.tasks[i].externalID = nil }
        }
        data.tasks[i].updated = Date()
    }

    static func importTask(_ row: ProjectTaskRow, project: String, list: ProjectTaskList, into data: inout SprintData) throws -> UUID {
        guard !project.isEmpty, list.rows.contains(where: { $0.id == row.id }) else { throw SprintIssue("프로젝트 작업을 다시 선택하세요.") }
        let github = ["Issue", "PR"].contains(row.source)
        let path = row.source == "PR" ? "pull" : "issues"
        let origin = github ? "https://github.com/\(list.repo)/\(path)/\(row.id.dropFirst(row.source.count))" : row.source
        // A line number is a locator, never a durable object identity. Preserve a
        // separate excerpt rather than silently attaching it to a moved TODO.
        let key = row.id.hasPrefix("line:") ? "excerpt:\(UUID())" : "project-task:" + (github ? list.repo + ":" : "") + row.id
        let body = [row.status, row.detail].filter { !$0.isEmpty }.joined(separator: "\n")
        return try snapshot(key: key, project: project, origin: origin, kind: github ? row.source : row.kind,
                            revision: SprintRevision(title: row.title, body: body, author: row.source), into: &data)
    }

    static func snapshot(key: String, project: String, origin: String, kind: String, revision: SprintRevision, into data: inout SprintData) throws -> UUID {
        if let index = data.notes.firstIndex(where: { $0.project == project && $0.externalID == key }) {
            let previous = data.notes[index]
            guard previous.accessible else { throw SprintIssue("접근할 수 없는 원본입니다.") }
            if previous.latest.body != revision.body || previous.latest.title != revision.title || previous.latest.author != revision.author {
                data.notes[index].revisions.append(revision)
            }
            return previous.id
        }
        let note = SprintNote(project: project, kind: kind, revisions: [revision], origin: origin, externalID: key)
        data.notes.append(note)
        return note.id
    }
}
