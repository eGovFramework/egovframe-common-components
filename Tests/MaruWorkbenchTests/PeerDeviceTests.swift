import Foundation
import Testing
@testable import MaruWorkbench

struct PeerDeviceTests {
    @Test func countsOnlyLiveTrustedDevicesOnceRegardlessOfRolesOrMissingProfiles() {
        let devices = [
            PeerDevice(id:"client",profile:PeerProfile(category:.client,roles:[.service])),
            PeerDevice(id:"server",profile:PeerProfile(category:.server)),
            PeerDevice(id:"compute",profile:PeerProfile(category:.compute,roles:[.inference,.build])),
            PeerDevice(id:"mixed",profile:PeerProfile(category:.hybrid)),
            PeerDevice(id:"private"), PeerDevice(id:"offline"), PeerDevice(id:"paused",paused:true)
        ]
        let links = Dictionary(uniqueKeysWithValues:devices.map { ($0.id,PeerLink(device:$0)) })
        let counts = PeerConnectionCounts(links:links,connected:["client","server","compute","mixed","private","paused","revoked"])
        #expect(counts.total == 5)
        #expect(counts.clients == 1 && counts.servers == 2)
        #expect(counts.hybrid == 1 && counts.unclassified == 1)
    }

    @Test func searchesAcrossLocalAliasRemoteNameRolesAndMemoWithoutConflatingMatchingDevices() {
        let profile = PeerProfile(name: "Studio", category: .compute, roles: [.inference, .build], tags: ["팀 A", "야간"], memo: "연구실")
        let first = PeerDevice(id: "first", nickname: "주 서버", profile: profile)
        let second = PeerDevice(id: "second", nickname: "주 서버", profile: profile, favorite: true)
        var directory = PeerDeviceDirectory(query: "주 studio 빌드 연구실 야간", tag: "팀 A", role: .inference)
        let peers = [first, second, PeerDevice(id: "unknown", nickname: "주 서버")]
        #expect(directory.sections(peers, connected: []).first?.devices.map(\.id) == ["second", "first"])
        directory.status = .connected
        #expect(directory.sections(peers, connected: ["first"]).first?.devices.map(\.id) == ["first"])
        directory.role = .storage
        #expect(directory.sections(peers, connected: ["first"]).isEmpty)
    }

    @Test func multipleTagsAndRolesKeepEveryMembershipAndSeparateLiteralUnclassifiedTag() {
        let remote = PeerProfile(roles: [.development, .build], tags: ["미분류", "QA"])
        let peers = [PeerDevice(id: "a", profile: remote), PeerDevice(id: "b")]
        var directory = PeerDeviceDirectory(group: .tag)
        let tags = directory.sections(peers, connected: [])
        #expect(tags.first { $0.id == "미분류" }?.devices.map(\.id) == ["a"])
        #expect(tags.first { $0.id == "QA" }?.devices.map(\.id) == ["a"])
        #expect(tags.first { $0.id == nil }?.devices.map(\.id) == ["b"])
        directory.group = .role
        let roles = directory.sections(peers, connected: [])
        #expect(Set(roles.compactMap(\.id)) == [PeerRole.development.rawValue, PeerRole.build.rawValue])
    }

    @Test func lastSyncAndLastConnectionAreDifferentSorts() {
        let a = PeerDevice(id: "a", lastConnected: Date(timeIntervalSince1970: 100))
        let b = PeerDevice(id: "b", lastConnected: Date(timeIntervalSince1970: 90), lastSync: Date(timeIntervalSince1970: 80))
        var directory = PeerDeviceDirectory(order: .synced)
        #expect(directory.sections([a, b], connected: []).first?.devices.map(\.id) == ["b", "a"])
        directory.order = .connected
        #expect(directory.sections([b, a], connected: []).first?.devices.map(\.id) == ["a", "b"])
    }

    @Test func policyReviewPreservesLiveChangesAndRejectsNewMappingOrRecipient() throws {
        let original = PeerDevice(id: "a")
        var draft = PeerDevicePolicy(original)
        draft.metadata = true
        draft.direction = .receive
        var current = original
        current.nickname = "사무실"
        current.lastConnected = Date(timeIntervalSince1970: 100)
        current.paused = true
        let result = try draft.applying(to: current, original: original)
        #expect(result.paused && result.nickname == "사무실" && result.lastConnected == current.lastConnected)
        #expect(result.metadata && !result.direction.canSend)
        current.scope.projects[UUID()] = "/new/project"
        #expect(throws: SprintIssue.self) { try draft.applying(to: current, original: original) }
        #expect(throws: SprintIssue.self) { try draft.applying(to: PeerDevice(id: "b"), original: original) }
    }

    @Test func removingSprintAlsoRevokesItsDocumentApprovalsWithoutDisturbingAnotherSprint() {
        let one = UUID(), two = UUID()
        let notes = [one, two].map { SprintNote(project: "", sprintID: $0, revisions: [SprintRevision(title: "계획", body: "본문")]) }
        let scope = PeerScope(sprints: [one, two], notes: Set(notes.map(\.id)), blocks: true)
        var draft = PeerDevicePolicy(PeerDevice(id: "a", scope: scope))
        draft.select(one, enabled: false, notes: notes)
        #expect(draft.scope.notes == [notes[1].id])
        #expect(draft.scope.sprints == [two] && draft.scope.blocks)
        draft.select(two, enabled: false, notes: notes)
        #expect(!draft.hasSharing && !draft.scope.blocks)
        draft.select(one, enabled: true, notes: notes)
        #expect(draft.scope.notes.isEmpty)
    }
}
