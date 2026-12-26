import SwiftUI

struct KnowledgeSources: View {
    @ObservedObject var library: KnowledgeStore
    let jobs: Bool
    @ViewState private var editing: KnowledgeSource?
    @ViewState private var deleting: KnowledgeSource?
    @ViewState private var remove = false
    @ViewState private var choosing = false
    @ViewState private var folderPath = ""

    var body: some View {
        Section {
            HStack {
                Label(jobs ? "색인 작업" : "연결한 폴더 \(library.sources.count)개", systemImage: jobs ? "list.bullet.clipboard" : "externaldrive")
                Spacer()
                if !jobs {
                    Button("저장소 추가…") { choose(nil) }.buttonStyle(.borderedProminent).disabled(choosing)
                }
                Button("연결 확인") { library.refresh() }
            }
            if choosing { ProgressView("폴더 접근 확인 중…").controlSize(.small) }
            if !jobs {
                WBNotice("문서 폴더를 선택하세요. 기존 지식 색인은 index/ks.db와 raw·wiki가 있는 상위 폴더를 선택한 뒤 ‘기존 지식 색인’을 켜세요. 원본은 변경하지 않습니다.")
                HStack {
                    TextField("마운트된 폴더 경로", text: $folderPath, prompt: Text("/Volumes/공유/문서"))
                        .textFieldStyle(.roundedBorder)
                    Button("폴더 확인") {
                        choose(nil, url: URL(fileURLWithPath: folderPath, isDirectory: true))
                    }.disabled(choosing || !folderPath.hasPrefix("/") || folderPath.contains("\0"))
                    Button("Finder 열기") { NSWorkspace.shared.open(FileManager.default.homeDirectoryForCurrentUser) }
                }
            }
        }
        .sheet(item: $editing) { source in KnowledgeSourceEditor(library: library, draft: source) }
        .confirmationDialog(remove ? "저장소 등록을 해제할까요?" : "이 Mac의 색인을 비울까요?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } }), titleVisibility: .visible, presenting: deleting) { source in
            Button(remove ? "등록 해제" : "색인 비우기", role: .destructive) { library.clear(source, remove: remove) }
        } message: { source in
            Text("\(source.name) · " + (remove ? "이 Mac의 색인, 접근 정보, 분류와 메모가 삭제됩니다." : "다시 색인할 때까지 검색 및 자동 갱신이 중단됩니다.") + " 원본과 스프린트 기록은 유지됩니다.")
        }
        ForEach(library.sources.sorted { $0.id == library.focus && $1.id != library.focus }) { source in
            Section {
                header(source)
                if !jobs {
                    Text(library.connected[source.id] ?? source.folder.path).font(.caption).textSelection(.enabled).foregroundStyle(.secondary)
                    Text([source.tags, source.metadataOnly ? "파일명만" : source.policy.rawValue, source.intervalMinutes == 0 ? "수동 갱신" : "변경분 확인 · \(source.intervalMinutes)분"].filter { !$0.isEmpty }.joined(separator: " · ")).font(.callout)
                }
                if source.usesLegacyIndex {
                    Label("기존 지식 색인 · index/ks.db · 읽기 전용", systemImage: "externaldrive.badge.checkmark")
                }
                summary(source)
                controls(source)
            }
        }
    }
    private func header(_ source: KnowledgeSource) -> some View {
        HStack {
            Label(source.name, systemImage: source.folder.network ? "network" : "externaldrive").font(.headline)
            Spacer()
            Text(source.folder.network ? "네트워크" : "디스크").foregroundStyle(.secondary)
            if source.paused { Text("일시 정지").foregroundStyle(.secondary) }
            else if source.folder.network && library.offline {
                Label("오프라인", systemImage: "network.slash").foregroundStyle(.orange)
            } else if library.reconnecting.contains(source.id) {
                ProgressView().controlSize(.small)
                Text(source.folder.network ? "네트워크 연결 확인 중…" : "연결 확인 중…")
            } else if library.connected[source.id] != nil {
                Label("연결됨", systemImage: "checkmark.circle").foregroundStyle(.green)
            } else { Text("연결 확인 필요").foregroundStyle(.orange) }
        }
    }
    @ViewBuilder private func summary(_ source: KnowledgeSource) -> some View {
        let id = source.id
        if let status = library.status[id], status != "연결됨", !status.isEmpty { WBNotice(status) }
        LabeledContent("검색 방식", value: (source.retrieval ?? .keyword).rawValue)
        if source.retrieval == .vault { WBNotice(RetrievalMode.vaultContract) }
        if let report = library.progress[id] {
            HStack { ProgressView().controlSize(.small); Text("확인 \(report.scanned) · 색인 \(report.indexed) · 제외 \(report.skipped)"); Spacer(); Button("중단") { library.cancel(id) } }
        }
        if let last = library.catalog.records[id] {
            let report = last.progress
            LabeledContent("최근 성공", value: last.completed.formatted(date: .abbreviated, time: .shortened))
            let label = library.connected[id] == nil ? "저장된 색인" : "검색 가능"
            Text("\(label) \(report.indexed)개 · 이번 추출 \(report.extracted)개 · 제외 \(report.skipped)개 · \(ByteCountFormatter.string(fromByteCount: report.bytes, countStyle: .file))").monospacedDigit()
            if !report.failures.isEmpty, library.connected[id] != nil {
                DisclosureGroup("실패·제외 사유 \(report.failures.count)건") {
                    ForEach(report.failures.indices, id: \.self) { i in Text(verbatim: report.failures[i]).font(.caption) }
                    Text("권한·형식·파일 크기를 확인한 뒤 변경분을 갱신하세요.")
                }
            }
        }
    }
    private func controls(_ source: KnowledgeSource) -> some View {
        let id = source.id
        let busy = library.busy.contains(id)
        return HStack {
            Button(library.catalog.records[id] == nil ? "색인 시작" : "변경분 갱신") { library.update(source) }
                .disabled(busy || source.paused || library.connected[id] == nil)
            Button(source.paused ? "다시 시작" : "일시 정지") { library.pause(source) }.disabled(busy && library.progress[id] == nil)
            if !source.paused {
                Button("다시 연결") { library.reconnect(source) }
                    .disabled(library.reconnecting.contains(id) || (source.folder.network && library.offline))
            }
            Spacer()
            Menu("관리") {
                Button("저장소 설정…") { editing = source }
                if source.usesHybrid {
                    Button("이전 키워드 색인으로 복귀") {
                        var previous = source
                        previous.retrieval = .keyword
                        editing = previous
                    }
                }
                Button("폴더 다시 승인…") { choose(source) }
                Divider()
                Button("색인 비우기…", role: .destructive) { remove = false; deleting = source }
                Button("등록 해제…", role: .destructive) { remove = true; deleting = source }
            }.disabled(busy || choosing).fixedSize().accessibilityLabel("\(source.name) 관리")
        }
    }
    private func choose(_ old: KnowledgeSource?) {
        let panel = NSOpenPanel()
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = false
        panel.prompt = "폴더 선택"
        panel.message = "지식관리시스템에서 읽을 하위 폴더를 선택하세요."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        choose(old, url: url)
    }
    private func choose(_ old: KnowledgeSource?, url: URL) {
        choosing = true
        Task {
            defer { choosing = false }
            do {
                let folder = try await KnowledgeVolume.register(url)
                if let duplicate = library.sources.first(where: { $0.id != old?.id && KnowledgeVolume.overlaps($0.folder, folder) }) {
                    library.focus = duplicate.id
                    throw KnowledgeIssue("이미 등록한 ‘\(duplicate.name)’와 겹칩니다. 기존 저장소를 사용하세요.")
                }
                var draft = old ?? KnowledgeSource(name: url.lastPathComponent, folder: folder)
                if let old, old.folder != folder {
                    draft.policy = .blocked
                    draft.intervalMinutes = 0
                }
                draft.folder = folder
                draft.paused = false
                folderPath = ""
                editing = draft
            } catch { library.error = error.localizedDescription }
        }
    }
}

