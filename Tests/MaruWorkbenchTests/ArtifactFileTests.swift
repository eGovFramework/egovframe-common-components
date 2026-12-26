import Foundation
import Testing
@testable import MaruWorkbench

struct ArtifactFileTests {
    @Test(.enabled(if: ProcessInfo.processInfo.environment["MARU_FIGCRAFT_TEST"] != nil))
    func renderKoreanScreenInIsolation() async throws {
        let binary = try #require(ProcessInfo.processInfo.environment["MARU_FIGCRAFT_TEST"])
        let original = try ArtifactFile(URL(fileURLWithPath: "specs/007-renewal/design/first-run.figcraft"))
        for format in ["png", "pdf"] {
            let (rendered, _) = try await ArtifactRenderer.fig.render(original, executable: binary, selection: "2", output: format)
            #expect(rendered.data.starts(with: format == "png" ? [137,80,78,71] : [37,80,68,70]))
            #expect(try ArtifactFile(original.url).digest == original.digest)
        }
    }

    private let png = Data(base64Encoded: "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+/aZkAAAAASUVORK5CYII=")!

    @Test func atomicReplacementDoesNotChangePinnedSnapshotOrOverwriteOriginal() throws {
        let scratch = try ArtifactScratch()
        let source = scratch.directory.appendingPathComponent("시안 1.PNG")
        let copy = scratch.directory.appendingPathComponent("사본.png")
        try png.write(to: source)
        let pinned = try ArtifactFile(source)
        try pinned.saveCopy(to: copy)
        #expect(try Data(contentsOf: copy) == png)
        try (png + Data([1])).write(to: source, options: .atomic)
        let changed = try ArtifactFile(source)
        #expect(pinned.stamp != changed.stamp)
        #expect(pinned.digest != changed.digest)
        #expect(throws: ArtifactError.self) { try pinned.saveCopy(to: source) }
        #expect(throws: ArtifactError.self) { try pinned.saveCopy(to: copy.deletingPathExtension().appendingPathExtension("command")) }
        #expect(try Data(contentsOf: source) == changed.data)
        #expect(try Data(contentsOf: copy) == pinned.data)
        try FileManager.default.removeItem(at: source)
        #expect(throws: ArtifactError.self) { try ArtifactFile.revision(source) }
    }

    @Test func rejectsSymlinksIncludingParentsAndHardLinks() throws {
        let scratch = try ArtifactScratch()
        let fm = FileManager.default
        let source = scratch.directory.appendingPathComponent("asset.png")
        let link = scratch.directory.appendingPathComponent("link.png")
        let parent = scratch.directory.appendingPathComponent("alias")
        try png.write(to: source)
        try fm.createSymbolicLink(at: link, withDestinationURL: source)
        try fm.createSymbolicLink(at: parent, withDestinationURL: scratch.directory)
        #expect(throws: ArtifactError.self) { try ArtifactFile(link) }
        #expect(throws: ArtifactError.self) { try ArtifactFile(parent.appendingPathComponent("asset.png")) }
        #expect(throws: ArtifactError.self) { try ArtifactFile(source).saveCopy(to: parent.appendingPathComponent("escape.png")) }
        try fm.removeItem(at: link)
        try fm.linkItem(at: source, to: link)
        #expect(throws: ArtifactError.self) { try ArtifactFile(link) }
    }

    @Test func refusesInvalidFilesURLsAndUnboundedInputs() throws {
        let scratch = try ArtifactScratch()
        for name in ["broken.png", "wrong.pdf", "script.command", "recipe.sh", "invalid.docx", "bad.figcraft", "playlist.mp4"] {
            let path = scratch.directory.appendingPathComponent(name)
            try Data("#!/bin/sh".utf8).write(to: path)
            #expect(throws: ArtifactError.self) { try ArtifactFile(path) }
        }
        #expect(throws: ArtifactError.self) { try ArtifactFile(URL(string: "https://example.org/file.png")!) }
        let path = scratch.directory.appendingPathComponent("large.png")
        try Data().write(to: path)
        #expect(throws: ArtifactError.self) { try ArtifactFile(path) }
        let handle = try FileHandle(forWritingTo: path)
        try handle.truncate(atOffset: 129 * 1024 * 1024)
        try handle.close()
        #expect(throws: ArtifactError.self) { try ArtifactFile(path) }
    }

    @Test func motionExportsRequireAnExplicitBoundedRangeAndSeparateProxyOptions() throws {
        let renderer = ArtifactRenderer.effect
        let interval = try #require(MediaInterval(start: 1.25, end: 4, duration: 10))
        let clip = try renderer.arguments(ext: "ecproj", output: "mp4", selection: "한글", motion: .init(interval: interval, proxy: false))
        #expect(clip.contains("1.25") && clip.contains("4.0") && clip.contains("한글"))
        #expect(!clip.contains("draft") && !clip.contains("--queue"))
        let proxy = try renderer.arguments(ext: "ecproj", output: "mp4", selection: "", motion: .init(interval: interval, proxy: true))
        #expect(proxy.contains("quarter") && proxy.contains("draft"))
        #expect(throws: ArtifactError.self) { try renderer.arguments(ext: "ecproj", output: "mp4", selection: "") }
        let long = try #require(MediaInterval(start: 0, end: 31, duration: 31))
        #expect(throws: ArtifactError.self) {
            try renderer.arguments(ext: "ecproj", output: "mp4", selection: "", motion: .init(interval: long, proxy: true))
        }
    }

    @Test func renderUsesOnlyExplicitConversionCommands() throws {
        let name = "표지; $(recipe.sh)"
        let args = try ArtifactRenderer.fig.arguments(ext: "figcraft", output: "png", selection: name)
        #expect(args == ["export", "input.figcraft", "-o", "output/result.png", "--node", name])
        #expect(throws: ArtifactError.self) { try ArtifactRenderer.fig.arguments(ext: "figcraft", output: "png", selection: "--run") }
        #expect(throws: ArtifactError.self) { try ArtifactRenderer.vector.arguments(ext: "svg", output: "../escape.png", selection: "") }
        #expect(throws: ArtifactError.self) { try ArtifactRenderer.photo.arguments(ext: "sh", output: "png", selection: "") }
        #expect(ArtifactRenderer(ext: "command") == nil)
        for ext in ["vectorcraft", "pcraft", "dxf", "dwg"] {
            let tool = try #require(ArtifactRenderer(ext: ext))
            #expect(try tool.arguments(ext: ext, output: "png", selection: "") == ["convert", "input.\(ext)", "output/result.png"])
        }
        for frame in [-1, 1_000_001] {
            #expect(throws: ArtifactError.self) { try ArtifactRenderer.effect.arguments(ext: "ecproj", output: "png", selection: "", frame: frame) }
        }
        let frame = try ArtifactRenderer.effect.arguments(ext: "ecproj", output: "png", selection: "Main")
        #expect(frame == ["render-frame", "--project", "input.ecproj", "--frame", "0", "--max-side", "1600", "--out", "output/result.png", "--comp", "Main"])
    }
}
