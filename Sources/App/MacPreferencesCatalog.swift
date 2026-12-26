import Foundation

enum MacSetting: String, CaseIterable, Identifiable, Codable {
    case extensions, hidden, dock, screenshot, power, awake
    case notifications, disk, accessibility, automation
    case fileVault, firewall, gatekeeper, accounts, login, sip, policy, services, sessions
    var id: Self { self }

    enum Group: String, CaseIterable {
        case desktop = "개발 편의", energy = "작업 중 전원", permission = "권한과 알림", protection = "보호 및 연결"
    }

    var group: Group {
        switch self {
        case .extensions, .hidden, .dock, .screenshot: .desktop
        case .power, .awake: .energy
        case .notifications, .disk, .accessibility, .automation: .permission
        default: .protection
        }
    }

    var descriptor: SettingDescriptor {
        let privacy = "시스템 설정 → 개인정보 보호 및 보안 → "
        let security = "com.apple.settings.PrivacySecurity.extension"
        switch self {
        case .extensions: return .init("파일 확장자 표시", "Finder 파인더 확장명", "Finder의 모든 파일 이름에 확장자를 표시합니다.", "Finder → 설정 → 고급 → 모든 파일 확장자 보기", restart: "Finder")
        case .hidden: return .init("숨김 파일 표시", "Finder 파인더 숨긴 파일", "Finder에서 ⇧⌘. 키로 표시를 전환하세요. 같은 키로 되돌립니다.", "Finder → 폴더 열기 → ⇧⌘.")
        case .dock: return .init("Dock 자동 숨김", "독 가리기", "포인터를 화면 가장자리로 옮기면 Dock이 나타납니다.", "시스템 설정 → 데스크탑 및 Dock → 자동으로 Dock 가리기 및 보기", "com.apple.Desktop-Settings.extension", restart: "Dock")
        case .screenshot: return .init("스크린샷 저장 위치", "화면 캡처 캡쳐", "⇧⌘5 → 옵션에서 원래 저장 위치를 확인한 뒤 변경하세요. 클립보드 등 일회성 대상은 다를 수 있습니다.", "스크린샷 → 옵션 → 다음으로 저장")
        case .power: return .init("전원 연결과 배터리", "충전 잔량 잠자기", "장시간 작업 전 전원을 연결하세요. 잠자기 옵션을 변경했다면 같은 메뉴에서 원래대로 되돌리세요.", "시스템 설정 → 배터리 또는 에너지 → 옵션", "com.apple.Battery-Settings.extension")
        case .awake: return .init("이번 작업 동안 깨어 있기", "잠자기 방지 절전 전원", "유휴 상태의 시스템 잠자기만 방지합니다. 화면 잠금·덮개 닫기에는 영향을 주지 않으며 배터리 소모가 늘 수 있습니다. 종료 시각 또는 앱 종료 시 해제됩니다.", "시스템 설정 → 잠금 화면", "com.apple.Lock-Screen-Settings.extension", access: .temporary)
        case .notifications: return .init("WorkBench 알림", "스프린트 예약 알림 권한", "예약 알림을 받으려면 알림을 허용하세요. 집중 모드와 잠자기 중에는 전달이 늦어질 수 있습니다.", "시스템 설정 → 알림 → MARU WorkBench", "com.apple.Notifications-Settings.extension")
        case .disk: return .init("전체 디스크 접근", "전체 디스크 접근 권한 FDA", "필요한 파일에 접근하지 못할 때만 해당 앱의 권한을 확인하세요. 확인을 위해 보호된 파일을 열지 않습니다.", privacy + "전체 디스크 접근 권한", security + "?Privacy_AllFiles", access: .guide)
        case .accessibility: return .init("손쉬운 사용", "접근성 AX", "다른 앱의 화면 제어가 필요할 때만 허용하세요. 이 화면에서는 권한을 요청하지 않습니다.", privacy + "손쉬운 사용", security + "?Privacy_Accessibility")
        case .automation: return .init("자동화", "Apple Events 앱 제어", "제어 대상 앱마다 권한이 다릅니다. 실제 작업에서 필요한 대상만 확인하세요.", privacy + "자동화", security + "?Privacy_Automation", access: .guide)
        case .fileVault: return .init("FileVault", "디스크 암호화", "시동 디스크의 암호화 상태를 확인하세요.", privacy + "FileVault", security + "?FileVault", report: "FileVault")
        case .firewall: return .init("방화벽", "수신 firewall", "수신 연결의 차단 여부는 보호 설정에서 확인하세요.", "시스템 설정 → 네트워크 → 방화벽", "com.apple.Network-Settings.extension?Firewall", report: "macOS 수신 방화벽")
        case .gatekeeper: return .init("Gatekeeper", "게이트키퍼 앱 보안", "다운로드한 앱의 실행 보호 상태를 확인하세요.", privacy + "보안", security, report: "Gatekeeper")
        case .accounts: return .init("인터넷 계정", "업무 계정 메일", "서비스별 연결과 동기화 상태는 업무 계정에서 확인하세요.", "시스템 설정 → 인터넷 계정", "com.apple.Internet-Accounts-Settings.extension", owner: 9)
        case .login: return .init("로그인 항목", "자동 시작 백그라운드", "로그인 시 열리는 앱과 백그라운드 접근을 확인하세요.", "시스템 설정 → 일반 → 로그인 항목", "com.apple.LoginItems-Settings.extension", access: .guide)
        case .sip: return .init("SIP", "시스템 무결성 보호", "시스템 파일 보호 기능입니다. 변경이 필요하면 기기 관리자에게 문의하세요.", "시스템 보호 설정 → SIP", report: "SIP")
        case .policy: return .init("관리 정책", "프로파일 MDM 기기 관리", "관리자가 적용한 설정은 이곳에서 변경할 수 없습니다. 조직 관리자에게 문의하세요.", "시스템 설정 → 기기 관리 또는 프로파일", access: .guide)
        case .services: return .init("서비스 관리", "개발환경 서버", "개발 서비스의 실행 상태와 관리는 서비스 화면에서 확인하세요.", "개발환경 → 서비스", owner: WorkPage.services.rawValue)
        case .sessions: return .init("세션 권한", "에이전트 승인", "이 Mac 설정이나 개발 준비 프리셋은 에이전트 실행 권한을 변경하지 않습니다.", "LLM 환경 → 에이전트 → 실행과 세션 → 세션 권한", owner: WorkPage.permissions.rawValue)
        }
    }

