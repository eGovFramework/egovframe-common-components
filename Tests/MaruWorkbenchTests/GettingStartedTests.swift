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

    private func inventory() throws -> DevelopmentInventory {
        let items = [("logi-options+", "cask", "Logi Options+"), ("497799835", "mas", "Xcode"),
                     ("git", "formula", "Git"), ("mise", "formula", "mise")]
        let rows: [[String: Any]] = items.map { id, kind, label in
            ["id": id, "kind": kind, "label": label, "status": "외부 관리", "source": "external",
             "state": "installed", "category": "개발", "version": "", "note": "", "target": "",
             "conflict": false, "required": false]
        }
        return try JSONDecoder().decode(DevelopmentInventory.self, from: JSONSerialization.data(withJSONObject: ["rows": rows]))
    }

    @Test func brewfilePreservesLiteralPlusAndDoesNotEnableDefaults() throws {
        let inventory = try inventory()
        let imported = try inventory.parse("""
        cask 'logi-options+'
        cask "logi-options+"
        mas "Xcode", id: 497799835
        mas "Xcode", id: 12345
        brew "logi-options+"
        """, previous: SetupChoices())
        #expect(imported.choices.selected == ["logi-options+", "497799835"])
        #expect(!imported.choices.wants("git"))
        #expect(imported.notes.contains { $0.contains("중복") })
        #expect(imported.notes.contains { $0.contains("12345") })
        let restored = try SetupChoices.decode(imported.choices.encoded())
        let exported = inventory.brewfile(restored)
        #expect(exported.1.isEmpty)
        #expect(try inventory.parse(exported.0, previous: SetupChoices()).choices == restored)
    }

    @Test(arguments: [#"tap "example/other""#, #"cask "logi-options+", trusted: true"#,
                      #"brew "git"; system("echo bad")"#, #"mas "Xcode", id: 497799835 + 1"#,
                      ##"cask "#{system('echo bad')}""##])
    func neverInterpretBrewfileCode(_ line: String) throws {
        let inventory = try inventory()
        #expect(throws: DevelopmentInventory.ImportError.self) {
            try inventory.parse("brew \"git\"\n" + line, previous: SetupChoices())
        }
    }

    @Test func restoredSelectionRechecksThisMacAndKeepsExclusions() throws {
        var choices = SetupChoices()
        choices.selected = ["497799835", "another-tool"]
        choices.excluded = ["git"]
        let transfer = try inventory().compare(choices, previous: SetupChoices())
        #expect(transfer.choices.selected == ["497799835"])
        #expect(!transfer.choices.wants("git"))
        #expect(transfer.notes.contains { $0.contains("another-tool") && $0.contains("정책") })
        #expect(transfer.notes.contains { $0.contains("Xcode") && $0.contains("외부 관리") })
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
