import Foundation
import Testing
@testable import MaruWorkbench

struct ExpertProbeTests {
    private func target(_ domain: ExpertDomain, _ commit: String = "") -> ExpertTarget {
        ExpertTarget(domain: domain, project: "fixture", projectID: "fixture", commit: commit, build: "42", environment: "test")
    }

    @Test func checkoutAndManifestAreObservedWithoutRunningProjectCode() async throws {
        let directory = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        func git(_ arguments: String...) throws {
            let process = Process()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/git")
            process.currentDirectoryURL = directory
            process.environment = ["PATH": "/usr/bin:/bin", "GIT_CONFIG_NOSYSTEM": "1", "GIT_CONFIG_GLOBAL": "/dev/null"]
            process.arguments = ["-c", "user.name=Fixture", "-c", "user.email=fixture@example.invalid"] + arguments
            try process.run()
            process.waitUntilExit()
            try #require(process.terminationStatus == 0)
        }
        try git("init", "-q")
        let manifest = directory.appendingPathComponent("Package.swift")
        try "// swift-tools-version: 5.9\nimport Foundation\nFileManager.default.createFile(atPath: \"executed\", contents: nil)".write(to: manifest, atomically: true, encoding: .utf8)
        try "Package.swift filter=fixture\n".write(to: directory.appendingPathComponent(".gitattributes"), atomically: true, encoding: .utf8)
        try git("add", ".")
        try git("commit", "-qm", "fixture")
        let commit = try await ExpertProbe.head(directory)
        func probe(_ revision: String) async throws -> [String: ExpertState] {
            let facts = try await ExpertProbe.run(target: target(.development, revision), project: directory, app: nil, endpoint: nil)
            #expect(!facts.contains { $0.observed.contains(directory.path) || $0.observed.contains("secret") })
            return Dictionary(uniqueKeysWithValues: facts.map { ($0.ruleID, $0.state) })
        }
        let clean = try await probe(commit)
        #expect(clean["git"] == .pass)
        #expect(clean["manifest"] == .pass)
        #expect(clean["swift"] == .pass)
        let mismatch = try await probe(String(repeating: "0", count: 40))
        #expect(mismatch["git"] == .fail)
        try git("config", "filter.fixture.clean", "touch executed; cat")
        try "secret".write(to: manifest, atomically: true, encoding: .utf8)
        let filtered = try await probe(commit)
        #expect(filtered["git"] == .unknown)
        #expect(!FileManager.default.fileExists(atPath: directory.appendingPathComponent("executed").path))
        try git("config", "--unset", "filter.fixture.clean")
        try FileManager.default.removeItem(at: manifest)
        let dirty = try await probe(commit)
        #expect(dirty["git"] == .fail)
        #expect(dirty["manifest"] == .fail)
    }

    @Test func absentAppAndEndpointCannotPass() async throws {
        let project = FileManager.default.temporaryDirectory
        let facts = try await ExpertProbe.run(target: target(.release), project: project, app: nil, endpoint: nil)
        #expect(facts.first?.ruleID == "signature")
        #expect(facts.first?.state == .unknown)
        await #expect(throws: (any Error).self) {
            _ = try await ExpertProbe.run(target: target(.model), project: project, app: nil, endpoint: nil)
        }
    }

    @Test func cancelledProbeDoesNotPublishFacts() async {
        let job = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            return try await ExpertProbe.run(target: target(.network), project: FileManager.default.temporaryDirectory, app: nil, endpoint: nil)
        }
        await #expect(throws: CancellationError.self) { _ = try await job.value }
    }
}
