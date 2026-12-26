import AppKit
import AVFoundation
import AVKit
import PDFKit
import SwiftUI

struct ArtifactPreview: View {
    let file: ArtifactFile
    var export: ((ArtifactFile) -> Void)? = nil
    var location: Binding<String> = .constant("")
    @ViewState private var image: MediaImage?
    @ViewState private var office: MediaOffice?
    @ViewState private var duration = 0.0
    @ViewState private var video = false
    @ViewState private var document: PDFDocument?
    @ViewState private var player: AVPlayer?
    @ViewState private var scratch: ArtifactScratch?
    @ViewState private var failure = ""

    var body: some View {
        Group {
            if let image {
                VStack(spacing: 2) {
                    if file.format == .craft { Text("내장 미리보기 · 현재 원본과 일치 여부 미확인").font(.caption) }
                    MediaImageView(image: image, name: file.url.lastPathComponent, export: export)
                }
            } else if let office {
                MediaPages(office: office, location: location)
            } else if let document {
                MediaPDF(document: document, location: location)
            } else if let player {
                MediaPlayback(player: player, duration: duration, video: video, location: location)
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
        case .craft:
            if ["anicraft", "fcproj", "scraft", "scraftz", "loopproj", "sbs", "mcraft"].contains(file.ext) {
                office = try await Task.detached { [file] in try MediaOffice(file) }.value
            } else {
                image = try await Task.detached { [file] in
                    try MediaArchive.embeddedPreview(file).map { try MediaImage($0) }
                }.value
            }
        case .image:
            let data = file.data
            image = try await Task.detached { try MediaImage(data) }.value
        case .pdf:
            guard let pdf = PDFDocument(data: file.data), !pdf.isLocked, pdf.pageCount > 0 else {
                throw ArtifactError("잠겨 있거나 손상된 PDF입니다.")
            }
            document = pdf
        case .office:
            office = try await Task.detached { [file] in try MediaOffice(file) }.value
        case .media:
            let scratch = try ArtifactScratch()
            let url = try await Task.detached { [file] in try scratch.stage(file) }.value
            try Task.checkCancellation()
            let asset = AVURLAsset(url: url, options: [AVURLAssetReferenceRestrictionsKey: AVAssetReferenceRestrictions.forbidAll.rawValue])
            let seconds = try await asset.load(.duration).seconds
            guard seconds.isFinite, seconds > 0, seconds <= 86400, try await asset.load(.isPlayable) else {
                throw ArtifactError("미지원 코덱·재생 길이 또는 손상된 미디어입니다.")
            }
            video = try await !asset.loadTracks(withMediaType: .video).isEmpty
            try Task.checkCancellation()
            duration = seconds
            self.scratch = scratch
            let next = AVPlayer(playerItem: AVPlayerItem(asset: asset))
            next.allowsExternalPlayback = false
            player = next
        }
    }
}

struct MediaGridComparison: View {
    let previous: ArtifactFile
    let current: ArtifactFile
    @ViewState private var expanded = false
    @ViewState private var report = ""

    var body: some View {
        DisclosureGroup("시트·인쇄 범위·값 변경", isExpanded: $expanded) {
            if expanded {
                if report.isEmpty {
                    ProgressView("셀 대조 중").task {
                        do {
                            let changes = try await Task.detached { [previous, current] in
                                try MediaOffice(current).sheetChanges(since: MediaOffice(previous))
                            }.value
                            try Task.checkCancellation()
                            report = changes.isEmpty ? "저장된 값·수식·인쇄 범위가 같습니다." : changes.joined(separator: "\n")
                        } catch { if !Task.isCancelled { report = error.localizedDescription } }
                    }
                } else {
                    ScrollView {
                        Text(verbatim: report).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading)
                    }.frame(maxHeight: 180)
                }
            }
        }
    }
}

