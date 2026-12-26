import AppKit
import SwiftUI

struct ProjectArtifacts: View {
    let projectPath: String
    @ViewState private var selected: URL?
    @ViewState private var comparison: URL?
    @ViewState private var comparisonSheet: ArtifactFile?
    @ViewState private var frozen: ArtifactRevision?
    @ViewState private var editSettings: ArtifactRenderSettings?
    @ViewState private var editor: URL?
    @ViewState private var copyDigest: String?
    @ViewState private var exchange = false
    @ViewState private var expanded = false
    @ViewState private var message = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Button("결과물 열기…", systemImage: "folder") {
                    if let url = choose() { select(url) }
                }.keyboardShortcut("o", modifiers: [.command, .shift])
                if selected != nil {
                    Button("비교 파일…", systemImage: "rectangle.split.2x1") {
                        if let url = choose(), comparison != url { frozen = nil; comparisonSheet = nil; comparison = url }
                    }
                    if comparison != nil || frozen != nil {
                        Button("비교 닫기") { comparison = nil; comparisonSheet = nil; frozen = nil }
                    }
                    Spacer()
                    Button("전체 화면 전환", systemImage: "macwindow") {
                        NSApp.keyWindow?.toggleFullScreen(nil)
                    }.labelStyle(.iconOnly).help("검토 창 전체 화면 전환")
                    Button(expanded ? "축소" : "확대", systemImage: expanded ? "arrow.down.right.and.arrow.up.left" : "arrow.up.left.and.arrow.down.right") {
                        expanded.toggle()
                    }.keyboardShortcut(.space, modifiers: [])
                }
            }
            if !message.isEmpty { Text(message).foregroundStyle(.orange) }
            if let selected {
                HStack(alignment: .top, spacing: 12) {
                    if let frozen {
                        VStack(alignment: .leading) {
                            Text("고정한 판본 · \(frozen.source.url.lastPathComponent)").lineLimit(1)
                            frozen.content(height: expanded ? 620 : 320)
                            Button("이 판본을 새 사본으로 복원…") { export(frozen.source) }
                            if let result = frozen.rendered { Button("고정 출력 저장…") { export(result) } }
                        }.frame(maxWidth: .infinity)
                    } else if let comparison {
                        ArtifactPane(project: projectPath, url: comparison, height: expanded ? 620 : 320, export: export, pin: nil, edit: nil,
                                     reportSheet: { comparisonSheet = $0 })
                            .id(comparison)
                    }
                    ArtifactPane(project: projectPath, url: selected, height: expanded ? 620 : 320, export: export,
                                 pin: { comparison = nil; comparisonSheet = nil; frozen = $0 }, edit: edit, initial: editSettings,
                                 editor: editor, copyDigest: copyDigest, exchange: exchange,
                                 baseline: frozen?.source ?? comparisonSheet).id(selected)
                }
            } else {
                ContentUnavailableView("결과물 한 개를 여기에 놓으세요", systemImage: "photo.on.rectangle.angled",
                    description: Text("이미지·PDF·영상·음향·Office 문서·Craft 원본\n선택한 파일만 읽습니다. 폴더 수집이나 업로드는 하지 않습니다."))
                    .frame(minHeight: 180)
            }
            MediaSupport(project: projectPath)
        }
        .onChange(of: projectPath) {
            selected = nil; comparison = nil; comparisonSheet = nil; frozen = nil
            editor = nil; editSettings = nil; copyDigest = nil; exchange = false; message = ""
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard urls.count == 1, let url = urls.first, url.isFileURL else { return false }
            select(url)
            return true
        }
    }

    private func select(_ url: URL) {
        selected = url; comparison = nil; comparisonSheet = nil; frozen = nil; editSettings = nil; message = ""
        editor = nil; copyDigest = nil; exchange = false
    }

    private func choose() -> URL? {
        let panel = NSOpenPanel()
        panel.directoryURL = URL(fileURLWithPath: projectPath, isDirectory: true)
        panel.resolvesAliases = false
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = false
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func destination(_ file: ArtifactFile) -> URL? {
        let panel = NSSavePanel()
        panel.title = "새 사본 저장 · 기존 파일 유지"
        panel.nameFieldStringValue = file.url.deletingPathExtension().lastPathComponent + "-copy." + file.ext
        panel.directoryURL = URL(fileURLWithPath: projectPath, isDirectory: true)
        return panel.runModal() == .OK ? panel.url : nil
    }

    private func export(_ file: ArtifactFile) {
        guard let target = destination(file) else { return }
        message = ""
        Task { @MainActor in
            do {
                try await Task.detached { try file.saveCopy(to: target) }.value
                NSWorkspace.shared.activateFileViewerSelecting([target])
            } catch { message = error.localizedDescription }
        }
    }

    private func edit(_ revision: ArtifactRevision, action: ArtifactEdit) {
        let source = revision.source
        let file: ArtifactFile
        if case .exchange = action {
            guard let result = revision.rendered, result.ext == "fig" else { return }
            file = result
        } else { file = source }
        guard let target = destination(file) else { return }
        message = ""
        Task { @MainActor in
            do {
                try await Task.detached {
                    try source.checkCurrent()
                    if case let .text(layer, text, visible) = action {
                        try MediaCraft.saveTextCopy(source, layer: layer, text: text, visible: visible, to: target)
                    } else { try file.saveCopy(to: target) }
                }.value
                guard selected == source.url else { return }
                select(target)
                frozen = revision
                if case .exchange = action {
                    exchange = true
                    copyDigest = file.digest
                    NSWorkspace.shared.activateFileViewerSelecting([target])
                    return
                }
                editSettings = revision.settings
                copyDigest = source.digest
                guard case let .application(app) = action else { return }
                guard try await Task.detached(operation: { try ArtifactFile(target).digest }).value == source.digest,
                      selected == target, MediaReopen.applications(for: target, project: projectPath).contains(app) else {
                    throw ArtifactError("사본 또는 등록 앱이 변경되어 열지 않았습니다.")
                }
                editor = app
                let launched = try await NSWorkspace.shared.open([target], withApplicationAt: app, configuration: .init())
                guard selected == target else { return }
                message = "\(launched.localizedName ?? app.lastPathComponent) 열기 요청 완료 · 앱에서 사본 내용을 확인하세요."
            } catch { if selected == source.url || selected == target { message = error.localizedDescription } }
        }
    }
}

