import SwiftUI

/// A shared entry point from project details, machine settings and the main workspaces.
struct WorkbenchFlow: View {
    @ObservedObject var model: Model
    @ObservedObject var expert: ExpertSession
    @ObservedObject var sprint: SprintStore
    @ObservedObject private var library = KnowledgeStore.shared
    @ViewState private var shown = false

    private func go(_ route: Int) {
        shown = false
        model.navigate(route)
    }

    private func link(_ title: String, _ detail: String, _ icon: String, _ tint: Color, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack(spacing: 10) {
                WBIcon(icon, tint: tint)
                VStack(alignment: .leading, spacing: 3) {
                    Text(title).font(.headline)
                    Text(verbatim: detail).font(.callout).foregroundStyle(.secondary).lineLimit(2).truncationMode(.middle)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.secondary)
            }.padding(8).contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityElement(children: .combine)
    }

    var body: some View {
        Button("작업 흐름", systemImage: "point.3.connected.trianglepath.dotted") { shown.toggle() }
            .keyboardShortcut("j", modifiers: [.command, .option]).help("진단, 근거와 후속 작업 (⌥⌘J)")
            .popover(isPresented: $shown) {
                VStack(alignment: .leading, spacing: 6) {
                    HStack {
                        Text("작업 흐름").font(.title3.bold())
                        Spacer(); Button("닫기") { shown = false }.keyboardShortcut(.cancelAction)
                    }.padding(.horizontal, 8)
                    if let path = model.projectPath {
                        link(URL(fileURLWithPath: path).lastPathComponent, "프로젝트로 돌아가기", "folder", .indigo) { go(0) }
                    }
                    Divider()
                    link("전문가 진단", "검사 대상과 규칙 검토", "checkmark.seal", .green) { go(WorkPage.expert.rawValue) }
                    link("근거 찾기", library.enabled ? "연결된 폴더 \(library.connected.count)개 · 바구니 \(library.evidence.count)개" : "지식관리 꺼짐", "books.vertical", .teal) {
                        go(library.enabled ? WorkPage.knowledgeSearch.rawValue : WorkPage.knowledgeSources.rawValue)
                    }
                    link("스프린트", "일정과 작업 · 검토 대기 \(sprint.data.proposals.lazy.filter(\.pending).count)건", "calendar", .blue) {
                        sprint.section = .schedule; go(WorkPage.sprint.rawValue)
                    }
                    let projectID = model.projectPath.map(ExpertTarget.digest)
                    if let last = expert.archive.reports.last(where: { projectID == nil || $0.target.projectID == projectID }) {
                        Divider()
                        link("판정 기록 · " + last.verdict.rawValue, last.target.project + " · " + last.target.domain.rawValue + " · " + last.date.formatted(), "clock.arrow.circlepath", last.verdict.style.1) {
                            expert.historySelection = last.id; go(WorkPage.expertHistory.rawValue)
                        }
                        ForEach(last.findings) { finding in
                            if let id = sprint.data.expertTaskID(reportID: last.id, ruleID: finding.id), let task = sprint.data.tasks.first(where: { $0.id == id }) {
                                link(task.title, task.status + " · " + finding.rule.title, "checklist", .blue) {
                                    sprint.selectedSprint = task.sprintID; sprint.selectedTask = task.id; sprint.section = .schedule
                                    go(WorkPage.sprint.rawValue)
                                }
                            }
                        }
                    }
                }.padding(12).frame(width: 350)
                .onAppear { expert.reload(); sprint.reload() }
            }
    }
}
