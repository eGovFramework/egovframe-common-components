import Foundation
import Testing
@testable import MaruWorkbench

struct BookmarkTests {
    private func fixture() throws -> BookmarkProfile {
        let source = #"""
        <!DOCTYPE NETSCAPE-Bookmark-file-1>
        <DL><p>
          <DT><H3>한글 &amp; 폴더</H3>
          <DL><p>
            <DT><A HREF="https://example.org/Path?a=A&amp;b=B#C">첫 번째</A>
            <DT><A href='https://example.org/Path?a=A&amp;b=B#C'>두 번째 &#x26; &quot;인용&quot;</A>
            <DT><A HREF="javascript:alert(1)">차단</A>
            <DT><H3>빈 폴더</H3><DL></DL>
          </DL><p>
          <DT><A href="https://example.org/other">Other</A>
        </DL><p>
        """#
        let result = try BookmarkHTML.parse(Data(source.utf8))
        #expect(result.skipped == 1)
        return BookmarkProfile(browser: "Safari", name: "test", scope: "all", writable: true, entries: result.entries)
    }

    @Test func manualExchange() throws {
        let profile = try fixture()
        let folder = profile.scoped(to: profile.entries[0].id)
        let imported = try BookmarkHTML.parse(BookmarkHTML.export(folder)).entries
        #expect(imported.map(\.title) == ["첫 번째", "두 번째 & \"인용\"", "빈 폴더"])
        #expect(imported[0].address == "https://example.org/Path?a=A&b=B#C")
        #expect(imported[0].address == imported[1].address)
        #expect(imported[0].sensitive)
        #expect(imported.allSatisfy { $0.parent == nil })
        #expect(throws: BookmarkIssue.self) { try BookmarkHTML.parse(Data("<DL><H3>잘림</H3>".utf8)) }
    }

    @Test func independentChangesAndConflicts() throws {
        let a = try fixture(), b = try fixture()
        var library = BookmarkLibrary(profiles: [a, b])
        let link = BookmarkLink(left: a.id, right: b.id, bilateral: true)
        library.profiles[1].work = true
        #expect(throws: BookmarkIssue.self) { try BookmarkReview(library, link: link) }
        library.profiles[1].work = false
        let first = try BookmarkReview(library, link: link)
        try first.apply(to: &library, allowDeletion: false)
        let i = try #require(library.profiles[0].entries.firstIndex { $0.title == "Other" })
        let j = try #require(library.profiles[1].entries.firstIndex { $0.title == "Other" })
        library.profiles[0].entries[i].title = "Edited"
        library.profiles[1].entries[j].parent = b.entries[3].id
        let review = try BookmarkReview(library, link: library.links[0])
        #expect(review.changes.map(\.choice) == [.merge])
        try review.apply(to: &library, allowDeletion: false)
        #expect(library.profiles[0].entries.first { $0.title == "Edited" }?.parent == a.entries[3].id)
        #expect(library.profiles[1].entries.first { $0.title == "Edited" }?.parent == b.entries[3].id)
        let next = try BookmarkReview(library, link: library.links[0])
        #expect(next.changes.isEmpty)
        library.profiles[0].entries.removeAll { $0.title == "Edited" }
        let index = try #require(library.profiles[1].entries.firstIndex { $0.title == "Edited" })
        library.profiles[1].entries[index].title = "Concurrent"
        var deletion = try BookmarkReview(library, link: library.links[0])
        #expect(deletion.changes.map(\.choice) == [.skip])
        deletion.changes[0].choice = .erase
        #expect(throws: BookmarkIssue.self) { try deletion.apply(to: &library, allowDeletion: false) }
        let old = library.profiles[1].entries[index]
        try deletion.apply(to: &library, allowDeletion: true)
        library.profiles[1].entries.append(old)
        let reconnect = try BookmarkReview(library, link: library.links[0])
        #expect(reconnect.changes.map(\.choice) == [.skip])
    }

    @Test func oneWayDuplicateRequiresExplicitPairing() throws {
        var a = try fixture(), b = try fixture()
        a.writable = false
        b.entries[4].title = "Same address, different source"
        let original = a.entries[4], target = b.entries[4]
        var library = BookmarkLibrary(profiles: [a, b])
        let link = BookmarkLink(left: a.id, right: b.id, bilateral: false)
        var review = try BookmarkReview(library, link: link)
        #expect(review.changes.map(\.choice) == [.skip, .skip])
        let candidate = try #require(review.changes.first { $0.right != nil })
        review.pair(original.id, with: candidate.id)
        let index = try #require(review.changes.firstIndex { $0.id == original.id })
        review.changes[index].choice = .left
        try review.apply(to: &library, allowDeletion: false)
        #expect(library.profiles[0] == a)
        #expect(library.profiles[1].entries.filter { $0.address == original.address }.map(\.id) == [target.id])
        #expect(library.profiles[1].entries.first { $0.id == target.id }?.title == original.title)
        let again = try BookmarkReview(library, link: library.links[0])
        #expect(again.changes.isEmpty)
    }

    @Test func scopedBackupAndConcurrentSave() throws {
        let dir = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let disk = BookmarkDisk(directory: dir)
        let original = try fixture()
        let version = try disk.save(BookmarkLibrary(profiles: [original]), replacing: BookmarkLibrary())
        var next = version
        let new = BookmarkEntry(parent: original.entries[0].id, order: 3, title: "Later", address: "https://example.org/new")
        next.profiles[0].entries.remove(at: 1)
        next.profiles[0].entries[3].title = "Keep"
        next.profiles[0].entries.append(new)
        _ = try disk.save(next, replacing: version)
        #expect(throws: BookmarkIssue.self) { try disk.save(version, replacing: version) }
        let url = try #require(try disk.backups().first)
        let saved = try disk.load(url).profiles[0]
        try next.profiles[0].restore(saved, item: original.entries[0].id)
        #expect(next.profiles[0].entries.contains(new))
        #expect(next.profiles[0].entries.contains(original.entries[1]))
        #expect(next.profiles[0].entries.contains { $0.title == "Keep" })
    }

    private func browserSnapshot() -> BookmarkSnapshot {
        BookmarkSnapshot(profile: "first", store: "account:one", root: "selected", ancestors: ["root", "bar"], folder: "개발", rows: [
            .init(id: "docs", order: 0, title: "문서"),
            .init(id: "link", parent: "docs", order: 0, title: "Guide", address: "https://example.org/Guide"),
            .init(id: "empty", order: 1, title: "자료")
        ], sequence: 1)
    }

    private func connected(_ snapshot: BookmarkSnapshot) throws -> BookmarkProfile {
        BookmarkProfile(browser: "Firefox", name: "Test", scope: snapshot.folder, writable: true, entries: try snapshot.imported(), source: snapshot)
    }

    @Test func accountAndSubtreeIsolationAcrossRegistrations() throws {
        let original = browserSnapshot()
        var library = BookmarkLibrary()
        let a = try connected(original)
        try library.put(a)
        var alias = original
        alias.profile = "second"
        alias.root = "another"
        alias.store = "  ACCOUNT:One "
        let duplicate = try connected(alias)
        #expect(throws: BookmarkIssue.self) { try library.put(duplicate) }
        var nested = original
        nested.root = "docs"
        nested.ancestors.append(original.root)
        nested.rows = [.init(id: "link", order: 0, title: "Guide", address: "https://example.org/Guide")]
        let child = try connected(nested)
        #expect(throws: BookmarkIssue.self) { try library.put(child) }
        var revoked = original
        revoked.sequence = 2
        revoked.rows = []
        #expect(throws: BookmarkIssue.self) { try BookmarkReview(library, refreshing: a, from: revoked) }
        var moved = original
        moved.sequence = 2
        moved.ancestors[1] = "managed"
        #expect(throws: BookmarkIssue.self) { try BookmarkReview(library, refreshing: a, from: moved) }
        #expect(library.profiles.map(\.id) == [a.id])
    }

    @Test func interruptedBrowserWriteResumesOnlyUnappliedChanges() throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let disk = BookmarkDisk(directory: dir)
        let original = browserSnapshot()
        var a = try connected(original)
        let added = BookmarkEntry(order: 2, title: "New", address: "https://example.org/new", tags: "local")
        a.entries.append(added)
        a.entries[1].title = "Offline"
        let exported = try original.patch(a)
        a.pendingPatch = exported.operation
        var library = BookmarkLibrary()
        try library.put(a)
        _ = try disk.save(library, replacing: BookmarkLibrary())
        library = try disk.load()
        let pending = library.profiles[0]
        #expect(pending.pendingPatch == exported.operation)
        #expect(throws: BookmarkIssue.self) { try original.patch(pending) }
        #expect(throws: BookmarkIssue.self) { try BookmarkReview(library, refreshing: pending, from: original) }

        var actual = original
        actual.sequence = 3
        actual.operation = UUID()
        #expect(throws: BookmarkIssue.self) { try BookmarkReview(library, refreshing: pending, from: actual) }
        actual.operation = exported.operation
        actual.rows.append(.init(id: "created", order: 2, title: added.title, address: added.address, createdFrom: added.id))
        let resume = try BookmarkReview(library, refreshing: pending, from: actual)
        #expect(resume.changes.map(\.choice) == [.left])
        try resume.apply(to: &library, allowDeletion: false)
        let resumed = library.profiles[0]
        #expect(resumed.pendingPatch == nil)
        #expect(resumed.entries.first { $0.origin == "created" }?.tags == "local")
        let remaining = try actual.patch(resumed)
        #expect(remaining.delta.changed == 1)
        #expect(remaining.delta.deleted == 0)
        #expect(remaining.desired.map(\.id) == ["docs", "link", "empty", "created"])
        actual.sequence = 5
        actual.rows[1].title = "Offline"
        let done = try BookmarkReview(library, refreshing: resumed, from: actual)
        #expect(done.changes.isEmpty)
        try done.apply(to: &library, allowDeletion: false)
        let noChange = try actual.patch(library.profiles[0])
        #expect(noChange.delta.changed == 0)
        #expect(noChange.delta.deleted == 0)
    }

    @Test func missingCreateReceiptRequiresPairingBeforeRetry() throws {
        let original = browserSnapshot()
        var a = try connected(original)
        let addition = BookmarkEntry(order: 2, title: "New", address: "https://example.org", note: "local note")
        a.entries.append(addition)
        a.pendingPatch = try original.patch(a).operation
        var library = BookmarkLibrary()
        try library.put(a)
        var actual = original
        actual.sequence = 3
        actual.rows.append(.init(id: "discovered", order: 2, title: "Renamed", address: "https://example.org/"))
        var review = try BookmarkReview(library, refreshing: library.profiles[0], from: actual)
        #expect(review.changes.map(\.choice) == [.skip, .skip])
        let browser = try #require(review.changes.first { $0.left == nil })
        review.pair(addition.id, with: browser.id)
        let index = try #require(review.changes.firstIndex { $0.id == addition.id })
        review.changes[index].choice = .right
        try review.apply(to: &library, allowDeletion: false)
        let resumed = library.profiles[0]
        #expect(resumed.entries.first { $0.origin == "discovered" }?.note == "local note")
        let retry = try actual.patch(resumed)
        #expect(retry.delta.changed == 0)
        #expect(retry.delta.deleted == 0)
    }

    @Test func keepBothAfterConcurrentDeleteAndRename() throws {
        let a = try fixture(), b = try fixture()
        var library = BookmarkLibrary(profiles: [a, b])
        let baseline = try BookmarkReview(library, link: BookmarkLink(left: a.id, right: b.id, bilateral: true))
        try baseline.apply(to: &library, allowDeletion: false)
        library.profiles[0].entries.removeLast()
        library.profiles[1].entries[4].title = "New name"
        var conflict = try BookmarkReview(library, link: library.links[0])
        let index = try #require(conflict.changes.firstIndex { $0.left == nil })
        conflict.changes[index].choice = .both
        try conflict.apply(to: &library, allowDeletion: false)
        for profile in library.profiles {
            let titles = profile.entries.filter { $0.address == "https://example.org/other" }.map(\.title)
            #expect(titles.sorted() == ["New name", "Other"])
        }
        let again = try BookmarkReview(library, link: library.links[0])
        #expect(again.changes.isEmpty)
    }

    @Test func browserReconciliationProtectsLocalEditsAfterDeletion() throws {
        let original = browserSnapshot()
        var a = try connected(original)
        var library = BookmarkLibrary()
        a.entries[1].title = "오프라인 이름"
        try library.put(a)
        var moved = original
        moved.sequence = 2
        var row = moved.rows.remove(at: 1)
        row.parent = "empty"
        moved.rows.append(row)
        let merge = try BookmarkReview(library, refreshing: library.profiles[0], from: moved)
        #expect(merge.changes.map(\.choice) == [.merge])
        try merge.apply(to: &library, allowDeletion: false)
        let merged = library.profiles[0]
        #expect(merged.entries.first { $0.origin == "link" }?.parent == a.entries[2].id)
        #expect(merged.entries.first { $0.origin == "link" }?.title == "오프라인 이름")
        var deleted = moved
        deleted.sequence = 3
        deleted.rows.removeLast()
        var conflict = try BookmarkReview(library, refreshing: merged, from: deleted)
        #expect(conflict.changes.map(\.choice) == [.skip])
        #expect(throws: BookmarkIssue.self) { try conflict.apply(to: &library, allowDeletion: false) }
        #expect(library.profiles[0] == merged)
        conflict.changes[0].choice = .left
        try conflict.apply(to: &library, allowDeletion: false)
        let recreate = try deleted.patch(library.profiles[0])
        #expect(recreate.desired.last?.id == "new:\(a.entries[1].id.uuidString)")
        #expect(recreate.desired.last?.parent == "empty")
    }

    @Test func bilateralAddReorderAndRenameConverge() throws {
        let source = browserSnapshot()
        var other = source
        other.profile = "second"
        other.store = "account:two"
        var library = BookmarkLibrary()
        try library.put(connected(source))
        try library.put(connected(other))
        let a = library.profiles[0], b = library.profiles[1]
        let link = BookmarkLink(left: a.id, right: b.id, bilateral: true)
        let baseline = try BookmarkReview(library, link: link)
        try baseline.apply(to: &library, allowDeletion: false)
        var edit = BookmarkEdit(profile: library.profiles[1], ids: [b.entries[2].id], parent: nil)
        edit.index = 1
        edit.move = true
        try library.put(edit.result())
        library.profiles[0].entries[1].title = "Renamed"
        library.profiles[0].entries.append(BookmarkEntry(order: 2, title: "One", address: "https://example.org/one"))
        library.profiles[1].entries.append(BookmarkEntry(order: 2, title: "Two", address: "https://example.org/two"))
        let changes = try BookmarkReview(library, link: library.links[0])
        try changes.apply(to: &library, allowDeletion: false)
        for profile in library.profiles {
            #expect(profile.ordered().map(\.title) == ["자료", "문서", "Renamed", "One", "Two"])
            #expect(profile.ordered().map(\.order) == [0, 1, 0, 2, 3])
        }
        let next = try BookmarkReview(library, link: library.links[0])
        #expect(next.changes.isEmpty)
    }

    @Test(arguments: [false, true])
    func writeLockEndsEvenWithAnInheritedDescriptor(abort: Bool) throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let disk = BookmarkDisk(directory: dir)
        let before = BookmarkLibrary()
        let next = BookmarkLibrary(profiles: [try fixture()])
        var inherited: Int32 = -1
        defer { if inherited >= 0 { close(inherited) } }
        struct Aborted: Error {}
        do {
            try disk.withWriteLock { fd in
                // dup shares the flock just like fork, without depending on process timing.
                inherited = dup(fd)
                try #require(inherited >= 0)
                #expect(throws: BookmarkIssue.self) { try disk.save(next, replacing: before) }
                if abort { throw Aborted() }
            }
        } catch is Aborted {}
        let saved = try disk.save(next, replacing: before)
        #expect(try disk.load().revision == saved.revision)
    }

    @Test func staleRollbackPreservesAnotherWritersEdit() throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let disk = BookmarkDisk(directory: dir)
        let before = try disk.save(BookmarkLibrary(), replacing: BookmarkLibrary())
        var restore = before
        try restore.restore(try fixture(), item: nil)
        let after = try disk.save(restore, replacing: before)
        var edit = after
        edit.profiles[0].name = "Edited after restore"
        let current = try disk.save(edit, replacing: after)
        let backups = try disk.backups()
        #expect(current.beforeRestore == nil)
        #expect(throws: BookmarkIssue.self) { try disk.undoRestore(after) }
        #expect(try disk.load() == current)
        #expect(try disk.backups() == backups)
    }

    @Test func rollbackRemovesOnlyTheJustRestoredCopy() throws {
        let dir = URL.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: dir) }
        let disk = BookmarkDisk(directory: dir)
        let original = try fixture()
        var edited = original
        edited.entries.remove(at: 1)
        edited.entries.append(.init(order: 2, title: "Later", address: "https://example.org/later"))
        let before = try disk.save(BookmarkLibrary(profiles: [edited]), replacing: BookmarkLibrary())
        var restore = before
        try restore.restore(original, item: original.entries[0].id)
        let after = try disk.save(restore, replacing: before)
        #expect(after.profiles[0].entries.contains(original.entries[1]))
        let undone = try disk.undoRestore(after)
        #expect(undone.profiles == before.profiles)
        #expect(throws: BookmarkIssue.self) { try disk.undoRestore(after) }
    }

    @Test func extensionIdentityAndPolicy() throws {
        let row = BookmarkSnapshot.Row(id: "42", order: 0, title: "Example", address: "https://example.org")
        var snapshot = BookmarkSnapshot(profile: "test", store: "account:test", root: "folder", ancestors: ["root"], folder: "Folder", rows: [row])
        var a = BookmarkProfile(browser: "Firefox", name: "A", scope: "Folder", entries: try snapshot.imported(), source: snapshot)
        #expect(throws: BookmarkIssue.self) { try snapshot.patch(a) }
        a.writable = true
        let patch = try snapshot.patch(a)
        #expect(patch.desired == snapshot.rows)
        snapshot.rows[0].title = "Edited"
        #expect(try snapshot.imported(over: a).first?.id == a.entries[0].id)
        snapshot.profile = "another"
        #expect(throws: BookmarkIssue.self) { try snapshot.imported(over: a) }
        let b = BookmarkProfile(browser: "Firefox", name: "B", scope: "Folder", writable: true, entries: try snapshot.imported(), source: snapshot)
        let library = BookmarkLibrary(profiles: [a,b])
        #expect(throws: BookmarkIssue.self) { try BookmarkReview(library, link: BookmarkLink(left: a.id, right: b.id, bilateral: true)) }
    }
}
