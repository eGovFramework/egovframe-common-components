import Foundation
import Testing
@testable import MaruWorkbench

struct ForgeSprintTests {
    let project = "/fixture/forge"
    let sprint = Sprint(title: "검토", goal: "", start: Date(), end: Date().addingTimeInterval(86400))

    private func source(_ id: String, title: String = "작업") -> SprintSource {
        let target = ForgeInfo.Repository(id: 73, level: 30, name: "team/repo", branch: "trunk", visibility: "public", readOnly: false)
        let info = ForgeInfo(host: "gitlab.com", account: "user", base: "a", revision: "b", url: "https://gitlab.com/team/repo",
                             protected: true, user: 44, source: target, target: target,
                             tree: ForgeInfo.Tree(key: "checkout", branch: "topic", sha: "head", path: project))
        let item = ForgeItem(id: id, title: title, detail: "검토 필요", state: "opened", url: info.url + "/-/issues/12",
                             version: "1", number: 12, sha: nil)
        return ForgeMatch.source(item, project: project, info: info, section: "issues")
    }

    @Test func downloadedAssetRejectsSameSizeReplacementAndSymlink() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: dir) }
        let file = dir.appendingPathComponent("item")
        let link = dir.appendingPathComponent("link")
        let asset = ForgeAsset(name: "item", digest: "sha256:ba7816bf8f01cfea414140de5dae2223b00361a396177a9cb410ff61f20015ad", size: 3)
        try Data("abc".utf8).write(to: file)
        #expect(try asset.verify(file))
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(throws: SprintIssue.self) { try asset.verify(link) }
        try Data("abd".utf8).write(to: file)
        #expect(try !asset.verify(file))
    }

    @Test func draftRecoveryKeepsRepliesSeparateAcrossAccountsAndThreads() {
        let repo = ForgeInfo.Repository(id: 73, level: 30, name: "team/repo", branch: "trunk", visibility: "public", readOnly: false)
        func tag(_ user: Int, _ thread: String, _ body: String) -> String {
            let info = ForgeInfo(host: "gitlab.com", account: "user", base: "a", revision: "b", url: "https://gitlab.com/team/repo",
                                 protected: true, user: user, source: repo, target: repo,
                                 tree: ForgeInfo.Tree(key: "checkout", branch: "topic", sha: "head", path: project))
            let request = ForgeRequest(object: "mr", operation: "reply", body: body, thread: thread)
            return ForgeSubmission(request: request, info: info, project: project, item: nil, intent: "리뷰 반영").draftTag
        }
        let saved = tag(42, "first", "답변")
        #expect(saved == tag(42, "first", "수정한 답변"))
        #expect(saved != tag(43, "first", "답변"))
        #expect(saved != tag(42, "another", "답변"))
    }

    @Test func todayResumesTheExactAccessibleSourceWithoutOpeningRemovedWork() throws {
        let id = "forge:gitlab.com:44:73:issues:52"
        let issue = source(id)
        let initial = SprintData(sprints: [sprint])
        var data = initial
        let task = SprintTask(sprintID: sprint.id, project: project, title: "작업", criteria: "검사", assignee: "담당")
        try issue.approve(task, replacing: nil, previous: nil, baseline: initial, fresh: issue.list, in: &data)
        let link = try #require(ForgeResume.active(in: data).first)
        #expect(link.task.id == task.id)
        #expect(link.object == id && link.number == 12 && link.section == "issues")
        data.notes[0].accessible = false
        #expect(ForgeResume.active(in: data).isEmpty)
        data.notes[0].accessible = true
        data.tasks[0].status = "완료"
        #expect(ForgeResume.active(in: data).isEmpty)
        data.tasks[0].status = "대기"
        data.workspaceLinks?[0].path = "https://other.example/group/repo/-/issues/12"
        #expect(ForgeResume.active(in: data).isEmpty)
    }

    @Test func sameIdentityUpdatesExistingWorkAndConcurrentCreationIsRejected() throws {
        let id = "forge:gitlab.com:44:73:issues:52"
        let first = source(id)
        let initial = SprintData(sprints: [sprint])
        var data = initial
        let draft = SprintTask(sprintID: sprint.id, project: project, title: "문서 수정", criteria: "검사", assignee: "담당")
        try first.approve(draft, replacing: nil, previous: nil, baseline: initial, fresh: first.list, in: &data)
        var second = draft
        second.id = UUID()
        #expect(throws: SprintIssue.self) {
            try first.approve(second, replacing: nil, previous: nil, baseline: initial, fresh: first.list, in: &data)
        }
        let changed = source(id, title: "리뷰 반영")
        let before = data
        let owner = try #require(changed.owners(in: data).first)
        #expect(owner.id == draft.id)
        try changed.approve(owner, replacing: owner, previous: changed.linked(in: before), baseline: before, fresh: changed.list, in: &data)
        #expect(data.tasks == [owner])
        #expect(data.notes.count == 1)
        #expect(data.notes.first?.latest.title == "리뷰 반영")
        #expect(data.links(for: owner).count == 1)
        #expect(source("forge:gitlab.com:44:73:requests:52").owners(in: data).isEmpty)
        #expect(source("forge:gitlab.com:44:74:issues:52").owners(in: data).isEmpty)
    }
}
