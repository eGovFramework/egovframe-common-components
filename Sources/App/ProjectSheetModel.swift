import AppKit
import SwiftUI

private struct ProjectSheetFocus: FocusedValueKey {
    typealias Value = ProjectSheetModel
}

extension FocusedValues {
    var projectSheet: ProjectSheetModel? {
        get { self[ProjectSheetFocus.self] }
        set { self[ProjectSheetFocus.self] = newValue }
    }
}

extension SheetCandidate {
    var folder: String {
        modulePath == "." ? projectPath : URL(fileURLWithPath: projectPath).appendingPathComponent(modulePath).path
    }
    var title: String {
        let project = URL(fileURLWithPath: projectPath).lastPathComponent
        return modulePath == "." ? project : project + " / " + modulePath
    }
    func matches(_ run: SheetRun) -> Bool { projectId == run.projectId && moduleId == run.moduleId }
}

struct SheetBookmark: Codable, Identifiable {
    let projectPath, modulePath, projectId, moduleId: String
    let saved: Date
    var id: String { moduleId }
    var folder: String { modulePath == "." ? projectPath : projectPath + "/" + modulePath }
    init(_ candidate: SheetCandidate) {
        projectPath = candidate.projectPath
        modulePath = candidate.modulePath
        projectId = candidate.projectId
        moduleId = candidate.moduleId
        saved = Date()
    }
}

@MainActor final class ProjectSheetModel: ObservableObject {
    enum Step {
        case idle, checking, checked(SheetPreparation), planning, review(SheetPlan), error(String)
    }

    @Published private(set) var selection: SheetCandidate?
    @Published private(set) var choices: SheetInventory?
    @Published private(set) var scanning = false
    @Published private(set) var step: Step = .idle
    @Published private(set) var bookmarks: [SheetBookmark] = []
    @Published private(set) var previous: SheetRun?
    @Published private(set) var run: SheetRun?
    @Published private(set) var runTarget: SheetCandidate?
    @Published private(set) var submitting = false
    @Published private(set) var reconciling = false
    @Published private(set) var statusError: String?
    @Published private(set) var cancelling = false

    private let defaults: UserDefaults
    private let makeClient: () -> SheetClient
    private static let retention: TimeInterval = 30 * 24 * 60 * 60
    private let savedKey = "projectSheet.remembered"
    private let pendingKey = "projectSheet.unconfirmedRun"
    private var session: SheetClient?
    private var control: Task<Void, Never>?
    private var expiry: Task<Void, Never>?
    private var foreground = false
    private var selectionId = ""
    private var pendingId: String? {
        get { defaults.string(forKey: pendingKey) }
        set { defaults.set(newValue, forKey: pendingKey) }
    }

    init(defaults: UserDefaults = .standard, makeClient: @escaping () -> SheetClient = { SheetClient() }) {
        self.defaults = defaults
        self.makeClient = makeClient
        if let data = defaults.data(forKey: savedKey),
           let items = try? JSONDecoder().decode([SheetBookmark].self, from: data) {
            bookmarks = items.filter { (0..<Self.retention).contains(-$0.saved.timeIntervalSinceNow) }
            if items.count != bookmarks.count { saveBookmarks() }
        }
    }

    var occupied: Bool {
        submitting || reconciling || statusError != nil || run?.terminationConfirmed == false
    }
    var currentRun: SheetRun? {
        guard let run, selection?.matches(run) == true, runTarget != nil else { return nil }
        return run
    }
    private func saveBookmarks() {
        if bookmarks.isEmpty { defaults.removeObject(forKey: savedKey) }
        else { defaults.set(try? JSONEncoder().encode(bookmarks), forKey: savedKey) }
    }

    func remember(_ item: SheetCandidate) {
        bookmarks.removeAll { $0.moduleId == item.moduleId || $0.folder == item.folder }
        bookmarks.insert(SheetBookmark(item), at: 0)
        bookmarks = Array(bookmarks.prefix(12))
        saveBookmarks()
    }

