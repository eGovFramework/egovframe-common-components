import Foundation
import Darwin

enum ArtifactRenderer: String {
    case fig = "FigCraft", vector = "VectorCraft", photo = "PhotoCraft", cad = "CADCraft", effect = "EffectCraft"

    init?(ext: String) {
        switch ext {
        case "figcraft", "fig": self = .fig
        case "vectorcraft", "svg": self = .vector
        case "pcraft", "psd": self = .photo
        case "dxf", "dwg": self = .cad
        case "ecproj": self = .effect
        default: return nil
        }
    }
    var version: String {
        switch self {
        case .fig: return "0.8.0"
        case .vector: return "0.14.0"
        case .photo: return "0.11.1"
        case .cad: return "0.10.0"
        case .effect: return "0.13.0"
        }
    }
    var binary: String { rawValue.lowercased() + "-cli" }
    var outputs: [String] {
        switch self {
        case .fig: return ["png", "pdf", "svg", "fig"]
        case .vector, .cad: return ["png", "pdf", "svg"]
        case .photo: return ["png"]
        case .effect: return ["png", "mp4"]
        }
    }

    struct Motion {
        let interval: MediaInterval
        let proxy: Bool
    }

    func arguments(ext: String, output: String, selection: String, frame: Int = 0, motion: Motion? = nil) throws -> [String] {
        guard Self(ext: ext) == self, outputs.contains(output), selection.utf8.count < 256,
              !selection.hasPrefix("-"), !selection.contains(where: { $0.isNewline || $0 == "\0" }) else {
            throw ArtifactError("형식 또는 프레임 이름을 확인하세요.")
        }
        let source = "input.\(ext)", target = "output/result.\(output)"
        if output == "mp4" {
            guard self == .effect, let motion, motion.interval.end <= 86400, motion.interval.end - motion.interval.start <= 30 else {
                throw ArtifactError("하루 이내의 위치에서 30초 이하로 구간을 정하세요.")
            }
            var args = ["render", "--project", source, "--out", target, "--format", "h264",
                        "--start", String(motion.interval.start), "--end", String(motion.interval.end)]
            if motion.proxy { args += ["--resolution", "quarter", "--quality", "draft", "--fps", "12"] }
            if !selection.isEmpty { args += ["--comp", selection] }
            return args
        }
        switch self {
        case .fig:
            var args = ["export", source, "-o", target]
            if !selection.isEmpty && output != "fig" { args += ["--node", selection] }
            return args
        case .effect:
            guard (0...1_000_000).contains(frame) else { throw ArtifactError("프레임 번호를 확인하세요.") }
            var args = ["render-frame", "--project", source, "--frame", String(frame), "--max-side", "1600", "--out", target]
            if !selection.isEmpty { args += ["--comp", selection] }
            return args
        default: return ["convert", source, target]
        }
    }

    // No PATH lookup, project tools, wrappers, scripts or symlinked installations.
    private func installed(outside projectPath: String) throws -> String {
        let project = URL(fileURLWithPath: projectPath).resolvingSymlinksInPath().path + "/"
        let locations = ["/Applications/\(rawValue).app/Contents/MacOS", "/opt/homebrew/bin", "/usr/local/bin"]
        for directory in locations {
            let path = directory + "/" + binary
            guard !path.hasPrefix(project) else { continue }
            let fd = open(path, O_RDONLY | O_CLOEXEC | O_NOFOLLOW_ANY | O_NONBLOCK)
            guard fd >= 0 else { continue }
            defer { close(fd) }
            var info = stat(), magic: UInt32 = 0
            guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1,
                  info.st_uid == 0 || info.st_uid == getuid(), info.st_mode & 0o022 == 0,
                  access(path, X_OK) == 0, read(fd, &magic, 4) == 4,
                  [0xfeedfacf, 0xbebafeca, 0xbfbafeca].contains(magic) else { continue }
            return path
        }
        throw ArtifactError("\(binary) \(version) 미설치 또는 경로·권한 확인 필요 · /Applications/\(rawValue).app/Contents/MacOS, /opt/homebrew/bin, /usr/local/bin의 실제 실행 파일만 지원합니다. 기존 출력도 열 수 있습니다.")
    }

