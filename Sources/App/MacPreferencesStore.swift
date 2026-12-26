import AppKit
import Combine

@MainActor final class MacPreferencesStore: ObservableObject {
    static let shared = MacPreferencesStore()
    private let system = MacPreferencesSystem.shared
    @Published var selection = MacSetting.extensions
    @Published var focusRevision = 0
    var requestedHistory: UUID?
    @Published var requestedReview: MacChange?
    @Published private(set) var observations: [MacSetting: SettingObservation] = [:]
    @Published private(set) var history: [ChangeSet] = []
    @Published var notice = ""
    @Published var restart: Set<MacSetting> = []
    private var notificationTask: Task<Void, Never>?
    private let journal = URL.applicationSupportDirectory
        .appending(path: Bundle.main.bundleIdentifier ?? "MaruWorkbench", directoryHint: .isDirectory)
        .appending(path: "MacChanges", directoryHint: .isDirectory)

    private init() {
        system.onExpiry = { [weak self] in self?.observations[.awake] = MacPreferencesSystem.shared.observe(.awake) }
        do {
            let files = try FileManager.default.contentsOfDirectory(at: journal, includingPropertiesForKeys: nil)
            let decoder = JSONDecoder()
            for file in files where file.pathExtension == "json" {
                do {
                    let change = try decoder.decode(ChangeSet.self, from: Data(contentsOf: file))
                    history.append(change)
                } catch { notice = "변경 기록 일부를 읽을 수 없습니다." }
            }
            history.sort { ($0.changes.first?.checked ?? .distantPast) > ($1.changes.first?.checked ?? .distantPast) }
        } catch CocoaError.fileReadNoSuchFile { }
        catch { notice = "변경 기록을 열 수 없습니다. 저장 위치의 접근 권한을 확인하세요." }
    }

    func focus(_ setting: MacSetting) {
        selection = setting
        focusRevision += 1
    }

    func refresh() {
        observations = Dictionary(uniqueKeysWithValues: MacSetting.allCases.map { ($0, system.observe($0)) })
        notificationTask?.cancel()
        notificationTask = Task {
            let current = await system.notifications()
            if !Task.isCancelled { observations[.notifications] = current }
        }
    }

    func apply(_ proposed: ChangeSet) {
        guard !history.contains(where: { batch in
            batch.id == proposed.id || batch.changes.contains { past in
                proposed.changes.contains { next in
                    past.id == next.id || (past.result == .verified && next.restoring != nil && next.restoring == past.restoring)
                }
            }
        }) else {
            notice = "이미 검토한 요청입니다. 변경 기록에서 처리 결과를 확인하세요."
            return
        }
        var batch = proposed
        do {
            try FileManager.default.createDirectory(at: journal, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
            let file = journal.appending(path: batch.id.uuidString + ".json")
            try batch.apply(to: system) { value in
                try JSONEncoder().encode(value).write(to: file, options: .atomic)
            }
            let verified = batch.changes.filter { $0.result == .verified }
            for change in verified where change.setting.descriptor.restart != nil { restart.insert(change.setting) }
            notice = "\(batch.changes.count)개 중 \(verified.count)개 확인됨"
            for failure in batch.changes where failure.result != .verified {
                notice += "\n\(failure.setting.descriptor.title) · \(failure.result.rawValue) · 이전 \(failure.before.label)"
                if failure.result == .conflict || failure.result == .expired { notice += " · 다시 읽고 재검토하세요." }
                if case .success(let current) = system.read(failure.setting) {
                    notice += " · 현재 \(current.label) → 제안 \(failure.after.label)"
                }
            }
        } catch {
            notice = "기록 저장 실패로 중지했습니다. 적용 여부와 원래 값을 아래 변경 기록에서 확인하세요."
        }
        history.insert(batch, at: 0)
        refresh()
    }

    func restartApp(_ setting: MacSetting) {
        guard let title = setting.descriptor.restart, restart.contains(setting) else { return }
        let identifier = setting == .extensions ? "com.apple.finder" : "com.apple.dock"
        guard let core = FileManager.default.urls(for: .coreServiceDirectory, in: .systemDomainMask).first,
              let app = NSRunningApplication.runningApplications(withBundleIdentifier: identifier).first(where: {
                  $0.bundleURL?.standardizedFileURL.path == core.appendingPathComponent(title + ".app").path
              }), let url = app.bundleURL,
              app.terminate() else {
            notice = "\(title) 종료를 요청할 수 없습니다. 로그아웃 후 다시 로그인하면 반영됩니다."
            return
        }
        restart.remove(setting)
        notice = "\(title) 종료 요청을 보냈습니다."
        Task {
            for _ in 0..<25 {
                if app.isTerminated {
                    // Dock is relaunched by macOS; Finder may need an explicit launch.
                    if setting == .extensions {
                        do { _ = try await NSWorkspace.shared.openApplication(at: url, configuration: .init()) }
                        catch { notice = "Finder를 다시 열지 못했습니다. Dock에서 Finder를 여세요." }
                    }
                    return
                }
                try? await Task.sleep(for: .milliseconds(200))
            }
            notice = "\(title) 종료를 확인하지 못했습니다. 로그아웃 후 다시 로그인하면 반영됩니다."
        }
    }
}
