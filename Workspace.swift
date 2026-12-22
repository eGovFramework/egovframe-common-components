import SwiftUI

struct ManagedTool: Decodable, Identifiable {
    let id, status, version, path, target: String
    let declared: Bool
}
struct WorkItem: Decodable, Identifiable {
    let id, status, type, updated: String
    var label: String {
        ["active":"진행 중", "paused":"일시정지", "done":"완료", "dropped":"중단"][status] ?? status
    }
}
struct WorkList: Decodable { let tasks: [WorkItem] }

@MainActor final class Workspace: ObservableObject {
    @Published var tools = [ManagedTool]()
    @Published var items = [WorkItem]()
    @Published var busy = false
    @Published var activity = ""
    @Published var loaded = false
    @Published var note = ""
    @Published var failure = ""
    func perform(_ command: String, _ args: [String] = [], then: @escaping () -> Void = {}) {
        guard !busy else { return }
        switch command {
        case "packages": activity = args == ["list"] ? "설치 상태 확인 중…" : (args.last ?? "")+" 패키지 변경 중…"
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
                let output = try await Task.detached { try query(command, args) }.value
                if command == "packages" {
                    if args != ["list"] { note = output; then() }
                    let json = args == ["list"] ? output : try await Task.detached { try query("packages", ["list"]) }.value
                    tools = try JSONDecoder().decode([ManagedTool].self, from: Data(json.utf8))
                } else if command == "tasks" || command == "start" {
                    if command == "start" { note = args[0] + " 작업을 시작했습니다."; then() }
                    let json = command == "tasks" ? output : try await Task.detached { try query("tasks", ["--all"]) }.value
                    items = try JSONDecoder().decode(WorkList.self, from: Data(json.utf8)).tasks.sorted {
                        ($0.updated, $0.id) > ($1.updated, $1.id)
                    }
                    loaded = true
                } else { note = output }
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
            Label(w.failure, systemImage: "exclamationmark.triangle").foregroundStyle(.orange).textSelection(.enabled)
        }
        if !w.note.isEmpty { Label(w.note, systemImage: "checkmark.circle").textSelection(.enabled) }
    }
}

