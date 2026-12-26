import Foundation
import Testing
@testable import MaruWorkbench

struct GettingStartedTests {
    @Test(arguments: [false, true]) func launchAndReopen(hasHistory: Bool) throws {
        let domain = UUID().uuidString
        let defaults = try #require(UserDefaults(suiteName: domain))
        defer { defaults.removePersistentDomain(forName: domain) }
        #expect(SetupChoices.firstLaunch(defaults: defaults, hasHistory: hasHistory) == !hasHistory)
        #expect(!SetupChoices.firstLaunch(defaults: defaults, hasHistory: false))
    }

    @Test(arguments: ["personal", "si", "public"]) func preserveChoices(profile: String) throws {
        var choice = SetupChoices(profile: profile)
        choice.choose("git", enabled: false)
        choice.choose("ghostty", enabled: true)
        choice.choose("unknown-tool", enabled: true)
        choice.choose("installed", enabled: true)
        let restored = try SetupChoices.decode(choice.encoded())
        #expect(!restored.wants("git"))
        let json = """
        {"profile":"\(profile)","token":"snapshot","repos":[],"batches":[],"backups":[],"errors":[],"selections":[],"rows":[
        {"id":"git","install":true,"remove":false,"status":"설치 가능","kind":"CLI","target":"git"},
        {"id":"ghostty","install":true,"remove":false,"status":"설치 가능","kind":"앱","target":"ghostty"},
        {"id":"installed","install":false,"remove":false,"status":"외부 관리","kind":"앱","target":"installed"}]}
        """
        let plan = try JSONDecoder().decode(InstallPlan.self, from: Data(json.utf8))
        #expect(restored.pending(plan) == ["ghostty"])
        choice.profile = "unsupported"
        #expect(choice.pending(plan).isEmpty)
        #expect(throws: SetupChoices.Failure.self) { try SetupChoices.decode(choice.encoded()) }
    }

    @Test func refuseModifiedFiles() throws {
        var choice = SetupChoices()
        choice.selected = ["git", "git"]
        #expect(throws: SetupChoices.Failure.self) { try SetupChoices.decode(choice.encoded()) }
        choice.selected = ["../untrusted"]
        #expect(throws: SetupChoices.Failure.self) { try SetupChoices.decode(choice.encoded()) }
        let valid = try SetupChoices().encoded()
        let altered = Data("{\"command\":\"untrusted\",".utf8) + valid.dropFirst()
        #expect(throws: SetupChoices.Failure.self) { try SetupChoices.decode(altered) }
    }
}