private struct KnowledgeSourceEditor: View {
    @ObservedObject var library: KnowledgeStore
    @ViewState var draft: KnowledgeSource
    @Environment(\.dismiss) private var dismiss
    @ViewState private var result: KnowledgeProgress?
    @ViewState private var task: Task<Void, Never>?
    @ViewState private var message = ""
    @ViewState private var saving = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("저장소 설정").font(.title2.bold())
            Form {
                Section {
                    Text(draft.folder.path).textSelection(.enabled)
                    TextField("표시 이름", text: $draft.name)
                    TextField("태그", text: $draft.tags, prompt: Text("업무, 기술 문서"))
                    Picker("모델 전송", selection: $draft.policy) {
                        ForEach(KnowledgePolicy.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.disabled(draft.metadataOnly)
                    Toggle("민감한 폴더 · 파일명만 색인", isOn: $draft.metadataOnly)
                    Picker("검색 방식", selection: Binding(get: { draft.retrieval ?? .keyword }, set: { draft.retrieval = $0 })) {
                        ForEach(RetrievalMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }
                    if draft.retrieval == .vault { WBNotice(RetrievalMode.vaultContract) }
                    if draft.retrieval == .hybrid {
                        if !draft.usesHybrid { WBNotice("혼합 검색에는 본문 색인과 이 Mac 모델 이용 권한이 필요합니다.") }
                        Text("\(RetrievalEncoder.label) · 이 Mac에서만 처리 · 외부 반출 없음. 기존 키워드 색인은 보존하며 색인 비우기는 두 색인을 모두 삭제합니다.").font(.caption)
                        Text("Markdown 절·표·코드 / PDF 텍스트(스캔 제외) · Office·HWPX·OCR은 기존 지식 색인의 추출문만 사용하며 표 구조와 인식 품질은 원문 대조 필요").font(.caption)
                    }
                    Toggle("기존 지식 색인 · index/ks.db", isOn: Binding(
                        get: { draft.usesLegacyIndex },
                        set: { enabled in
                            draft.legacyIndex = enabled
                            if enabled { draft.policy = .blocked }
                        }
                    )).disabled(draft.metadataOnly)
                    if draft.usesLegacyIndex {
                        Text("범위 확인 시 기존 DB를 읽습니다. 저장하면 raw·wiki 원본의 해시가 일치하는 문서만 기존 추출문으로 검색합니다. DOCX·HWPX·PPTX·OCR 포함.").font(.caption)
                    }
                    TextField("제외 폴더", text: Binding(get: { draft.exclusions.joined(separator: ",") }, set: { draft.exclusions = $0.components(separatedBy: ",") }), prompt: Text("보관, 임시"))
                    HStack {
                        Stepper("파일당 최대 \(draft.limitMB) MB", value: $draft.limitMB, in: 1...100)
                        if draft.usesLegacyIndex && draft.limitMB < 32 {
                            Button("32 MB로 확대") { draft.limitMB = 32 }
                        }
                    }
                    Picker("갱신", selection: $draft.intervalMinutes) {
                        Text("수동").tag(0)
                        ForEach([15, 60, 360, 1440], id: \.self) { Text("\($0)분마다").tag($0) }
                    }
                }.disabled(task != nil)
                Section {
                    WBNotice(draft.metadataOnly ? "파일명과 판본 정보를 이 Mac에 저장합니다. 본문은 읽지 않습니다." : "텍스트와 검색 색인이 이 Mac에 남습니다. 원본 폴더에는 쓰지 않습니다. 검색과 모델 전송은 별도입니다.")
                    if let old = library.sources.first(where: { $0.id == draft.id }), draft.needsRebuild(from: old) {
                        WBNotice("기존 색인을 비운 뒤 선택한 범위로 다시 만듭니다. 원본과 스프린트 기록은 유지합니다.", symbol: "exclamationmark.triangle", tint: .orange)
                    }
                    if let result {
                        Text("대상 \(result.indexed)개 · 제외 \(result.skipped)개 · 예상 공간 \(ByteCountFormatter.string(fromByteCount: result.bytes, countStyle: .file))").bold()
                        if draft.usesHybrid {
                            let chunks = max(Int64(result.indexed), result.bytes / 4000)
                            let estimate = result.bytes + chunks * 8192
                            Text("혼합 색인 예상 \(ByteCountFormatter.string(fromByteCount: estimate, countStyle: .file)) · 약 \(max(1, chunks / 10))초 (초당 10구간 가정, 네트워크 시간 별도)").font(.caption)
                        }
                        ForEach(result.failures.indices, id: \.self) { i in Text(verbatim: result.failures[i]).font(.caption) }
                    }
                    if !message.isEmpty { Text(message).foregroundStyle(.red) }
                }
            }.formStyle(.grouped)
            HStack {
                Button("취소") { task?.cancel(); dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
                Spacer()
                if task != nil { ProgressView().controlSize(.small) }
                Button(result == nil ? "색인 범위 확인" : (draft.usesHybrid ? "혼합 색인 승인 및 시작" : "저장 및 색인 시작")) { submit() }
                    .buttonStyle(.borderedProminent).disabled(task != nil || (draft.retrieval == .hybrid && !draft.usesHybrid) || draft.name.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            }
        }.padding(20).frame(minWidth: 500, idealWidth: 560, minHeight: 470, idealHeight: 610)
        .onChange(of: draft) { result = nil; message = "" }
        .interactiveDismissDisabled(saving)
        .onDisappear { task?.cancel() }
    }
    private func submit() {
        var source = draft
        source.paused = false
        source.exclusions = source.exclusions.map { $0.trimmingCharacters(in: .whitespacesAndNewlines) }.filter { !$0.isEmpty }
        if source.metadataOnly { source.policy = .blocked; source.legacyIndex = nil }
        task = Task {
            defer { task = nil; saving = false }
            do {
                if result != nil {
                    saving = true
                    try await library.register(source)
                    dismiss()
                } else { result = try await KnowledgeIndex.preview(source) }
            } catch { message = error.localizedDescription }
        }
    }
}
