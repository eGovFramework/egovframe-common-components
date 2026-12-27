import SwiftUI
import UserNotifications
import Security
import LocalAuthentication
import CryptoKit

struct RenewalWorkspace: View {
    let page: WorkPage
    @ObservedObject var sprint: SprintStore
    let project: String?

    @ViewBuilder var body: some View {
        switch page {
        case .bookPress: BookPressView()
        case .circuitLab: CircuitLabView()
        case .volumeDesk: VolumeDeskView()
        case .deviceDesk: DeviceDeskView()
        case .teamRun: TeamRunView()
        case .visualReview: VisualWorkshop(project: project)
        default: OperationsBoard(page: page, sprint: sprint)
        }
    }
}

struct OperationItem: Decodable, Identifiable {
    let id, title, status, detail: String
    let warning: Bool
    let url, revision: String?
    let count: Int?
    var recoveryTicket: String?
    struct Patch: Decodable {
        var verdict = "근거 부족", product = "", version = "", response = "미정", note = "", proof = ""
    }
    var patch: Patch?
}

struct OperationResult: Decodable {
    struct Publisher: Decodable, Identifiable {
        let id, result: String
        let automatic, watch: Bool
    }
    let rows: [OperationItem]
    let message: String
    let assets: [OperationItem]?
    let sources: [Publisher]?
    let deliveries: [String:[OperationItem]]?
    let heartbeat: String?
    let deferred: Int?
}

enum OperationsEvent {
    static func deliveryReceipt(_ rows: [OperationItem], route: String, routes: [String]) -> [String: Any] {
        var counts = [String: Int]()
        var tickets = [String: String]()
        for row in rows {
            counts[row.id] = row.count ?? 0
            tickets[row.id] = row.recoveryTicket
        }
        return ["route": route, "routes": routes, "counts": counts, "recoveryTickets": tickets]
    }

    static func request(_ action: String, _ args: [String: Any] = [:]) async throws -> OperationResult {
        let payload = String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self)
        return try await Task.detached(priority: .utility) {
            let data = try queryData("operations-feed", [action], input: payload)
            return try JSONDecoder().decode(OperationResult.self, from: data)
        }.value
    }

    static func record(source: String, key: String, title: String, urgent: Bool) async {
        do {
            _ = try await request("record", ["source": source, "key": key, "title": title, "urgent": urgent])
        } catch {
            await MainActor.run { NotificationChannel.shared.status = "사건 저장 실패 · 저장 공간과 접근 권한을 확인하세요." }
        }
    }

    @MainActor static func runScheduled(_ sprint: SprintStore) async {
        async let monitoring: Void = monitor()
        async let storage: Void = scheduleStorage(sprint)
        async let sharing: Void = DeviceDeskModel.monitorSharing()
        _ = await (monitoring, storage, sharing)
    }

    @MainActor private static func scheduleStorage(_ sprint: SprintStore) async {
        let database = FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MARU WorkBench/volume-desk/desk.sqlite")
        while !Task.isCancelled {
            if FileManager.default.fileExists(atPath:database.path) {
                do {
                    let now=Date()
                    let active=sprint.data.blocks.filter { $0.end>now && ["예약","승인 대기","진행 중"].contains($0.status) }
                    let times=Dictionary(uniqueKeysWithValues:active.map { ("block_"+$0.id.uuidString,Int($0.start.timeIntervalSince1970)) })
                    let input=String(decoding:try JSONEncoder().encode(["blocks":times]),as:UTF8.self)
                    _ = try await Task.detached(priority: .background) { try queryData("volume-desk", ["tick"], input: input) }.value
                } catch {
                    await MainActor.run { NotificationChannel.shared.status = "스토리지 예약 확인 실패" }
                }
            }
            do { try await Task.sleep(for:.seconds(60)) } catch { return }
        }
    }

    @MainActor private static func monitor() async {
        let channel = NotificationChannel.shared
        guard !channel.running else { return }
        channel.running = true
        channel.restartSubscription()
        defer { channel.running = false; channel.stopSubscription() }
        while !Task.isCancelled {
            do {
                try await IncidentMonitor.collect(background: false)
            } catch let error as NtfyTransport.Failure { channel.status = error.localizedDescription }
            catch { channel.status = "수집 또는 통지 보류 · 연결과 권한을 확인하세요." }
            do { try await Task.sleep(for: .seconds(60)) } catch { return }
        }
    }
}