    func forget(_ item: SheetBookmark) {
        bookmarks.removeAll { $0.moduleId == item.moduleId }
        saveBookmarks()
        if selection?.moduleId == item.moduleId && !submitting {
            discardReview()
            selection = nil
            previous = nil
        }
    }

    func appear() {
        foreground = true
        if !submitting { refreshStatus() }
    }

    func disappear() {
        foreground = false
        discardReview()
        control?.cancel()
        control = nil
        cancelling = false
    }

    func chooseFolder() {
        guard !submitting else { return }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = false
        panel.allowsMultipleSelection = false
        panel.resolvesAliases = false
        if let selection {
            panel.directoryURL = URL(fileURLWithPath: selection.projectPath, isDirectory: true)
        } else {
            let projects = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Developer", isDirectory: true)
            if FileManager.default.isReadableFile(atPath: projects.path) { panel.directoryURL = projects }
        }
        panel.message = "선택한 프로젝트 안에서 모듈을 찾습니다. 코드를 실행하지 않습니다."
        panel.prompt = "프로젝트 열기"
        if panel.runModal() == .OK, let url = panel.url { inventory(url.path) }
    }

    // The object identity is the request generation: A → B → A cannot revive a stale response.
    func discardReview() {
        expiry?.cancel()
        expiry = nil
        session?.close()
        session = nil
        choices = nil
        scanning = false
        step = .idle
    }

    func inventory(_ root: String, reopening bookmark: SheetBookmark? = nil) {
        guard !submitting else { return }
        discardReview()
        let client = makeClient()
        session = client
        scanning = true
        Task {
            defer { client.close() }
            do {
                let report = try await client.inventory(root: root)
                guard client === session else { return }
                session = nil
                scanning = false
                if let bookmark {
                    guard let item = report.candidates.first(where: {
                        $0.projectId == bookmark.projectId && $0.moduleId == bookmark.moduleId &&
                        $0.projectPath == bookmark.projectPath && $0.modulePath == bookmark.modulePath
                    }) else {
                        step = .error("기억한 폴더가 바뀌었거나 접근할 수 없습니다. 프로젝트를 다시 선택하세요.")
                        return
                    }
                    choose(item)
                    remember(item)
                } else {
                    choices = report
                }
            } catch {
                guard client === session else { return }
                discardReview()
                step = .error(error.localizedDescription)
            }
        }
    }

    func choose(_ item: SheetCandidate) {
        guard !submitting else { return }
        discardReview()
        selection = item
        selectionId = UUID().uuidString.lowercased()
        previous = nil
        if let run, run.terminationConfirmed {
            if item.matches(run) { previous = run }
            self.run = nil
            runTarget = nil
        }
    }

    func prepare() {
        guard let target = selection, !submitting, currentRun?.terminationConfirmed != false else { return }
        discardReview()
        if let run, run.terminationConfirmed {
            if target.matches(run) { previous = run }
            self.run = nil
            runTarget = nil
        }
        let client = makeClient()
        let id = selectionId
        session = client
        step = .checking
        Task {
            do {
                let report = try await client.prepare(projectPath: target.projectPath, modulePath: target.modulePath, selectionId: id)
                guard session === client else { return }
                guard report.selectionId == id, report.projectId == target.projectId, report.moduleId == target.moduleId else {
                    discardReview()
                    selection = nil
                    previous = nil
                    step = .error("폴더가 교체되었습니다. 실제 위치를 다시 선택하세요.")
                    return
                }
                step = .checked(report)
                if let last = report.latestRunId, last != previous?.runId {
                    let reader = makeClient()
                    defer { reader.close() }
                    let prior = try await reader.status(runId: last)
                    if client === session, let prior, target.matches(prior), prior.terminationConfirmed { previous = prior }
                }
            } catch {
                guard client === session else { return }
                discardReview()
                step = .error(error.localizedDescription)
            }
        }
    }

