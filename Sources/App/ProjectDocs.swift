import AppKit
import SwiftUI

private struct Delivery: Decodable, Identifiable {
    let id, title, path, state, modified, level: String
    var available: Bool { state != "미작성" && state != "보호됨" }
    var statusLabel: some View {
        let tint: Color = switch state {
        case "완료": .teal
        case "검토 필요", "보호됨": .orange
        case "작성 중": .indigo
        default: .secondary
        }
        return WBBadge(state, symbol: state == "보호됨" ? "lock" : nil, tint: tint)
    }
}

private struct EditorSession: Identifiable {
    let id = UUID()
    let docs: [MarkdownDraft]
    let mode: String
    let generated: Bool
}

private struct MarkdownDraft: Decodable {
    let path, version: String
    let title, evidence: String?
    var body: String
    var name: String { title ?? URL(fileURLWithPath:path).deletingPathExtension().lastPathComponent }
    var payload: [String:String] {
        var fields = ["path":path,"version":version,"body":body]
        fields["evidence"] = evidence
        return fields
    }
}

private struct DocsResponse: Decodable {
    var rows: [Delivery]?
    var paths: [String]?
    var docs: [MarkdownDraft]?
    var version, text, approval: String?
}

private func docsQuery(_ project: String, _ command: String, _ args: [String:Any]) async throws -> DocsResponse {
    let data = try JSONSerialization.data(withJSONObject: args)
    return try await Task.detached(priority: .userInitiated) {
        let raw = try queryData("deliverables", [project,command], input: String(decoding:data,as:UTF8.self))
        return try JSONDecoder().decode(DocsResponse.self, from: raw)
    }.value
}

private struct DocumentTree: View {
    let paths: [String]
    let prefix: String
    let open: (String) -> Void

    var body: some View {
        let groups = Dictionary(grouping: paths) { String($0.dropFirst(prefix.count).prefix { $0 != "/" }) }
        ForEach(groups.keys.sorted(), id: \.self) { name in
            let path = prefix + name
            if let children = groups[name], children.first != path {
                DisclosureGroup {
                    DocumentTree(paths: children, prefix: path+"/", open: open).padding(.leading,12)
                } label: { Label(name,systemImage:"folder") }
            } else {
                Button { open(path) } label: { Label(name,systemImage:"doc.text") }.buttonStyle(.link)
            }
        }
    }
}

struct ProjectDocs: View {
    let project: Inventory.Project
    let navigate: (Int,String?) -> Void
    var body: some View { DocsWorkspace(project:project,navigate:navigate).id(project.path) }
}

private struct DocsWorkspace: View {
    let project: Inventory.Project
    let navigate: (Int,String?) -> Void
    @ViewState private var rows = [Delivery]()
    @ViewState private var paths = [String]()
    @ViewState private var version = ""
    @ViewState private var section = "산출물 관리"
    @ViewState private var filter = "전체"
    @ViewState private var level = "전체"
    @ViewState private var search = ""
    @ViewState private var keyword = ""
    @ViewState private var results = ""
    @ViewState private var title = ""
    @ViewState private var selection = Set<String>()
    @ViewState private var structure = true
    @ViewState private var settings = true
    @ViewState private var busy = false
    @ViewState private var message = ""
    @ViewState private var failed = false
    @ViewState private var mode = "질의"
    @ViewState private var question = ""
    @ViewState private var source = ""
    @ViewState private var aiPreview = ""
    @ViewState private var aiToken = ""
    @ViewState private var answer = ""
    @ViewState private var editor: EditorSession?

    @EnvironmentObject private var memory: ProjectMemory
    @ViewState private var restored = false
    @ViewState private var recent: [String] = []
    private let levels = ProjectViewState.levels
    private var filtered: [Delivery] {
        rows.filter { row in
            (filter == "전체" || row.state == filter) && (level == "전체" || row.level == level) &&
            (search.isEmpty || row.title.localizedCaseInsensitiveContains(search) || row.path.localizedCaseInsensitiveContains(search))
        }
    }
    private var selected: [Delivery] { rows.filter { selection.contains($0.id) } }