private final class NoNtfyRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor final class NotificationChannel: ObservableObject {
    static let shared = NotificationChannel()
    @Published var status = ""
    @Published private(set) var subscriptionStatus = ""
    private var subscription: Task<Void,Never>?
    private var publishing: Task<String,Error>?
    private struct Access: Codable {
        let publish, subscribe: String?
    }
    var running = false
    @Published private(set) var address = UserDefaults.standard.string(forKey: "incidentTopic") ?? ""
    @Published private(set) var mode = UserDefaults.standard.string(forKey: "incidentMode") ?? "꺼짐"
    @Published private(set) var local = UserDefaults.standard.bool(forKey: "incidentLocal")
    private let session = URLSession(configuration: .ephemeral, delegate: NoNtfyRedirects(), delegateQueue: nil)

    nonisolated static func endpoint(_ address: String) throws -> URL {
        guard let u = URLComponents(string: address), u.scheme == "https", u.host?.isEmpty == false,
              u.user == nil, u.password == nil, u.query == nil, u.fragment == nil,
              u.percentEncodedPath.wholeMatch(of: #/^\/[A-Za-z0-9_-]{1,64}$/#) != nil, let url = u.url else {
            throw SprintIssue("https://서버/토픽 형식으로 입력하세요. 인증 정보는 주소에 넣지 마세요.")
        }
        return url
    }

    private func service(_ address: String) -> String {
        "local.maru.ntfy." + SHA256.hash(data: Data(address.utf8)).map { String(format: "%02x", $0) }.joined()
    }

