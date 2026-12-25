import Foundation
import Testing
@testable import MaruWorkbench

struct SprintConnectorTests {
    let now = Date(timeIntervalSince1970: 1_800_000_000)
    let identity = SprintGitHubIdentity(account: "tester", accountID: "A", workspace: "alpha/repo", ownerID: "O",
        repositoryID: "R", visibility: "PRIVATE", fork: true, permission: "WRITE", issues: true)

    private func fixture() throws -> (SprintData, SprintPublication) {
        let scope = SprintConnection(host: "github.com", account: identity.account, workspace: identity.workspace,
                                     project: "/fixture", allowWrite: true, github: identity)
        let note = SprintNote(project: scope.project, revisions: [.init(title: "기한", body: "다음 주")], localOnly: false)
        let item = SprintPublication(connectionID: scope.id, noteID: note.id, revisionID: note.latest.id,
            target: scope.workspace, operation: "이슈 생성", base: identity.repositoryID,
            expires: now.addingTimeInterval(60), github: identity, project: scope.project)
        var data = SprintData()
        data.connections = [scope]; data.notes = [note]
        try data.enqueueGitHub(item, now: now)
        return (data, item)
    }

    @Test func lostResponseRequiresReconciliationAcrossRestart() throws {
        var (data, item) = try fixture()
        let request = try data.beginGitHubPost(item, now: now)
        #expect(request.publicationID == item.id)
        data = try JSONDecoder().decode(SprintData.self, from: JSONEncoder().encode(data))
        data.finishGitHubPost(item, response: .init(error: "offline"), reconcile: false)
        #expect(throws: SprintIssue.self) { _ = try data.beginGitHubPost(item, now: now) }
        item.id = UUID(); item.approvalID = UUID()
        #expect(throws: SprintIssue.self) { try data.enqueueGitHub(item, now: now) }
        let pending = data.publications[0]
        data.finishGitHubPost(pending, response: .init(identity: identity, resultID: "issue"), reconcile: true)
        #expect(data.publications[0].resultID == "issue")
        data.purgePublications(for: item.noteID)
        #expect(data.publications.isEmpty)
    }

    @Test func staleAuthorityAndContentDoNotSend() throws {
        var (data, item) = try fixture()
        #expect(throws: SprintIssue.self) { _ = try data.beginGitHubPost(item, now: item.expires) }
        data.connections[0].github?.accountID = "B"
        #expect(throws: SprintIssue.self) { _ = try data.beginGitHubPost(item, now: now) }
        data.connections[0].github = identity
        data.notes[0].localOnly = true
        #expect(throws: SprintIssue.self) { _ = try data.beginGitHubPost(item, now: now) }
        data.notes[0].localOnly = false
        data.notes[0].revisions.append(.init(title: "기한", body: "오늘"))
        #expect(throws: SprintIssue.self) { _ = try data.beginGitHubPost(item, now: now) }
    }

    @Test func revocationAndRepeatedReadsAreScoped() throws {
        var (data, _) = try fixture()
        let scope = data.connections[0]
        var other = scope
        other.id = UUID(); other.workspace = "beta/repo"; other.github?.workspace = other.workspace
        data.connections.append(other)
        let task = SprintTask(project: scope.project, title: "검토", status: "진행 중")
        data.tasks.append(task)
        let row = SprintGitHubItem(id: "obj", number: 7, title: "점검", state: "CLOSED", updatedAt: "v2", __typename: "Issue", body: "완료")
        for connection in [scope, scope, other] { try data.importGitHub(row, from: connection, taskID: connection == scope ? task.id : nil) }
        #expect(data.notes.count == 3)
        #expect(data.notes[1].revisions.count == 1)
        #expect(data.tasks[0].status == "진행 중")
        #expect(data.tasks[0].sourceIDs == [data.notes[1].id])
        data.applyGitHubScope(SprintGitHubService.Response(error: "access").applying(to: scope))
        #expect(!data.notes[1].accessible && data.notes[2].accessible)
        #expect(data.publications.isEmpty)
        #expect(throws: SprintIssue.self) { try data.importGitHub(row, from: scope, taskID: nil) }
    }
}
