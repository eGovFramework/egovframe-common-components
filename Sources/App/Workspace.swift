import SwiftUI

private struct ManagedTool: Decodable, Identifiable {
    let id, status, version, path, target, source, state, kind, note, latest: String
    let label: String?
    let shared, actions: [String]
    let required, outdated, declared: Bool
    var stateLabel: String {
        switch state {
        case "installed": return "설치됨"
        case "missing": return "미설치"
        default: return "경로 미확인"
        }
    }
    var sourceLabel: String {
        ["brew":"Homebrew", "system":"macOS 기본", "external":"외부 관리"][source] ?? source
    }
    var summary: String {
        var text = stateLabel
        if !version.isEmpty { text += " \(version)" }
        if !latest.isEmpty && latest != version { text += " → \(latest)" }
        if status != sourceLabel { text += " · \(status)" }
        text += " · \(sourceLabel)"
        if kind != source { text += " · \(kind)" }
        return text
    }
    func matches(_ search: String, _ filter: String) -> Bool {
        guard filter == "전체" || filter == stateLabel || (filter == "업데이트" && outdated) else { return false }
        return search.isEmpty || [id, label ?? "", path, target, note, source, sourceLabel, kind, status, version].contains {
            $0.localizedCaseInsensitiveContains(search)
        }
    }
}
struct WorkItem: Decodable, Identifiable {
    let id, status, type, updated: String
    var label: String {
        ["active":"진행 중", "paused":"일시정지", "done":"완료", "dropped":"중단"][status] ?? status
    }
}
struct WorkList: Decodable { let tasks: [WorkItem] }

@MainActor final class Workspace: ObservableObject {
    @Published var hubRefresh = 0
    @Published var items = [WorkItem]()
    @Published var busy = false
    @Published var activity = ""
    @Published var loaded = false
    @Published var note = ""
    @Published var failure = ""
    func perform(_ command: String, _ args: [String] = [], then: @escaping () -> Void = {}) {
        guard !busy else { return }
        switch command {
        case "tasks": activity = "작업 목록 불러오는 중…"
        case "start": activity = "브랜치와 워크트리 만드는 중…"
        case "open": activity = (args.first ?? "")+" 실행 중…"
        default: activity = "처리 중…"
        }
        busy = true
        failure = ""
        note = ""
        Task {
            defer { busy = false }
            do {
                if command == "tasks" || command == "start" {
                    if command == "start" {
                        _ = try await Task.detached { try queryData(command, args) }.value
                        note = args[0] + " 작업을 시작했습니다."
                        then()
                    }
                    items = try await Task.detached {
                        let data = try queryData("tasks", command == "start" ? ["--all"] : args)
                        return try JSONDecoder().decode(WorkList.self, from: data).tasks.sorted {
                            ($0.updated, $0.id) > ($1.updated, $1.id)
                        }
                    }.value
                    loaded = true
                } else {
                    note = try await Task.detached { try query(command, args) }.value
                }
            } catch {
                failure = error.localizedDescription
            }
        }
    }
}

struct Feedback: View {
    @ObservedObject var w: Workspace
    var body: some View {
        if w.busy { ProgressView(w.activity).controlSize(.small) }
        if !w.failure.isEmpty {
            WBNotice(w.failure, symbol: "exclamationmark.triangle", tint: .orange)
        }
        if !w.note.isEmpty { WBNotice(w.note, symbol: "checkmark.circle", tint: .teal) }
    }
}

enum LaunchTerminal: String, CaseIterable {
    case ghostty, terminal
    var label: String { self == .ghostty ? "Ghostty" : "macOS 터미널" }
    func arguments(for tool: String) -> [String] { [tool, rawValue] }
}

struct TerminalChoice: View {
    @Binding var selection: LaunchTerminal
    var body: some View {
        Picker("실행 터미널",selection:$selection) {
            ForEach(LaunchTerminal.allCases,id: \.self) { Text($0.label).tag($0) }
        }.pickerStyle(.segmented).fixedSize()
    }
}

