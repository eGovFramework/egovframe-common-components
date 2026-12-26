import Foundation
import CryptoKit

struct AgencyStore {
    let directory: URL
    init(project: URL, root: URL = URL.applicationSupportDirectory.appending(path: "MARU WorkBench/Agency")) {
        directory = root.appending(path: Self.digest(Data(project.standardizedFileURL.path.utf8)))
    }
    private static func digest(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
    private var index: URL { directory.appending(path: "state.json") }
    private func prepare() throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        guard try directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink != true else { throw AgencyError("문서 보관 폴더를 확인하세요.") }
    }
    func load() throws -> AgencyArchive {
        try prepare()
        guard FileManager.default.fileExists(atPath: index.path) else { return AgencyArchive() }
        return try JSONDecoder().decode(AgencyArchive.self, from: Self.read(index, limit: 64 << 20))
    }
    func save(_ archive: inout AgencyArchive) throws {
        try prepare()
        let fd = open(directory.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw AgencyError("문서 보관함에 접근할 수 없습니다.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0, try load().generation == archive.generation else {
            throw AgencyError("다른 창에서 기록이 변경됐습니다. 편집 내용을 따로 복사한 다음 다시 여세요.")
        }
        var next = archive
        next.generation += 1
        let data = try JSONEncoder().encode(next)
        guard data.count < 64 << 20 else { throw AgencyError("보관함 용량을 확인하세요.") }
        try data.write(to: index, options: .atomic)
        archive = next
    }
    static func read(_ url: URL, limit: Int = 20 << 20) throws -> Data {
        let fd = open(url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC | O_NONBLOCK)
        guard fd >= 0 else { throw AgencyError("일반 파일 읽기 권한을 확인하세요.") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        var info = stat()
        guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_size > 0, info.st_size <= limit,
              let data = try handle.read(upToCount: limit + 1), data.count == info.st_size else {
            throw AgencyError("빈 파일·용량 초과·변경된 파일은 사용할 수 없습니다.")
        }
        return data
    }
    func ingest(_ url: URL) throws -> AgencyFile { try keep(Self.read(url), name: url.lastPathComponent) }
    func keep(_ data: Data, name: String) throws -> AgencyFile {
        let file = AgencyFile(name: name, hash: Self.digest(data), size: data.count)
        guard file.safe, !data.isEmpty, data.count <= 20 << 20 else { throw AgencyError("파일명·종류·크기를 확인하세요.") }
        let matches: Bool
        switch file.ext {
        case "txt", "md": matches = !data.contains(0) && String(data: data, encoding: .utf8) != nil
        case "pdf": matches = data.starts(with: "%PDF-".utf8)
        case "png": matches = data.starts(with: [137, 80, 78, 71, 13, 10, 26, 10])
        case "jpg", "jpeg": matches = data.starts(with: [255, 216, 255])
        case "docx", "hwpx", "xlsx":
            let part = ["docx":"word/document.xml", "hwpx":"Contents/section0.xml", "xlsx":"xl/workbook.xml"][file.ext]!
            matches = data.starts(with: [80, 75, 3, 4]) && data.range(of: Data(part.utf8)) != nil
        default: matches = false
        }
        guard matches else { throw AgencyError("파일 내용과 확장자가 일치하지 않습니다.") }
        try prepare()
        let location = directory.appending(path: file.hash)
        if !FileManager.default.fileExists(atPath: location.path) {
            try data.write(to: location, options: .withoutOverwriting)
            try FileManager.default.setAttributes([.posixPermissions: 0o400], ofItemAtPath: location.path)
        }
        _ = try bytes(file)
        return file
    }
    func bytes(_ file: AgencyFile) throws -> Data {
        guard file.safe, file.hash.count == 64, file.hash.allSatisfy(\.isHexDigit) else { throw AgencyError("파일 기록 오류") }
        let data = try Self.read(directory.appending(path: file.hash))
        guard file.size == data.count, Self.digest(data) == file.hash else { throw AgencyError("고정된 파일의 크기 또는 SHA-256이 다릅니다.") }
        return data
    }

    func preview(_ draft: AgencyDraft) async throws -> AgencyRelease {
        try draft.validate()
        let content: Data, ext: String
        var checkedParts: Int?
        if draft.kind == .letter, let form = draft.form {
            let reply = try await AgencyTool.render(bytes(form.original), ext: form.original.ext, values: draft.mapped)
            guard reply.names == form.fields, reply.slots == form.slots, reply.checked > 0 else {
                throw AgencyError("서식 판본이나 편집 영역이 다릅니다. 원본을 다시 등록하고 영역을 대조하세요.")
            }
            checkedParts = reply.checked
            content = reply.data
            ext = form.original.ext
        } else {
            ext = "md"
            content = Data("# \(draft.title)\n\n\(draft.kind.rawValue) · \(draft.version)\n\n\(draft.body)\n\n시험: 미실행\n".utf8)
        }
        let primary = try keep(content, name: draft.kind.rawValue + "." + ext)
        let files = [primary] + draft.attachments
        try draft.checkFiles(files)
        for file in draft.attachments { _ = try bytes(file) }
        return AgencyRelease(id: UUID(), draft: draft, files: files, date: Date(), checkedParts: checkedParts)
    }

    func verifyReview(_ release: AgencyRelease, at folder: URL) throws {
        let names = try FileManager.default.contentsOfDirectory(atPath: folder.path).filter { $0 != ".DS_Store" }
        guard Set(names) == Set(release.files.map(\.name)) else {
            throw AgencyError("검토 폴더의 파일 목록이 바뀌었습니다. 검토본을 다시 생성하세요.")
        }
        if let original = release.draft.form?.original { _ = try bytes(original) }
        for file in release.files {
            let exported = try Self.read(folder.appendingPathComponent(file.name))
            guard exported.count == file.size, Self.digest(exported) == file.hash else {
                throw AgencyError("검토한 파일과 보관본이 다릅니다. 검토본을 다시 생성하세요.")
            }
            _ = try bytes(file)
        }
    }

    func export(_ release: AgencyRelease, into folder: URL, review: Bool) throws -> URL {
        try release.draft.checkFiles(release.files)
        guard release.files.dropFirst().elementsEqual(release.draft.attachments), !release.files.isEmpty else { throw AgencyError("붙임 목록이 일치하지 않습니다.") }
        let label = review ? "검토본" : "제출본"
        let destination = folder.appending(path: "\(label)-\(release.id.uuidString)")
        let temp = folder.appending(path: ".\(UUID().uuidString)")
        let manager = FileManager.default
        try manager.createDirectory(at: temp, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? manager.removeItem(at: temp) }
        for file in release.files {
            let url = temp.appendingPathComponent(file.name)
            try bytes(file).write(to: url, options: .withoutOverwriting)
            try manager.setAttributes([.posixPermissions: 0o400], ofItemAtPath: url.path)
            guard Self.digest(try Self.read(url)) == file.hash else { throw AgencyError("내보낸 파일이 원본과 다릅니다.") }
        }
        try manager.moveItem(at: temp, to: destination)
        return destination
    }
}

enum AgencyTool {
    struct Rendered: Decodable {
        let names: [String]
        let slots: [AgencyForm.Slot]
        let checked: Int
        let data: Data
    }
    private struct FormRequest: Encodable { let data: Data; let ext: String; let values: [String:String]? }
    static func render(_ data: Data, ext: String, values: [String:String]? = nil) async throws -> Rendered {
        try await run(FormRequest(data: data, ext: ext, values: values))
    }
    static func changes(project: URL, draft: AgencyDraft) async throws -> AgencyEvidence {
        try await run(["project": project.path, "base": draft.base, "target": draft.target, "scope": draft.scope])
    }
    private static func run<Request: Encodable, Reply: Decodable>(_ request: Request) async throws -> Reply {
        guard let script = Bundle.main.url(forResource: "AgencyDocuments", withExtension: "py") else { throw AgencyError("문서 도구를 찾을 수 없습니다.") }
        return try await Task.detached(priority: .userInitiated) {
            let process = Process(), input = Pipe(), output = Pipe()
            process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
            process.arguments = ["-I", "-B", script.path]
            process.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
            process.standardInput = input
            process.standardError = output
            process.standardOutput = output
            let payload = try JSONEncoder().encode(request)
            try process.run()
            try input.fileHandleForWriting.write(contentsOf: payload)
            try input.fileHandleForWriting.close()
            let result = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            guard process.terminationStatus == 0 else {
                let reason = String(decoding: result, as: UTF8.self)
                throw AgencyError(reason.hasPrefix("Traceback") ? "문서 구조와 도구 설치 상태를 확인하세요." : reason)
            }
            return try JSONDecoder().decode(Reply.self, from: result)
        }.value
    }
}
