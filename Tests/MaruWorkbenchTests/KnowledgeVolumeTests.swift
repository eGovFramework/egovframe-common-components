import Darwin
import Foundation
import Testing
@testable import MaruWorkbench

struct KnowledgeVolumeTests {
    private let files = FileManager.default

    private func fixture() throws -> URL {
        let base = files.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try files.createDirectory(at: base.appendingPathComponent("docs/하위"), withIntermediateDirectories: true)
        return base
    }

    @Test func restoredApprovalRecognizesRenamesAndNestedRegistrations() async throws {
        let base = try fixture()
        defer { try? files.removeItem(at: base) }
        let docs = base.appendingPathComponent("docs")
        let approved = try await KnowledgeVolume.register(docs)
        let copy = try JSONDecoder().decode(KnowledgeFolder.self, from: JSONEncoder().encode(approved))
        let moved = base.appendingPathComponent("moved")
        try files.moveItem(at: docs, to: moved)
        try files.createDirectory(at: docs, withIntermediateDirectories: false)
        let child = try await KnowledgeVolume.register(moved.appendingPathComponent("하위"))
        let sibling = try await KnowledgeVolume.register(docs)
        let renamed = try await KnowledgeVolume.register(moved)
        #expect(KnowledgeVolume.overlaps(copy, child))
        #expect(KnowledgeVolume.overlaps(child, copy))
        #expect(KnowledgeVolume.overlaps(copy, renamed))
        #expect(!KnowledgeVolume.overlaps(copy, sibling))
        let root = try await KnowledgeVolume.resolve(copy)
        #expect(root.url.lastPathComponent == "moved")
    }

    @Test func staleRootCannotReadReplacementOrFollowSymlinks() async throws {
        let base = try fixture()
        defer { try? files.removeItem(at: base) }
        let docs = base.appendingPathComponent("docs")
        let folder = try await KnowledgeVolume.register(docs)
        let root = try await KnowledgeVolume.resolve(folder)
        let bytes = Data("private".utf8)
        try bytes.write(to: base.appendingPathComponent("outside.txt"))
        try files.createSymbolicLink(at: docs.appendingPathComponent("link"), withDestinationURL: base)
        try files.createSymbolicLink(at: docs.appendingPathComponent("alias.txt"), withDestinationURL: base.appendingPathComponent("outside.txt"))
        await #expect(throws: KnowledgeIssue.self) { try await KnowledgeVolume.register(docs.appendingPathComponent("link")) }
        for path in ["link/outside.txt", "alias.txt", "../outside.txt", "하위/../../outside.txt", "하위"] {
            await #expect(throws: KnowledgeIssue.self) { try await KnowledgeVolume.read(root, relative: path, limit: 100) }
            await #expect(throws: KnowledgeIssue.self) { try await KnowledgeVolume.verify(root, relative: path) }
        }
        try files.moveItem(at: docs, to: base.appendingPathComponent("old"))
        try files.createDirectory(at: docs, withIntermediateDirectories: false)
        try bytes.write(to: docs.appendingPathComponent("note.txt"))
        await #expect(throws: KnowledgeIssue.self) { try await KnowledgeVolume.read(root, relative: "note.txt", limit: 100) }
        await #expect(throws: KnowledgeIssue.self) { try await KnowledgeVolume.list(root) }
    }

    @Test func metadataAndContentsRespectBoundariesAndByteLimit() async throws {
        let base = try fixture()
        defer { try? files.removeItem(at: base) }
        let docs = base.appendingPathComponent("docs")
        let folder = try await KnowledgeVolume.register(docs)
        let root = try await KnowledgeVolume.resolve(folder)
        let bytes = Data("본문".utf8)
        let path = "하위/메모.md"
        try bytes.write(to: docs.appendingPathComponent(path))
        try bytes.write(to: docs.appendingPathComponent(".env.txt"))
        try files.createDirectory(at: docs.appendingPathComponent("Example.app"), withIntermediateDirectories: false)
        try files.createSymbolicLink(at: docs.appendingPathComponent("alias"), withDestinationURL: base)
        try #require(mkfifo(docs.appendingPathComponent("pipe.txt").path, 0o600) == 0)
        let listing = try await KnowledgeVolume.listing(root)
        #expect(listing.entries.map(\.name) == ["하위"])
        #expect(listing.entries.first?.directory == true)
        #expect(listing.denied.isEmpty)
        let info = try await KnowledgeVolume.statFile(root, relative: path)
        #expect(info.st_size == bytes.count)
        let contents = try await KnowledgeVolume.read(root, relative: path, limit: bytes.count)
        #expect(contents == bytes)
        await #expect(throws: KnowledgeIssue.self) { try await KnowledgeVolume.read(root, relative: path, limit: bytes.count - 1) }
        await #expect(throws: KnowledgeIssue.self) { try await KnowledgeVolume.verify(root, relative: "pipe.txt") }
        await #expect(throws: KnowledgeIssue.self) { try await KnowledgeVolume.verify(root, relative: ".env.txt") }
    }

