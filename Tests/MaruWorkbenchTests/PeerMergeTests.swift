import Foundation
import Testing
@testable import MaruWorkbench

struct PeerMergeTests {
    private let start = Date(timeIntervalSince1970: 1_700_000_000)

    private func workspace() -> (SprintData, PeerScope) {
        let sprint = Sprint(title: "출시", goal: "백업", start: start, end: start.addingTimeInterval(3_600), zone: "Asia/Seoul")
        let note = SprintNote(project: "/source", sprintID: sprint.id, kind: "계획서", tags: ["기존"],
                              revisions: [SprintRevision(title: "검토", body: "하나\n둘\n셋\n")])
        let task = SprintTask(sprintID: sprint.id, project: "/source", title: "점검", checkpoint: "private", sourceIDs: [note.id])
        let block = SprintBlock(taskID: task.id, start: start, end: sprint.end, zone: "America/New_York",
                                reminder: start.addingTimeInterval(-600), seriesID: UUID())
        return (SprintData(sprints: [sprint], tasks: [task], blocks: [block], notes: [note]),
                PeerScope(sprints: [sprint.id], notes: [note.id], blocks: true, projects: [UUID(): task.project]))
    }

    @Test func textHunksPreserveLinesAndRejectOverlaps() throws {
        let (data, scope) = workspace()
        let base = try #require(try PeerMerge.export(data, scope: scope).first { $0.kind == .note })
        var left = base, right = base
        left.fields["body"] = "머리\n하나\n둘\n셋!\n"
        right.fields["body"] = "하나\n두 번째\n셋\n"
        right.fields["title"] = "공통"
        let merged = try #require(try PeerMerge.merge(base: base, local: left, remote: right))
        #expect(merged.fields["body"] == "머리\n하나\n두 번째\n셋!\n")
        #expect(merged.fields["title"] == "공통")
        #expect(try PeerMerge.merge(base: base, local: right, remote: left) == merged)
        left.fields["body"] = "하나\n다른 문장\n셋\n"
        #expect(throws: SprintIssue.self) { try PeerMerge.merge(base: base, local: left, remote: right) }
        var line = base
        line.fields["body"] = "기능 1 · 버전 2\r\n"
        left.fields["body"] = "기능 3 · 버전 2\r\n"
        right.fields["body"] = "기능 1 · 버전 4\r\n"
        #expect(try PeerMerge.merge(base: line, local: left, remote: right)?.fields["body"] == "기능 3 · 버전 4\r\n")
    }

    @Test func profileSetsPreserveRemovalsAndIndependentAdditions() throws {
        let base = PeerProfile(roles: [.agent, .build], tags: ["집", "서재"])
        var left = base, right = base
        left.tags = ["서재", "회의"]
        left.roles = [.agent, .storage]
        right.tags.insert("작업")
        right.roles.insert(.inference)
        let merged = try #require(try PeerMerge.merge(base: base.record(), local: left.record(), remote: right.record()))
        let decoded = try PeerProfile.decode(merged)
        #expect(decoded.tags == ["서재", "회의", "작업"])
        #expect(decoded.roles == [.agent, .storage, .inference])
    }

    @Test func ancestryAndChronologyAreNotLastWriterWins() throws {
        let (data, scope) = workspace()
        let base = try #require(try PeerMerge.export(data, scope: scope).first { $0.kind == .sprint })
        var left = base, right = base
        left.fields["start"] = String(start.addingTimeInterval(2_000).timeIntervalSince1970)
        right.fields["end"] = String(start.addingTimeInterval(1_000).timeIntervalSince1970)
        #expect(throws: SprintIssue.self) { try PeerMerge.merge(base: base, local: left, remote: right) }
        #expect(throws: SprintIssue.self) { try PeerMerge.merge(base: nil, local: base, remote: base) }
        #expect(throws: SprintIssue.self) { try PeerMerge.merge(base: base, local: nil, remote: right) }
        #expect(try PeerMerge.merge(base: base, local: base, remote: nil) == nil)
        right.fields["zone"] = "Invalid/Zone"
        #expect(throws: SprintIssue.self) { try PeerMerge.merge(base: base, local: base, remote: right) }
    }