    // sandbox-exec parameters keep paths out of the profile language. No network,
    // other programs, project assets, user plug-ins, preferences or external URLs.
    private static let profile = #"""
    (version 1)
    (deny default)
    (import "dyld-support.sb")
    (allow process-exec (literal (param "TOOL")))
    (allow sysctl-read)
    (allow file-read* file-map-executable
        (literal (param "TOOL")) (subpath "/System/Library") (subpath "/usr/lib")
        (subpath "/Library/Fonts") (literal "/dev/null") (literal "/dev/urandom"))
    (allow file-read* (subpath (param "WORK")))
    (allow file-write* (subpath (param "OUT")) (literal "/dev/null"))
    """#

    private func run(_ args: [String], executable: String, work: URL, output: URL) async throws -> String {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        process.currentDirectoryURL = work
        process.environment = ["HOME": work.path, "TMPDIR": work.path, "PATH": "/usr/bin:/bin"]
        process.arguments = ["-D", "TOOL=" + executable, "-D", "WORK=" + work.path, "-D", "OUT=" + output.path,
                             "-p", Self.profile, executable] + args
        process.standardInput = FileHandle.nullDevice
        let log = work.appendingPathComponent(UUID().uuidString)
        try Data().write(to: log, options: .withoutOverwriting)
        let handle = try FileHandle(forUpdating: log)
        defer { try? handle.close() }
        process.standardOutput = handle
        process.standardError = handle
        try Task.checkCancellation()
        try process.run()
        defer { if process.isRunning { kill(process.processIdentifier, SIGKILL) } }
        let deadline = ContinuousClock.now + .seconds(30)
        while process.isRunning {
            guard ContinuousClock.now < deadline, try handle.offset() <= 64 * 1024 else {
                throw ArtifactError("렌더 시간 또는 진단 출력 한도를 넘었습니다.")
            }
            try await Task.sleep(for: .milliseconds(80))
        }
        try Task.checkCancellation()
        try handle.seek(toOffset: 0)
        let text = String(decoding: try handle.read(upToCount: 2048) ?? Data(), as: UTF8.self).trimmingCharacters(in: .whitespacesAndNewlines)
        guard process.terminationStatus == 0 else {
            throw ArtifactError("격리 렌더 실패 · 형식, 연결 자산 및 판본 확인 필요\n\(text)")
        }
        return text
    }

    func render(_ source: ArtifactFile, project: String, selection: String, output: String, frame: Int = 0, motion: Motion? = nil) async throws -> (ArtifactFile, String) {
        try await render(source, executable: installed(outside: project), selection: selection, output: output, frame: frame, motion: motion)
    }

    func render(_ source: ArtifactFile, executable: String, selection: String, output: String, frame: Int = 0, motion: Motion? = nil) async throws -> (ArtifactFile, String) {
        let args = try arguments(ext: source.ext, output: output, selection: selection, frame: frame, motion: motion)
        let scratch = try ArtifactScratch()
        // Atomic exporters create a sibling file, then rename it. Never grant writes to the input directory.
        let directory = scratch.directory.appendingPathComponent("output", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        let target = directory.appendingPathComponent("result.\(output)")
        let actual = try await run(["--version"], executable: executable, work: scratch.directory, output: directory)
        let expected = "\(binary) \(version)"
        guard actual == expected || actual.hasPrefix(expected + " ") else {
            throw ArtifactError("렌더러 판본 불일치 · 필요: \(expected) · 감지: \(actual)")
        }
        _ = try scratch.stage(source)
        let notes = try await run(args, executable: executable, work: scratch.directory, output: directory)
        guard try ArtifactFile.revision(source.url) == source.stamp else { throw ArtifactError("원본이 변경되어 렌더를 폐기했습니다.") }
        return (try ArtifactFile(target), notes)
    }
}