    @Test func smbApprovalIsScopedToOneMountWithinOneBoot() {
        let boot = UUID()
        var fsid = fsid_t()
        fsid.val = (101, 22)
        let share = Data("share-a".utf8)
        let path = "/Volumes/Team"
        let approved = KnowledgeVolume.smbMountID(boot: boot, fsid: fsid, share: share, mountPath: path)
        #expect(approved == KnowledgeVolume.smbMountID(boot: boot, fsid: fsid, share: share, mountPath: path))
        #expect(approved != KnowledgeVolume.smbMountID(boot: UUID(), fsid: fsid, share: share, mountPath: path))
        #expect(approved != KnowledgeVolume.smbMountID(boot: boot, fsid: fsid, share: Data("share-b".utf8), mountPath: path))
        #expect(approved != KnowledgeVolume.smbMountID(boot: boot, fsid: fsid, share: share, mountPath: path + "-1"))
        fsid.val.0 += 1
        #expect(approved != KnowledgeVolume.smbMountID(boot: boot, fsid: fsid, share: share, mountPath: path))
    }

    @Test func onlySubtreeDenialIsRecoverable() async throws {
        guard geteuid() != 0 else { return }
        let base = try fixture()
        defer { try? files.removeItem(at: base) }
        let docs = base.appendingPathComponent("docs")
        let child = docs.appendingPathComponent("하위")
        let folder = try await KnowledgeVolume.register(docs)
        let root = try await KnowledgeVolume.resolve(folder)
        try #require(chmod(child.path, 0) == 0)
        defer { chmod(child.path, 0o700) }
        await #expect(throws: KnowledgeVolume.PermissionDenied.self) {
            try await KnowledgeVolume.list(root, relative: "하위")
        }
        await #expect(throws: KnowledgeIssue.self) { try await KnowledgeVolume.listing(root, relative: "missing") }
        try #require(chmod(docs.path, 0) == 0)
        defer { chmod(docs.path, 0o700) }
        await #expect(throws: KnowledgeIssue.self) { try await KnowledgeVolume.listing(root, relative: "하위") }
    }

    @Test func excludesUnsafeComponentsAndMatchesWholeFolderNames() {
        let rules = ["비공개", "team/review/"]
        for path in ["", "/a", "a//b", "a/", "..", "a/../b", "a\0b", "a/.git/b", "a/.env.dev", "a/KEY.P12",
                     "id_ed25519", "backup/비공개/a", "TEAM/review/a", "x.app/contents/readme.txt", "../\u{301}secret"] {
            #expect(KnowledgeVolume.excluded(path, rules: rules))
        }
        for path in ["team/reviewer/a", "비공개아님/b", "docs/team/review", "guide.env.md"] {
            #expect(!KnowledgeVolume.excluded(path, rules: rules))
        }
    }

    @Test func disconnectedApprovalDoesNotAdoptAReplacementAtTheSamePath() async throws {
        let base = try fixture()
        defer { try? files.removeItem(at: base) }
        let docs = base.appendingPathComponent("docs")
        let approved = try await KnowledgeVolume.register(docs)
        let replacement = base.appendingPathComponent("replacement")
        try files.createDirectory(at: replacement, withIntermediateDirectories: false)
        try files.removeItem(at: docs)
        try files.moveItem(at: replacement, to: docs)
        await #expect(throws: KnowledgeIssue.self) { try await KnowledgeVolume.resolve(approved) }
    }

    @Test func cancelledAccessDoesNotReturnDocumentBytes() async throws {
        let base = try fixture()
        defer { try? files.removeItem(at: base) }
        let folder = try await KnowledgeVolume.register(base)
        let root = try await KnowledgeVolume.resolve(folder)
        try Data("text".utf8).write(to: base.appendingPathComponent("sample.txt"))
        let task = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await KnowledgeVolume.read(root, relative: "sample.txt", limit: 4)
        }
        await #expect(throws: CancellationError.self) { try await task.value }
    }

    @Test func rejectsUnmountedAndCredentialBearingInputs() async throws {
        for value in ["smb://server/share/sub", "file://user:secret@localhost/tmp/sub", "file://server/share/sub", "file:///"] {
            let url = try #require(URL(string: value))
            await #expect(throws: KnowledgeIssue.self) { try await KnowledgeVolume.register(url) }
        }
    }
}