private enum ArtifactEdit {
    case application(URL)
    case text(MediaCraft.TextLayer, String, Bool)
    case exchange
}

private struct ArtifactRenderSettings {
    let output: String
    let selection: String
    let frame: Int
}

private struct ArtifactRevision {
    let source: ArtifactFile
    var rendered: ArtifactFile?
    var settings: ArtifactRenderSettings?
    var detail = ""

    func content(height: CGFloat, export: ((ArtifactFile) -> Void)? = nil, location: Binding<String> = .constant("")) -> some View {
        VStack(alignment: .leading) {
            if let rendered, rendered.format == .craft {
                ArtifactPreview(file: source).id(source.digest).frame(height: height)
                Text("원본 보기 · \(rendered.ext.uppercased()) 출력은 내보내기로 저장하세요. 화면 비교에는 PNG를 사용하세요.")
                    .font(.caption)
            } else {
                ArtifactPreview(file: rendered ?? source, export: export, location: location)
                    .id((rendered ?? source).digest).frame(height: height)
            }
            Text("\(source.ext.uppercased()) · \(source.stamp.size.formatted(.byteCount(style: .file))) · SHA-256 \(source.digest.prefix(12))")
                .font(.caption.monospacedDigit()).textSelection(.enabled).help(source.digest)
            if !detail.isEmpty { Text(detail).font(.caption).textSelection(.enabled) }
        }
    }
}