struct ToolPanel: View {
    @ObservedObject var w: Workspace
    @ObservedObject var m: Model
    var profile: String = "personal"
    var body: some View {
        PackageView(profile: profile, w: w) { m.refresh() }.id(profile)
    }
}

struct PackageCatalog: View {
    let profile: String
    @StateObject private var workspace = Workspace()
    var body: some View {
        PackageView(profile: profile, w: workspace) {}.id(profile)
    }
}

private struct CatalogResponse: Decodable {
    let rows: [ManagedTool]
    let warning: String
}

private struct PackagePlan: Decodable {
    let message: String
    let token: String?
}

private struct StatusFilter: View {
    let options: [String]
    @Binding var selection: String

    private var picker: some View {
        Picker("상태", selection: $selection) {
            ForEach(options, id: \.self) { Text($0) }
        }
    }

    var body: some View {
        ViewThatFits(in: .horizontal) {
            picker.pickerStyle(.segmented).fixedSize()
            picker.pickerStyle(.menu)
        }
    }
}

private struct PackageView: View {
    let profile: String
    @ObservedObject var w: Workspace
    let onChange: () -> Void
    @AppStorage("workspaceTerminal") private var terminal = LaunchTerminal.ghostty
    @ViewState private var report: CatalogResponse?
    @ViewState private var custom = false
    @ViewState private var customSearch = ""
    @ViewState private var search = ""
    @ViewState private var filter = "전체"
    @ViewState private var sort = "이름"
    @ViewState private var checked = false
    @ViewState private var needsList = false
    @ViewState private var approval: PackagePlan?
    @ViewState private var action = ""
    @ViewState private var name = ""
    private let verbs = ["install":"설치","update":"업데이트","remove":"제거","repair":"기록 복구"]

    private var matches: [ManagedTool] {
        var rows = (report?.rows ?? []).filter { $0.matches(search, filter) }
        switch sort {
        case "출처": rows.sort { ($0.sourceLabel, $0.id) < ($1.sourceLabel, $1.id) }
        case "상태": rows.sort { ($0.stateLabel, $0.id) < ($1.stateLabel, $1.id) }
        case "필수 우선": rows.sort { $0.required == $1.required ? $0.id < $1.id : $0.required }
        default: rows.sort { $0.id < $1.id }
        }
        return rows
    }

    private func run(_ op: String, _ args: [String] = []) {
        if op == "list" {
            approval = nil
            needsList = w.busy
        }
        guard !w.busy else { return }
        if op == "check" { WorkbenchCache.shared.invalidate() }
        let key = profile
        w.busy = true
        w.note = ""
        w.failure = ""
        w.activity = ["check":"제공 버전 확인 중…", "preview":"변경 영향 확인 중…", "apply":"패키지 변경 중…"][op] ?? "설치 상태 확인 중…"
        Task {
            defer { w.busy = false }
            do {
                if op == "preview" || op == "apply" {
                    let plan = try await Task.detached {
                        let data = try queryData("package-catalog", [op, key] + args)
                        return try JSONDecoder().decode(PackagePlan.self, from: data)
                    }.value
                    if op == "preview" {
                        guard !needsList else { return }
                        action = args[0]
                        name = args[1]
                        approval = plan
                        return
                    }
                    w.note = plan.message
                    onChange()
                }
                if op == "apply" { needsList = false }
                let result = try await Task.detached {
                    let data = try queryData("package-catalog", [op == "check" ? "check" : "list", key])
                    return try JSONDecoder().decode(CatalogResponse.self, from: data)
                }.value
                guard !needsList else { return }
                report = result
                checked = op == "check"
            } catch {
                w.failure = error.localizedDescription
                if op == "apply" { needsList = false }
                if op == "apply" || op == "list" { report = nil }
            }
        }
    }

