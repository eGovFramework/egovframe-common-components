import SwiftUI

struct MediaReopen: View {
    let project: String
    let source: ArtifactFile
    let editor: URL?
    let exchange: Bool
    @Binding var report: String
    @AppStorage(MediaReopenRecord.key) private var archive = Data()
    @ViewState private var version = ""
    @ViewState private var opened = false
    @ViewState private var busy = false
    @ViewState private var message = ""
    @ViewState private var failed = false

    static func applications(for file: URL, project: String) -> [URL] {
        let root = URL(fileURLWithPath: project).resolvingSymlinksInPath().path + "/"
        return NSWorkspace.shared.urlsForApplications(toOpen: file).filter { app in
            let resolved = app.resolvingSymlinksInPath().path
            return !resolved.hasPrefix(root) && (resolved.hasPrefix("/Applications/") || resolved.hasPrefix("/System/Applications/"))
        }
    }

    private var name: String { exchange ? "Figma" : editor?.deletingPathExtension().lastPathComponent ?? "" }
    private var recorded: String {
        let id = MediaReopenRecord.projectID(project)
        let rows = (try? MediaReopenRecord.read(archive)) ?? []
        return rows.first { $0.matches(source, projectID: id) && (name.isEmpty || $0.application == name) }?.description ?? ""
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            if let editor {
                Button("\(name)에서 사본 다시 열기") { reopen(editor) }
            } else if exchange {
                Text("실험적 FIG · 주석·바인딩·Dev Mode 정보 손실 가능. 자동 업로드하지 않습니다. 직접 Figma에서 가져온 후 결과만 기록하세요.")
                TextField("확인한 Figma 판본", text: $version)
            }
            if !message.isEmpty { Text(message).foregroundStyle(failed ? Color.orange : Color.secondary) }
            if exchange || opened {
                Menu("대상 앱에서 직접 확인한 결과 기록") {
                    ForEach(MediaReopenRecord.Result.allCases, id: \.rawValue) { result in
                        Button(result.rawValue) { save(result) }
                    }
                }.disabled(version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || version.utf8.count > 100)
            }
            if !recorded.isEmpty { Text("이 판본 · " + recorded).textSelection(.enabled) }
        }.font(.caption).disabled(busy)
        .onChange(of: recorded, initial: true) { report = recorded }
    }

    private func reopen(_ app: URL) {
        opened = false; busy = true; message = ""; failed = false
        Task { @MainActor in
            defer { busy = false }
            do {
                try await Task.detached { [source] in try source.checkCurrent() }.value
                guard Self.applications(for: source.url, project: project).contains(app) else {
                    throw ArtifactError("등록 앱이 사라졌거나 위치가 바뀌었습니다. 다른 앱에서 새 사본을 여세요.")
                }
                let launched = try await NSWorkspace.shared.open([source.url], withApplicationAt: app, configuration: .init())
                guard launched.bundleURL?.resolvingSymlinksInPath().path == app.resolvingSymlinksInPath().path else {
                    throw ArtifactError("열린 앱이 선택한 대상인지 확인할 수 없습니다.")
                }
                try await Task.detached { [source] in try source.checkCurrent() }.value
                version = Bundle(url: app)?.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String ?? "버전 미확인"
                message = "\(name) \(version) 재열기 요청 완료 · 내용 미확인"
                opened = true
            } catch { message = error.localizedDescription; failed = true }
        }
    }

    private func save(_ result: MediaReopenRecord.Result) {
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                try await Task.detached { [source] in try source.checkCurrent() }.value
                let record = MediaReopenRecord(projectID: MediaReopenRecord.projectID(project), digest: source.digest, ext: source.ext,
                                               application: name, version: version, environment: MediaReopenRecord.currentEnvironment, result: result, date: .now)
                archive = try record.saving(in: archive)
                failed = false; message = ""; opened = false
            } catch { message = error.localizedDescription; failed = true }
        }
    }
}