    @Test func projectionOmitsProtectedContentAndRejectsSmuggledFields() throws {
        var (data, scope) = workspace()
        data.drafts.append(SprintNoteDraft(data.notes[0]))
        data.drafts[0].body = "비공개 임시 저장본"
        data.notes[0].revisions.insert(SprintRevision(title: "이전", body: "비공개"), at: 0)
        data.tasks.append(SprintTask(sprintID: data.sprints[0].id, project: "", title: "이 Mac", externalID: "maru://management/agents"))
        let rows = try PeerMerge.export(data, scope: scope)
        let payload = String(decoding: try JSONEncoder().encode(rows), as: UTF8.self)
        for forbidden in ["private", "비공개", "source", "reminder", "management", "이 Mac"] { #expect(!payload.contains(forbidden)) }
        var task = try #require(rows.first { $0.kind == .task })
        task.fields["checkpoint"] = "run"
        #expect(throws: SprintIssue.self) { try PeerMerge.validate(task) }
        task.fields["checkpoint"] = nil
        task.fields["status"] = "진행 중"
        #expect(throws: SprintIssue.self) { try PeerMerge.validate(task) }
        data.tasks[0].criteria = "password: abc"
        data.notes[0].kind = "발췌"
        #expect(try PeerMerge.export(data, scope: scope).map(\.kind) == [.sprint])
        data.notes[0].kind = "메모"
        scope.notes.removeAll()
        #expect(try PeerMerge.export(data, scope: scope).map(\.kind) == [.sprint])
        scope.sprints.removeAll()
        #expect(try PeerMerge.export(data, scope: scope).isEmpty)
    }

    @Test func mappedReceiveKeepsExecutionAndDraftsLocal() throws {
        let (source, scope) = workspace()
        let rows = try PeerMerge.export(source, scope: scope)
        let task = try #require(rows.first { $0.kind == .task })
        let note = try #require(rows.first { $0.kind == .note })
        let block = try #require(rows.first { $0.kind == .block })
        var target = SprintData(), receive = scope
        receive.projects.removeAll()
        try PeerMerge.apply(rows.first, replacing: nil, to: &target, scope: receive, copy: false)
        #expect(throws: SprintIssue.self) { try PeerMerge.apply(task, replacing: nil, to: &target, scope: receive, copy: false) }
        receive.projects = scope.projects.mapValues { _ in "/target" }
        for row in [task, note] { try PeerMerge.apply(row, replacing: nil, to: &target, scope: receive, copy: false) }
        #expect(target.tasks.first?.project == "/target")
        #expect(target.tasks.first?.checkpoint == nil)
        #expect(target.tasks.first?.sourceIDs == [])
        #expect(target.notes.first?.localOnly == true)
        try PeerMerge.checkBlock(block, data: target, mirrors: [])
        #expect(throws: SprintIssue.self) { try PeerMerge.apply(block, replacing: nil, to: &target, scope: receive, copy: false) }
        #expect(target.blocks.isEmpty)
        target.drafts.append(SprintNoteDraft(target.notes[0]))
        let saved = target
        var changed = note
        changed.fields["body"] = "수정본"
        #expect(throws: SprintIssue.self) { try PeerMerge.apply(changed, replacing: note, to: &target, scope: receive, copy: false) }
        #expect(throws: SprintIssue.self) { try PeerMerge.apply(nil, replacing: note, to: &target, scope: receive, copy: false) }
        #expect(target == saved)
        try PeerMerge.apply(changed, replacing: note, to: &target, scope: receive, copy: true)
        #expect(target.notes.last?.latest.body == "수정본")
        #expect(target.notes.last?.id != saved.notes[0].id)
        #expect(target.drafts == saved.drafts)
    }

    @Test func remoteStandaloneNoteDeletionSurvivesReloadAndRestoresHistory() throws {
        let (fixture, scope) = workspace()
        var data = SprintData(sprints: fixture.sprints, notes: fixture.notes)
        data.notes[0].revisions.append(SprintRevision(title: "최종 검토", body: "수정", author: "WorkBench 기기"))
        let original = data
        let record = try #require(try PeerMerge.export(data, scope: scope).first { $0.kind == .note })
        var ledger = PeerLedger()
        var link = PeerLink(device: PeerDevice(id: "peer", scope: scope))
        link.known[record.id] = record
        ledger.links["peer"] = link
        let batch = UUID(), deletion = PeerDelta(base: record, value: nil)
        try ledger.receive(batch, changes: [deletion], from: "peer", data: &data)
        try ledger.receive(batch, changes: [deletion], from: "peer", data: &data)
        #expect(ledger.conflicts.isEmpty)
        #expect(data.notes.isEmpty)
        data = try JSONDecoder().decode(SprintData.self, from: JSONEncoder().encode(data))
        let entry = try #require(data.trash.first)
        #expect(throws: SprintIssue.self) { try PeerMerge.apply(record, replacing: nil, to: &data, scope: scope, copy: false) }
        #expect(throws: SprintIssue.self) { try data.restore(entry, now: entry.expires) }
        try data.restore(entry)
        #expect(data == original)
    }

    @Test func remoteNoteDeletionRequiresReviewAndRestoreNeverOverwritesDraftOrRecreatesParent() throws {
        let (fixture, scope) = workspace()
        var data = fixture
        let rows = try PeerMerge.export(data, scope: scope)
        let note = try #require(rows.first { $0.kind == .note })
        let sprint = try #require(rows.first { $0.kind == .sprint })
        #expect(throws: SprintIssue.self) { try PeerMerge.apply(nil, replacing: note, to: &data, scope: scope, copy: false) }
        #expect(data == fixture)
        data.drafts.append(SprintNoteDraft(fixture.notes[0]))
        #expect(throws: SprintIssue.self) {
            try PeerMerge.apply(nil, replacing: note, to: &data, scope: scope, copy: false, resolving: true)
        }
        data.drafts.removeAll()
        #expect(data == fixture)
        try PeerMerge.apply(nil, replacing: note, to: &data, scope: scope, copy: false, resolving: true)
        #expect(data.tasks.first?.sourceIDs == [])
        let entry = try #require(data.trash.first)
        try PeerMerge.apply(nil, replacing: sprint, to: &data, scope: scope, copy: false, resolving: true)
        data.drafts.append(SprintNoteDraft(fixture.notes[0]))
        let pending = data
        #expect(throws: SprintIssue.self) { try data.restore(entry) }
        #expect(data == pending)
        data.drafts.removeAll()
        try data.restore(entry)
        var detached = fixture.notes[0]
        detached.sprintID = nil
        #expect(data.notes == [detached])
        #expect(data.sprints.isEmpty)
        #expect(data.trash.first?.sprints == fixture.sprints)
    }