    func matches(_ text: String) -> Bool {
        let item = descriptor
        let haystack = "\(group.rawValue) \(item.title) \(item.aliases) \(item.path)"
        return text.split(whereSeparator: \.isWhitespace).allSatisfy { haystack.localizedStandardContains(String($0)) }
    }
}

struct SettingDescriptor {
    let title, aliases, impact, path: String
    let pane, restart, report: String?
    let owner: Int?
    let minimumOS = 14
    enum Access { case readOnly, preference, temporary, guide }
    let access: Access
    var canRead: Bool { access != .guide }
    var canWrite: Bool { access == .preference || access == .temporary }
    var canRestore: Bool { canWrite }
    var verification: String {
        if restart != nil { return "현재 사용자 설정 키를 다시 읽어 확인" }
        if canWrite { return "전원 요청 ID와 종료 시각 확인" }
        return canRead ? "조회 전용" : "직접 확인"
    }

    init(_ title: String, _ aliases: String, _ impact: String, _ path: String, _ pane: String? = nil,
         restart: String? = nil, report: String? = nil, owner: Int? = nil, access: Access = .readOnly) {
        self.access = restart != nil ? .preference : owner != nil ? .guide : access
        self.title = title; self.aliases = aliases; self.impact = impact; self.path = path
        self.pane = pane; self.restart = restart; self.report = report; self.owner = report == nil ? owner : 1
    }
}

struct SettingObservation {
    enum State: Equatable {
        case known, unsupported, managed, needsPermission, unknown, guidance
    }
    let value, source: String
    var state = State.known
    var checked = Date()
    var original: MacValue?
}
