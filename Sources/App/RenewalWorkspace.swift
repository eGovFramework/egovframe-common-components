import SwiftUI
import UserNotifications
import Security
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
}

enum OperationsEvent {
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
        _ = await (monitoring, storage)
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
        defer { channel.running = false }
        while !Task.isCancelled {
            do {
                let result = try await request("tick")
                if !result.rows.isEmpty {
                    try await channel.deliver(result.rows)
                }
                try await channel.receiveIfNeeded()
            } catch { channel.status = "수집 또는 통지 보류 · 연결과 권한을 확인하세요." }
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

    func configure(address next: String, mode nextMode: String, token: String, local notify: Bool, restricted: Bool) async throws {
        if nextMode != "꺼짐" {
            _ = try Self.endpoint(next)
            guard restricted, !token.isEmpty else { throw SprintIssue("사건 통지용 접근 제한 토픽과 인증 토큰을 확인하세요.") }
        }
        if notify {
            guard try await UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound]) else {
                throw SprintIssue("시스템 설정에서 알림을 허용하세요.")
            }
        }
        if nextMode != "꺼짐" {
            try ModelKey.store(KeyTarget(service: service(next), base: "ntfy"), Data(token.utf8))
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
        }
        mode = nextMode
        local = notify
        address = nextMode == "꺼짐" ? "" : next
        defaults.set(address, forKey: "incidentTopic")
        defaults.set(mode, forKey: "incidentMode")
        defaults.set(local, forKey: "incidentLocal")
        status = "알림 설정 저장됨 · 앱 실행 중에만 자동 조회"
    }

    private func remote(read: Bool, message: String = "", topic: String, authenticated: Bool = true) async throws -> Data {
        var url = try Self.endpoint(topic)
        if read {
            let since = UserDefaults.standard.string(forKey: "incidentCursor") ?? "1h"
            url = url.appendingPathComponent("json").appending(queryItems: [.init(name: "poll", value: "1"), .init(name: "since", value: since)])
        }
        var request = URLRequest(url: url, timeoutInterval: 12)
        if authenticated {
            var data: CFTypeRef?
            let match: [String: Any] = [kSecClass as String:kSecClassGenericPassword,kSecAttrAccount as String:NSUserName(),
                                        kSecAttrService as String:service(topic),kSecReturnData as String:true]
            guard SecItemCopyMatching(match as CFDictionary, &data) == errSecSuccess, let bytes = data as? Data else {
                throw SprintIssue("키체인에서 ntfy 자격을 확인할 수 없습니다.")
            }
            request.setValue("Bearer " + String(decoding: bytes, as: UTF8.self), forHTTPHeaderField: "Authorization")
        }
        if !read { request.httpMethod = "POST"; request.httpBody = Data(message.utf8) }
        let (stream, response) = try await session.bytes(for: request)
        guard let http = response as? HTTPURLResponse, (200...299).contains(http.statusCode) else { throw SprintIssue("ntfy 요청 거절") }
        var payload = Data()
        for try await byte in stream {
            guard payload.count < 1024 * 1024 else { throw SprintIssue("수신량 제한 초과 · 구독 이력 확인 필요") }
            payload.append(byte)
        }
        return payload
    }

    func test(_ topic: String, tokenRequired: Bool) async throws {
        _ = try await remote(read: false, message: "WorkBench 알림 연결 시험", topic: topic, authenticated: tokenRequired)
        status = "서버 접수 · 휴대폰의 실제 알림 수신을 확인하세요."
    }

    func deliver(_ rows: [OperationItem]) async throws {
        guard local || mode == "발행" || mode == "양방향" else { return }
        let incoming = rows.filter { !$0.id.hasPrefix("ntfy.") }
        let message = "WorkBench 사건 \(incoming.count)건 · 긴급 \(incoming.filter(\.warning).count)건"
        if local {
            let item = UNMutableNotificationContent()
            item.title = "WorkBench 사건함"
            item.body = "새 알림 \(rows.count)건 · 긴급 \(rows.filter(\.warning).count)건"
            item.sound = .default
            try await UNUserNotificationCenter.current().add(.init(identifier: "operations."+rows[0].id, content: item, trigger: nil))
        }
        if !incoming.isEmpty && (mode == "발행" || mode == "양방향") {
            let selected=address
            let response = try await remote(read: false, message: message, topic: selected)
            guard selected == address, let object = try JSONSerialization.jsonObject(with: response) as? [String:Any],
                  let id = object["id"] as? String else { throw SprintIssue("발행 확인 보류") }
            let defaults = UserDefaults.standard
            let sent = defaults.stringArray(forKey:"incidentPublished") ?? []
            defaults.set(Array((sent+[id]).suffix(256)),forKey:"incidentPublished")
        }
        let counts = Dictionary(uniqueKeysWithValues: rows.map { ($0.id, $0.count ?? 0) })
        _ = try await OperationsEvent.request("delivered", ["counts":counts])
    }

    func receiveIfNeeded() async throws {
        guard mode == "구독" || mode == "양방향" else { return }
        let selected = address
        let payload = try await remote(read: true, topic: selected)
        let defaults = UserDefaults.standard
        for line in payload.split(separator: 10) {
            guard selected == address else { return }
            guard let obj = try JSONSerialization.jsonObject(with: Data(line)) as? [String:Any], obj["event"] as? String == "message",
                  let id = obj["id"] as? String, id.wholeMatch(of: #/[a-zA-Z0-9_-]{1,64}/#) != nil else { continue }
            if !(defaults.stringArray(forKey: "incidentPublished") ?? []).contains(id) && id != defaults.string(forKey: "incidentCursor") {
                _ = try await OperationsEvent.request("record", ["source":"ntfy", "key":id, "title":"ntfy 구독 메시지 · 원본 앱에서 확인", "urgent":(obj["priority"] as? Int ?? 0) >= 4])
            }
            defaults.set(id, forKey: "incidentCursor")
        }
    }
}
