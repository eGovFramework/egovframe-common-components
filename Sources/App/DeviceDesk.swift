import SwiftUI
import AppKit

struct DeskFolderAccess: Codable, Equatable {
    let uid, mode, dev: Int
    let inode: UInt64
    let rules: [String]
    var summary: String {
        let base = "소유자 UID \(uid) · 모드 \(String(mode, radix: 8)) · "
        return base + (rules.isEmpty ? "추가 ACL 없음" : rules.joined(separator: "\n"))
    }
}

struct DeskFolder: Codable, Equatable {
    let name, path: String
    let guest, readOnly, shared, sealed: Bool
    let acl: DeskFolderAccess?
    var summary: String {
        [shared ? "공유 중" : "공유 안 함", readOnly ? "읽기 전용" : "쓰기 허용", guest ? "게스트 허용" : "게스트 차단", sealed ? "암호화 필수" : "암호화 선택"].joined(separator: " · ")
    }
}

struct DeskMac: Decodable {
    let names, services: [String: String]
    let folders: [String: DeskFolder]
    let effective, undo, undoLabel: String
    let restricted: Bool
    let history, scope: [String]
}

struct DeskPhone: Decodable, Identifiable {
    let id, device, platform, route, title, status: String
    let ready, disconnectable: Bool
    var android: Bool { platform == "Android" }
    var label: String { "\(title) · \(device.prefix(6)) · \(route)" }
}

struct DeskMobile: Decodable {
    let rows: [DeskPhone]
    let warnings: [String]
    let adb, scrcpy: Bool
}

struct DeskResponse: Decodable {
    let message, path, detail: String?
    let info: DeskFolderAccess?
    let scope: [String]?
    let mac: DeskMac?
    let mobile: DeskMobile?
}

extension Encodable {
    fileprivate func deskJSON() throws -> Any {
        try JSONSerialization.jsonObject(with: JSONEncoder().encode(self))
    }
}

@MainActor final class DeviceDeskModel: ObservableObject {
    @Published var mac: DeskMac?
    @Published var mobile: DeskMobile?
    @Published var serviceDetail = ""
    @Published private(set) var inventoryRevision = 0
    private var inspectPending: String?
    private var mirroring: NSRunningApplication?
    private var launchingMirror = false
    @Published var busy = false
    @Published var notice = ""
    @Published var session = ""
    @Published var target = ""
    @Published var stopping = false
    private var refreshPending = false
    private var visible = false
    private var currentMobile = false
    private static var macRevision = 0
    private static var macRequests = 0
    nonisolated static let monitoringKey = "deviceDesk.monitorSharing"
    nonisolated static let lastCheckKey = "deviceDesk.lastSharingCheck"
    nonisolated static let checkFailedKey = "deviceDesk.sharingCheckFailed"

    static func monitorSharing() async {
        let defaults = UserDefaults.standard
        while !Task.isCancelled {
            if defaults.bool(forKey: monitoringKey), macRequests == 0,
               Date().timeIntervalSince1970 - defaults.double(forKey: lastCheckKey) >= 60 {
                let revision = macRevision
                do {
                    let reply = try await call(Self.payload(["action": "sharingScope"]))
                    if let scope = reply.scope, !Task.isCancelled, defaults.bool(forKey: monitoringKey), revision == macRevision {
                        await observe(scope, passive: true, notify: true)
                    }
                } catch {
                    if revision == macRevision { defaults.set(true, forKey: checkFailedKey) }
                }
            }
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
        }
    }

    private static func observe(_ scope: [String], passive: Bool, notify: Bool) async {
        let defaults = UserDefaults.standard
        let key = "deviceDesk.serviceScope.v2"
        let previous = defaults.stringArray(forKey: key).map { Set($0) }
        var current = Set(scope)
        if passive, let previous {
            // Background observations do not read folder ACLs. Keep their last
            // known baseline until the user explicitly visits the sharing page.
            current.formUnion(previous.lazy.filter { $0.hasPrefix("acl:") })
        }
        defaults.set(Date().timeIntervalSince1970, forKey: lastCheckKey)
        defaults.set(false, forKey: checkFailedKey)
        guard previous != current else { return }
        defaults.set(Array(current), forKey: key)
        if let previous, notify, !current.isSubset(of: previous) {
            await OperationsEvent.record(source: "sharing", key: "scope", title: "공유 활성화 또는 허용 범위 확대", urgent: true)
        }
    }

