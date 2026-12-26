import AVFoundation
import Foundation
import Testing
@testable import MaruWorkbench

struct MediaReviewTests {
    private func package(_ ext: String, _ entries: [String: String]) throws -> ArtifactFile {
        let scratch = try ArtifactScratch()
        let result = scratch.directory.appendingPathComponent("검토.\(ext)")
        for (name, text) in entries {
            let file = scratch.directory.appendingPathComponent(name)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            try Data(text.utf8).write(to: file)
        }
        let zip = Process()
        zip.executableURL = URL(fileURLWithPath: "/usr/bin/zip")
        zip.currentDirectoryURL = scratch.directory
        zip.environment = [:]
        zip.arguments = ["-q", result.path] + entries.keys.sorted()
        try zip.run()
        zip.waitUntilExit()
        try #require(zip.terminationStatus == 0)
        return try ArtifactFile(result)
    }

    @Test func readsExplicitWordBreaksAndRejectsEntitiesAndBadChecksums() throws {
        let word = try package("docx", ["word/document.xml": "<w:document xmlns:w='urn:word'><w:p><w:t>가나다</w:t><w:br w:type='page'/><w:t>검토</w:t></w:p></w:document>"])
        let review = try MediaOffice(word)
        #expect(review.sections.map(\.text) == ["가나다", "검토\n"])
        let unsafe = try package("docx", ["word/document.xml": "<!DOCTYPE r [<!ENTITY x SYSTEM 'file:///forbidden'>]><r><t>&x;</t></r>"])
        #expect(throws: ArtifactError.self) { try MediaOffice(unsafe) }
        var corrupted = word.data
        let index = try #require(corrupted.range(of: Data([80, 75, 1, 2])))
        corrupted[index.lowerBound + 16] ^= 1
        var archive = try MediaArchive(corrupted)
        #expect(throws: ArtifactError.self) { try archive.read("word/document.xml") }
        #expect(throws: ArtifactError.self) { try MediaArchive(Data(word.data.dropLast())) }
    }

    @Test func readsSheetRelationshipsAndNeverCalculatesFormulas() throws {
        let workbook = try package("xlsx", [
            "xl/workbook.xml": "<workbook xmlns:r='urn:relationships'><sheet name='비용' r:id='r7'/><definedName name='_xlnm.Print_Area' localSheetId='0'>비용!$A$1:$B$2</definedName></workbook>",
            "xl/_rels/workbook.xml.rels": "<Relationships><Relationship Id='r7' Target='/xl/worksheets/sheet3.xml'/></Relationships>",
            "xl/sharedStrings.xml": "<sst><si><r><t>합</t></r><r><t>계</t></r></si></sst>",
            "xl/worksheets/sheet3.xml": "<worksheet><dimension ref='A1:B2'/><row><c r='A1' t='s'><v>0</v></c><c r='B1' t='inlineStr'><is><t>단가</t></is></c><c r='A2'><f>1+1</f><v>3</v></c><c r='B2'><f>2+2</f></c></row></worksheet>"
        ])
        let section = try #require(try MediaOffice(workbook).sections.first)
        #expect(section.title == "비용")
        #expect(section.text.contains("인쇄 범위: 비용!$A$1:$B$2"))
        #expect(section.text.contains("A1\t합계\nB1\t단가\nA2\t3  [=1+1]\nB2\t미계산  [=2+2]"))
    }

    @Test func honorsPresentationOrderAndRejectsExternalParts() throws {
        var entries = ["ppt/presentation.xml": "<presentation xmlns:r='urn:r'><sldId r:id='b'/><sldId r:id='a'/></presentation>",
                       "ppt/_rels/presentation.xml.rels": "<Relationships><Relationship Id='a' Target='slides/slide1.xml'/><Relationship Id='b' Target='slides/slide2.xml'/></Relationships>",
                       "ppt/slides/slide1.xml": "<p><t>뒤</t></p>", "ppt/slides/slide2.xml": "<p><t>앞</t></p>"]
        let deck = try MediaOffice(package("pptx", entries))
        #expect(deck.sections.map(\.text) == ["앞\n", "뒤\n"])
        entries["ppt/_rels/presentation.xml.rels"] = "<Relationships><Relationship Id='b' TargetMode='External' Target='slides/slide2.xml'/></Relationships>"
        #expect(throws: ArtifactError.self) { try MediaOffice(package("pptx", entries)) }
        let layout = try MediaOffice(package("idml", ["designmap.xml": "<Document><Spread src='Spreads/x.xml'/><Story src='Stories/y.xml'/></Document>",
            "Spreads/x.xml": "<Spread><Page Name='2'/><TextFrame ParentStory='y'/></Spread>", "Stories/y.xml": "<Story><Content>글</Content></Story>"]))
        #expect(layout.sections.map(\.text) == ["쪽: 2\n텍스트 프레임 → y\n", "글"])
    }

