import AppKit
import SwiftUI

struct DocumentExportButton: View {
    let documents: [String: String]
    @ViewState private var exporting = false
    @ViewState private var error: String?

    var body: some View {
        Button(action: chooseFolder) {
            if exporting { ProgressView().controlSize(.small) }
            else { Label("내보내기…", systemImage: "square.and.arrow.up") }
        }
        .disabled(exporting || documents.isEmpty)
        .help("Markdown · DOCX · XLSX · PDF · HWPX 및 SHA-256 목록과 ZIP을 새 폴더에 저장합니다.")
        .alert("문서 내보내기 실패", isPresented: Binding(get: { error != nil }, set: { if !$0 { error = nil } })) {
            Button("확인", role: .cancel) { error = nil }
        } message: { Text(error ?? "") }
    }

    @MainActor private func chooseFolder() {
        let picker = NSOpenPanel()
        picker.canChooseFiles = false
        picker.canChooseDirectories = true
        picker.canCreateDirectories = true
        picker.prompt = "내보내기"
        picker.message = "문서 \(documents.count)개를 새 폴더에 저장합니다.\nMarkdown · DOCX · XLSX · PDF · HWPX · ZIP · SHA256SUMS.txt"
        guard picker.runModal() == .OK, let folder = picker.url else { return }
        exporting = true
        Task { [documents] in
            defer { exporting = false }
            do {
                let path = try await Task.detached(priority: .userInitiated) {
                    let input = try JSONEncoder().encode(documents)
                    return try query("doc-export", [folder.path], input: String(decoding: input, as: UTF8.self))
                }.value
                let output = URL(fileURLWithPath: path, isDirectory: true)
                if !NSWorkspace.shared.open(output) { NSWorkspace.shared.activateFileViewerSelecting([output]) }
            } catch { self.error = error.localizedDescription }
        }
    }
}
