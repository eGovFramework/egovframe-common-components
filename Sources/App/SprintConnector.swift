import Foundation

struct SprintConnection: Identifiable, Codable, Equatable {
    var id = UUID()
    var service = "GitHub"
    var host: String
    var account: String
    var workspace: String
    var project: String
    var allowRead = true
    var allowModel = false
    var allowWrite = false
    var paused = false
    var revoked = false
    var lastSuccess: Date?
    var lastError: String?
    var retryAfter: Date?
    var github: SprintGitHubIdentity?
    var page: SprintGitHubPage?

    var active: Bool { allowRead && !paused && !revoked }
    func externalID(_ object: String) -> String { id.uuidString + ":" + object }
    func owns(_ note: SprintNote) -> Bool {
        note.project == project && note.externalID?.hasPrefix(externalID("")) == true
    }
}

struct SprintPublication: Identifiable, Codable, Equatable {
    var id = UUID()
    var connectionID: UUID
    var noteID: UUID
    var revisionID: UUID
    var target: String
    var operation: String
    var base: String
    var approvalID = UUID()
    var expires = Date().addingTimeInterval(900)
    var state = "대기"
    var resultID: String?
    var github: SprintGitHubIdentity?
    var number: Int?
    var project: String?
    var noteIDs: Set<UUID> { [noteID] }

    func matches(_ other: Self) -> Bool {
        github == other.github && noteID == other.noteID && revisionID == other.revisionID &&
        operation == other.operation && number == other.number
    }

    func source(in data: SprintData, now: Date = Date()) throws -> SprintRevision {
        guard expires > now, state == "대기", let github,
              let scope = data.connections.first(where: { $0.id == connectionID }),
              scope.active, scope.allowWrite, scope.service == "GitHub", scope.host == "github.com",
              scope.github == github, github.workspace == scope.workspace, github.account == scope.account,
              scope.project == project, (scope.retryAfter ?? .distantPast) <= now,
              let note = data.notes.first(where: { $0.id == noteID }), note.project == project,
              note.latest.id == revisionID else { throw SprintIssue("계정, 권한, 승인 기한 또는 노트가 변경되었습니다. 다시 검토하세요.") }
        let revision = try note.exportRevision()
        guard !revision.body.isEmpty, revision.body.utf8.count <= 60000,
              number != nil || (github.issues && !revision.title.isEmpty && revision.title.unicodeScalars.count <= 256) else {
            throw SprintIssue("이슈 제목(1~256자), 본문(1~60,000바이트) 및 이슈 사용 여부를 확인하세요.")
        }
        return revision
    }
}

extension SprintNote {
    func exportRevision() throws -> SprintRevision {
        guard accessible, !project.isEmpty, !localOnly, externalID == nil,
              !SprintProposalPreview.restricted(latest.title), !SprintProposalPreview.restricted(latest.body) else {
            throw SprintIssue("외부 발췌, 로컬 전용, 미분류 또는 민감한 내용이 있는 노트는 반출할 수 없습니다.")
        }
        return latest
    }
}

extension SprintData {
    mutating func purgePublications(for noteID: UUID) {
        publications.removeAll { $0.noteIDs.contains(noteID) }
    }

    mutating func enqueueGitHub(_ item: SprintPublication, now: Date = Date()) throws {
        _ = try item.source(in: self, now: now)
        guard !publications.contains(where: {
            $0.approvalID == item.approvalID || $0.id == item.id ||
            ($0.matches(item) && $0.state != "충돌" && ($0.state != "대기" || $0.expires > now))
        }) else { throw SprintIssue("같은 변경이 이미 대기 중이거나 발행되었습니다. 먼저 발행 결과를 확인하세요.") }
        publications.removeAll { $0.matches(item) && ($0.state == "충돌" || $0.expires <= now) }
        publications.append(item)
    }

    mutating func applyGitHubScope(_ scope: SprintConnection, disconnect: Bool = false) {
        guard let i = connections.firstIndex(where: { $0.id == scope.id && $0.service == "GitHub" }) else { return }
        if disconnect || !scope.allowWrite || !scope.active {
            publications.removeAll { $0.connectionID == scope.id && ["대기", "충돌"].contains($0.state) }
        }
        if disconnect || scope.revoked || !scope.allowRead {
            for n in notes.indices where scope.owns(notes[n]) { notes[n].accessible = false }
            if disconnect { connections.remove(at: i); return }
        }
        connections[i] = scope
        if scope.revoked || !scope.allowRead { connections[i].page = nil }
    }

    mutating func importGitHub(_ item: SprintGitHubItem, from scope: SprintConnection, taskID: UUID?) throws {
        guard scope.active, connections.contains(scope), let body = item.body, let url = item.original(scope),
              !SprintProposalPreview.restricted(item.title), !SprintProposalPreview.restricted(body) else {
            throw SprintIssue("연결 권한 또는 원문에 포함된 민감한 정보를 확인하세요.")
        }
        let key = scope.externalID(item.id)
        let revision = SprintRevision(title: item.title, body: body, author: "GitHub · \(item.state) · \(item.updatedAt)")
        let noteID: UUID
        if let i = notes.firstIndex(where: { $0.externalID == key }) {
            guard scope.owns(notes[i]) else { throw SprintIssue("자료의 프로젝트가 다릅니다.") }
            let old = notes[i].latest
            if old.title != revision.title || old.body != body || old.author != revision.author {
                notes[i].revisions.append(revision)
            }
            notes[i].accessible = true
            notes[i].localOnly = !scope.allowModel
            noteID = notes[i].id
        } else {
            let note = SprintNote(project: scope.project, kind: "발췌", revisions: [revision], origin: url.absoluteString,
                                  externalID: key, localOnly: !scope.allowModel)
            notes.append(note)
            noteID = note.id
        }
        if let taskID {
            guard let i = tasks.firstIndex(where: { $0.id == taskID && $0.project == scope.project }),
                  tasks[i].externalID == nil || tasks[i].externalID == key else { throw SprintIssue("작업의 프로젝트 또는 기존 연결이 변경되었습니다.") }
            if !tasks[i].sourceIDs.contains(noteID) { tasks[i].sourceIDs.append(noteID) }
            tasks[i].externalID = key
            tasks[i].updated = Date()
        }
    }
}

struct SprintGitHubIdentity: Codable, Equatable {
    var account, accountID, workspace, ownerID, repositoryID, visibility: String
    var fork: Bool
    var permission: String
    var issues: Bool
    var label: String { "@\(account) · \(workspace) · \(fork ? "포크" : "원본") · \(visibility) · \(permission)" }
}

struct SprintGitHubItem: Identifiable, Codable, Equatable {
    var id: String
    var number: Int
    var title, state, updatedAt, __typename: String
    var body: String?
    var base: String { id + ":" + updatedAt }
    var label: String { "#\(number) · \(state) · \(title)" }

    func original(_ scope: SprintConnection) -> URL? {
        guard scope.host == "github.com", scope.workspace.range(of: #"\A[A-Za-z0-9-]{1,39}/[A-Za-z0-9_.-]{1,100}\z"#, options: .regularExpression) != nil,
              ![".", ".."].contains(String(scope.workspace.split(separator: "/").last ?? "")), number > 0 else { return nil }
        let kind = __typename == "PullRequest" ? "pull" : "issues"
        return URL(string: "https://github.com/\(scope.workspace)/\(kind)/\(number)")
    }
}

struct SprintGitHubPage: Codable, Equatable {
    var pull: Bool
    var rows: [SprintGitHubItem]
    var cursor: String?
}
