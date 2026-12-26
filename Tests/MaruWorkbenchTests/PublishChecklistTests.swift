import Testing
@testable import MaruWorkbench

struct PublishChecklistTests {
    @Test func flagsPlaceholders() {
        let s = "TODO\n- **TBD**\n1. 작성 필요\n* FIXME:\ntext TODO later"
        #expect(PublishChecklist.unresolved(in: s) == [1, 2, 3, 4])
    }

    @Test func flagsIssueFormAndBareCheckbox() {
        let s = "### Why\n_No response_\n- [ ]\n- [ ] write docs\n- [x]"
        #expect(PublishChecklist.unresolved(in: s) == [2, 3])
    }

    @Test func flagsEmptyHeadings() {
        let s = "# A\n\n## B\ntext\n## C\n\n"
        #expect(PublishChecklist.unresolved(in: s) == [1, 5])
    }

    @Test func ignoresFencedCode() {
        let s = "```\nTODO\n- [ ]\n## H\n```\n~~~~\n_No response_\n~~~~"
        #expect(PublishChecklist.unresolved(in: s).isEmpty)
    }

    @Test func handlesCRLF() {
        #expect(PublishChecklist.unresolved(in: "ok\r\nTBD\r\n") == [2])
    }
}
