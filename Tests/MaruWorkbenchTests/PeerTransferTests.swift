import Foundation
import Testing
@testable import MaruWorkbench

struct PeerTransferTests {
    private typealias Preference = ManagementTransfer.Preference

    @Test func sendsOnlyReviewedInstalledToolsAndPreferences() throws {
        let rows = try (0..<17).map { index -> InstallPlan.Row in
            let object: [String: Any] = ["id": "tool-\(index)", "version": "1.2.3", "kind": "CLI",
                                         "status": index == 16 ? "설치 가능" : "MARU 관리",
                                         "target": "/Users/" + "private/project", "install": index == 16, "remove": false]
            return try JSONDecoder().decode(InstallPlan.Row.self, from: JSONSerialization.data(withJSONObject: object))
        }
        let local = try [#require(Preference(id: .extensions, current: .flag(true))),
                         #require(Preference(id: .dock, current: .flag(false)))]
        let chosen = Set(rows.dropFirst().map(\.id))
        let transfer = ManagementTransfer(reviewing: rows, local: local, tools: chosen, settings: [.extensions, .dock])
        let data = try transfer.data()
        let received = try ManagementTransfer.decode(data)
        #expect(received.tools.map(\.id) == (1...15).map { "tool-\($0)" })
        #expect(received.settings == local)
        #expect(!String(decoding: data, as: UTF8.self).contains("/Users"))
        let settingsOnly = ManagementTransfer(reviewing: rows, local: local, tools: [], settings: [.dock])
        #expect(settingsOnly.tools.isEmpty)
        #expect(settingsOnly.settings == [local[1]])
    }

    @Test func allowsOnlyConcretePreferenceChangesWithKnownLocalValues() throws {
        let source = try ManagementTransfer(rows: [], settings: [
            #require(Preference(id: .extensions, current: .flag(nil))),
            #require(Preference(id: .dock, current: .flag(false)))
        ])
        let local = try [#require(Preference(id: .extensions, current: .flag(true))),
                         #require(Preference(id: .dock, current: .flag(nil)))]
        let changes = source.proposedChanges(local: local)
        #expect(changes.map(\.setting) == [.dock])
        #expect(changes.first?.before == .flag(nil))
        #expect(changes.first?.after == .flag(false))
        #expect(source.proposedChanges(local: []).isEmpty)
        #expect(source.proposedChanges(local: source.settings).isEmpty)
    }

    @Test func previewCannotFollowAnIdentityOrScopeChange() {
        let original = PeerDevice(id: "first", nickname: "Mac", configurations: true)
        var current = original
        current.lastConnected = Date()
        #expect(original.permitsTransfer(to: current))
        current.id = "second"
        #expect(!original.permitsTransfer(to: current))
        current = original
        current.scope.projects[UUID()] = "/personal/project"
        #expect(!original.permitsTransfer(to: current))
        current = original
        current.direction = .send
        #expect(!original.permitsTransfer(to: current))
        current = original
        current.paused = true
        #expect(!original.permitsTransfer(to: current))
        current = original
        current.configurations = false
        #expect(!original.permitsTransfer(to: current))
    }

    @Test func mappingIsPeerLocalAndRejectsStaleRestrictedAndAmbiguousTargets() throws {
        func project(_ path: String, group: String = "personal", storage: String? = nil) -> Inventory.Project {
            Inventory.Project(worktrees: [], worktreeError: false, id: path, group: group, name: "api", path: path,
                              branch: "main", stack: [], notes: [], stackKey: nil, attention: false, storageGroup: storage)
        }
        let projects = [project("/a/api"), project("/b/api"), project("/work/api", group: "si"), project("/c/api", storage: "si")]
        let id = UUID()
        let a = try PeerProjectMapping.adding(id, path: "/a/api", projects: projects, to: [:])
        let b = try PeerProjectMapping.adding(id, path: "/b/api", projects: projects, to: [:])
        #expect(a[id] == "/a/api")
        #expect(b[id] == "/b/api")
        #expect(PeerProjectMapping.candidates(projects, excluding: a).map(\.path) == ["/b/api"])
        #expect(throws: PeerProjectMapping.MappingError.self) {
            try PeerProjectMapping.adding(id, path: "/b/api", projects: projects, to: a)
        }
        for path in ["/a/api", "/work/api", "/c/api", "/unregistered/api"] {
            #expect(throws: PeerProjectMapping.MappingError.self) {
                try PeerProjectMapping.adding(UUID(), path: path, projects: projects, to: a)
            }
        }
    }
}