    var body: some View {
        Section {
            HStack {
                Image(systemName:"magnifyingglass").foregroundStyle(.secondary).accessibilityHidden(true)
                TextField("패키지 검색", text: $search, prompt: Text("이름, 출처 또는 경로"))
                    .labelsHidden().textFieldStyle(.roundedBorder)
                if !search.isEmpty || filter != "전체" {
                    Button("필터 해제") { search = ""; filter = "전체" }
                }
                Picker("정렬", selection: $sort) {
                    ForEach(["이름","필수 우선","상태","출처"], id: \.self) { Text($0) }
                }.fixedSize()
            }
            StatusFilter(options: ["전체","설치됨","미설치","업데이트","경로 미확인"], selection: $filter)
            HStack {
                if profile == "personal" {
                    Button("사용자 지정 설치…", systemImage: "checklist") {
                        customSearch = ""
                        custom = true
                    }.buttonStyle(.borderedProminent)
                }
                Button("업데이트 확인", systemImage: "network") { run("check") }
                    .help("Homebrew와 mise에서 제공하는 버전을 조회합니다. 설치하지 않습니다.")
                if checked, let report {
                    Text("업데이트 가능 \(report.rows.lazy.filter(\.outdated).count)개")
                        .foregroundStyle(.secondary)
                }
            }.disabled(w.busy)
            if profile == "personal" { TerminalChoice(selection: $terminal).disabled(w.busy) }
            Feedback(w: w)
            if let report, !report.warning.isEmpty {
                Label(report.warning, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
            }
        } header: { WBSectionTitle("패키지 관리",symbol:"shippingbox") } footer: {
            Text("설치와 제거는 이 Mac의 모든 환경에 적용됩니다. 제공 버전은 ‘업데이트 확인’을 누를 때만 조회합니다.")
        }
        .sheet(isPresented: $custom, onDismiss: {
            WorkbenchCache.shared.invalidate()
            run("list")
            onChange()
        }) { DevelopmentSetup(search: customSearch) }
        .onAppear { if report == nil { run("list") } }
        .onChange(of:w.busy) { _,busy in
            if !busy && needsList { run("list") }
        }
        .onWorkbenchRefresh { run("list") }
        if let report {
            let rows = matches
            Section("패키지 \(rows.count) / \(report.rows.count)개") {
                if filter == "업데이트" && !checked {
                    Text("‘업데이트 확인’을 눌러 변경 가능한 버전을 확인하세요.")
                } else if rows.isEmpty {
                    Text("조건에 맞는 패키지가 없습니다.").foregroundStyle(.secondary)
                }
                ForEach(rows) { tool in
                    packageRow(tool).disabled(w.busy)
                }
            }.confirmationDialog("\(name) \(verbs[action] ?? "")", isPresented: Binding(
                get: { approval != nil }, set: { if !$0 { approval = nil } }
            ), titleVisibility: .visible, presenting: approval) { plan in
                if let token = plan.token {
                    Button(verbs[action] ?? "", role: action == "remove" ? .destructive : nil) {
                        run("apply", [action, name, token])
                    }
                }
                Button("취소", role: .cancel) {}
            } message: { plan in Text(plan.message) }
        }
    }

    private func packageRow(_ tool: ManagedTool) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Text(tool.label.map { $0 == tool.id ? $0 : "\($0) · \(tool.id)" } ?? tool.id).font(.headline).textSelection(.enabled)
                if tool.required { WBBadge("필수",tint:.indigo) }
                else if tool.id == "git-lfs" { WBBadge("조건부") }
                else { Text("선택").font(.caption).foregroundStyle(.secondary) }
                if tool.outdated { WBBadge("업데이트 가능",symbol:"arrow.up.circle",tint:.orange) }
                Spacer()
                if ["herdr","omp"].contains(tool.id) && tool.state == "installed" {
                    Button("실행", systemImage: "terminal") { w.perform("open", terminal.arguments(for: tool.id)) }
                        .help(terminal.label + "에서 " + tool.id + " 열기")
                }
                if profile == "personal", tool.actions.isEmpty, tool.state == "missing",
                   tool.status == "설치 가능" || tool.kind == "mas" {
                    Button("사용자 지정 설치…") {
                        customSearch = tool.id
                        custom = true
                    }
                } else if tool.actions.count > 1 {
                    Menu("관리") { actions(tool) }
                        .fixedSize().accessibilityLabel("\(tool.id) 관리")
                } else {
                    actions(tool)
                }
                if tool.status == "Homebrew 필요" {
                    Link("설치 안내", destination: URL(string: "https://brew.sh/ko/")!)
                }
            }.controlSize(.small)
            DisclosureGroup {
                LabeledContent(tool.path.isEmpty ? "설치 대상" : "설치 위치",
                               value: tool.path.isEmpty ? tool.target : tool.path)
                    .textSelection(.enabled)
                LabeledContent("공유 환경", value: tool.shared.joined(separator: " / "))
            } label: {
                Text(tool.summary).foregroundStyle(.secondary)
            }.font(.callout)
            if !tool.note.isEmpty { Text(tool.note).font(.callout) }
            if !tool.declared && tool.status != "선언 없음" {
                Text("설치 선언 없음 · chezmoi-dotfiles 확인 필요").font(.caption).foregroundStyle(.orange)
            }
        }
    }

    private func actions(_ tool: ManagedTool) -> some View {
        ForEach(tool.actions, id: \.self) { operation in
            Button((verbs[operation] ?? operation) + "…", role: operation == "remove" ? .destructive : nil) {
                run("preview", [operation, tool.id])
            }
        }
    }
}

