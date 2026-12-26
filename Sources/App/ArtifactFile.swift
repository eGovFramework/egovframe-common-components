import Foundation
import CryptoKit
import Darwin

struct ArtifactError: LocalizedError {
    let errorDescription: String?
    init(_ message: String) { errorDescription = message }
}

enum ArtifactFormat: Equatable {
    case image, pdf, media, office, craft

    static func identify(_ ext: String) throws -> Self {
        switch ext {
        case "png", "jpg", "jpeg", "gif", "webp", "heic", "heif", "tiff", "tif", "bmp", "psd",
             "dng", "cr2", "cr3", "nef", "arw", "raf", "orf", "rw2": return .image
        case "pdf": return .pdf
        case "mov", "mp4", "m4v", "mp3", "m4a", "wav", "aiff", "caf": return .media
        case "docx", "xlsx", "pptx", "idml": return .office
        case "figcraft", "fig", "vectorcraft", "svg", "pcraft", "dxf", "dwg", "ecproj",
             "anicraft", "fcproj", "scraft", "scraftz", "loopproj", "tcraft", "mcraft", "sbs": return .craft
        default: throw ArtifactError("지원하지 않는 형식입니다. PNG·PDF 또는 렌더된 미디어를 선택하세요.")
        }
    }
}

struct ArtifactStamp: Hashable {
    let device: dev_t, inode: ino_t, size: off_t
    let modified: Int, nanos: Int, changed: Int, changeNanos: Int

    init(_ fd: Int32) throws {
        var info = stat()
        guard fstat(fd, &info) == 0, (info.st_mode & S_IFMT) == S_IFREG, info.st_nlink == 1 else {
            throw ArtifactError("링크·폴더가 아닌 일반 파일을 선택하세요.")
        }
        guard info.st_size > 0, info.st_size <= 128 * 1024 * 1024 else {
            throw ArtifactError("빈 파일이거나 미리보기 한도(128 MB)를 넘었습니다.")
        }
        device = info.st_dev; inode = info.st_ino; size = info.st_size
        modified = info.st_mtimespec.tv_sec; nanos = info.st_mtimespec.tv_nsec
        changed = info.st_ctimespec.tv_sec; changeNanos = info.st_ctimespec.tv_nsec
    }
}

struct ArtifactFile {
    let url: URL
    let format: ArtifactFormat
    let stamp: ArtifactStamp
    let data: Data
    let digest: String
    var ext: String { url.pathExtension.lowercased() }

    private static func withInput<T>(_ url: URL, _ work: (FileHandle, ArtifactStamp) throws -> T) throws -> T {
        guard url.isFileURL, (url.host ?? "").isEmpty, !url.path.utf8.contains(0) else {
            throw ArtifactError("로컬 파일 경로를 확인하세요.")
        }
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW_ANY | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw ArtifactError("파일 위치·접근 권한·볼륨 연결을 확인하세요. 심볼릭 링크는 열지 않습니다.") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        return try work(handle, ArtifactStamp(fd))
    }

    static func revision(_ url: URL) throws -> ArtifactStamp {
        try withInput(url) { _, stamp in stamp }
    }

    init(_ url: URL) throws {
        let ext = url.pathExtension.lowercased()
        format = try ArtifactFormat.identify(ext)
        self.url = url
        (stamp, data) = try Self.withInput(url) { handle, initial in
            guard let bytes = try handle.read(upToCount: Int(initial.size)), bytes.count == initial.size,
                  try ArtifactStamp(handle.fileDescriptor) == initial, try Self.revision(url) == initial else {
                throw ArtifactError("저장 중인 파일입니다. 저장이 끝난 후 다시 여세요.")
            }
            return (initial, bytes)
        }
        let archive = data.starts(with: [0x50, 0x4b, 3, 4])
        if format == .media {
            let valid: Bool
            switch ext {
            case "wav": valid = data.starts(with: "RIFF".utf8) && data.dropFirst(8).starts(with: "WAVE".utf8)
            case "aiff": valid = data.starts(with: "FORM".utf8)
            case "caf": valid = data.starts(with: "caff".utf8)
            case "mp3": valid = data.starts(with: "ID3".utf8) || (data.count >= 2 && data[0] == 0xff && data[1] & 0xe0 == 0xe0)
            default:
                let atom = data.dropFirst(4)
                valid = ["ftyp", "moov", "mdat", "wide", "free"].contains { atom.starts(with: $0.utf8) }
            }
            guard valid else { throw ArtifactError("미디어 컨테이너가 올바르지 않습니다.") }
        }
        switch ext {
        case "png" where !data.starts(with: [137,80,78,71,13,10,26,10]),
             "pdf" where !data.starts(with: "%PDF-".utf8),
             "docx" where !archive, "xlsx" where !archive, "pptx" where !archive, "idml" where !archive,
             "scraftz" where !archive, "mcraft" where !archive, "tcraft" where !archive,
             "figcraft" where !archive && !data.starts(with: [123]),
             "anicraft" where !Self.hasObject(data), "fcproj" where !Self.hasObject(data),
             "scraft" where !Self.hasObject(data), "loopproj" where !Self.hasObject(data),
             "sbs" where data.first(where: { ![9, 10, 13, 32].contains($0) }) != 60,
             "psd" where !data.starts(with: "8BPS".utf8):
            throw ArtifactError("파일 내용과 확장자가 다르거나 파일이 손상되었습니다.")
        default: break
        }
        digest = SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }

    private static func hasObject(_ data: Data) -> Bool {
        data.first(where: { ![9, 10, 13, 32].contains($0) }) == 123
    }

    func checkCurrent() throws {
        guard try Self.revision(url) == stamp else { throw ArtifactError("파일이 변경되었습니다. 갱신 후 다시 시도하세요.") }
    }

    // Exclusive creation also protects a destination replaced after the save panel closed.
    func saveCopy(to target: URL) throws {
        guard target.pathExtension.lowercased() == ext else { throw ArtifactError("같은 형식의 새 파일 이름을 지정하세요.") }
        try Self.create(data, at: target)
    }

    static func create(_ data: Data, at target: URL) throws {
        guard target.isFileURL, (target.host ?? "").isEmpty, !target.path.utf8.contains(0) else { throw ArtifactError("로컬 파일 경로를 확인하세요.") }
        let fd = open(target.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW_ANY | O_CLOEXEC, 0o600)
        guard fd >= 0 else { throw ArtifactError("기존 파일을 바꾸지 않습니다. 새 이름과 저장 폴더 권한을 확인하세요.") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        try handle.write(contentsOf: data)
        try handle.close()
    }
}

final class ArtifactScratch {
    let directory: URL
    init() throws {
        // Foundation shortens /private/var to /var, which O_NOFOLLOW_ANY correctly rejects.
        guard let canonical = realpath(FileManager.default.temporaryDirectory.path, nil) else {
            throw ArtifactError("임시 폴더에 접근할 수 없습니다.")
        }
        defer { free(canonical) }
        directory = URL(fileURLWithPath: String(cString: canonical), isDirectory: true).appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
    }
    deinit { try? FileManager.default.removeItem(at: directory) }

    func stage(_ file: ArtifactFile) throws -> URL {
        let url = directory.appendingPathComponent("input.\(file.ext)")
        try file.saveCopy(to: url)
        return url
    }
}
