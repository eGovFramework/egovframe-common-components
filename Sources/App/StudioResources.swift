import Foundation

enum StudioResources {
    static func prepare(executable: URL, home: URL) throws {
        let contents = executable.deletingLastPathComponent().deletingLastPathComponent()
        let verify = Process()
        verify.executableURL = URL(fileURLWithPath: "/usr/bin/codesign")
        let requirement = #"identifier "ai.elementlabs.lmstudio" and anchor apple generic and certificate leaf[subject.OU] = "D65G88RHWN""#
        verify.arguments = ["--verify", "--strict", "-R=\(requirement)", contents.deletingLastPathComponent().path]
        verify.standardError = FileHandle.nullDevice
        try verify.run()
        verify.waitUntilExit()
        guard verify.terminationStatus == 0 else {
            throw SprintIssue("LM Studio 서명을 확인할 수 없습니다. 공식 앱을 재설치한 뒤 WorkBench에서 실행하세요.")
        }
        try seed(from: contents.appendingPathComponent("Resources/app/.webpack/bin"),
                 into: home.appendingPathComponent(".lmstudio"))
    }

    static func seed(from source: URL, into root: URL) throws {
        let fm = FileManager.default
        // Install whole versioned packs, not individual files inside existing runtimes.
        func install(_ folder: URL, at destination: URL, depth: Int = 0) throws {
            guard fm.fileExists(atPath: folder.path) else { return }
            for item in try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: [.isDirectoryKey], options: .skipsHiddenFiles) {
                guard try item.resourceValues(forKeys: [.isDirectoryKey]).isDirectory == true else { continue }
                let name = item.lastPathComponent
                let target = destination.appendingPathComponent(name)
                if depth > 0 {
                    try install(item, at: target, depth: depth - 1)
                } else if name == "vendor" && folder.lastPathComponent == "backends" {
                    try install(item, at: target, depth: 1)
                } else if !fm.fileExists(atPath: target.path) {
                    try fm.createDirectory(at: destination, withIntermediateDirectories: true)
                    let stage = destination.appendingPathComponent(".workbench-\(UUID().uuidString)")
                    defer { try? fm.removeItem(at: stage) }
                    try fm.copyItem(at: item, to: stage)
                    try fm.moveItem(at: stage, to: target)
                }
            }
        }
        for kind in ["backends", "frameworks", "models"] {
            let path = "extensions/" + kind
            try install(source.appendingPathComponent(path), at: root.appendingPathComponent(path))
        }
        try install(source.appendingPathComponent("bundled-models"),
                    at: root.appendingPathComponent(".internal/bundled-models"), depth: 1)
    }
}
