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
    let ready: Bool
    var android: Bool { platform == "Android" }
    var label: String { "\(title) · \(device.prefix(6)) · \(route)" }
}

struct DeskMobile: Decodable {
    let rows: [DeskPhone]
    let adb, scrcpy: Bool
}

struct DeskResponse: Decodable {
    let message, path, detail: String?
    let info: DeskFolderAccess?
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
    @Published var busy = false
    @Published var notice = ""
    @Published var session = ""
    @Published var target = ""
    @Published var stopping = false
    private var refreshPending = false
    private var visible = false
    private var currentMobile = false
    private var previousScope: Set<String>?

    func appear(mobile: Bool) {
        visible = true
        currentMobile = mobile
        if !mobile { refresh() }
    }

    func leave() {
        visible = false
        stop()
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
        busy = true
        if !quiet { notice = "" }
        Task {
            defer {
                busy = false
                if refreshPending { refreshPending = false; refresh() }
            }
            do {
                let result = try await Self.call(body)
                if let value = result.mac {
                    mac = value
                    let scope = Set(value.scope)
                    let defaults = UserDefaults.standard
                    let key = "deviceDesk.serviceScope.v1"
                    let previous = previousScope ?? defaults.stringArray(forKey: key).map { Set($0) }
                    if previous != scope {
                        previousScope = scope
                        defaults.set(value.scope, forKey: key)
                        if let previous, !scope.isSubset(of: previous), action == "mac" || action == "rename" {
                            await OperationsEvent.record(source: "sharing", key: "scope", title: "공유 활성화 또는 허용 범위 확대", urgent: true)
                        }
                    }
                }
                if let value = result.mobile { mobile = value }
                if let message = result.message { notice = message }
                done(result)
            } catch {
                notice = error.localizedDescription
                if ["folder", "rename", "restore"].contains(action) { refreshPending = true }
            }
        }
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
            target = ""
            session = ""
            stopping = false
            refresh()
        }
    }

    func stop() {
        guard !session.isEmpty, !stopping else { return }
        stopping = true
        let token = session
        Task {
            do { _ = try await Self.call(Self.payload(["action": "stop", "token": token])) }
            catch { stopping = false; notice = error.localizedDescription }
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