    @MainActor private func load() async throws {
        let reply = try await docsQuery(project.path,"list",[:])
        rows = reply.rows ?? []
        selection.formIntersection(rows.lazy.filter { $0.state != "보호됨" }.map(\.id))
        paths = reply.paths ?? []
        if let saved = memory.saved {
            recent = saved.resolve(paths)
            if !restored {
                section = saved.section
                filter = saved.filter
                level = saved.level
                if !saved.selection.isEmpty {
                    selection = Set(rows.filter { $0.state != "보호됨" && saved.selection.contains(ExpertTarget.digest($0.id)) }.map(\.id))
                }
                if recent.count != saved.documents.count || selection.count != saved.selection.count {
                    message = "목록에서 사라졌거나 보호된 문서는 건너뛰었습니다."
                }
            }
        } else { recent = [] }
        restored = true
        version = reply.version ?? ""
        if !paths.contains(source) { source = paths.first ?? "" }
        aiPreview = ""
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        message = ""
        failed = false
        Task { @MainActor in
            defer { busy = false }
            do { try await action() }
            catch { failed = true; message = error.localizedDescription }
        }
    }

    private func update(_ command: String, _ args: [String:Any]) {
        run {
            var request = args
            request["version"] = version
            let result = try await docsQuery(project.path,command,request)
            if command == "adr" { title = "" }
            try await load()
            message = result.text ?? ""
        }
    }

    private func open(_ command: String, _ args: [String:Any], edit: Bool = false) {
        run {
            let result = try await docsQuery(project.path,command,args)
            if let docs = result.docs, !docs.isEmpty {
                if memory.enabled, command == "read" {
                    memory.update { state in
                        for doc in docs.prefix(5) where paths.contains(doc.path) { state.remember(doc.path) }
                    }
                }
                editor = EditorSession(docs:docs,mode:edit ? "편집" : "미리보기",generated:command == "preview")
            }
        }
    }

    private func prepare(_ items: [Delivery], export: Bool = false) {
        open(export ? "export" : "preview",["keys":items.map(\.id)])
    }

    var body: some View {
        Group {
            Section {
                overview
                Picker("작업",selection:$section) {
                    ForEach(ProjectViewState.sections,id:\.self) { Text($0) }
                }.pickerStyle(.segmented).labelsHidden()
                if !message.isEmpty {
                    WBNotice(message, symbol: failed ? "exclamationmark.triangle" : "info.circle",
                             tint: failed ? .orange : .secondary).textSelection(.enabled)
                }
            }
            .task { run { try await load() } }
            .onChange(of: [section, filter, level]) {
                memory.update { $0.section = section; $0.filter = filter; $0.level = level }
            }
            .onChange(of: selection) {
                memory.update { $0.selection = Set(selection.prefix(300).map(ExpertTarget.digest)) }
            }
            .sheet(item:$editor, onDismiss: { run { try await load() } }) { session in
                DocumentEditor(project:project,version:version,rows:rows,generated:session.generated,docs:session.docs,mode:session.mode)
            }
            switch section {
            case "결과물": Section { ProjectArtifacts(projectPath: project.path) }
            case "문서 탐색": Section { browser }
            case "ADR": Section { decisions }
            case "AI 도우미": Section { assistant }
            case "내보내기": exports
            default: manager
            }
        }
        .disabled(busy)
    }

