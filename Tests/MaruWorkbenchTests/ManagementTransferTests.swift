import Foundation
import Testing
@testable import MaruWorkbench

struct ManagementTransferTests {
    private func row(_ id: String, _ version: String, _ status: String = "MARU 관리", install: Bool = false,
                     presence: String? = nil) throws -> InstallPlan.Row {
        var object: [String: Any] = ["id": id, "version": version, "status": status, "kind": "CLI",
                                    "target": "/example/home/.ssh/key", "install": install, "remove": false]
        object["presence"] = presence
        return try JSONDecoder().decode(InstallPlan.Row.self, from: JSONSerialization.data(withJSONObject: object))
    }

    @Test func exportIncludesOnlySelectedFlagsAndSafeInstalledPackages() throws {
        let selected = try #require(ManagementTransfer.Preference(id: .dock, current: .flag(nil)))
        let source = try ManagementTransfer(rows: [row("git", "2.50.1_1", "Homebrew 관리"),
                                                   row("gh", "2.0-token-secret"), row("omp", "/example/home"),
                                                   row("../unsafe", "1"), row("mise", "1", "설치 기록 확인 필요"),
                                                   row("uv", "", "설치 가능", install: true)], settings: [selected])
        let data = try source.data()
        #expect(String(decoding: data, as: UTF8.self) == #"{"schema":1,"settings":[{"id":"dock","value":"systemDefault"}],"tools":[{"id":"git","version":"2.50.1_1"},{"id":"gh"},{"id":"omp"}]}"#)
        #expect(try ManagementTransfer.decode(data) == source)
        #expect(ManagementTransfer.Preference(id: .dock, current: .flag(false))?.value == .off)
        #expect(ManagementTransfer.Preference(id: .extensions, current: .awake(nil)) == nil)
    }

    @Test func comparisonOnlyHandsOffLocallyInstallableMissingTools() throws {
        let source = try ManagementTransfer(rows: ["git", "mise", "omp", "uv", "gh", "bruno"].map { try row($0, "1") }, settings: [])
        let destination = try [row("git", "2"), row("mise", "", "설치 가능", install: true),
                               row("omp", "", "mise 필요", install: true), row("uv", "1", "설치 기록 확인 필요"),
                               row("gh", "1"), row("chezmoi", "2")]
        let comparison = try ManagementTransfer.decode(source.data()).compare(with: destination)
        #expect(comparison.map(\.state) == [.changed, .missing, .missing, .unknown, .same, .outside, .additional])
        #expect(comparison.filter { $0.state == .missing }.map(\.id) == ["mise", "omp"])
    }

    @Test func comparisonUsesObservedInstallationRatherThanReceiptOwnership() throws {
        let installed = try row("omp", "19.8.14", "설치 기록 확인 필요", presence: "installed")
        let unresolved = try row("uv", "1", "외부 관리", presence: "unknown")
        let source = ManagementTransfer(rows: [installed, unresolved], settings: [])
        #expect(source.tools == [.init(id: "omp", version: "19.8.14")])
        #expect(source.compare(with: [installed]).map(\.state) == [.same])
        let previous = try ManagementTransfer(rows: [row("omp", "19.8.9")], settings: [])
        #expect(previous.compare(with: [installed]).map(\.state) == [.changed])
    }

    @Test func rejectsUntrustedAndOversizedInput() throws {
        for json in [
            #"{"schema":2,"settings":[],"tools":[{"id":"git"}]}"#,
            #"{"schema":1,"settings":[],"tools":[{"id":"git"},{"id":"git"}]}"#,
            #"{"schema":1,"settings":[],"tools":[{"id":"--force"}]}"#,
            #"{"schema":1,"settings":[],"tools":[{"id":"git","version":"1;rm"}]}"#,
            #"{"schema":1,"settings":[],"tools":[{"action":"remove","id":"git"}]}"#,
            #"{"schema":1,"settings":[{"id":"firewall","value":"off"}],"tools":[]}"#,
            #"{"schema":1,"settings":[{"id":"dock","value":"off"},{"id":"dock","value":"on"}],"tools":[]}"#,
            #"{"schema":1,"schema":1,"settings":[],"tools":[{"id":"git"}]}"#
        ] {
            #expect(throws: (any Error).self) { try ManagementTransfer.decode(Data(json.utf8)) }
        }
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false)
        defer { try? FileManager.default.removeItem(at: directory) }
        let file = directory.appendingPathComponent("transfer.json")
        let link = directory.appendingPathComponent("alias.json")
        let source = try ManagementTransfer(rows: [row("git", "2")], settings: [])
        try source.data().write(to: file)
        #expect(try ManagementTransfer.read(file) == source)
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: file)
        #expect(throws: ManagementTransfer.Failure.self) { try ManagementTransfer.read(link) }
        try Data(repeating: 32, count: 65537).write(to: file)
        #expect(throws: ManagementTransfer.Failure.self) { try ManagementTransfer.read(file) }
    }
}