final class TaskPanelDraft: ObservableObject {
    @Published var search = ""
    @Published var filter = "열린 작업"
    @Published var name = ""
    @Published var agent = true
    @Published var confirm = false
    @Published var limit = 20
    var nameError: String? {
        if name.isEmpty { return nil }
        if name == "main" { return "기본 브랜치 main은 사용할 수 없습니다." }
        if name.utf8.count > 63 { return "작업 이름은 63자까지 입력할 수 있습니다." }
        if name.hasPrefix("-") { return "영문 소문자 또는 숫자로 시작하세요." }
        if !name.utf8.allSatisfy({ (97...122).contains($0) || (48...57).contains($0) || $0 == 45 }) {
            return "영문 소문자, 숫자, 하이픈만 입력하세요."
        }
        return nil
    }
    var canStart: Bool { !name.isEmpty && nameError == nil }
}

struct TaskPanel: View {
    @ObservedObject var w: Workspace
    @StateObject private var draft = TaskPanelDraft()
    var matches: [WorkItem] {
        w.items.filter { item in
            (draft.filter == "전체" || draft.filter == item.label ||
             (draft.filter == "열린 작업" && !["done","dropped"].contains(item.status))) &&
            (draft.search.isEmpty || item.id.localizedCaseInsensitiveContains(draft.search) || item.type.localizedCaseInsensitiveContains(draft.search))
        }
    }
    var body: some View {
        Section("agent-workbench") {
            Button(w.loaded ? "작업 새로고침" : "작업 불러오기", systemImage: "arrow.clockwise") {
                w.perform("tasks", ["--all"])
            }.disabled(w.busy).help("연결한 저장소의 scripts/task를 실행합니다.")
            Feedback(w:w)
        }
        Section("새 작업") {
            TextField("작업 이름", text: $draft.name, prompt: Text("예시  py-card-merge"))
            HStack {
                Toggle("OMP 함께 시작", isOn: $draft.agent).toggleStyle(.checkbox)
                Spacer()
                Button("Herdr에서 시작…") { draft.confirm = true }.buttonStyle(.borderedProminent)
                    .disabled(w.busy || !draft.canStart)
            }
            if let error = draft.nameError {
                Label(error,systemImage:"exclamationmark.triangle").foregroundStyle(.orange).font(.callout)
            } else {
                Text("에이전트 실행에서 Herdr를 먼저 여세요. 새 작업은 연결한 저장소의 scripts/task로 만듭니다.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.confirmationDialog("새 브랜치와 워크트리를 만들까요?", isPresented: $draft.confirm, titleVisibility: .visible) {
            Button("작업 시작") { w.perform("start", [draft.name] + (draft.agent ? ["--omp"] : [])) { draft.name = "" } }
            Button("취소", role: .cancel) {}
        } message: { Text(draft.name + (draft.agent ? " · OMP 사용" : "")) }
        if w.loaded {
            let rows = matches
            Section("작업 목록 · \(rows.count)개") {
                StatusFilter(options: ["열린 작업","진행 중","일시정지","완료","중단","전체"], selection: $draft.filter)
                TextField("작업 검색", text: $draft.search, prompt: Text("이름 또는 유형"))
                    .textFieldStyle(.roundedBorder)
                if rows.isEmpty { Text("조건에 맞는 작업이 없습니다.").foregroundStyle(.secondary) }
                ForEach(rows.prefix(draft.limit)) { item in
                    HStack {
                        VStack(alignment: .leading, spacing: 4) {
                            Text(item.id).textSelection(.enabled)
                            Text(item.type + " · " + item.updated).font(.caption).foregroundStyle(.secondary)
                        }
                        Spacer()
                        Text(item.label).foregroundStyle(item.status == "active" ? Color.accentColor : Color.secondary)
                    }
                }
                if rows.count > draft.limit { Button("더 보기") { draft.limit += 20 } }
            }
        }
    }
}

enum MaruTheme {
    static func apply(home: URL = FileManager.default.homeDirectoryForCurrentUser) throws {
        let source = home.appendingPathComponent(".config/ghostty/themes/Maru")
        let lines = try String(contentsOf:source,encoding:.utf8).components(separatedBy:.newlines)
        var colors = [String:NSColor]()
        var overlay = ["font-family = ", "font-family = Menlo", "font-size = 14", "background-opacity = 1"]
        for line in lines {
            let pair = line.components(separatedBy:"=").map { $0.trimmingCharacters(in:.whitespaces) }
            guard let value = pair.last, value.count == 7, value.first == "#",
                  let rgb = UInt32(value.dropFirst(),radix:16) else { continue }
            let key: String
            if pair.count == 3, pair[0] == "palette", let index = Int(pair[1]), (0...15).contains(index) {
                key = "palette = \(index)"
            } else if pair.count == 2, ["foreground","background","cursor-color","cursor-text","selection-background","selection-foreground"].contains(pair[0]) {
                key = pair[0]
            } else { continue }
            colors[key] = NSColor(srgbRed:CGFloat(rgb >> 16)/255,green:CGFloat((rgb >> 8)&255)/255,blue:CGFloat(rgb&255)/255,alpha:1)
            overlay.append(key + "=" + value)
        }
        guard colors.count == 22, let font = NSFont(name:"Menlo-Regular",size:14) else { throw CocoaError(.fileReadCorruptFile) }
        var profile: [String:Any] = ["type":"Window Settings","ProfileCurrentVersion":2.09,
            "Font":try NSKeyedArchiver.archivedData(withRootObject:font,requiringSecureCoding:true)]
        var fields = ["BackgroundColor":"background","TextColor":"foreground","TextBoldColor":"foreground",
                      "CursorColor":"cursor-color","SelectionColor":"selection-background"]
        for (index,name) in ["Black","Red","Green","Yellow","Blue","Magenta","Cyan","White"].enumerated() {
            fields["ANSI"+name+"Color"] = "palette = \(index)"
            fields["ANSIBright"+name+"Color"] = "palette = \(index+8)"
        }
        for (field,key) in fields {
            guard let color = colors[key] else { throw CocoaError(.fileReadCorruptFile) }
            profile[field] = try NSKeyedArchiver.archivedData(withRootObject:color,requiringSecureCoding:true)
        }
        let dir = home.appendingPathComponent("Library/Application Support/MARU WorkBench/terminal")
        try FileManager.default.createDirectory(at:dir,withIntermediateDirectories:true)
        let data = try PropertyListSerialization.data(fromPropertyList:profile,format:.xml,options:0)
        try data.write(to:dir.appendingPathComponent("Maru.plist"),options:.atomic)
        try overlay.joined(separator:"\n").write(to:dir.appendingPathComponent("Maru.conf"),atomically:true,encoding:.utf8)
    }
}
