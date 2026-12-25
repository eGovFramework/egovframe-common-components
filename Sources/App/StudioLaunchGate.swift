import Darwin
import Foundation

// zsystem flock uses POSIX record locks, not BSD flock. Closing the descriptor
// releases waiting shells even when WorkBench terminates during a launch.
@MainActor final class StudioLaunchGate {
    nonisolated static let relativePath = "Library/Application Support/MARU WorkBench/studio-launch.lock"
    private let descriptor: Int32
    private let directory: URL
    private var watcher: DispatchSourceFileSystemObject?
    private var deadline: Task<Void, Never>?

    init(home: URL) throws {
        directory = home.appendingPathComponent(".lmstudio/.internal")
        let file = home.appendingPathComponent(Self.relativePath)
        for folder in [directory, file.deletingLastPathComponent()] {
            try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                    attributes: [.posixPermissions: 0o700])
        }
        let fd = open(file.path, O_RDWR | O_CREAT | O_CLOEXEC | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw SprintIssue("LM Studio 시작 잠금 파일을 열 수 없습니다.") }
        guard lockf(fd, F_TLOCK, 0) == 0 else {
            close(fd)
            throw SprintIssue("다른 WorkBench가 LM Studio를 시작하고 있습니다.")
        }
        descriptor = fd
    }

    deinit {
        watcher?.cancel()
        deadline?.cancel()
        close(descriptor)
    }

    // The CLI uses Studio's control service, not the optional OpenAI server on 1234.
    // Only read the PID and port record; local-inference.json contains a private token.
    func ready(pid: Int32) -> Bool {
        struct Server: Decodable { let pid: Int32; let port: UInt16 }
        let file = directory.appendingPathComponent("http-server.json")
        guard let data = try? Data(contentsOf: file),
              let server = try? JSONDecoder().decode(Server.self, from: data),
              server.pid == pid, server.port != 0 else { return false }
        let inference = directory.appendingPathComponent("local-inference.json")
        let size = try? inference.resourceValues(forKeys: [.fileSizeKey]).fileSize
        return (size ?? 0) > 0
    }

    func cancelObservation() {
        watcher?.cancel()
        watcher = nil
        deadline?.cancel()
        deadline = nil
    }

    func observe(pid: Int32, completion: @escaping (Bool) -> Void) {
        let fd = open(directory.path, O_EVTONLY | O_CLOEXEC)
        guard fd >= 0 else { completion(false); return }
        let source = DispatchSource.makeFileSystemObjectSource(fileDescriptor: fd, eventMask: .write, queue: .main)
        source.setCancelHandler { close(fd) }
        source.setEventHandler { [weak self] in
            guard let self, self.watcher != nil, self.ready(pid: pid) else { return }
            self.cancelObservation()
            completion(true)
        }
        watcher = source
        source.resume()
        if ready(pid: pid) {
            cancelObservation()
            completion(true)
            return
        }
        deadline = Task { [weak self] in
            do { try await Task.sleep(for: .seconds(15)) } catch { return }
            guard let self, !Task.isCancelled else { return }
            self.cancelObservation()
            completion(self.ready(pid: pid))
        }
    }
}