    func review() {
        guard case .checked(let report) = step, report.readiness == "ready", let revision = report.targetRevision,
              let client = session, !occupied else { return }
        step = .planning
        let started = ContinuousClock.now
        Task { [self] in
            do {
                let plan = try await client.plan(selectionId: report.selectionId, targetRevision: revision)
                guard session === client else { return }
                guard plan.selectionId == selectionId, plan.targetRevision == revision,
                      plan.cwd == selection?.folder, !plan.argv.isEmpty, !occupied else {
                    discardReview()
                    step = .error("선택한 대상이나 실행 상태가 바뀌었습니다. 다시 확인하세요.")
                    return
                }
                step = .review(plan)
                expiry = Task { [weak self] in
                    do { try await Task.sleep(until: started.advanced(by: .seconds(plan.approvalTtlSeconds)), clock: .continuous) }
                    catch { return }
                    guard let self, client === self.session else { return }
                    self.discardReview()
                    self.step = .error("검토 시간이 지났습니다. 실행하지 않았습니다. 준비부터 다시 확인하세요.")
                }
            } catch {
                guard session === client else { return }
                discardReview()
                step = .error(error.localizedDescription)
            }
        }
    }

    // Transfer ownership before yielding. Closing this window cannot revoke a submitted run.
    func approve(_ planId: String) {
        guard case .review(let plan) = step, plan.planId == planId, !occupied,
              let target = selection, let client = session else { return }
        session = nil
        discardReview()
        submitting = true
        let id = UUID().uuidString.lowercased()
        pendingId = id
        runTarget = target
        Task {
            defer { client.close() }
            do {
                let accepted = try await client.execute(plan: plan, runId: id)
                submitting = false
                guard accepted.runId == id, accepted.planId == planId, target.matches(accepted),
                      accepted.targetRevision == plan.targetRevision else {
                    refreshStatus()
                    return
                }
                receive(accepted)
                if !accepted.terminationConfirmed && foreground { refreshStatus() }
            } catch {
                submitting = false
                // A lost response is not evidence that the command did not start.
                if let failure = error as? SheetClientError, Self.definiteRejection.contains(failure.code) {
                    pendingId = failure.runId
                    runTarget = nil
                    step = .error(failure.localizedDescription)
                }
                refreshStatus()
            }
        }
    }

    private static let definiteRejection: Set<String> = [
        "TARGET_CHANGED", "NOT_READY", "PLAN_INVALID", "APPROVAL_EXPIRED", "ACCESS_DENIED",
        "OUT_OF_SCOPE", "SELECTION_CHANGED", "RUN_BUSY", "PLAN_CONSUMED", "RUN_ID_CONFLICT"
    ]

    private func receive(_ receipt: SheetRun) {
        run = receipt
        if runTarget?.matches(receipt) != true { runTarget = nil }
        pendingId = receipt.terminationConfirmed ? nil : receipt.runId
        statusError = nil
        reconciling = false
    }

    func refreshStatus(cancel: Bool = false) {
        guard !submitting else { return }
        control?.cancel()
        let id = pendingId
        cancelling = cancel
        reconciling = true
        control = Task {
            let client = makeClient()
            defer {
                client.close()
                if !Task.isCancelled { cancelling = false; reconciling = false }
            }
            do {
                var receipt: SheetRun?
                if cancel, let id { receipt = try await client.cancel(runId: id) }
                else {
                    do { receipt = try await client.status(runId: id) }
                    catch let failure as SheetClientError where id != nil && failure.code == "RUN_NOT_FOUND" {
                        receipt = try await client.status(runId: nil)
                        if receipt == nil, !Task.isCancelled {
                            pendingId = nil
                            runTarget = nil
                            step = .error("이전 요청의 결과를 확인할 수 없습니다. 활성 기록이 없습니다. 변경된 파일을 확인하세요.")
                        }
                    }
                }
                guard !Task.isCancelled else { return }
                statusError = nil
                while let value = receipt {
                    receive(value)
                    if value.terminationConfirmed || value.phase == "unresolved" || !foreground { break }
                    try await Task.sleep(for: .milliseconds(650))
                    receipt = try await client.status(runId: value.runId)
                    guard !Task.isCancelled else { return }
                }
            } catch {
                guard !Task.isCancelled else { return }
                statusError = error.localizedDescription
            }
        }
    }
}