    private var overview: some View {
        let required = rows.lazy.filter { $0.level == "필수" }
        let total = required.count
        let done = required.filter { $0.state == "완료" }.count
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                if !rows.isEmpty {
                    WBMetric("필수 검토 완료", value: "\(done) / \(total)", symbol: "checklist", tint: .teal)
                    WBMetric("작성된 문서", value: "\(rows.lazy.filter(\.available).count) / \(rows.count)", symbol: "doc.text")
                    WBMetric("검토 필요", value: "\(rows.lazy.filter { $0.state == "검토 필요" }.count)개", symbol: "text.magnifyingglass", tint: .orange)
                }
                Spacer(minLength: 0)
                if busy { ProgressView().controlSize(.small).accessibilityLabel("문서 처리 중") }
                Button("새로고침",systemImage:"arrow.clockwise") { run { try await load() } }
                    .labelStyle(.iconOnly).help("산출물 목록 새로고침 (⌘R)").keyboardShortcut("r")
            }
            if total > 0 {
                ProgressView(value: Double(done), total: Double(total))
                    .tint(.teal).accessibilityLabel("필수 산출물 검토 완료")
                    .accessibilityValue("\(total)개 중 \(done)개")
            }
        }
    }

    @ViewBuilder private var manager: some View {
        let visible = filtered
        let selectable = visible.lazy.filter { $0.state != "보호됨" }
        let writable = rows.filter { $0.state != "보호됨" }
        let chosen = selected
        Section {
            HStack {
                ProjectSearchField(prompt: "이름·경로 검색", text: $search)
                Picker("구분",selection:$level) {
                    Text("전체 구분").tag("전체")
                    ForEach(levels,id:\.self) { Text($0) }
                }.labelsHidden().frame(width:104)
                Picker("상태",selection:$filter) {
                    Text("전체 상태").tag("전체")
                    ForEach(ProjectViewState.filters,id:\.self) { Text($0) }
                }.labelsHidden().frame(width:104)
            }
            HStack {
                Text("표시 \(visible.count) · 선택 \(chosen.count)").monospacedDigit().foregroundStyle(.secondary)
                Button("표시 항목 선택") { selection = Set(selectable.map(\.id)) }.disabled(selectable.isEmpty)
                    .help("현재 선택을 보호된 문서 외의 표시 항목으로 바꿉니다.")
                Button("선택 해제") { selection.removeAll() }.disabled(selection.isEmpty)
                Spacer(minLength: 0)
                Menu("생성·갱신…") {
                    Button("선택한 산출물 \(chosen.count)개…") { prepare(chosen) }.disabled(chosen.isEmpty)
                    Button("전체 산출물 \(writable.count)개…") { prepare(writable) }
                }.fixedSize().disabled(writable.isEmpty)
            }
            if writable.count != rows.count {
                WBNotice("보호된 문서는 생성·갱신과 내보내기에서 제외됩니다.", symbol: "lock", tint: .orange)
            }
            if !search.isEmpty || level != "전체" || filter != "전체" {
                HStack {
                    if visible.isEmpty { Text("조건에 맞는 산출물이 없습니다.").foregroundStyle(.secondary) }
                    Spacer()
                    Button("필터 초기화") { search = ""; level = "전체"; filter = "전체" }
                }
            }
            DisclosureGroup("문서 구조 및 설정 초기화") {
                Toggle("docs/ 표준 하위 폴더 만들기",isOn:$structure)
                Toggle(".maru/deliverables.json 만들기",isOn:$settings)
                WBNotice("없는 항목만 만듭니다. 산출물 구분 변경과 검토 상태 저장 시에도 설정 파일을 생성합니다. 계약·과업지시서에 맞게 조정하세요.")
                Button("선택한 항목 만들기") { update("init",["structure":structure,"settings":settings]) }.disabled(!structure && !settings)
            }
        }
        if !visible.isEmpty {
            Section {
                ForEach(visible) { row in deliveryRow(row) }
            } header: {
                WBSectionTitle("산출물 \(visible.count)개", symbol: "doc.on.doc")
            }
        }
    }

    private func check(_ row: Delivery) -> some View {
        Toggle(row.title,isOn:Binding(get:{ selection.contains(row.id) },set:{ value in
            if value { selection.insert(row.id) } else { selection.remove(row.id) }
        })).toggleStyle(.checkbox).disabled(row.state == "보호됨")
    }

    private func deliveryRow(_ row: Delivery) -> some View {
        VStack(alignment:.leading,spacing:6) {
            HStack(spacing:8) {
                check(row).fontWeight(.medium)
                Spacer(minLength: 0)
                row.statusLabel
                Picker("구분",selection:Binding(get:{ row.level },set:{ value in
                    update("level",["key":row.id,"level":value])
                })) { ForEach(levels,id:\.self) { Text($0) } }
                    .labelsHidden().fixedSize().accessibilityLabel("\(row.title) 구분")
                if row.available {
                    Button("열기") { open("read",["path":row.path]) }.accessibilityLabel("\(row.title) 열기")
                    Menu {
                        Button("편집", systemImage: "pencil") { open("read",["path":row.path],edit:true) }
                        Button("근거 갱신 미리보기", systemImage: "doc.text.magnifyingglass") { prepare([row]) }
                        Button("Finder에서 보기", systemImage: "folder") { reveal(row.path) }
                    } label: { Image(systemName:"ellipsis") }
                        .fixedSize().accessibilityLabel("\(row.title) 추가 작업")
                } else if row.state != "보호됨" {
                    Button("초안 보기") { prepare([row]) }.accessibilityLabel("\(row.title) 초안 생성 미리보기")
                }
            }
            HStack {
                Text(verbatim: row.path).lineLimit(1).truncationMode(.middle).help(row.path)
                Spacer()
                if row.available { Text(row.modified).monospacedDigit() }
            }.font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
        }
    }

    private func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([project.url.appendingPathComponent(path)])
    }

    @ViewBuilder private var browser: some View {
        HStack {
            ProjectSearchField(prompt: "문서 본문 검색",text:$keyword).onSubmit(find)
                .onChange(of: keyword) { results = "" }
            Button("검색",action:find).disabled(keyword.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
            Button("프로젝트 폴더") { NSWorkspace.shared.open(project.url) }
        }
        Text("루트 및 docs/ Markdown · docs 최대 300개 파일, 본문 256 KiB 이하 · 코드 블록과 기밀 의심 행을 제외한 상위 10건").font(.caption).foregroundStyle(.secondary)
        ForEach(Array(results.components(separatedBy:"\n").enumerated()),id:\.offset) { _,line in
            if !line.isEmpty {
                if let path = paths.first(where:{ line.hasPrefix($0+":") }) {
                    Button { open("read",["path":path]) } label: { Text(verbatim:line).multilineTextAlignment(.leading) }.buttonStyle(.link)
                } else { Text(verbatim:line) }
            }
        }
        if memory.saved != nil, !recent.isEmpty {
            WBSectionTitle("최근 연 문서", symbol: "clock")
            ForEach(recent, id: \.self) { path in
                Button { open("read", ["path": path]) } label: { Text(verbatim: path) }.buttonStyle(.link)
            }
        }
        WBSectionTitle("Markdown 문서 \(paths.count)개", symbol: "folder")
        if paths.isEmpty { WBNotice("루트 또는 docs/에 Markdown 문서를 추가하세요.") }
        DocumentTree(paths:paths,prefix:"") { open("read",["path":$0]) }
    }

    private func find() {
        guard !keyword.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else { return }
        run { results = try await docsQuery(project.path,"search",["question":keyword]).text ?? "" }
    }

    @ViewBuilder private var decisions: some View {
        HStack {
            TextField("기술 결정 제목",text:$title)
            Button("새 ADR 생성", systemImage:"plus") { update("adr",["title":title]) }
                .disabled(title.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
        }
        let records = paths.filter {
            $0.lowercased().hasPrefix("docs/adr/") &&
            !["index","readme"].contains(URL(fileURLWithPath:$0).deletingPathExtension().lastPathComponent.lowercased())
        }
        WBSectionTitle("기술 결정 기록 \(records.count)건 · docs/adr", symbol: "list.bullet.rectangle")
        ForEach(records.reversed(),id:\.self) { path in
            HStack {
                Button(path) { open("read",["path":path]) }.buttonStyle(.link)
                Spacer()
                Button("편집") { open("read",["path":path],edit:true) }
                Button("원본 위치") { reveal(path) }
            }
        }
        if let index = rows.first(where:{ $0.id == "adr" }) {
            Button("ADR 목록 생성·갱신") { prepare([index]) }
        }
    }

    @ViewBuilder private var exports: some View {
        let existing = rows.filter(\.available)
        let chosen = selected.filter(\.available)
        let reviewed = chosen.lazy.filter { $0.state == "완료" }.count
        Section {
            WBSectionTitle("인수인계 준비", symbol: "shippingbox")
            if let handover = rows.first(where: { $0.id == "handover" }) {
                HStack {
                    Text(handover.title)
                    handover.statusLabel
                    Spacer()
                    if handover.available {
                        Button("인수인계서 열기") { open("read", ["path":handover.path]) }
                    } else if handover.state != "보호됨" {
                        Button("초안 보기") { prepare([handover]) }
                    }
                }
            }
            WBNotice("원본과 별도 폴더에 Markdown · DOCX · XLSX · PDF · HWPX와 ZIP, SHA256SUMS.txt를 저장합니다. 제출 전 기밀·개인정보와 검토 상태를 확인하세요.")
            if reviewed < chosen.count {
                WBNotice("선택한 문서 중 \(chosen.count - reviewed)개는 검토가 끝나지 않았습니다.", symbol: "exclamationmark.triangle", tint: .orange)
            }
            if selection.count > chosen.count {
                WBNotice("미작성 문서 \(selection.count - chosen.count)개는 내보낼 수 없습니다.")
            }
            HStack {
                Button("선택 미리보기 (\(chosen.count))") { prepare(chosen,export:true) }
                    .buttonStyle(.borderedProminent).disabled(chosen.isEmpty)
                Button("전체 미리보기 (\(existing.count))") { prepare(existing,export:true) }.disabled(existing.isEmpty)
                Spacer()
                Button("무결성 검사") { navigate(22,project.path) }.help("내보낸 폴더와 SHA-256 목록 비교")
            }
        }
        Section {
            if existing.isEmpty {
                Button("산출물 관리에서 초안 만들기") { section = "산출물 관리" }
            } else {
                HStack {
                    Button("검토 완료만 선택") { selection = Set(existing.lazy.filter { $0.state == "완료" }.map(\.id)) }
                    Button("선택 해제") { selection.removeAll() }.disabled(selection.isEmpty)
                }
                ForEach(existing) { row in HStack { check(row); Spacer(); row.statusLabel } }
            }
        } header: { WBSectionTitle("내보낼 문서 선택", symbol: "checklist") }
    }

    @ViewBuilder private var assistant: some View {
        WBNotice("허가된 개인 프로젝트·개발환경 프로필에 한해 등록된 원격 추론 서버로 전송합니다. 자동 필터가 모든 기밀을 제거하지는 않습니다. 전송 전 비밀·개인정보와 권한을 확인하세요.", symbol: "lock.shield", tint: .orange)
        if project.personalAllowed {
            Picker("작업",selection:$mode) { ForEach(["질의","초안 보완","검토","인수인계 요약"],id:\.self) { Text($0) } }
            if mode == "질의" { TextField("문서에서 검색할 질문",text:$question) }
            else if paths.isEmpty { WBNotice("먼저 Markdown 문서를 작성하세요.") }
            else { Picker("대상 문서",selection:$source) { ForEach(paths,id:\.self) { Text($0) } } }
            HStack {
                Button("전송 내용 미리보기") { ask(false) }
                    .disabled(mode == "질의" ? question.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty : source.isEmpty)
                Button("모델 관리") { navigate(20,project.path) }
            }.onChange(of:[mode,source,question]) { _,_ in aiPreview = ""; aiToken = ""; answer = "" }
            if !aiPreview.isEmpty {
                WBSectionTitle("전송 전 · 승인 대기", symbol: "hand.raised", tint: .orange)
                Text(verbatim:aiPreview).font(.callout.monospaced()).textSelection(.enabled)
                HStack {
                    Button("허가 범위 확인 · 전송 승인") { ask(true) }.buttonStyle(.borderedProminent).disabled(aiToken.isEmpty)
                    Button("취소") { aiPreview = ""; aiToken = "" }
                }
            }
            if !answer.isEmpty {
                Text("AI 제안 · 원본에 자동 적용되지 않습니다.").font(.headline)
                ReportDocument(text:answer)
                Button("제안 복사") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(answer,forType:.string) }
                if mode != "질의" { Button("원본 편집") { open("read",["path":source],edit:true) } }
            }
        } else {
            WBNotice("이 프로젝트에서는 AI 전송을 사용할 수 없습니다.", symbol: "lock")
        }
    }

    private func ask(_ approve: Bool) {
        run {
            var request = ["mode":mode,"question":question,"path":source]
            if approve { request["approval"] = aiToken }
            aiPreview = ""
            answer = ""
            let reply = try await docsQuery(project.path,"ai",request)
            if approve { answer = reply.text ?? "" }
            else { aiPreview = reply.text ?? ""; aiToken = reply.approval ?? "" }
        }
    }
}

