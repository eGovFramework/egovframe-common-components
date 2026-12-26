import Testing
@testable import MaruWorkbench

struct AgencyDeliveryCheckTests {
    @Test func cleanNamesPass() {
        #expect(AgencyDeliveryCheck.collisions(["a.pdf", "b.xyz", "보고서.txt"]).isEmpty)
    }

    @Test func caseUnicodeAndWhitespaceCollisions() {
        let names = ["Café.pdf", "cafe\u{301}.PDF", " report.txt.", "report.txt", "ＡＢ.txt", "ab.txt", "ok.txt"]
        #expect(AgencyDeliveryCheck.collisions(names) == Array(names.dropLast()))
    }

    @Test func reservedNames() {
        let names = ["con", "Nul.txt", "com1.tar.gz", "LPT9 .log", "console.txt"]
        #expect(AgencyDeliveryCheck.collisions(names) == Array(names.dropLast()))
    }

    @Test func unsafeEmptyAndLong() {
        let names = ["a/b", "a\\b", "x\u{0007}y", "evil\u{202E}fdp.exe", "", " . ", "..", "ａ／ｂ", String(repeating: "a", count: 256), "fine"]
        #expect(AgencyDeliveryCheck.collisions(names) == Array(names.dropLast()))
    }
}