    func configure(address next: String, mode nextMode: String, token: String, reader: String, local notify: Bool, restricted: Bool) async throws {
        let access = Access(publish: ["발행","양방향"].contains(nextMode) ? token:nil,
                            subscribe: ["구독","양방향"].contains(nextMode) ? reader:nil)
        if nextMode != "꺼짐" {
            _ = try Self.endpoint(next)
            guard restricted, [access.publish,access.subscribe].compactMap({$0}).allSatisfy({
                !$0.isEmpty && $0.utf8.allSatisfy { (33...126).contains($0) }
            }) else { throw SprintIssue("접근 제한 토픽과 각 방향의 인증 토큰을 확인하세요.") }
        }
        if notify {
            guard try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) else {
                throw SprintIssue("시스템 설정에서 알림을 허용하세요.")
            }
        }
        if nextMode != "꺼짐" {
            try ModelKey.store(KeyTarget(service: service(next), base: "ntfy"), try JSONEncoder().encode(access))
        }
        let defaults = UserDefaults.standard
        if next != address || nextMode == "꺼짐" {
            if !address.isEmpty {
                let old: [String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrAccount as String:NSUserName(),kSecAttrService as String:service(address)]
                let status = SecItemDelete(old as CFDictionary)
                guard status == errSecSuccess || status == errSecItemNotFound else { throw SprintIssue("이전 토픽의 키체인 항목을 삭제하지 못했습니다.") }
            }
            defaults.removeObject(forKey: "incidentCursor")
            defaults.removeObject(forKey: "incidentPublished")
            defaults.removeObject(forKey: "incidentReceived")
        }
        publishing?.cancel()
        mode = nextMode
        local = notify
        address = nextMode == "꺼짐" ? "" : next
        defaults.set(address, forKey: "incidentTopic")
        defaults.set(mode, forKey: "incidentMode")
        defaults.set(local, forKey: "incidentLocal")
        status = "알림 설정 저장됨 · 실시간 구독은 앱 실행 중에만 동작합니다."
        restartSubscription()
    }

    private func transport(read: Bool, background: Bool = false) throws -> NtfyTransport {
        var value: CFTypeRef?
        var match: [String:Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrAccount as String:NSUserName(),
                                   kSecAttrService as String:service(address),kSecReturnData as String:true]
        if background {
            let context = LAContext()
            context.interactionNotAllowed = true
            match[kSecUseAuthenticationContext as String] = context
        }
        guard SecItemCopyMatching(match as CFDictionary,&value)==errSecSuccess, let data=value as? Data,
              let access=try? JSONDecoder().decode(Access.self,from:data),
              let token=read ? access.subscribe : access.publish else {
            throw SprintIssue("ntfy 방향별 인증 토큰을 다시 저장하세요.")
        }
        return NtfyTransport(session:session,url:try Self.endpoint(address),token:token)
    }

    private func publish(_ message:String, urgent:Bool, background:Bool = false) async throws {
        guard publishing == nil else { throw SprintIssue("발행 중입니다.") }
        let writer=try transport(read:false, background:background)
        let task=Task { try await writer.publish(message,urgent:urgent) }
        publishing=task
        defer { publishing=nil }
        let id=try await task.value
        guard !task.isCancelled else { throw CancellationError() }
        let defaults=UserDefaults.standard
        let sent=defaults.stringArray(forKey:"incidentPublished") ?? []
        defaults.set(Array((sent+[id]).suffix(256)),forKey:"incidentPublished")
    }

    func test(_ topic: String, tokenRequired: Bool) async throws {
        if tokenRequired {
            try await publish("WorkBench 알림 연결 시험",urgent:false)
        } else {
            let writer=NtfyTransport(session:session,url:try Self.endpoint(topic),token:nil)
            _ = try await writer.publish("WorkBench 알림 연결 시험",urgent:false)
        }
        status = "서버 접수 · 휴대폰의 실제 알림 수신을 확인하세요."
    }

    func deliver(_ batches: [String:[OperationItem]], routes: [String], background: Bool) async throws {
        var failure: Error?
        for route in routes {
            guard let rows = batches[route], !rows.isEmpty else { continue }
            do {
                let message = "WorkBench 사건 \(rows.count)건 · 긴급 \(rows.filter(\.warning).count)건"
                if route == "local", local {
                    let center = UNUserNotificationCenter.current()
                    let settings = await center.notificationSettings()
                    guard [.authorized, .provisional].contains(settings.authorizationStatus) else {
                        throw SprintIssue("시스템 설정에서 알림 권한을 확인하세요.")
                    }
                    let item = UNMutableNotificationContent()
                    item.title = "WorkBench 사건함"
                    item.body = message
                    item.sound = .default
                    try await center.add(.init(identifier: "operations."+rows[0].id, content: item, trigger: nil))
                } else if route == "ntfy", mode == "발행" || mode == "양방향" {
                    try await publish(message, urgent: rows.contains(where:\.warning), background: background)
                } else { continue }
                let receipt = OperationsEvent.deliveryReceipt(rows, route: route, routes: routes)
                _ = try await OperationsEvent.request("delivered", receipt)
            } catch { failure = error }
        }
        if let failure { throw failure }
    }

    func stopSubscription() {
        subscription?.cancel()
        subscription=nil
        subscriptionStatus=""
    }

    func restartSubscription() {
        stopSubscription()
        guard running, mode == "구독" || mode == "양방향" else { return }
        subscription=Task { await listen() }
    }

    private func listen() async {
        let defaults=UserDefaults.standard
        var delay=2
        while !Task.isCancelled {
            do {
                let reader=try transport(read:true)
                let cursor=defaults.string(forKey:"incidentCursor")
                subscriptionStatus="ntfy 구독 연결 중"
                var recent=defaults.stringArray(forKey:"incidentReceived") ?? []
                try await reader.subscribe(since:cursor,seen:Set(recent)) { item in
                    try Task.checkCancellation()
                    if item.event=="open" {
                        delay=2
                        subscriptionStatus=cursor == nil ? "연결됨 · 최근 1시간부터 수신" : "연결됨 · 마지막 메시지 이후 복구 요청 · 보관 만료 구간은 확인 불가"
                        return
                    }
                    let pending=await publishing?.result
                    try Task.checkCancellation()
                    let echoed=(try? pending?.get()) == item.id || (defaults.stringArray(forKey:"incidentPublished") ?? []).contains(item.id)
                    if !echoed && item.id != defaults.string(forKey:"incidentCursor") {
                        _ = try await OperationsEvent.request("record", ["source":"ntfy", "key":reader.eventKey(item.id),
                            "title":"ntfy 구독 메시지 · 원본 앱에서 확인", "urgent":(item.priority ?? 0)>=4])
                    }
                    try Task.checkCancellation()
                    recent.append(item.id)
                    if recent.count>256 { recent.removeFirst() }
                    defaults.set(recent,forKey:"incidentReceived")
                    defaults.set(item.id, forKey:"incidentCursor")
                }
            } catch {
                if Task.isCancelled { return }
                if let failure=error as? NtfyTransport.Failure {
                    subscriptionStatus=failure.localizedDescription
                    if case .denied=failure { return }
                    if case .limited=failure { delay=60 }
                } else if let issue=error as? SprintIssue {
                    subscriptionStatus=issue.localizedDescription
                    return
                } else { subscriptionStatus="ntfy 연결 끊김 · 재연결 대기" }
                do { try await Task.sleep(for:.seconds(delay)) } catch { return }
                delay=min(delay*2,120)
            }
        }
    }
}