private struct ArtifactPane: View {
    let project: String
    let url: URL
    let height: CGFloat
    let export: (ArtifactFile) -> Void
    let pin: ((ArtifactRevision) -> Void)?
    let edit: ((ArtifactRevision, ArtifactEdit) -> Void)?
    var initial: ArtifactRenderSettings? = nil
    var editor: URL? = nil
    var copyDigest: String? = nil
    var exchange = false
    var baseline: ArtifactFile? = nil
    var reportSheet: ((ArtifactFile?) -> Void)? = nil
    @ViewState private var location = ""
    @ViewState private var start = 0.0
    @ViewState private var end = 3.0
    @ViewState private var motion: (clip: ArtifactRenderer.Motion, source: ArtifactStamp)?
    @ViewState private var approveMotion = false
    @ViewState private var verifiedOpen = ""
    @ViewState private var linking = false
    @ViewState private var revision: ArtifactRevision?
    @ViewState private var failure = ""
    @ViewState private var selection = ""
    @ViewState private var frame = 0
    @ViewState private var generation = UUID()
    @ViewState private var rendering = false
    @ViewState private var automatic = false
    @ViewState private var applications = [URL]()
    @ViewState private var output = "png"

    private var renderer: ArtifactRenderer? { ArtifactRenderer(ext: url.pathExtension.lowercased()) }

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(url.lastPathComponent).font(.headline).lineLimit(1).truncationMode(.middle).help(url.path)
                Spacer()
                Button("새로고침", systemImage: "arrow.clockwise") { generation = UUID() }
                    .labelStyle(.iconOnly).help("이 파일 다시 읽기")
            }
            if let revision {
                revision.content(height: height, export: export, location: $location)
                actions(revision)
                if edit != nil {
                    if applications.isEmpty {
                        Text("이 형식을 등록한 앱이 없습니다. 내보내기로 새 사본을 저장할 수 있습니다.").font(.caption).foregroundStyle(.secondary)
                    } else if let product = MediaProduct.product(for: revision.source.ext) {
                        let registered = applications.contains { $0.deletingPathExtension().lastPathComponent.caseInsensitiveCompare(product.id) == .orderedSame }
                        Text(product.id + (registered ? " 등록 앱 있음 · 사본만 전달 · 편집 호환성 별도 확인" : " 등록 앱 없음 · 다른 앱에 사본 전달 가능"))
                            .font(.caption).foregroundStyle(.secondary)
                    }
                }
                if let baseline, baseline.ext == "xlsx", revision.source.ext == "xlsx" {
                    MediaGridComparison(previous: baseline, current: revision.source)
                        .id(baseline.digest + revision.source.digest)
                }
                if let copyDigest {
                    Text(copyDigest == revision.source.digest ? "처음 판본과 동일" : "사본 저장 감지 · 처음 판본과 내용 다름")
                        .font(.caption)
                }
                if renderer != nil || revision.source.ext == "tcraft" {
                    MediaCraftInspector(source: revision.source, selection: $selection, saveText: edit.map { handler in
                        { layer, text, visible in handler(revision, .text(layer, text, visible)) }
                    }).disabled(rendering)
                }
                if let renderer { renderActions(renderer) }
                if edit != nil {
                    MediaReopen(project: project, source: revision.source, editor: editor, exchange: exchange && copyDigest == revision.source.digest,
                                report: $verifiedOpen).id(revision.source.stamp)
                    MediaReviewForm(project: project, source: revision.source, result: revision.rendered,
                                    detail: [revision.detail, verifiedOpen].filter { !$0.isEmpty }.joined(separator: " · "), location: location)
                        .id(revision.source.digest + (revision.rendered?.digest ?? ""))
                }
            } else if failure.isEmpty {
                ProgressView("파일 확인 중")
            }
            if !failure.isEmpty { Text(failure).foregroundStyle(.orange).textSelection(.enabled) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .onChange(of: revision?.source.stamp) {
            if let reportSheet, url.pathExtension.lowercased() == "xlsx" { reportSheet(revision?.source) }
        }
        .task(id: generation) {
            if revision == nil, let initial {
                selection = initial.selection
                frame = initial.frame
                output = initial.output
                automatic = true
            }
            await monitor(generation)
        }
    }

    private func linkOutput(_ source: ArtifactFile, label: String) {
        let panel = NSOpenPanel()
        panel.directoryURL = source.url.deletingLastPathComponent()
        panel.resolvesAliases = false
        panel.allowsMultipleSelection = false
        guard panel.runModal() == .OK, let chosen = panel.url else { return }
        automatic = false
        linking = true
        let token = generation
        Task { @MainActor in
            defer { linking = false }
            do {
                let output = try await Task.detached {
                    let output = try ArtifactFile(chosen)
                    try source.checkCurrent()
                    return output
                }.value
                guard generation == token else { return }
                guard output.format != .craft, output.stamp != source.stamp else { throw ArtifactError("별도의 이미지·PDF·문서·미디어를 선택하세요.") }
                guard revision?.source.stamp == source.stamp else { return }
                location = ""
                failure = ""
                revision = ArtifactRevision(source: source, rendered: output,
                    detail: "\(label) · \(chosen.lastPathComponent) · SHA-256 \(output.digest.prefix(12)) · 원본과 일치 여부 미확인")
            } catch { failure = error.localizedDescription }
        }
    }

    private func actions(_ item: ArtifactRevision) -> some View {
        ViewThatFits(in: .horizontal) {
            HStack { buttons(item) }
            VStack(alignment: .leading) { buttons(item) }
        }
    }

    @ViewBuilder private func buttons(_ item: ArtifactRevision) -> some View {
        if let pin { Button("판본 고정·비교") { pin(item) } }
        if let edit {
            Menu("사본 편집…") {
                ForEach(applications, id: \.self) { app in
                    Button(app.deletingPathExtension().lastPathComponent) { edit(item, .application(app)) }
                }
            }.disabled(applications.isEmpty).help(applications.isEmpty ? "이 형식을 등록한 설치 앱이 없습니다." : "선택한 앱에서 새 사본을 엽니다.")
        }
        if MediaProduct.product(for: item.source.ext) != nil {
            Menu("출력 연결") {
                Button("기존 출력 고정…") { linkOutput(item.source, label: "기존 출력") }
                Button("프록시 고정…") { linkOutput(item.source, label: "프록시") }
                if ["scraft", "scraftz", "loopproj"].contains(item.source.ext) {
                    Button("개별 트랙 고정…") { linkOutput(item.source, label: "개별 트랙") }
                    Button("믹스 고정…") { linkOutput(item.source, label: "믹스") }
                }
                if item.rendered != nil {
                    Button("연결 해제·원본 보기") { automatic = false; location = ""; revision = ArtifactRevision(source: item.source) }
                }
            }.disabled(rendering || linking)
        }
        Menu("내보내기") {
            Button("원본 사본 저장…") { export(item.source) }
            if let rendered = item.rendered {
                Button("출력 사본 저장…") { export(rendered) }
                if let edit, rendered.ext == "fig" {
                    Button("FIG 사본 저장·Figma 재열기 대조…") { edit(item, .exchange) }
                }
            }
        }
    }

    private func renderActions(_ tool: ArtifactRenderer) -> some View {
        VStack(alignment: .leading) {
            Text("\(tool.rawValue) \(tool.version) · 연결 자산 제외" + (tool == .fig ? " · 내장 글꼴만 사용" : ""))
                .font(.caption).foregroundStyle(.secondary)
            if tool == .fig || tool == .effect {
                TextField(tool == .fig ? "프레임 이름 또는 ID · 비우면 첫 페이지" : "컴포지션 이름", text: $selection)
                    .disabled(rendering).onChange(of: selection) { if revision != nil { automatic = false } }
            }
            if tool == .effect {
                HStack {
                    TextField("프레임 번호", value: $frame, format: .number.grouping(.never)).frame(maxWidth: 180)
                    Stepper("프레임 번호", value: $frame, in: 0...1_000_000).labelsHidden()
                }.disabled(rendering).onChange(of: frame) { if revision != nil { automatic = false } }
                DisclosureGroup("구간 렌더 · 최대 30초") {
                    HStack {
                        TextField("시작(초)", value: $start, format: .number)
                        TextField("끝(초)", value: $end, format: .number)
                    }
                    HStack {
                        Button("저해상도 프록시 생성") { renderMotion(proxy: true) }
                        Button("MP4 생성…") { approveMotion = true }
                    }
                    .confirmationDialog("연결 자산 없이 \(start)초부터 \(end)초까지 MP4를 생성할까요?", isPresented: $approveMotion) {
                        Button("이 구간만 생성") { renderMotion(proxy: false) }
                    }
                    Text("격리 환경에서 H.264 인코더가 작동해야 합니다. 구간은 저장 시 자동 생성하지 않습니다.").font(.caption)
                }.disabled(rendering || linking)
            }
            HStack {
                if rendering {
                    ProgressView().controlSize(.small)
                    Button("렌더 취소") { automatic = false; generation = UUID() }
                } else {
                    Menu("사본에서 생성") {
                        ForEach(tool.outputs.filter { $0 != "mp4" }, id: \.self) { ext in
                            Button(ext == "fig" ? "FIG · 실험적 교환 (전체)" : ext.uppercased()) {
                                motion = nil; output = ext; automatic = true; generation = UUID()
                            }
                        }
                    }
                    .disabled(linking)
                    if automatic { Text("저장 시 다시 생성").font(.caption) }
                }
            }
        }
    }

    private func renderMotion(proxy: Bool) {
        guard let interval = MediaInterval(start: start, end: end, duration: 86400), end - start <= 30 else {
            failure = "시작·끝 시간을 확인하세요. 한 번에 30초 이하만 생성합니다."
            return
        }
        guard let source = revision?.source else { return }
        automatic = false; output = "mp4"
        motion = (.init(interval: interval, proxy: proxy), source.stamp)
        generation = UUID()
    }

    @MainActor private func monitor(_ token: UUID) async {
        rendering = false
        var requestedMotion = motion
        motion = nil
        var observed: ArtifactStamp?
        var first = true
        let path = url
        while !Task.isCancelled && generation == token {
            do {
                let stamp = try await Task.detached(priority: .utility) { try ArtifactFile.revision(path) }.value
                try Task.checkCancellation()
                if first || stamp != observed {
                    if !first { try await Task.sleep(for: .milliseconds(350)) }
                    let source = try await Task.detached(priority: .userInitiated) { try ArtifactFile(path) }.value
                    try Task.checkCancellation()
                    guard generation == token else { return }
                    guard source.stamp == stamp else { continue }
                    observed = stamp
                    first = false
                    let clip = requestedMotion?.source == source.stamp ? requestedMotion?.clip : nil
                    failure = requestedMotion != nil && clip == nil ? "승인한 판본이 바뀌어 구간 렌더를 취소했습니다." : ""
                    requestedMotion = nil
                    location = ""
                    if revision?.source.stamp != source.stamp { verifiedOpen = "" }
                    revision = ArtifactRevision(source: source)
                    if edit != nil { applications = MediaReopen.applications(for: path, project: project) }
                    if let renderer, automatic || clip != nil {
                        rendering = true
                        do {
                            let requested = selection, requestedFrame = frame
                            let (result, notes) = try await renderer.render(source, project: project, selection: requested, output: output, frame: requestedFrame, motion: clip)
                            try Task.checkCancellation()
                            guard generation == token else { return }
                            let current = try await Task.detached { try ArtifactFile.revision(path) }.value
                            guard current == source.stamp else { rendering = false; continue }
                            try Task.checkCancellation()
                            guard generation == token else { return }
                            let timing = clip.map { "\($0.proxy ? "저해상도 프록시" : "제출용 렌더") · \(MediaInterval.stamp($0.interval.start)) – \(MediaInterval.stamp($0.interval.end))" }
                            let detail = ["\(renderer.rawValue) \(renderer.version) · \(output.uppercased())", output == "fig" ? "실험적 교환 · 대상 앱 호환성 미확인" : requested,
                                          timing ?? (renderer == .effect ? "프레임 \(requestedFrame)" : ""), notes]
                                .filter { !$0.isEmpty }.joined(separator: " · ")
                            let settings = ArtifactRenderSettings(output: output, selection: requested, frame: requestedFrame)
                            revision = ArtifactRevision(source: source, rendered: result, settings: clip == nil ? settings : nil, detail: detail)
                        } catch {
                            guard !Task.isCancelled, generation == token else { return }
                            automatic = false
                            failure = error.localizedDescription
                        }
                        rendering = false
                    }
                }
            } catch {
                guard !Task.isCancelled, generation == token else { return }
                revision = nil
                observed = nil
                requestedMotion = nil
                failure = error.localizedDescription
            }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
    }
}
