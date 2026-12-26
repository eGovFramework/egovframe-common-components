import SwiftUI
import Darwin

// Only identifiers and closed lists live here. Never serialize a Destination, draft or run.
struct ProjectViewState: Codable, Equatable {
    var version = 1
    let identity: String
    var revision = UUID()
    var updated = Date()
    var route = 0
    var relatedRoute: Int?
    var taskKind = "전체", taskSource = "모든 출처", taskState = "모든 상태"
    var page = 0, sortByTitle = false
    var section = "산출물 관리", filter = "전체", level = "전체"
    var selection: Set<String> = []
    var documents: [String] = []
    var sprintView: String?
    var task: UUID?
    var note: UUID?

    static let kinds = ["전체", "작업", "TODO"]
    static let sources = ["모든 출처", "MARU", "Spec Kit", "agent-workbench", "체크리스트", "TODO", "FIXME", "HACK", "GitHub", "Issue", "PR"]
    static let states = ["모든 상태", "미종료", "종료"]
    static let sections = ["산출물 관리", "결과물", "문서 탐색", "ADR", "AI 도우미", "내보내기"]
    static let filters = ["미작성", "작성 중", "검토 필요", "완료", "보호됨"]
    static let levels = ["필수", "권장", "선택"]

    static func related(_ route: Int) -> Bool {
        ToolArea.containing(route) != nil || MenuGroup.agent.routes.contains(route)
            || MenuGroup.expertRoutes.contains(route) || MenuGroup.knowledgeRoutes.contains(route)
            || [23, WorkPage.macLLM.rawValue, WorkPage.remoteLLM.rawValue, WorkPage.circuitLab.rawValue,
                WorkPage.visualReview.rawValue, WorkPage.bookPress.rawValue].contains(route)
    }

    var valid: Bool {
        version == 1 && (ProjectSection.contains(route) && route != ProjectSection.settings || route == WorkPage.sprint.rawValue)
            && (relatedRoute.map(Self.related) ?? true)
            && Self.kinds.contains(taskKind) && Self.sources.contains(taskSource) && Self.states.contains(taskState)
            && (0...100_000).contains(page) && Self.sections.contains(section)
            && (filter == "전체" || Self.filters.contains(filter)) && (level == "전체" || Self.levels.contains(level))
            && (sprintView == nil || SprintSection(rawValue: sprintView ?? "") != nil)
            && documents.count <= 5 && selection.count <= 300 && (documents + selection).allSatisfy {
                $0.utf8.count == 64 && $0.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
            }
    }

    mutating func remember(_ path: String) {
        let key = ExpertTarget.digest(path)
        documents.removeAll { $0 == key }
        documents.insert(key, at: 0)
        if documents.count > 5 { documents.removeLast() }
    }

    func resolve(_ paths: [String]) -> [String] {
        guard !documents.isEmpty else { return [] }
        var available = [String: String]()
        for path in paths { available[ExpertTarget.digest(path)] = path }
        return documents.compactMap { available[$0] }
    }
}

@MainActor final class ProjectMemory: ObservableObject {
    let path: String
    private let defaults: UserDefaults
    private let key: String
    private var optIn: String { key + ".enabled" }
    @Published private(set) var enabled = false
    @Published private(set) var saved: ProjectViewState?
    @Published private(set) var notice = ""
    private(set) var previous: ProjectViewState?

    static func key(_ path: String) -> String { "projectView." + ExpertTarget.digest(path) }
    private var identity: String? {
        var info = stat()
        guard lstat(path, &info) == 0, info.st_mode & S_IFMT == S_IFDIR, access(path, R_OK | X_OK) == 0 else { return nil }
        let birth = info.st_birthtimespec
        return ExpertTarget.digest("\(key):\(info.st_dev):\(info.st_ino):\(birth.tv_sec):\(birth.tv_nsec)")
    }

    init(_ path: String, defaults: UserDefaults = .standard) {
        self.path = path
        self.defaults = defaults
        key = Self.key(path)
        enabled = defaults.bool(forKey: optIn)
        guard enabled, defaults.object(forKey: key) != nil else { return }
        guard let state = read(), state.identity == identity else {
            notice = "폴더가 바뀌었거나 복원 기록을 읽을 수 없어 기본 화면을 열었습니다. 기록을 지우면 다시 저장합니다."
            return
        }
        previous = state
        saved = state
    }

    private func read() -> ProjectViewState? {
        guard let data = defaults.data(forKey: key), data.count <= 32768,
              let state = try? JSONDecoder().decode(ProjectViewState.self, from: data), state.valid else { return nil }
        return state
    }

