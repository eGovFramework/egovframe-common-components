import Foundation

enum StudioResources {
    static let skipUnbundling = "SKIP_DEPS_UNBUNDLING"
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
                    do {
                        try fm.moveItem(at: stage, to: target)
                    } catch CocoaError.fileWriteFileExists where fm.fileExists(atPath: target.path) {
                        // Another launch installed this pack while it was being staged.
                    }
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

// lms can start a separate --run-as-service process before the desktop app is ready.
// It inherits the calling shell's environment, not the WorkBench child's environment.
enum StudioShellProtection {
    private static let marker = "# MARU WorkBench: LM Studio CLI"
    private static let signatureOnly = "\n\(marker)\nexport \(StudioResources.skipUnbundling)=1\n# End MARU WorkBench: LM Studio CLI\n"
    private static let block = """

    \(marker)
    export \(StudioResources.skipUnbundling)=1
    function _maru_wait_for_studio() {
      local gate="$HOME/\(StudioLaunchGate.relativePath)"
      [[ -f $gate ]] || return 0
      ( zmodload zsh/system && zsystem flock -r -t 25 -i 0.05 "$gate" ) || {
        print -u2 -- 'LM Studio 시작 대기 실패. WorkBench에서 상태를 확인하세요.'
        return 1
      }
    }
    if (( ! $+functions[lms] && ! $+aliases[lms] )); then
      function lms() {
        _maru_wait_for_studio || return 1
        if (( $+commands[lms] )); then
          command lms "$@"
        else
          "$HOME/.lmstudio/bin/lms" "$@"
        fi
      }
    fi
    if [[ ${ZSH_EXECUTION_STRING-} == *'/lms'* ]]; then
      _maru_wait_for_studio
    fi
    # End MARU WorkBench: LM Studio CLI

    """

    private static func read(_ file: URL) throws -> String? {
        let attributes: [FileAttributeKey: Any]
        do {
            attributes = try FileManager.default.attributesOfItem(atPath: file.path)
        } catch CocoaError.fileReadNoSuchFile { return nil }
        guard attributes[.type] as? FileAttributeType == .typeRegular,
              attributes[.ownerAccountID] as? UInt32 == getuid(),
              attributes[.referenceCount] as? Int == 1,
              let size = attributes[.size] as? Int, size <= 1_048_576 else {
            throw SprintIssue("~/.zshenv 파일의 소유자·링크·크기를 확인하세요. 설정은 변경하지 않았습니다.")
        }
        return try String(contentsOf: file, encoding: .utf8)
    }

    private static func managedBlock(in text: String) throws -> String? {
        let match = text.contains(signatureOnly) ? signatureOnly : block
        let parts = text.components(separatedBy: match)
        guard parts.count <= 2, !parts.contains(where: {
            $0.contains(marker) || $0.contains(StudioResources.skipUnbundling)
        }) else {
            throw SprintIssue("~/.zshenv에 별도 설정 또는 수정된 보호 영역이 있습니다. 직접 확인하세요.")
        }
        return parts.count == 2 ? match : nil
    }

    static func enabled(home: URL) throws -> Bool {
        try managedBlock(in: read(home.appendingPathComponent(".zshenv")) ?? "") == block
    }

    static func set(_ enable: Bool, home: URL) throws {
        let file = home.appendingPathComponent(".zshenv")
        let original = try read(file)
        let text = original ?? ""
        let current = try managedBlock(in: text)
        let desired = enable ? block : nil
        guard current != desired else { return }
        let updated = current.map { text.replacingOccurrences(of: $0, with: desired ?? "") } ?? (text + block)
        let fm = FileManager.default
        let stage = home.appendingPathComponent(".maru-zshenv-\(UUID().uuidString)")
        defer { try? fm.removeItem(at: stage) }
        if original != nil {
            try fm.copyItem(at: file, to: stage)
        } else {
            guard fm.createFile(atPath: stage.path, contents: nil, attributes: [.posixPermissions: 0o600]) else {
                throw SprintIssue("zsh 설정 파일을 만들 수 없습니다.")
            }
        }
        try Data(updated.utf8).write(to: stage)
        guard try read(file) == original else {
            throw SprintIssue("~/.zshenv가 변경되었습니다. 새로고침 후 다시 시도하세요.")
        }
        if original == nil {
            try fm.moveItem(at: stage, to: file)
        } else if rename(stage.path, file.path) != 0 {
            throw SprintIssue("~/.zshenv를 교체하지 못했습니다. 쓰기 권한을 확인하세요.")
        }
    }
}