private struct MediaPages: View {
    let office: MediaOffice
    let location: Binding<String>
    @ViewState private var index = 0
    @ViewState private var query = ""
    @ViewState private var missing = false
    @ViewState private var found = ""

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                Picker("목록", selection: $index) {
                    ForEach(office.sections.indices, id: \.self) { i in Text(verbatim: office.sections[i].title).tag(i) }
                }.labelsHidden()
                TextField("본문 검색", text: $query).onSubmit(find)
                Button("찾기", action: find)
            }
            if missing { Text("검색 결과 없음").foregroundStyle(.secondary) }
            if !found.isEmpty { Text(verbatim: found).font(.caption).foregroundStyle(.blue).textSelection(.enabled) }
            ScrollView {
                let text = office.sections[index].text
                Text(verbatim: text.isEmpty ? "텍스트 없음" : text).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }.id(index)
            if let table = office.sections[index].table {
                Button("문서용 셀 표 복사") {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(table.markdown, forType: .string)
                }.help("선택한 시트의 셀 주소·저장된 값을 Markdown 표로 복사합니다. 수식은 실행하지 않습니다.")
            }
            if !office.references.isEmpty { MediaReferenceCheck(names: office.references) }
            Text(office.notice).font(.caption).foregroundStyle(.secondary)
        }
        .onChange(of: index, initial: true) { location.wrappedValue = office.sections[index].title }
        .onChange(of: query) { missing = false; found = "" }
    }
    private func find() {
        missing = false
        guard !query.isEmpty else { return }
        for offset in 1...office.sections.count {
            let i = (index + offset) % office.sections.count
            let text = office.sections[i].text
            if let match = text.localizedStandardRange(of: query) {
                index = i
                let left = text[..<match.lowerBound].suffix(36)
                let right = text[match.upperBound...].prefix(50)
                found = "검색 · \(office.sections[i].title): …\(left)【\(text[match])】\(right)…"
                return
            }
        }
        missing = true
    }
}

private struct MediaPDF: View {
    let document: PDFDocument
    let location: Binding<String>
    @ViewState private var query = ""
    @ViewState private var index = 0
    @ViewState private var selection: PDFSelection?
    @ViewState private var missing = false

    var body: some View {
        VStack {
            HStack {
                Stepper("\(index + 1)/\(document.pageCount)", value: $index, in: 0...(document.pageCount - 1))
                TextField("PDF 검색", text: $query).onSubmit(find)
                Button("찾기", action: find)
            }
            if missing { Text("검색 결과 없음").foregroundStyle(.secondary) }
            ArtifactPDF(document: document, index: index, selection: selection)
        }
        .onChange(of: index, initial: true) { location.wrappedValue = "\(index + 1)쪽" }
        .onChange(of: query) { missing = false; selection = nil }
    }
    private func find() {
        guard !query.isEmpty else { return }
        selection = document.findString(query, fromSelection: selection, withOptions: .caseInsensitive)
            ?? document.findString(query, fromSelection: nil, withOptions: .caseInsensitive)
        missing = selection == nil
        if let page = selection?.pages.first { index = document.index(for: page) }
    }
}

private struct ArtifactPDF: NSViewRepresentable {
    let document: PDFDocument
    let index: Int
    let selection: PDFSelection?
    func makeNSView(context: Context) -> PDFView {
        let view = PDFView()
        view.autoScales = true
        view.displaysPageBreaks = true
        view.displayMode = .singlePage
        view.document = document
        view.delegate = context.coordinator
        return view
    }
    func updateNSView(_ view: PDFView, context: Context) {
        if view.document !== document { view.document = document }
        if let page = document.page(at: index), view.currentPage !== page { view.go(to: page) }
        if selection?.pages.first === view.currentPage { view.setCurrentSelection(selection, animate: false) }
        else { view.clearSelection() }
    }
    func makeCoordinator() -> Coordinator { Coordinator() }
    final class Coordinator: NSObject, PDFViewDelegate {
        // PDFKit opens external URLs by default if no delegate intercepts them.
        func pdfViewWillClick(onLink sender: PDFView, with url: URL) {
            NSSound.beep()
        }
    }
}
