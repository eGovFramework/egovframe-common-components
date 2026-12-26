import AppKit
import SwiftUI

struct ProjectArtifacts: View {
    let projectPath: String
    @ViewState private var selected: URL?
    @ViewState private var comparison: URL?
    @ViewState private var frozen: ArtifactRevision?
    @ViewState private var editSettings: ArtifactRenderSettings?
    @ViewState private var editor: URL?
    @ViewState private var copyDigest: String?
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
                        if let url = choose() { frozen = nil; comparison = url }
                    }
                    if comparison != nil || frozen != nil {
                        Button("비교 닫기") { comparison = nil; frozen = nil }
                    }
                    Spacer()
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
                            Button("이 판본 사본 저장…") { export(frozen.source) }
                        }.frame(maxWidth: .infinity)
                    } else if let comparison {
                        ArtifactPane(project: projectPath, url: comparison, height: expanded ? 620 : 320, export: export, pin: nil, edit: nil)
                            .id(comparison)
                    }
                    ArtifactPane(project: projectPath, url: selected, height: expanded ? 620 : 320, export: export,
                                 pin: { comparison = nil; frozen = $0 }, edit: edit, initial: editSettings,
                                 editor: editor, copyDigest: copyDigest).id(selected)
                }
            } else {
                ContentUnavailableView("결과물 한 개를 여기에 놓으세요", systemImage: "photo.on.rectangle.angled",
                    description: Text("이미지·PDF·영상·음향·Office 문서·Craft 원본\n선택한 파일만 읽습니다. 폴더 수집이나 업로드는 하지 않습니다."))
                    .frame(minHeight: 180)
            }
            MediaSupport()
        }
        .dropDestination(for: URL.self) { urls, _ in
            guard urls.count == 1, let url = urls.first, url.isFileURL else { return false }
            select(url)
            return true
        }
    }

    private func select(_ url: URL) {
        selected = url; comparison = nil; frozen = nil; editSettings = nil; message = ""
        editor = nil; copyDigest = nil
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

    private func edit(_ revision: ArtifactRevision, app: URL) {
        let source = revision.source
        guard let target = destination(source) else { return }
        message = ""
        Task { @MainActor in
            do {
                try await Task.detached { try source.saveCopy(to: target) }.value
                guard selected == source.url else { return }
                comparison = nil; frozen = revision; editSettings = revision.settings; selected = target
                editor = app; copyDigest = source.digest
                guard try await Task.detached(operation: { try ArtifactFile(target).digest }).value == source.digest else {
                    throw ArtifactError("사본이 변경되어 앱을 열지 않았습니다.")
                }
                let launched = try await NSWorkspace.shared.open([target], withApplicationAt: app, configuration: .init())
                guard selected == target else { return }
                message = "\(launched.localizedName ?? app.lastPathComponent) 열기 요청 완료 · 앱에서 사본 내용을 확인하세요."
            } catch { message = error.localizedDescription }
        }
    }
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
                Text("\(rendered.ext.uppercased()) 생성됨 · 내보내기로 저장하세요. 화면 비교에는 PNG를 사용하세요.")
                    .frame(height: height)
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
    let edit: ((ArtifactRevision, URL) -> Void)?
    var initial: ArtifactRenderSettings? = nil
    var editor: URL? = nil
    var copyDigest: String? = nil
    @ViewState private var location = ""
    @ViewState private var reopenStatus = ""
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
                if let editor, let copyDigest {
                    Text(copyDigest == revision.source.digest ? "처음 만든 사본과 동일" : "사본 저장 감지 · 처음 판본과 내용 다름")
                        .font(.caption)
                    Button("\(editor.deletingPathExtension().lastPathComponent)에서 사본 다시 열기") { reopen(revision.source, editor) }
                        .disabled(!applications.contains(editor))
                    if !reopenStatus.isEmpty {
                        Text(reopenStatus).font(.caption)
                        Menu(verifiedOpen.isEmpty ? "재열기 결과 기록" : verifiedOpen) {
                            Button("내용 일치") { verifiedOpen = "사용자 확인 · 내용 일치" }
                            Button("차이 발견") { verifiedOpen = "사용자 확인 · 차이 발견" }
                            Button("열리지 않음") { verifiedOpen = "사용자 확인 · 열리지 않음" }
                            Button("미확인") { verifiedOpen = "" }
                        }.help("실제 대상 앱에서 확인한 결과만 선택하세요. 스프린트 의견과 함께 기록할 수 있습니다.")
                    }
                }
                if let renderer {
                    MediaCraftInspector(source: revision.source, selection: $selection).disabled(rendering)
                    renderActions(renderer)
                }
                if edit != nil {
                    MediaReviewForm(project: project, source: revision.source, result: revision.rendered,
                                    detail: [revision.detail, reopenStatus, verifiedOpen].filter { !$0.isEmpty }.joined(separator: " · "), location: location)
                        .id(revision.source.digest + (revision.rendered?.digest ?? ""))
                }
            } else if failure.isEmpty {
                ProgressView("파일 확인 중")
            }
            if !failure.isEmpty { Text(failure).foregroundStyle(.orange).textSelection(.enabled) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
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

    private func reopen(_ source: ArtifactFile, _ app: URL) {
        verifiedOpen = ""
        reopenStatus = ""
        Task { @MainActor in
            do {
                let stamp = try await Task.detached { try ArtifactFile.revision(source.url) }.value
                guard stamp == source.stamp else { throw ArtifactError("사본이 변경되었습니다. 갱신 후 다시 시도하세요.") }
                let launched = try await NSWorkspace.shared.open([source.url], withApplicationAt: app, configuration: .init())
                guard revision?.source.digest == source.digest else { return }
                let version = Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "버전 미확인"
                reopenStatus = "\(launched.localizedName ?? app.lastPathComponent) \(version) 재열기 요청 완료"
            } catch { reopenStatus = error.localizedDescription }
        }
    }

    private func linkOutput(_ source: ArtifactFile, proxy: Bool) {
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
                let output = try await Task.detached { try ArtifactFile(chosen) }.value
                guard generation == token else { return }
                guard output.format != .craft, output.url != source.url else { throw ArtifactError("별도의 이미지·PDF·문서·미디어를 선택하세요.") }
                guard revision?.source.stamp == source.stamp else { return }
                location = ""
                failure = ""
                let label = proxy ? "프록시" : "기존 출력"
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
                    Button(app.deletingPathExtension().lastPathComponent) { edit(item, app) }
                }
            }.disabled(applications.isEmpty).help(applications.isEmpty ? "이 형식을 등록한 설치 앱이 없습니다." : "선택한 앱에서 새 사본을 엽니다.")
        }
        if item.source.format == .craft {
            Menu("출력 연결") {
                Button("기존 출력 고정…") { linkOutput(item.source, proxy: false) }
                Button("프록시 고정…") { linkOutput(item.source, proxy: true) }
            }.disabled(rendering || linking)
        }
        Menu("내보내기") {
            Button("원본 사본 저장…") { export(item.source) }
            if let rendered = item.rendered { Button("렌더 결과 저장…") { export(rendered) } }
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
            }
            HStack {
                if rendering {
                    ProgressView().controlSize(.small)
                    Button("렌더 취소") { automatic = false; generation = UUID() }
                } else {
                    Menu("사본에서 생성") {
                        ForEach(tool.outputs, id: \.self) { ext in
                            Button(ext == "fig" ? "FIG · 실험적 교환 (전체)" : ext.uppercased()) {
                                output = ext; automatic = true; generation = UUID()
                            }
                        }
                    }
                    .disabled(linking)
                    if automatic { Text("저장 시 다시 생성").font(.caption) }
                }
            }
        }
    }

    @MainActor private func monitor(_ token: UUID) async {
        rendering = false
        var observed: ArtifactStamp?
        var first = true
        let path = url
        while !Task.isCancelled && generation == token {
            do {
                let stamp = try await Task.detached(priority: .utility) { try ArtifactFile.revision(path) }.value
                try Task.checkCancellation()
                if first || stamp != observed {
                    if !first { try await Task.sleep(for: .milliseconds(350)) }
                    observed = stamp
                    first = false
                    let source = try await Task.detached(priority: .userInitiated) { try ArtifactFile(path) }.value
                    try Task.checkCancellation()
                    guard generation == token else { return }
                    failure = ""
                    location = ""
                    verifiedOpen = ""
                    reopenStatus = ""
                    revision = ArtifactRevision(source: source)
                    if edit != nil {
                        let root = URL(fileURLWithPath: project).resolvingSymlinksInPath().path + "/"
                        applications = NSWorkspace.shared.urlsForApplications(toOpen: path).filter { app in
                            let resolved = app.resolvingSymlinksInPath().path
                            return !resolved.hasPrefix(root) && (resolved.hasPrefix("/Applications/") || resolved.hasPrefix("/System/Applications/"))
                        }
                    }
                    if let renderer, automatic {
                        rendering = true
                        do {
                            let requested = selection, requestedFrame = frame
                            let (result, notes) = try await renderer.render(source, project: project, selection: requested, output: output, frame: requestedFrame)
                            try Task.checkCancellation()
                            guard generation == token else { return }
                            let current = try await Task.detached { try ArtifactFile.revision(path) }.value
                            guard current == source.stamp else { rendering = false; continue }
                            try Task.checkCancellation()
                            guard generation == token else { return }
                            let detail = ["\(renderer.rawValue) \(renderer.version) · \(output.uppercased())", output == "fig" ? "실험적 교환 · 대상 앱 호환성 미확인" : requested,
                                          renderer == .effect ? "프레임 \(requestedFrame)" : "", notes]
                                .filter { !$0.isEmpty }.joined(separator: " · ")
                            revision = ArtifactRevision(source: source, rendered: result, settings: .init(output: output, selection: requested, frame: requestedFrame), detail: detail)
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
                failure = error.localizedDescription
            }
            do { try await Task.sleep(for: .seconds(1)) } catch { return }
        }
    }
}
