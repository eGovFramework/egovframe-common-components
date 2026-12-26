import AppKit
import CryptoKit
import SwiftUI

struct ForgeAsset: Decodable, Equatable {
    let name, digest: String
    let size: Int64

    func verify(_ file: URL) throws -> Bool {
        guard file.isFileURL, size >= 0, digest.hasPrefix("sha256:"), digest.utf8.count == 71 else {
            throw SprintIssue("릴리즈 파일의 크기와 SHA-256을 확인하세요.")
        }
        let fd = open(file.path, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
        guard fd >= 0 else { throw SprintIssue("파일 또는 링크를 확인하세요.") }
        let handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
        defer { try? handle.close() }
        var before = stat(), after = stat(), current = stat()
        guard fstat(fd, &before) == 0, before.st_mode & S_IFMT == S_IFREG, before.st_size == size else { return false }
        var hash = SHA256()
        var count: Int64 = 0
        while count < size {
            try Task.checkCancellation()
            guard let data = try handle.read(upToCount: Int(min(1_048_576, size - count))), !data.isEmpty else { return false }
            hash.update(data: data)
            count += Int64(data.count)
        }
        guard fstat(fd, &after) == 0, lstat(file.path, &current) == 0, after.st_size == size,
              before.st_ctimespec.tv_sec == after.st_ctimespec.tv_sec,
              before.st_ctimespec.tv_nsec == after.st_ctimespec.tv_nsec,
              current.st_dev == before.st_dev, current.st_ino == before.st_ino else { return false }
        return digest == "sha256:" + hash.finalize().map { String(format: "%02x", $0) }.joined()
    }
}

struct ForgeRelease: View {
    let asset: ForgeAsset
    @ViewState private var result = ""
    @ViewState private var busy = false

    var body: some View {
        HStack {
            Button("다운로드 검증 · " + asset.name) {
                let panel = NSOpenPanel()
                panel.message = "공식 릴리즈에서 내려받은 파일을 선택하세요. 내용을 전송하거나 실행하지 않습니다."
                guard panel.runModal() == .OK, let url = panel.url else { return }
                busy = true; result = ""
                Task { @MainActor in
                    defer { busy = false }
                    do {
                        let matches = try await Task.detached { try asset.verify(url) }.value
                        result = matches ? "크기·SHA-256 일치 · 서명 별도 확인" : "파일 불일치 · 실행하지 마세요"
                    } catch { result = error.localizedDescription }
                }
            }.disabled(busy)
            if busy { ProgressView().controlSize(.small) }
            Text(verbatim: result)
        }
    }
}
