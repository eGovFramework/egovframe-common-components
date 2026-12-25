import SwiftUI
import Combine

struct ProjectCommandResult: Decodable, Sendable {
    let status, command: String
    let code: Int
    let seconds: Double
}

// Only the application owns approved work. View lifetimes must not control it.
@MainActor final class ProjectRuns: ObservableObject {
    static let shared = ProjectRuns()
    struct Run: Identifiable {
        let path, command: String
        let started = Date()
        var outcome: Result<ProjectCommandResult, Error>?
        var id: String { path }
        var running: Bool { outcome == nil }
        var status: String {
            switch outcome {
            case .none: return "실행 중"
            case .success(let result): return result.status
            case .failure: return "실행 오류"
            }
        }
    }
    @Published private(set) var entries: [Run] = []

    func latest(_ path: String) -> Run? { entries.first { $0.path == path } }

    @discardableResult func start(_ path: String, command: String,
        execute: @escaping @Sendable () throws -> ProjectCommandResult) -> Task<Void, Never>? {
        guard latest(path)?.running != true else { return nil }
        entries.removeAll { $0.path == path }
        entries.insert(Run(path: path, command: command), at: 0)
        return Task {
            let result = await Task.detached(priority: .userInitiated, operation: execute).result
            guard let index = entries.firstIndex(where: { $0.path == path }) else { return }
            entries[index].outcome = result
            // Bound only completed history; never evict a running project.
            if entries.count > 20, entries.lazy.filter({ !$0.running }).count > 20,
               let last = entries.lastIndex(where: { !$0.running }) {
                entries.remove(at: last)
            }
        }
    }

    func clearCompleted() { entries.removeAll { !$0.running } }
}

struct ActivityButton: View {
    @ObservedObject private var runs = ProjectRuns.shared
    @ViewState private var presented = false
    @ViewState private var background = [String: Int]()
    let open: (Int, String?) -> Void
    @ObservedObject var ops: Operations

    var body: some View {
        let count = runs.entries.filter(\.running).count + background.values.reduce(0, +)
        Button { presented.toggle() } label: {
            HStack(spacing: 4) {
                Image(systemName: count == 0 ? "list.bullet.rectangle" : "waveform.path.ecg")
                if count > 0 { Text("\(count)").monospacedDigit() }
            }
        }
        .accessibilityLabel("작업 목록 · 진행 중 \(count)개")
        .help("작업 목록 (⇧⌘J)").keyboardShortcut("j", modifiers: [.command, .shift])
        .onAppear { background = PerformanceMonitor.shared.activeCommands }
        .onReceive(NotificationCenter.default.publisher(for: PerformanceMonitor.changed).receive(on: RunLoop.main)) { _ in
            let next = PerformanceMonitor.shared.activeCommands
            if next != background { background = next }
        }
        .popover(isPresented: $presented, arrowEdge: .bottom) {
            VStack(alignment: .leading, spacing: 12) {
                HStack {
                    Text("작업 목록").font(.headline)
                    Spacer()
                    Button("완료 기록 지우기") { runs.clearCompleted() }
                        .disabled(!runs.entries.contains { !$0.running })
                    Button("닫기") { presented = false }.keyboardShortcut(.cancelAction)
                }
                if background.isEmpty && runs.entries.isEmpty {
                    ContentUnavailableView("진행 중인 작업이 없습니다", systemImage: "checkmark.circle",
                        description: Text("이 Mac에서 실행 중인 명령과 프로젝트별 최근 빌드·테스트가 표시됩니다."))
                } else {
                    List {
                        if !runs.entries.isEmpty {
                            Section("프로젝트별 최근 빌드 및 테스트") {
                                ForEach(runs.entries) { run in
                                    Button {
                                        presented = false
                                        open(ProjectSection.tests, run.path)
                                    } label: {
                                        HStack {
                                            VStack(alignment: .leading, spacing: 3) {
                                                Text(verbatim: URL(fileURLWithPath: run.path).lastPathComponent).bold()
                                                Text(verbatim: run.command).font(.callout.monospaced())
                                                Text(verbatim: run.path).font(.caption).foregroundStyle(.secondary)
                                                    .lineLimit(1).truncationMode(.middle).help(run.path)
                                            }
                                            Spacer()
                                            VStack(alignment: .trailing) {
                                                Text(run.status).fixedSize()
                                                Text(run.started, style: .time).font(.caption).foregroundStyle(.secondary)
                                            }
                                            Image(systemName: "chevron.right").foregroundStyle(.secondary)
                                        }.contentShape(Rectangle()).padding(.vertical, 3)
                                    }.buttonStyle(.plain).help("프로젝트의 빌드 및 테스트 열기")
                                }
                            }
                        }
                        if !background.isEmpty {
                            Section("실행 중인 백그라운드 명령") {
                                ForEach(background.keys.sorted(), id: \.self) { name in
                                    if name == "ops", let route = ops.runningRoute {
                                        Button {
                                            presented = false
                                            open(route, nil)
                                        } label: {
                                            HStack {
                                                Text(pages[route])
                                                Spacer()
                                                if ops.total > 0 { Text("\(ops.completed) / \(ops.total)개 완료") }
                                                else { Text("진행 중") }
                                                Image(systemName: "chevron.right")
                                            }.contentShape(Rectangle())
                                        }.buttonStyle(.plain)
                                    } else { LabeledContent(name, value: "\(background[name] ?? 0)개") }
                                }
                            }
                        }
                    }
                }
                Text("목록을 닫거나 화면을 옮겨도 실행은 계속됩니다. 기록은 앱을 종료하면 사라집니다.")
                    .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }.padding(16).frame(width: 414, height: 356)
        }
    }
}