    @Test func waveformTracksPeakPositionWithoutPlaying() async throws {
        let scratch = try ArtifactScratch()
        let url = scratch.directory.appendingPathComponent("신호.wav")
        var wav = Data("RIFF".utf8)
        func integer(_ value: UInt32, _ count: Int = 4) { withUnsafeBytes(of: value.littleEndian) { wav.append(contentsOf: $0.prefix(count)) } }
        integer(36 + 16000); wav.append(contentsOf: "WAVEfmt ".utf8); integer(16); integer(1, 2); integer(1, 2)
        integer(8000); integer(16000); integer(2, 2); integer(16, 2); wav.append(contentsOf: "data".utf8); integer(16000)
        wav.append(Data(count: 8000)); integer(32768, 2); wav.append(Data(count: 7998))
        try wav.write(to: url)
        let asset = AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
        let peaks = try await MediaWaveform.read(asset, duration: 1)
        #expect(peaks.prefix(240).allSatisfy { $0 == 0 })
        #expect(peaks[248...260].max() == 1)
        #expect(peaks.suffix(240).allSatisfy { $0 == 0 })
        #expect(MediaInterval(start: 0, end: .nan, duration: 1) == nil)
        #expect(MediaInterval(start: 1, end: 1, duration: 2) == nil)
        #expect(MediaInterval(start: 0, end: 3, duration: 2) == nil)
        #expect(MediaInterval.stamp(59.9999) == "00:01:00.000")
    }

    @Test func designInspectionUsesRealFrameIDsAndNeverLoadsCADReferences() throws {
        let design = try ArtifactFile(URL(fileURLWithPath: "specs/007-renewal/design/first-run.figcraft"))
        let metadata = try MediaCraft(design)
        let frame = try #require(metadata.frames.first { $0.id == 2 })
        #expect(frame.name.contains("시작하기"))
        let scratch = try ArtifactScratch()
        let url = scratch.directory.appendingPathComponent("도면.dxf")
        try Data("9\r\n$INSUNITS\r\n70\r\n4\r\n0\r\nDIMENSION\r\n8\r\n치수선\r\n1\r\nmissing.dwg\r\n".utf8).write(to: url)
        let cad = try MediaCraft(ArtifactFile(url))
        #expect(cad.summary.contains("mm") && cad.summary.contains("치수선") && cad.summary.contains("외부 참조 후보 1개"))
    }

    @Test func channelExportAndLocalReviewKeepTheExactRevision() throws {
        let source = try ArtifactFile(URL(fileURLWithPath: "specs/007-renewal/design/projects.png"))
        let image = try MediaImage(source.data)
        let alpha = try image.render(.alpha, exposure: 0)
        let jpeg = try MediaImage.jpeg(alpha)
        let decoded = try MediaImage(jpeg.data)
        #expect(decoded.bitmap.width == image.bitmap.width)
        #expect(decoded.bitmap.height == image.bitmap.height)
        var data = SprintData()
        let task = SprintTask(project: "/one", title: "검토")
        data.tasks = [task]
        let review = MediaReview(project: "/one", source: source, result: jpeg, detail: "알파", location: "00:01", comment: "확인")
        try review.attach(to: task.id, in: &data)
        let note = try #require(data.notes.first)
        #expect(note.localOnly && data.tasks[0].sourceIDs == [note.id])
        #expect(note.latest.body.contains(source.digest) && note.latest.body.contains(jpeg.digest))
        data.tasks[0].project = "/two"
        #expect(throws: ArtifactError.self) { try review.attach(to: task.id, in: &data) }
        #expect(data.notes.count == 1)
    }
}