    func appear(mobile: Bool) {
        visible = true
        currentMobile = mobile
        serviceDetail = ""
        if !mobile { refresh() }
        if let mirroring, mirroring.isTerminated { mirrorEnded(mirroring) }
    }

    func leave() {
        visible = false
        inspectPending = nil
        stop()
    }

    func inspectAfterRefresh(_ key: String) {
        inspectPending = key
        if !busy { refresh() }
    }

    func refresh() {
        guard visible, session.isEmpty else { return }
        if busy { refreshPending = true; return }
        perform(["action": currentMobile ? "mobile" : "mac"], quiet: true)
    }

    private static func payload(_ request: [String: Any]) throws -> String {
        var request = request
        if let prior = request["prior"] as? DeskFolder { request["prior"] = try prior.deskJSON() }
        if let info = request["info"] as? DeskFolderAccess { request["info"] = try info.deskJSON() }
        return String(decoding: try JSONSerialization.data(withJSONObject: request), as: UTF8.self)
    }

    private nonisolated static func call(_ body: String) async throws -> DeskResponse {
        try await Task.detached(priority: .userInitiated) {
            let data = try queryData("device-desk", [], input: body)
            return try JSONDecoder().decode(DeskResponse.self, from: data)
        }.value
    }

    func perform(_ request: [String: Any], quiet: Bool = false, done: @escaping (DeskResponse) -> Void = { _ in }) {
        guard !busy, session.isEmpty else { return }
        let body: String
        do { body = try Self.payload(request) } catch { notice = error.localizedDescription; return }
        let action = request["action"] as? String ?? ""
        let observesMac = ["mac", "folder", "rename", "restore"].contains(action)
        if observesMac { Self.macRevision += 1; Self.macRequests += 1 }
        busy = true
        if !quiet { notice = "" }
        Task {
            defer {
                if observesMac { Self.macRequests -= 1 }
                busy = false
                if refreshPending { refreshPending = false; refresh() }
                else if let key = inspectPending, visible, !currentMobile {
                    inspectPending = nil
                    perform(["action": "service", "key": key], quiet: true)
                }
            }
            do {
                let result = try await Self.call(body)
                if let value = result.mac {
                    mac = value
                    await Self.observe(value.scope, passive: false, notify: action == "mac" || action == "rename")
                }
                if let detail = result.detail { serviceDetail = detail }
                if let value = result.mobile { mobile = value; inventoryRevision += 1 }
                if let message = result.message { notice = message }
                done(result)
            } catch {
                notice = error.localizedDescription
                if ["folder", "rename", "restore", "disconnect", "launch", "test", "push", "install", "connect"].contains(action) {
                    refreshPending = true
                }
                if action == "mobile" { mobile = nil; inventoryRevision += 1 }
                if action == "service" { serviceDetail = "" }
            }
        }
    }

    func startMirror(at url: URL) {
        guard session.isEmpty, !busy else { return }
        guard NSRunningApplication.runningApplications(withBundleIdentifier: "com.apple.ScreenContinuity").isEmpty else {
            notice = "이미 실행 중입니다. 기존 Apple 미러링을 먼저 종료하세요."; return
        }
        launchingMirror = true
        target = "iPhone 미러링 · 대상과 입력은 Apple에서 관리"
        session = UUID().uuidString
        notice = ""
        Task {
            do {
                let app = try await NSWorkspace.shared.openApplication(at: url, configuration: .init())
                launchingMirror = false
                mirroring = app
                if app.isTerminated { mirrorEnded(app) }
                else if stopping || !visible { stopMirror(app) }
            } catch {
                launchingMirror = false
                finishSession()
                notice = "Apple 미러링을 실행하지 못했습니다. 지원 조건을 확인하세요."
            }
        }
    }

