import ServiceManagement
import SwiftUI

// The agent runs the signed app executable without opening a window. It uses
// the same Keychain identity as the foreground sender, never a token in a plist.
enum IncidentMonitor {
    static let service = SMAppService.agent(plistName: "local.maru.workbench.incidents.plist")
    static var installed: Bool {
        let home = FileManager.default.homeDirectoryForCurrentUser
        return Bundle.main.bundleIdentifier == "local.maru.workbench" &&
            Bundle.main.bundleURL.standardizedFileURL.path == home.appendingPathComponent("Applications/MARU WorkBench.app").path
    }

    @MainActor static func runAgent() -> Never {
        guard installed, service.status == .enabled else { exit(2) }
        NSApplication.shared.setActivationPolicy(.prohibited)
        Task { @MainActor in
            do { try await collect(background: true); exit(0) }
            catch { exit(1) }
        }
        dispatchMain()
    }

    @MainActor static func collect(background: Bool) async throws {
        let folder = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MARU WorkBench/observations")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true,
                                                attributes: [.posixPermissions: 0o700])
        // Keep one sender through read, publish and receipt, including app relaunch.
        let fd = open(folder.path, O_RDONLY | O_DIRECTORY | O_NOFOLLOW | O_CLOEXEC)
        guard fd >= 0 else { throw SprintIssue("사건함 폴더를 열 수 없습니다.") }
        defer { close(fd) }
        guard flock(fd, LOCK_EX | LOCK_NB) == 0 else {
            if errno == EWOULDBLOCK { return }
            throw SprintIssue("사건함 수집 잠금 실패")
        }
        let channel = NotificationChannel.shared
        var routes = [String]()
        if channel.local { routes.append("local") }
        if channel.mode == "발행" || channel.mode == "양방향" { routes.append("ntfy") }
        let result = try await OperationsEvent.request("tick", ["background": background, "routes": routes])
        if let batches = result.deliveries, !batches.isEmpty {
            try await channel.deliver(batches, routes: routes, background: background)
        }
    }
}

struct IncidentMonitorSettings: View {
    let heartbeat: String?
    let deferred: Int
    let review: () -> Void
    @Environment(\.scenePhase) private var phase
    @ViewState private var status = SMAppService.Status.notRegistered
    @ViewState private var approving = false
    @ViewState private var changing = false
    @ViewState private var error = ""

    var body: some View {
        Section("앱 종료 후 로그 수집") {
            Text("로그인 중 매분 등록한 파일을 확인하고 저장한 알림 설정에 따라 건수만 보냅니다. 절전·로그아웃 중에는 중단됩니다. ntfy 구독과 공개 공지 조회는 앱을 열어야 합니다.")
                .font(.callout).foregroundStyle(.secondary)
            if IncidentMonitor.installed {
                HStack {
                    switch status {
                    case .enabled: Label("등록됨", systemImage: "checkmark.circle")
                    case .requiresApproval:
                        Button("시스템 설정에서 허용") { SMAppService.openSystemSettingsLoginItems() }
                    case .notFound: Text("설치 파일 확인 필요")
                    default: Text("꺼짐")
                    }
                    Spacer()
                    if status == .enabled || status == .requiresApproval {
                        Button("예약 해제") { update(false) }
                    } else {
                        Button("수집 예약…") { approving = true }.disabled(status == .notFound)
                    }
                }.disabled(changing)
            } else { Text("예약은 사용자 응용 프로그램 폴더의 정식 앱에서 관리하세요.").foregroundStyle(.secondary) }
            if let heartbeat { Text(heartbeat).font(.callout) }
            if deferred > 0 {
                Text("전달 보류 \(deferred)건 · 알림 권한과 토픽 인증을 확인하세요. 응답이 유실된 경우 이미 도착했을 수 있습니다.").foregroundStyle(.orange)
                Button("보류된 알림 복구 검토…", action: review)
            }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
        }
        .onAppear { refresh() }
        .onChange(of: phase) { _, next in if next == .active { refresh() } }
        .confirmationDialog("앱을 닫아도 등록한 로그를 수집할까요?", isPresented: $approving, titleVisibility: .visible) {
            Button("이 Mac에 예약 등록") { update(true) }
        } message: { Text("로그인 상태에서 실행합니다. 알림을 켰다면 macOS 및 설정한 ntfy 토픽에 건수만 전달합니다. 앱을 옮기거나 제거하기 전에 예약을 해제하세요.") }
    }

    private func refresh() {
        if IncidentMonitor.installed { status = IncidentMonitor.service.status }
    }

    private func update(_ enabled: Bool) {
        changing = true
        error = ""
        Task {
            defer { changing = false; refresh() }
            do {
                if enabled { try IncidentMonitor.service.register() }
                else { try await IncidentMonitor.service.unregister() }
            } catch { self.error = error.localizedDescription }
        }
    }
}
