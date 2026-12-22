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
    @Published var loaded = false
    @Published var note = ""
    @Published var failure = ""
    func perform(_ command: String, _ args: [String] = [], then: @escaping () -> Void = {}) {
        guard !busy else { return }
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
        if w.busy { ProgressView("처리 중…").controlSize(.small) }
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

struct ToolPanel: View {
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
            Feedback(w: w)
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
                    if tool.id=="omp" && ["MARU 관리","외부 관리"].contains(tool.status) {
                        Button("실행",systemImage:"terminal"){w.perform("open",["omp"])}
                    }
                    if tool.id=="omp" && tool.status=="설치 기록 확인 필요" {
                        Button("기록 복구…"){request("repair",tool.id)}
                    } else if tool.status == "설치 가능" {
                        Button("설치…") { request("install", tool.id) }
                    } else if tool.status == "MARU 관리" {
                        if tool.declared { Button("업데이트…") { request("update", tool.id) } }
                        Button("제거…", role: .destructive) { request("remove", tool.id) }
                    } else if tool.status == "Homebrew 필요" {
                        Link("설치 안내", destination: URL(string: "https://brew.sh/ko/")!)
                    }
                }.disabled(w.busy)
            }
            Text("chezmoi-dotfiles에 선언된 도구를 개별 설치합니다. 기존 설치는 외부 관리로 표시하며 변경하지 않습니다.")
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
            HStack {
                Button("Herdr 열기", systemImage: "rectangle.split.2x1") { w.perform("open", ["herdr"]) }
                Button("OMP 열기", systemImage: "terminal") { w.perform("open", ["omp"]) }
                Spacer()
                Button("작업 불러오기", systemImage: "arrow.clockwise") { w.perform("tasks", ["--all"]) }.keyboardShortcut("r")
            }.disabled(w.busy)
            Text("Ghostty에서 연결된 저장소를 엽니다. 목록 조회와 새 작업 생성은 해당 저장소의 scripts/task를 실행합니다.")
                .font(.callout).foregroundStyle(.secondary)
            Feedback(w: w)
        }
        Section("새 작업") {
            TextField("작업 이름", text: $draft.name, prompt: Text("예시  py-card-merge"))
            HStack {
                Toggle("OMP 함께 시작", isOn: $draft.agent).toggleStyle(.checkbox)
                Spacer()
                Button("Herdr에서 시작…") { draft.confirm = true }.buttonStyle(.borderedProminent)
                    .disabled(w.busy || draft.name.isEmpty)
            }
            Text("Herdr를 먼저 열어 주세요. 영문 소문자, 숫자, 하이픈으로 이름을 지정합니다.")
                .font(.callout).foregroundStyle(.secondary)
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