private struct DocumentEditor: View {
    let project: Inventory.Project
    let version: String
    let rows: [Delivery]
    let generated: Bool
    @ViewState var docs: [MarkdownDraft]
    @ViewState var mode: String
    @Environment(\.dismiss) private var dismiss
    @ViewState private var index = 0
    @ViewState private var status = "검토 필요"
    @ViewState private var diff = ""
    @ViewState private var approval = ""
    @ViewState private var history = ""
    @ViewState private var error = ""
    @ViewState private var busy = false
    @ViewState private var changed = false
    @ViewState private var discard = false

    private var current: MarkdownDraft { docs[index] }
    private var delivery: Delivery? { rows.first { $0.path == current.path } }
    private var canApprove: Bool { !approval.isEmpty && mode == "변경 비교" }
    private var documents: [String:String] { Dictionary(uniqueKeysWithValues:docs.lazy.map { ($0.name,$0.body) }) }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                WBIcon("doc.text")
                VStack(alignment:.leading,spacing:4) {
                    Text(delivery?.title ?? current.name).font(.headline).lineLimit(1)
                    Text(verbatim:current.path).font(.caption).foregroundStyle(.secondary)
                        .lineLimit(1).truncationMode(.middle).help(current.path).textSelection(.enabled)
                }
                Spacer()
                if let delivery {
                    Text("목록 상태").foregroundStyle(.secondary)
                    delivery.statusLabel
                }
                if current.version != "missing" {
                    Button("원본 위치",systemImage:"folder") { NSWorkspace.shared.activateFileViewerSelecting([project.url.appendingPathComponent(current.path)]) }
                        .labelStyle(.iconOnly).help("Finder에서 원본 보기")
                }
                DocumentExportButton(documents:documents)
            }
            if docs.count > 1 {
                HStack {
                    Picker("문서 \(index + 1) / \(docs.count)",selection:$index) {
                        ForEach(docs.indices,id:\.self) { i in Text(docs[i].path).tag(i) }
                    }
                    Button("이전 문서",systemImage:"chevron.left") { index -= 1 }
                        .keyboardShortcut("[", modifiers: .command).disabled(index == 0).labelStyle(.iconOnly)
                    Button("다음 문서",systemImage:"chevron.right") { index += 1 }
                        .keyboardShortcut("]", modifiers: .command).disabled(index == docs.count - 1).labelStyle(.iconOnly)
                }
            }
            if generated || changed {
                WBNotice(generated ? "자동 초안 · 기존 문서는 근거 구간만 교체하거나 끝에 추가합니다. 내보내기에는 저장 전 내용도 포함됩니다." : "저장하지 않은 편집 내용도 내보내기에 포함됩니다.", symbol:"pencil", tint:.orange)
            }
            Picker("보기",selection:Binding(get:{ mode },set:{ choice in
                mode = choice
                if choice == "Git 이력" && history.isEmpty && current.version != "missing" { perform("history") }
                if choice == "변경 비교" && approval.isEmpty { perform("diff") }
            })) {
                ForEach(["미리보기","편집","변경 비교","Git 이력"],id:\.self) { Text($0) }
            }.pickerStyle(.segmented).labelsHidden()
            content.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            Divider()
            if !error.isEmpty { WBNotice(error,symbol:"exclamationmark.triangle",tint:.orange).textSelection(.enabled) }
            if delivery != nil {
                WBNotice(docs.count == 1 ? "검토 상태는 .maru/deliverables.json에 저장됩니다. 비교 후 승인해야 원본과 상태가 변경됩니다." :
                    "\(docs.count)개 모두에 같은 상태를 저장합니다. 검토 완료는 개별 문서에서만 가능합니다.")
            }
            HStack {
                Button("닫기") { if changed { discard = true } else { dismiss() } }.keyboardShortcut(.cancelAction)
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                if delivery != nil {
                    Picker("저장 상태",selection:$status) {
                        Text("작성 중").tag("작성 중")
                        Text("검토 필요").tag("검토 필요")
                        if docs.count == 1 { Text("완료").tag("완료") }
                    }.fixedSize().onChange(of:status) { _,_ in approval = ""; diff = "" }
                }
                Button("저장 전 비교") { perform("diff") }.keyboardShortcut("s")
                    .help("모든 문서의 변경 비교 (⌘S) · 승인하기 전에는 저장하지 않습니다.")
                Button("\(docs.count)개 저장 승인") { perform("save") }.disabled(!canApprove).buttonStyle(.borderedProminent)
            }
        }.padding(20).frame(minWidth:740,idealWidth:860,minHeight:540,idealHeight:660)
        .disabled(busy).interactiveDismissDisabled(changed || busy)
        .onChange(of:index) { _,_ in history = ""; mode = "미리보기" }
        .alert("편집한 내용을 버릴까요?",isPresented:$discard) {
            Button("취소",role:.cancel) {}
            Button("버리기",role:.destructive) { dismiss() }
        }
    }

    @ViewBuilder private var content: some View {
        switch mode {
        case "편집":
            TextEditor(text:Binding(get:{ current.body },set:{ body in
                docs[index].body = body; changed = true; approval = ""; diff = ""
            })).font(.body.monospaced()).id(index).accessibilityLabel("\(current.name) Markdown 편집")
        case "변경 비교":
            VStack(alignment:.leading,spacing:8) {
                WBSectionTitle("전체 \(docs.count)개 변경 비교", symbol: "arrow.left.arrow.right")
                if diff.isEmpty {
                    if !busy { WBNotice("저장 전 비교를 눌러 모든 문서의 변경 내역을 확인하세요.") }
                } else {
                    ScrollView {
                        Text(verbatim:diff).font(.callout.monospaced()).textSelection(.enabled)
                            .frame(maxWidth:.infinity,alignment:.leading)
                    }
                }
            }
        case "Git 이력":
            if current.version == "missing" {
                WBNotice("새 문서에는 아직 Git 이력이 없습니다.")
            } else {
                VStack(alignment:.leading,spacing:8) {
                    HStack {
                        WBSectionTitle("최근 커밋 · 최대 20건", symbol:"clock.arrow.circlepath")
                        Spacer()
                        Button("다시 조회") { perform("history") }
                    }
                    ScrollView {
                        Text(verbatim:history).lineSpacing(6).textSelection(.enabled)
                            .frame(maxWidth:.infinity,alignment:.leading)
                    }
                }
            }
        default:
            Form { ReportDocument(text:current.body) }.formStyle(.grouped).id(index)
        }
    }

    private func perform(_ action: String) {
        busy = true; error = ""
        if action == "history" { history = "" }
        if action == "diff" { diff = "" }
        Task { @MainActor in
            defer { busy = false }
            do {
                var request: [String:Any] = ["path":current.path]
                if action != "history" {
                    request = ["version":version,"state":status,"docs":docs.map(\.payload),"approval":approval]
                    approval = ""
                }
                let result = try await docsQuery(project.path,action,request)
                if action == "history" { history = result.text ?? ""; mode = "Git 이력" }
                else if action == "diff" { diff = result.text ?? ""; approval = result.approval ?? ""; mode = "변경 비교" }
                else { dismiss() }
            } catch { self.error = error.localizedDescription }
        }
    }
}
