import AppKit
import AVFoundation
import AVKit
import ImageIO
import PDFKit
import QuickLookThumbnailing
import SwiftUI

struct ArtifactPreview: View {
    let file: ArtifactFile
    @ViewState private var image: NSImage?
    @ViewState private var document: PDFDocument?
    @ViewState private var player: AVPlayer?
    @ViewState private var scratch: ArtifactScratch?
    @ViewState private var failure = ""

    var body: some View {
        Group {
            if let image {
                Image(nsImage: image).resizable().scaledToFit().accessibilityLabel(file.url.lastPathComponent)
            } else if let document {
                ArtifactPDF(document: document)
            } else if let player {
                VideoPlayer(player: player).onDisappear { player.pause() }
            } else if !failure.isEmpty {
                Text(failure).foregroundStyle(.orange)
            } else if file.format == .craft {
                Text(ArtifactRenderer(ext: file.ext) == nil ? "원본 렌더 미지원 · 기존 출력 파일을 여세요." : "원본 사본에서 미리보기를 생성하세요.")
                    .foregroundStyle(.secondary)
            } else {
                ProgressView("미리보기 준비 중")
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
        .task {
            do { try await prepare() }
            catch { if !Task.isCancelled { failure = error.localizedDescription } }
        }
    }

    @MainActor private func prepare() async throws {
        switch file.format {
        case .craft: break
        case .image:
            let data = file.data
            let bitmap = try await Task.detached(priority: .userInitiated) {
                let settings: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                    kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: 3072]
                guard let source = CGImageSourceCreateWithData(data as CFData, nil),
                      let cg = CGImageSourceCreateThumbnailAtIndex(source, 0, settings as CFDictionary) else {
                    throw ArtifactError("이미지가 손상되었거나 지원하지 않는 형식입니다.")
                }
                return cg
            }.value
            try Task.checkCancellation()
            image = NSImage(cgImage: bitmap, size: .zero)
        case .pdf:
            guard let pdf = PDFDocument(data: file.data), !pdf.isLocked, pdf.pageCount > 0 else {
                throw ArtifactError("잠겨 있거나 손상된 PDF입니다.")
            }
            document = pdf
        case .office, .media:
            let scratch = try ArtifactScratch()
            let url = try await Task.detached { [file] in try scratch.stage(file) }.value
            try Task.checkCancellation()
            if file.format == .office {
                let request = QLThumbnailGenerator.Request(fileAt: url, size: CGSize(width: 1200, height: 1200), scale: 1, representationTypes: .thumbnail)
                let result = try await QLThumbnailGenerator.shared.generateBestRepresentation(for: request)
                guard result.type == .thumbnail else { throw ArtifactError("문서 미리보기 미지원 · PDF로 내보낸 결과를 여세요.") }
                image = result.nsImage
            } else {
                let asset = AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
                guard try await asset.load(.isPlayable) else { throw ArtifactError("미지원 코덱 또는 손상된 미디어입니다.") }
                try Task.checkCancellation()
                self.scratch = scratch
                player = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            }
        }
    }
}

private struct ArtifactPDF: NSViewRepresentable {
    let document: PDFDocument
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displaysPageBreaks = true
        view.document = document
        view.delegate = context.coordinator
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {
        if view.document !== document { view.document = document }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator: NSObject, PDFViewDelegate {
        // PDFKit opens external URLs by default if no delegate intercepts them.
        func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
            NSSound.beep()
        }
    }
}
