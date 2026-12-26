import SwiftUI

// These are device-local observations, never authority to run commands or send input.
struct SprintWorkspaceLink: Codable, Equatable, Identifiable, Sendable {
    var id = UUID()
    let taskID: UUID
    let project: String
    let kind: String
    let key: String
    var revision: String
    var label: String
    var path = ""
    var updated = Date()
    var noteID: UUID?

    struct Target: Hashable {
        let taskID: UUID
        let kind, key: String
    }
    var target: Target { Target(taskID: taskID, kind: kind, key: key) }
}

extension SprintData {
    func links(for task: SprintTask) -> [SprintWorkspaceLink] {
        workspaceLinks?.filter { $0.taskID == task.id && $0.project == task.project } ?? []
    }

    mutating func linkWorkspace(_ link: SprintWorkspaceLink) throws {
        guard let task = tasks.first(where: { $0.id == link.taskID }), !task.project.isEmpty,
              task.project == link.project, !link.key.isEmpty, ["source", "tree", "run"].contains(link.kind),
              link.noteID.map(task.sourceIDs.contains) ?? true else {
            throw SprintIssue("작업과 프로젝트 또는 연결 대상이 변경됐습니다. 다시 선택하세요.")
        }
        if let index = workspaceLinks?.firstIndex(where: { $0.target == link.target }), let old = workspaceLinks?[index] {
            guard old.project == link.project else { throw SprintIssue("이전 프로젝트의 연결을 먼저 확인하세요.") }
            var revised = link
            revised.id = old.id
            workspaceLinks?[index] = revised
        } else if workspaceLinks == nil { workspaceLinks = [link] }
        else { workspaceLinks?.append(link) }
    }

    mutating func unlinkWorkspace(_ id: UUID) {
        workspaceLinks?.removeAll { $0.id == id }
        if workspaceLinks?.isEmpty == true { workspaceLinks = nil }
    }

    // Retain local links through reversible trash, but not a purge, reassignment, or removed note.
    mutating func pruneWorkspaceLinks() {
        guard workspaceLinks != nil else { return }
        var owners = [UUID: SprintTask]()
        for task in trash.lazy.flatMap(\.tasks) { owners[task.id] = task }
        for task in tasks { owners[task.id] = task }
        func obsolete(_ link: SprintWorkspaceLink) -> Bool {
            guard let task = owners[link.taskID], task.project == link.project else { return true }
            return link.noteID.map { !task.sourceIDs.contains($0) } ?? false
        }
        if workspaceLinks?.contains(where: obsolete) == true { workspaceLinks?.removeAll(where: obsolete) }
        if workspaceLinks?.isEmpty == true { workspaceLinks = nil }
    }
}

struct SprintWorkspaceSettings: View {
    @AppStorage("workspaceSpacesEnabled") private var spaces = true
    @AppStorage("workspaceSourcesEnabled") private var sources = true
    @AppStorage("workspaceTreesEnabled") private var trees = true
    @AppStorage("workspaceTimelineEnabled") private var timeline = true

    var body: some View {
        Section("작업 공간 연결 설정") {
            Toggle("Herdr 공간과 창 이동", isOn: $spaces)
            Toggle("작업 및 TODO 연결", isOn: $sources)
            Toggle("워크트리와 관련 코드", isOn: $trees)
            Toggle("협업 실행 기록과 완료 검토", isOn: $timeline)
            Text("이 Mac에서만 적용됩니다. 꺼도 연결 기록과 삭제 보호는 유지되며 실행 중인 세션은 종료되지 않습니다.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

struct SprintWorkspaceDetail: View {
    @ObservedObject var store: SprintStore
    let task: SprintTask
    @AppStorage("workspaceSourcesEnabled") private var sources = true
    @AppStorage("workspaceTreesEnabled") private var trees = true
    @AppStorage("workspaceTimelineEnabled") private var timeline = true

    var body: some View {
        if sources { SprintSourceLinks(store: store, task: task) }
        if trees { SprintTreeLinks(store: store, task: task) }
        if timeline { SprintRunLinks(store: store, task: task) }
    }
}
