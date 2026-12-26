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
