import Testing
@testable import MaruWorkbench

private func col(_ n: String, _ p: Int, _ w: Int = 100, _ v: Bool = true) -> FolderViewSelection.Column {
    .init(name: n, position: p, visible: v, width: w)
}

@Suite struct FolderViewSelectionTests {
    let live = [col("name column", 0, 200), col("size", 1, 80), col("kind", 2, 90), col("date", 3, 120)]

    @Test func partialRestoreReordersOnlySelectedSlots() throws {
        let saved = [col("name column", 0, 300), col("kind", 1, 50), col("size", 2, 60), col("date", 3, 400)]
        let out = try FolderViewSelection.restore(live: live, saved: saved, selected: ["size", "kind"])
        #expect(out.map(\.name) == ["name column", "kind", "size", "date"])
        #expect(out[0] == live[0] && out[3] == live[3])
        #expect(out[1].width == 50 && out[2].position == 2)
    }

    @Test func duplicateDataIsRejected() {
        let dup = [col("name column", 0), col("size", 1), col("size", 2)]
        #expect(throws: FolderViewSelection.Failure.duplicateName) {
            try FolderViewSelection.restore(live: dup, saved: dup, selected: ["size"])
        }
    }

    @Test func unknownSelectionIsRejected() {
        #expect(throws: FolderViewSelection.Failure.unknownSelection("zzz")) {
            try FolderViewSelection.restore(live: live, saved: live, selected: ["zzz"])
        }
    }
}