final class ToolPanelDraft: ObservableObject {
    @Published var pending = false
    @Published var name = ""
    @Published var action = ""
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
    @AppStorage("workspaceTerminal") private var terminal = LaunchTerminal.ghostty
    @ObservedObject var w: Workspace
    @ObservedObject var m: Model
    @StateObject private var draft = ToolPanelDraft()
    var verb: String { ["install":"설치","update":"업데이트","remove":"제거","repair":"기록 복구"][draft.action] ?? "" }
    func request(_ operation: String, _ id: String) {
        draft.action = operation
        draft.name = id
        draft.pending = true
    }
    var body: some View {
        Section("패키지 관리") {
            Feedback(w:w)
            TerminalChoice(selection:$terminal).disabled(w.busy)
            ForEach(w.tools) { tool in
                HStack {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(tool.id).font(.headline)
                        Text(tool.path.isEmpty ? tool.target : tool.path)
                            .font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                        Text([tool.status, tool.version].filter{ !$0.isEmpty }.joined(separator: " · "))
                            .foregroundStyle(.secondary).font(.callout)
                    }
                    Spacer()
                    if ["gh","chezmoi","git"].contains(tool.id) { Label("필수",systemImage:"lock").foregroundStyle(.secondary) }
                    if ["herdr","omp"].contains(tool.id) && ["MARU 관리","외부 관리"].contains(tool.status) {
                        Button("실행",systemImage:"terminal"){w.perform("open",terminal.arguments(for:tool.id))}
                            .help(terminal.label+"에서 "+tool.id+" 열기")
                            .accessibilityLabel(terminal.label+"에서 "+tool.id+" 실행")
                    }
                    if tool.id=="omp" && tool.status=="설치 기록 확인 필요" {
                        Button("기록 복구…"){request("repair",tool.id)}
                    } else if tool.status == "설치 가능" {
                        Button("설치…") { request("install", tool.id) }
                    } else if tool.status == "Homebrew 관리" {
                        if tool.declared { Button("업데이트…") { request("update", tool.id) } }
                    } else if tool.status == "MARU 관리" {
                        if tool.declared { Button("업데이트…") { request("update", tool.id) } }
                        Button("제거…", role: .destructive) { request("remove", tool.id) }
                    } else if tool.status == "Homebrew 필요" {
                        Link("설치 안내", destination: URL(string: "https://brew.sh/ko/")!)
                    }
                }.disabled(w.busy)
            }
            Text("chezmoi-dotfiles에 선언된 도구를 개별 설치합니다. 필수 도구는 Homebrew 설치와 업데이트만 지원합니다. macOS 기본 Git은 유지됩니다.")
                .font(.callout).foregroundStyle(.secondary)
        }.confirmationDialog("\(draft.name) \(verb)", isPresented: $draft.pending, titleVisibility: .visible) {
            Button(verb, role: draft.action == "remove" ? .destructive : nil) {
                w.perform("packages", [draft.action, draft.name]) { m.refresh() }
            }
            Button("취소", role: .cancel) {}
        } message: {
            Text(draft.action == "repair" ? "기존 MARU 경로와 공식 GitHub의 최신 Apple Silicon 파일 해시가 일치할 때만 기록을 복구합니다." : draft.action == "remove" ? "선택한 도구만 제거합니다. 사용자 설정과 프로젝트는 보존됩니다." :
                (draft.name == "omp" ? "mise로 oh-my-pi를 받아 ~/.local/bin/omp에 연결합니다." :
                (w.tools.first{$0.id == draft.name}?.target ?? "") + "\nHomebrew가 선택한 패키지와 필요한 의존성을 변경할 수 있습니다."))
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
    @AppStorage("workspaceTerminal") private var terminal = LaunchTerminal.ghostty
    var matches: [WorkItem] {
        w.items.filter { item in
            (draft.filter == "전체" || draft.filter == item.label ||
             (draft.filter == "열린 작업" && !["done","dropped"].contains(item.status))) &&
            (draft.search.isEmpty || item.id.localizedCaseInsensitiveContains(draft.search) || item.type.localizedCaseInsensitiveContains(draft.search))
        }
    }
    var body: some View {
        Section("agent-workbench") {
            HStack {
                TerminalChoice(selection:$terminal)
                Spacer()
                Button("공통 테마 적용") {
                    w.note = ""; w.failure = ""
                    do {
                        try MaruTheme.apply()
                        w.note = "두 터미널의 새 창에 Maru 색상과 Menlo 14pt를 적용합니다."
                    } catch { w.failure = error.localizedDescription }
                }
            }.disabled(w.busy)
            HStack {
                Button("Herdr 열기", systemImage: "rectangle.split.2x1") { w.perform("open", terminal.arguments(for:"herdr")) }
                Button("OMP 열기", systemImage: "terminal") { w.perform("open", terminal.arguments(for:"omp")) }
                Spacer()
                Button(w.loaded ? "작업 새로고침" : "작업 불러오기", systemImage: "arrow.clockwise") { w.perform("tasks", ["--all"]) }.keyboardShortcut("r").help("연결한 저장소의 scripts/task를 실행합니다 (⌘R)")
            }.disabled(w.busy)
            Text("터미널 선택은 패키지 관리와 공유합니다. 테마는 MARU에서 새로 여는 두 터미널에 적용됩니다.")
                .font(.callout).foregroundStyle(.secondary)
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
                Text("Herdr를 먼저 여세요. 새 작업은 연결한 저장소의 scripts/task로 만듭니다.")
                    .font(.callout).foregroundStyle(.secondary)
            }
        }.confirmationDialog("새 브랜치와 워크트리를 만들까요?", isPresented: $draft.confirm, titleVisibility: .visible) {
            Button("작업 시작") { w.perform("start", [draft.name] + (draft.agent ? ["--omp"] : [])) { draft.name = "" } }
            Button("취소", role: .cancel) {}
        } message: { Text(draft.name + (draft.agent ? " · OMP 사용" : "")) }
        if w.loaded {
            let rows = matches
            Section("작업 목록 · \(rows.count)개") {
                Picker("상태", selection: $draft.filter) {
                    ForEach(["열린 작업","진행 중","일시정지","완료","중단","전체"], id: \.self) { Text($0) }
                }.pickerStyle(.segmented)
                TextField("이름 또는 유형 검색", text: $draft.search)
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