    @Test func duplicateParentsAndSchedulesRequireReview() throws {
        var (data, scope) = workspace()
        let rows = try PeerMerge.export(data, scope: scope)
        let task = try #require(rows.first { $0.kind == .task })
        var duplicate = task
        duplicate.id = UUID()
        #expect(throws: SprintIssue.self) { try PeerMerge.apply(duplicate, replacing: nil, to: &data, scope: scope, copy: false) }
        duplicate.scope = UUID()
        scope.sprints.insert(duplicate.scope)
        #expect(throws: SprintIssue.self) { try PeerMerge.apply(duplicate, replacing: nil, to: &data, scope: scope, copy: false, resolving: true) }
        let original = try #require(rows.first { $0.kind == .block })
        var mirror = original
        mirror.id = UUID()
        #expect(throws: SprintIssue.self) { try PeerMerge.checkBlock(mirror, data: data, mirrors: []) }
        try PeerMerge.checkBlock(mirror, data: data, mirrors: [], resolving: true)
        #expect(throws: SprintIssue.self) { try PeerMerge.apply(nil, replacing: task, to: &data, scope: scope, copy: false) }
        try PeerMerge.apply(nil, replacing: task, to: &data, scope: scope, copy: false, resolving: true)
        #expect(data.tasks.isEmpty && data.blocks.isEmpty)
        #expect(data.trash.first?.blocks.first?.id == original.id)
        #expect(throws: SprintIssue.self) { try PeerMerge.checkBlock(mirror, data: data, mirrors: [], resolving: true) }
    }
}