    func setEnabled(_ value: Bool) {
        if value && !defaults.bool(forKey: optIn) { defaults.removeObject(forKey: key) }
        defaults.set(value, forKey: optIn)
        enabled = value
        if !value { clear() }
    }

    func clear() {
        defaults.removeObject(forKey: key)
        if defaults.string(forKey: "resumeProjectID") == ExpertTarget.digest(path) {
            defaults.removeObject(forKey: "resumeProjectID")
            defaults.removeObject(forKey: "resumeProjectRoute")
        }
        previous = nil
        saved = nil
        notice = ""
    }

    func update(_ change: (inout ProjectViewState) -> Void) {
        guard enabled, defaults.bool(forKey: optIn), notice.isEmpty, let identity else { return }
        guard (saved == nil ? defaults.object(forKey: key) == nil : saved?.identity == identity && read()?.revision == saved?.revision) else {
            notice = "폴더 또는 저장된 화면이 바뀌어 덮어쓰지 않았습니다. 프로젝트를 다시 여세요."
            return
        }
        var state = saved ?? ProjectViewState(identity: identity)
        change(&state)
        guard state != saved, state.valid else { return }
        state.revision = UUID()
        state.updated = Date()
        guard let data = try? JSONEncoder().encode(state), data.count <= 32768 else { return }
        defaults.set(data, forKey: key)
        saved = state
    }

    private var entered = false
    func record(_ route: Int) {
        let initial = !entered
        entered = true
        guard ProjectSection.contains(route), route != ProjectSection.settings else { return }
        if initial, let prior = previous, saved?.revision == prior.revision,
           (prior.relatedRoute != nil && route == prior.route || prior.route == WorkPage.sprint.rawValue && route == 0) { return }
        update { $0.route = route; $0.relatedRoute = nil }
    }

    func recordSprint(_ store: SprintStore) {
        let task = store.data.tasks.first { $0.id == store.selectedTask && $0.project == path }
        let note = store.data.notes.first { $0.id == store.selectedNote && $0.project == path && $0.accessible }
        guard task != nil || note != nil else { return }
        update {
            $0.route = WorkPage.sprint.rawValue
            $0.relatedRoute = nil
            $0.sprintView = store.section.rawValue
            $0.task = task?.id
            $0.note = note?.id
        }
    }
}

struct ProjectHistory: View {
    @ObservedObject var memory: ProjectMemory
    @ObservedObject private var runs = ProjectRuns.shared
    @EnvironmentObject private var sprint: SprintStore
    let open: (Int) -> Void

    var body: some View {
        if !memory.notice.isEmpty {
            Section {
                WBNotice(memory.notice, symbol: "exclamationmark.triangle", tint: .orange)
                Button("이 프로젝트의 복원 기록 지우기", action: memory.clear)
            }
        } else if memory.enabled, let prior = memory.previous {
            let task = sprint.data.tasks.first { $0.id == prior.task && $0.project == memory.path }
            let note = sprint.data.notes.first { $0.id == prior.note && $0.project == memory.path && $0.accessible }
            let destination = prior.relatedRoute ?? prior.route
            let isSprint = destination == WorkPage.sprint.rawValue
            let gone = isSprint && task == nil && note == nil
            let description = [prior.route == 24 ? prior.section : nil,
                               prior.documents.isEmpty ? nil : "최근 문서 참조 \(prior.documents.count)개",
                               gone ? "이전 작업을 찾지 못해 건너뜁니다" : task.map { "스프린트 · \($0.status)" }]
                .compactMap { $0 }.joined(separator: " · ")
            Section {
                ProjectContextCard(title: pages[destination], detail: description, updated: prior.updated, resume: {
                    guard memory.enabled, memory.previous == prior else { return }
                    if isSprint {
                        let latest = sprint.data.tasks.first { $0.id == prior.task && $0.project == memory.path }
                        let accessible = sprint.data.notes.first { $0.id == prior.note && $0.project == memory.path && $0.accessible }
                        guard latest != nil || accessible != nil else { open(0); return }
                        sprint.selectedSprint = latest?.sprintID ?? accessible?.sprintID
                        sprint.selectedTask = latest?.id
                        sprint.selectedNote = accessible?.id
                        sprint.section = SprintSection(rawValue: prior.sprintView ?? "") ?? .today
                    }
                    open(destination)
                }, clear: memory.clear)
                if let run = runs.latest(memory.path) {
                    Label("현재 Mac의 빌드·테스트 · " + run.status, systemImage: run.running ? "play.circle" : "clock")
                }
            }
        }
    }
}
