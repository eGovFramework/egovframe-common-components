import Foundation

enum PeerCategory: String, Codable, CaseIterable {
    case client = "접속 단말기", server = "일반 서버", compute = "연산 서버", hybrid = "복합 기기"
}

enum PeerRole: String, Codable, CaseIterable {
    case development = "개발", inference = "추론", agent = "에이전트", service = "서비스", build = "빌드·테스트"
    case storage = "저장소·백업", relay = "동기화 중계", monitoring = "모니터링", gateway = "게이트웨이"
}

struct PeerProfile: Codable, Equatable, Identifiable {
    var id = UUID()
    var name = "이 Mac"
    var category: PeerCategory = .client
    var roles: Set<PeerRole> = []
    var tags: Set<String> = []
    var icon = "desktopcomputer"
    var color = "indigo"
    var memo = ""
}

enum PeerDirection: String, Codable, CaseIterable {
    case both = "양방향", send = "보내기만", receive = "받기만"
    var canSend: Bool { self != .receive }
    var canReceive: Bool { self != .send }
}

struct PeerScope: Codable, Equatable {
    var sprints: Set<UUID> = []
    var notes: Set<UUID> = []
    var blocks = false
    var projects: [UUID:String] = [:]
}

struct PeerDevice: Codable, Equatable, Identifiable {
    var id: String
    var nickname = ""
    var profile: PeerProfile? = nil
    var name: String { !nickname.isEmpty ? nickname : profile?.name ?? "원격 · " + String(id.prefix(8)) }
    var favorite = false
    var paused = false
    var automatic = false
    // Older devices used one switch for both directions.
    var automaticReceive: Bool?
    var receivesAutomatically: Bool { automaticReceive ?? automatic }
    var configurations = false
    var metadata = false
    var direction = PeerDirection.both
    var scope = PeerScope()
    var lastConnected: Date?
    var lastSync: Date?
    // nil means no merge report (including releases that only acknowledge delivery).
    var remoteConflicts: Int?
    var status: PeerStatus?
}

struct PeerStatus: Codable, Equatable {
    enum Capability: String, Codable, CaseIterable {
        case sprint = "작업 동기화", schedules = "일정 보기", configuration = "구성 검토"
    }
    var version: String
    var capabilities: [Capability]
    var observed = Date()
}

struct PeerOffer: Codable, Equatable, Identifiable {
    var id: UUID
    var peer: String
    var sprint: UUID
    var isNote: Bool
}

struct PeerLog: Codable, Equatable, Identifiable {
    var id = UUID()
    var date = Date()
    var peer: String
    var message: String
}

struct PeerManifest: Codable, Equatable, Identifiable {
    var id: UUID
    var peer: String
    var data: Data
    var date = Date()
}

struct PeerRecord: Codable, Equatable, Identifiable {
    enum Kind: String, Codable, CaseIterable { case sprint, task, note, block, device }
    var id: UUID
    var kind: Kind
    var scope: UUID
    var fields: [String:String]
}

struct PeerConflict: Codable, Equatable, Identifiable {
    var id = UUID()
    var peer: String
    var base, local, remote: PeerRecord?
    var reason: String
    var incomingChange: UUID?
    var date = Date()
}

enum PeerChoice { case local, remote, copy, manual(PeerRecord) }