    func mirrorEnded(_ app: NSRunningApplication) {
        guard app.processIdentifier == mirroring?.processIdentifier else { return }
        mirroring = nil
        finishSession()
        notice = "iPhone 미러링을 종료했습니다."
    }

    private func stopMirror(_ app: NSRunningApplication) {
        if app.isTerminated { mirrorEnded(app) }
        else if !app.terminate() {
            stopping = false
            notice = "미러링 앱에서 직접 종료해 주세요."
        }
    }

    private func finishSession() {
        target = ""
        session = ""
        stopping = false
    }

    func start(_ request: [String: Any], label: String) {
        guard session.isEmpty, !busy else { return }
        var request = request
        let token = UUID().uuidString
        request["token"] = token
        request["appPID"] = ProcessInfo.processInfo.processIdentifier
        let body: String
        do { body = try Self.payload(request) } catch { notice = error.localizedDescription; return }
        target = label
        session = token
        notice = ""
        Task {
            do { notice = try await Self.call(body).message ?? "" }
            catch { notice = error.localizedDescription }
            finishSession()
            refresh()
        }
    }

    func stop() {
        guard !session.isEmpty, !stopping else { return }
        stopping = true
        if launchingMirror { return }
        if let mirroring { stopMirror(mirroring); return }
        let token = session
        Task {
            do { _ = try await Self.call(Self.payload(["action": "stop", "token": token])) }
            catch {
                if session == token { stopping = false; notice = error.localizedDescription }
            }
        }
    }
}

struct DeviceDeskView: View {
    @StateObject private var model = DeviceDeskModel()
    @ViewState private var mobile = false
    @ViewState private var appeared = false
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Picker("분류", selection: $mobile) {
                    Text("macOS · 이름 및 공유").tag(false)
                    Text("모바일").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth: 360)
                    .disabled(!model.session.isEmpty || model.busy)
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                Button(mobile ? "연결 기기 조회" : "상태 다시 읽기") { model.refresh() }
                    .disabled(model.busy || !model.session.isEmpty)
            }
            if !model.notice.isEmpty {
                Text(model.notice).font(.callout).foregroundStyle(.secondary).textSelection(.enabled)
            }
            if !model.session.isEmpty {
                HStack {
                    Label("고정 대상 · " + model.target, systemImage: "lock.display")
                    Spacer()
                    Button(model.stopping ? "종료 요청 중" : "세션 종료", role: .destructive) { model.stop() }
                        .disabled(model.stopping)
                }
            }
            if mobile {
                DeviceDeskMobile(model: model)
            } else if let mac = model.mac {
                DeviceDeskMac(model: model, mac: mac)
            } else if !model.busy {
                ContentUnavailableView("상태를 읽지 못했습니다", systemImage: "desktopcomputer.trianglebadge.exclamationmark", description: Text("권한을 확인하고 다시 읽어 주세요."))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .onAppear { appeared = true; model.appear(mobile: mobile) }
        .onDisappear { appeared = false; model.leave() }
        .onChange(of: mobile) { _, value in model.notice = ""; model.appear(mobile: value) }
        .onReceive(NSWorkspace.shared.notificationCenter.publisher(for: NSWorkspace.didTerminateApplicationNotification)) { note in
            if let app = note.userInfo?[NSWorkspace.applicationUserInfoKey] as? NSRunningApplication {
                model.mirrorEnded(app)
            }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.willTerminateNotification)) { _ in model.leave() }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            if appeared && !mobile && !model.busy { model.refresh() }
        }
        .task(id: mobile) {
            guard !mobile else { return }
            while !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(45)) } catch { return }
                if !model.busy { model.refresh() }
            }
        }
    }
}

struct DeskSection<Content: View>: View {
    let title: String
    @ViewBuilder var content: () -> Content
    var body: some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 10, content: content)
                .frame(maxWidth: .infinity, alignment: .leading).padding(8)
        } label: { Text(title).font(.headline) }
    }
}
