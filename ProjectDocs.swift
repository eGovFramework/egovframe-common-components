import AppKit
import SwiftUI

private struct Delivery: Decodable, Identifiable {
    let id, title, path, state, modified, level: String
    var available: Bool { state != "미작성" && state != "보호됨" }
}

private struct EditorSession: Identifiable {
    let id = UUID()
    let docs: [MarkdownDraft]
    let mode: String
    let generated: Bool
}

private struct MarkdownDraft: Decodable {
    let path, version: String
    let title: String?
    var body: String
    var name: String { title ?? URL(fileURLWithPath:path).deletingPathExtension().lastPathComponent }
    var payload: [String:String] { ["path":path,"version":version,"body":body] }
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
        let raw = try query("deliverables", [project,command], input: String(decoding:data,as:UTF8.self))
        return try JSONDecoder().decode(DocsResponse.self, from: Data(raw.utf8))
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
    @ViewState private var mode = "질의"
    @ViewState private var question = ""
    @ViewState private var source = ""
    @ViewState private var aiPreview = ""
    @ViewState private var aiToken = ""
    @ViewState private var answer = ""
    @ViewState private var editor: EditorSession?

    private let levels = ["필수","권장","선택"]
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
        paths = reply.paths ?? []
        version = reply.version ?? ""
        if !paths.contains(source) { source = paths.first ?? "" }
        aiPreview = ""
    }

    private func run(_ action: @escaping @MainActor () async throws -> Void) {
        guard !busy else { return }
        busy = true
        message = ""
        Task { @MainActor in
            defer { busy = false }
            do { try await action() }
            catch { message = error.localizedDescription }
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
                editor = EditorSession(docs:docs,mode:edit ? "편집" : "미리보기",generated:command == "preview")
            }
        }
    }

    private func prepare(_ items: [Delivery], export: Bool = false) {
        open(export ? "export" : "preview",["keys":items.map(\.id)])
    }

    var body: some View {
        Section {
            overview
            Picker("작업",selection:$section) {
                ForEach(["산출물 관리","문서 탐색","ADR","AI 도우미","내보내기"],id:\.self) { Text($0) }
            }.pickerStyle(.segmented).labelsHidden()
            if !message.isEmpty { Text(verbatim:message).textSelection(.enabled).foregroundStyle(.secondary) }
            switch section {
            case "문서 탐색": browser
            case "ADR": decisions
            case "AI 도우미": assistant
            case "내보내기": exports
            default: manager
            }
        }
        .disabled(busy)
        .task { run { try await load() } }
        .sheet(item:$editor, onDismiss: { run { try await load() } }) { session in
            DocumentEditor(project:project,version:version,rows:rows,generated:session.generated,docs:session.docs,mode:session.mode)
        }
    }

    private var overview: some View {
        let required = rows.filter { $0.level == "필수" }
        let done = required.filter { $0.state == "완료" }.count
        return HStack {
            VStack(alignment:.leading) {
                HStack {
                    Text("필수 검토 \(done)/\(required.count)").font(.headline)
                    Spacer()
                    Text("작성 \(rows.filter(\.available).count)/\(rows.count)").foregroundStyle(.secondary)
                }.monospacedDigit()
                if !required.isEmpty {
                    ProgressView(value:Double(done),total:Double(required.count))
                        .accessibilityLabel("필수 산출물 검토 완료")
                }
            }
            if busy { ProgressView().controlSize(.small) }
            Button("새로고침",systemImage:"arrow.clockwise") { run { try await load() } }
                .labelStyle(.iconOnly).help("산출물 목록 새로고침").keyboardShortcut("r")
        }
    }

    @ViewBuilder private var manager: some View {
        DisclosureGroup("문서 구조 및 설정 초기화") {
            Toggle("docs/ 표준 하위 폴더 만들기",isOn:$structure)
            Toggle(".maru/deliverables.json 만들기",isOn:$settings)
            Text("없는 항목만 만듭니다. 산출물 구분 변경과 검토 상태 저장 시에도 설정 파일을 생성합니다. 계약·과업지시서에 맞게 조정하세요.").foregroundStyle(.secondary)
            Button("선택한 항목 만들기") { update("init",["structure":structure,"settings":settings]) }.disabled(!structure && !settings)
        }
        HStack {
            TextField("검색",text:$search,prompt:Text("이름·경로 검색")).labelsHidden().textFieldStyle(.roundedBorder)
            Picker("구분",selection:$level) {
                Text("전체 구분").tag("전체")
                ForEach(levels,id:\.self) { Text($0) }
            }.labelsHidden().frame(width:104)
            Picker("상태",selection:$filter) {
                Text("전체 상태").tag("전체")
                ForEach(["미작성","작성 중","검토 필요","완료","보호됨"],id:\.self) { Text($0) }
            }.labelsHidden().frame(width:104)
        }
        HStack {
            Button("표시 항목 선택") { selection = Set(filtered.map(\.id)) }.disabled(filtered.isEmpty)
            Button("선택 해제") { selection.removeAll() }.disabled(selection.isEmpty)
            Spacer()
            Menu("생성·갱신…") {
                Button("선택한 산출물 \(selected.count)개…") { prepare(selected) }.disabled(selected.isEmpty)
                Button("전체 산출물 \(rows.count)개…") { prepare(rows) }
            }.fixedSize().disabled(rows.isEmpty)
        }
        ForEach(filtered) { row in deliveryRow(row) }
        if filtered.isEmpty && !busy && !rows.isEmpty {
            HStack {
                Text("조건에 맞는 산출물이 없습니다.").foregroundStyle(.secondary)
                Spacer()
                Button("필터 초기화"){search="";level="전체";filter="전체"}
            }
        }
    }

    private func check(_ row: Delivery) -> some View {
        Toggle(row.title,isOn:Binding(get:{ selection.contains(row.id) },set:{ value in
            if value { selection.insert(row.id) } else { selection.remove(row.id) }
        })).toggleStyle(.checkbox)
    }

    private func deliveryRow(_ row: Delivery) -> some View {
        HStack {
            VStack(alignment:.leading,spacing:4) {
                check(row)
                Text(row.path).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).help(row.path).textSelection(.enabled)
            }
            Spacer()
            Picker("구분",selection:Binding(get:{ row.level },set:{ value in
                update("level",["key":row.id,"level":value])
            })) { ForEach(levels,id:\.self) { Text($0) } }.labelsHidden().fixedSize()
            VStack(alignment:.trailing) {
                Text(row.state).foregroundStyle(row.state == "완료" ? Color.green : row.state == "검토 필요" ? Color.orange : Color.secondary)
                Text(row.modified).font(.caption2).foregroundStyle(.secondary)
            }
            if row.available {
                Button("열기") { open("read",["path":row.path]) }
                Menu {
                    Button("편집") { open("read",["path":row.path],edit:true) }
                    Button("근거 갱신 미리보기") { prepare([row]) }
                    Button("Finder에서 보기") { reveal(row.path) }
                } label: { Image(systemName:"ellipsis") }.fixedSize()
            } else {
                Button("생성") { prepare([row]) }.disabled(row.state == "보호됨")
            }
        }
    }

    private func reveal(_ path: String) {
        NSWorkspace.shared.activateFileViewerSelecting([project.url.appendingPathComponent(path)])
    }

    @ViewBuilder private var browser: some View {
        HStack {
            TextField("문서 본문 검색",text:$keyword).onSubmit(find)
            Button("검색",action:find)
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
        if paths.isEmpty { Text("Markdown 문서가 없습니다.") }
        DocumentTree(paths:paths,prefix:"") { open("read",["path":$0]) }
    }

    private func find() {
        run { results = try await docsQuery(project.path,"search",["question":keyword]).text ?? "" }
    }

    @ViewBuilder private var decisions: some View {
        HStack {
            TextField("기술 결정 제목",text:$title)
            Button("새 ADR 생성") { update("adr",["title":title]) }.disabled(title.isEmpty)
        }
        let records = paths.filter { $0.lowercased().hasPrefix("docs/adr/") && !["index.md","readme.md"].contains(URL(fileURLWithPath:$0).lastPathComponent.lowercased()) }
        Text("docs/adr · 결정 기록 \(records.count)건").foregroundStyle(.secondary)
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
        Text("원본과 별도 폴더로 내보냅니다. 제출 전에 기밀·개인정보와 검토 상태를 확인하세요.")
        HStack {
            Button("선택 미리보기 (\(chosen.count))") { prepare(chosen,export:true) }.disabled(chosen.isEmpty)
            Button("전체 미리보기 (\(existing.count))") { prepare(existing,export:true) }.disabled(existing.isEmpty)
        }
        ForEach(existing) { row in HStack { check(row); Spacer(); Text(row.state) } }
    }

    @ViewBuilder private var assistant: some View {
        Text("허가된 개인 프로젝트·개인 프로필에 한해 등록 Brain으로 전송합니다. 자동 필터가 모든 기밀을 제거하지는 않습니다. 전송 전 비밀·개인정보와 권한을 확인하세요.").foregroundStyle(.secondary)
        if project.group == "personal" {
            Picker("작업",selection:$mode) { ForEach(["질의","초안 보완","검토","인수인계 요약"],id:\.self) { Text($0) } }
            if mode == "질의" { TextField("문서에서 검색할 질문",text:$question) }
            else { Picker("대상 문서",selection:$source) { ForEach(paths,id:\.self) { Text($0) } } }
            HStack {
                Button("전송 내용 미리보기") { ask(false) }
                Button("로컬 AI 설정") { navigate(20,project.path) }
            }.onChange(of:[mode,source,question]) { _,_ in aiPreview = ""; answer = "" }
            if !aiPreview.isEmpty {
                Text(verbatim:aiPreview).font(.callout.monospaced()).textSelection(.enabled)
                HStack {
                    Button("허가 범위 확인 · 전송 승인") { ask(true) }.buttonStyle(.borderedProminent)
                    Button("취소") { aiPreview = "" }
                }
            }
            if !answer.isEmpty {
                Text("AI 제안 · 원본에 자동 적용되지 않습니다.").font(.headline)
                ReportDocument(text:answer)
                Button("제안 복사") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(answer,forType:.string) }
                if mode != "질의" { Button("원본 편집") { open("read",["path":source],edit:true) } }
            }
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
    private var managed: Bool { rows.contains { $0.path == current.path } }
    private var documents: [String:String] { Dictionary(uniqueKeysWithValues:docs.map { ($0.name,$0.body) }) }

    var body: some View {
        VStack(alignment:.leading,spacing:12) {
            HStack {
                Picker("문서",selection:$index) {
                    ForEach(docs.indices,id:\.self) { i in Text(docs[i].path).tag(i) }
                }
                if current.version != "missing" {
                    Button("원본 위치") { NSWorkspace.shared.activateFileViewerSelecting([project.url.appendingPathComponent(current.path)]) }
                    Button("Git 이력") { perform("history") }
                }
                DocumentExportButton(documents:documents)
            }
            if generated { Text("자동 초안 · 기존 문서는 근거 구간만 교체하거나 끝에 추가합니다. 저장 전 모든 변경을 비교하세요.").foregroundStyle(.secondary) }
            Picker("보기",selection:$mode) {
                ForEach(["미리보기","편집","변경 비교","Git 이력"],id:\.self) { Text($0) }
            }.pickerStyle(.segmented).labelsHidden()
            content.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            if !error.isEmpty { Text(verbatim:error).foregroundStyle(.red).textSelection(.enabled) }
            if managed { Text("검토 상태는 .maru/deliverables.json에 저장됩니다. 검토 완료는 개별 문서에서만 가능합니다.").font(.caption) }
            HStack {
                Button("닫기") { if changed { discard = true } else { dismiss() } }.keyboardShortcut(.cancelAction)
                if busy { ProgressView().controlSize(.small) }
                Spacer()
                if managed {
                    Picker("저장 상태",selection:$status) {
                        Text("작성 중").tag("작성 중")
                        Text("검토 필요").tag("검토 필요")
                        if docs.count == 1 { Text("완료").tag("완료") }
                    }.fixedSize().onChange(of:status) { _,_ in approval = "" }
                }
                Button("저장 전 비교") { perform("diff") }
                Button("\(docs.count)개 저장 승인") { perform("save") }.disabled(approval.isEmpty || mode != "변경 비교").buttonStyle(.borderedProminent)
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
            })).font(.body.monospaced()).id(index)
        case "변경 비교":
            ScrollView { Text(verbatim:diff.isEmpty ? "저장 전 비교를 눌러 모든 문서의 변경 내역을 확인하세요." : diff).font(.callout.monospaced()).textSelection(.enabled) }
        case "Git 이력":
            ScrollView { Text(verbatim:history.isEmpty ? "기존 파일에서 Git 이력 버튼을 누르세요." : history).textSelection(.enabled) }
        default:
            Form { ReportDocument(text:current.body) }.formStyle(.grouped).id(index)
        }
    }

    private func perform(_ action: String) {
        busy = true; error = ""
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
