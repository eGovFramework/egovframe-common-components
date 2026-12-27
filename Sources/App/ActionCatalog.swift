import Foundation

// ⌘K 동작 사전. 한글 자연어와 전문 키워드를 로컬에서만 대조한다.
// 파일·설정을 쓰지 않고, 네트워크·외부 모델을 호출하지 않으며, 기존 MenuGroup 검색을 대신하지 않는다.
// matches(_:)는 기존 검색이 놓치는 화면을 "추가"로만 돌려준다. 병합과 중복 제거는 호출한 쪽이 한다.

enum ActionKind: String, Equatable {
    case read, change, mixed

    var label: String {
        switch self {
        case .read: return "읽기 전용"
        case .change: return "변경 가능"
        case .mixed: return "읽기·변경"
        }
    }

    var symbol: String {
        switch self {
        case .read: return "eye"
        case .change: return "pencil.circle"
        case .mixed: return "arrow.left.arrow.right.circle"
        }
    }
}

/// 사전의 한 동작. keys는 공백으로 나눈 단서이며 "정기+검사"처럼 +로 이으면 모두 있어야 일치한다.
struct ActionEntry: Equatable {
    let route: Int
    let title: String
    let kind: ActionKind
    let scope: String
    let evidence: String
    let keys: [String]
}

/// 결과 한 줄 아래에 보여 줄 근거·범위·읽기/변경 구분.
struct ActionNote: Equatable {
    let route: Int
    let title: String
    let kind: ActionKind
    let scope: String
    let evidence: String
    let matched: [String]

    var summary: String {
        var parts = [kind.label]
        if !matched.isEmpty { parts.append("일치: " + matched.prefix(3).joined(separator: ", ")) }
        parts.append("범위: " + scope)
        return parts.joined(separator: " · ")
    }
}

enum ActionCatalog {
    struct Hit: Equatable {
        let route: Int
        let score: Int
        let matched: [String]
        let entryIndex: Int
    }

    // MARK: 공개 진입

    /// 기존 검색에 더할 화면 번호. 점수 순이며 같은 화면은 한 번만 나온다. 일치가 없으면 빈 배열이다.
    static func matches(_ term: String) -> [Int] {
        store.current.search(term).map(\.route)
    }

    static func hits(_ term: String) -> [Hit] { store.current.search(term) }

    /// 한 결과 화면의 근거 설명. 사전에 없거나 질의와 일치하지 않으면 nil이다.
    static func notes(for term: String) -> [Int: ActionNote] {
        let index = store.current
        var result: [Int: ActionNote] = [:]
        for hit in index.search(term, limit: Int.max) {
            let entry = index.entry(at: hit.entryIndex)
            result[hit.route] = ActionNote(route: hit.route, title: entry.title, kind: entry.kind,
                                          scope: entry.scope, evidence: entry.evidence, matched: hit.matched)
        }
        return result
    }

    static func note(route: Int, term: String) -> ActionNote? { notes(for: term)[route] }

    static func entries(for route: Int) -> [ActionEntry] { entries.filter { $0.route == route } }

    /// 색인을 처음부터 다시 만든다. 화면 번호가 유효하지 않은 항목은 제외된다.
    static func rebuild() { store.rebuild() }

    /// 색인을 만든 뒤 화면 목록이 달라졌으면 true.
    static var isStale: Bool { store.current.pageCount != pages.count }

    static var status: String {
        let index = store.current
        var text = "동작 \(index.entryCount)개 · 구성 " + index.builtAt.formatted(date: .omitted, time: .shortened)
        if index.dropped > 0 { text += " · 제외 \(index.dropped)개" }
        return text
    }

    // MARK: 정규화

    fileprivate static func normalize(_ raw: String) -> (tokens: [String], compact: String) {
        let folded = String(raw.prefix(200)).precomposedStringWithCompatibilityMapping.lowercased()
        var tokens = [String]()
        var current = ""
        for scalar in folded.unicodeScalars {
            if CharacterSet.alphanumerics.contains(scalar) {
                current.unicodeScalars.append(scalar)
            } else if !current.isEmpty {
                tokens.append(current)
                current = ""
            }
        }
        if !current.isEmpty { tokens.append(current) }
        let limited = Array(tokens.prefix(32))
        return (limited, limited.joined())
    }

    // MARK: 색인

    final class Index {
        fileprivate struct Piece {
            let text: String
            let ascii: Bool
        }
        fileprivate struct Key {
            let display: String
            let pieces: [Piece]
            let weight: Int
        }
        fileprivate struct Item {
            let entry: ActionEntry
            let keys: [Key]
        }
        fileprivate struct Query {
            let tokens: [String]
            let compact: String
            let words: Set<String>

            init(_ raw: String) {
                let normalized = ActionCatalog.normalize(raw)
                tokens = normalized.tokens
                compact = normalized.compact
                var forms = Set<String>()
                func addWord(_ token: String) {
                    guard forms.insert(token).inserted else { return }
                    for suffix in ["은", "는", "이", "가", "을", "를", "에", "에서", "로", "으로", "와", "과", "도", "만", "의", "요"] where token.hasSuffix(suffix) {
                        forms.insert(String(token.dropLast(suffix.count)))
                    }
                }
                for token in tokens { addWord(token) }
                if tokens.count > 1 { addWord(compact) }
                words = forms
            }

            func matches(_ key: Key) -> Bool {
                // 단서가 하나뿐이면 다른 단어에 우연히 포함된 부분 문자열은 근거가 아니다.
                if key.pieces.count == 1 { return words.contains(key.pieces[0].text) }
                return key.pieces.allSatisfy(has)
            }

            private func has(_ piece: Piece) -> Bool {
                if piece.ascii {
                    for token in tokens {
                        if token == piece.text { return true }
                        if piece.text.count >= 3 && token.hasPrefix(piece.text) { return true }
                    }
                    return piece.text.count >= 4 && compact.contains(piece.text)
                }
                return compact.contains(piece.text)
            }
        }

        private let items: [Item]
        let entryCount: Int
        let dropped: Int
        let builtAt: Date
        let pageCount: Int

        init(entries: [ActionEntry]) {
            var built = [Item]()
            var skipped = 0
            for entry in entries {
                let keys = entry.keys.compactMap { Index.prepare($0) }
                if pages.indices.contains(entry.route) && !keys.isEmpty {
                    built.append(Item(entry: entry, keys: keys))
                } else {
                    skipped += 1
                }
            }
            items = built
            entryCount = built.count
            dropped = skipped
            builtAt = Date()
            pageCount = pages.count
        }

        private static func prepare(_ raw: String) -> Key? {
            var pieces = [Piece]()
            for part in raw.split(separator: "+") {
                let text = ActionCatalog.normalize(String(part)).compact
                if text.isEmpty { return nil }
                pieces.append(Piece(text: text, ascii: text.unicodeScalars.allSatisfy { $0.isASCII }))
            }
            let weight = pieces.reduce(0) { $0 + $1.text.count }
            guard !pieces.isEmpty, weight >= 2 else { return nil }
            return Key(display: raw.replacingOccurrences(of: "+", with: "·"), pieces: pieces, weight: weight)
        }

        func entry(at index: Int) -> ActionEntry { items[index].entry }

        func search(_ term: String, limit: Int = 20) -> [Hit] {
            let query = Query(term)
            guard !query.compact.isEmpty else { return [] }
            var found = [Hit]()
            for (position, item) in items.enumerated() {
                var score = 0
                var matched = [String]()
                for key in item.keys where query.matches(key) {
                    score += key.weight
                    // 질의 전체가 단서와 같으면 가장 정확한 일치다.
                    if key.pieces.count == 1 && key.pieces[0].text == query.compact { score += 4 }
                    matched.append(key.display)
                }
                if score >= 2 {
                    found.append(Hit(route: item.entry.route, score: score, matched: matched, entryIndex: position))
                }
            }
            found.sort { $0.score != $1.score ? $0.score > $1.score : $0.entryIndex < $1.entryIndex }
            var seen = Set<Int>()
            var result = [Hit]()
            for hit in found {
                if seen.insert(hit.route).inserted {
                    result.append(hit)
                    if result.count >= limit { break }
                }
            }
            return result
        }
    }

    private final class Store: @unchecked Sendable {
        private let lock = NSLock()
        private var built: Index?

        var current: Index {
            lock.withLock {
                if let built { return built }
                let fresh = Index(entries: ActionCatalog.entries)
                built = fresh
                return fresh
            }
        }

        func rebuild() {
            let fresh = Index(entries: ActionCatalog.entries)
            lock.withLock { built = fresh }
        }
    }

    private static let store = Store()

    // MARK: 동작 사전

    static let entries: [ActionEntry] = {
        var list = [ActionEntry]()
        func add(_ route: Int, _ title: String, _ kind: ActionKind, _ scope: String, _ evidence: String, _ keys: String) {
            list.append(ActionEntry(route: route, title: title, kind: kind, scope: scope, evidence: evidence,
                                    keys: keys.split(whereSeparator: \.isWhitespace).map(String.init)))
        }
        // 이 사전은 전후 차이를 계산하지 않는다. 차이는 미리보기 시트가, 적용은 기존 화면이 맡는다.
        let unknownDiff = "적용은 기존 화면에서 별도 확인 뒤에만 합니다."
        // 근거에는 앱 컨트롤 목록(Controls.txt)에 실제로 있는 제목만 인용한다. 제목에서 읽히지 않는 동작은 적지 않는다.
        func shown(_ titles: String...) -> String {
            titles.map { "‘\($0)’" }.joined(separator: "·") + " 항목이 화면에 있습니다. "
        }
        let lookOnly = "제목상 조회·열람 동작입니다."

        // 네트워크·보안
        add(2, "네트워크 진단", .read, "이 Mac의 연결·DNS·Wi-Fi 상태",
            "네트워크 화면이 현재 연결 상태와 진단 결과를 보여 줍니다. 점검을 새로 하면 점검 보고서와 네트워크 기록이 이 앱에 남을 수 있고, 네트워크·시스템 설정은 바꾸지 않습니다.",
            "네트워크 인터넷 와이파이 wifi dns 끊겨 끊김 ping 지연 공유기")
        add(2, "VPN·DNS·방화벽 상태", .read, "이 Mac의 VPN·DNS·방화벽 상태 표시",
            shown("VPN · DNS · 방화벽") + "제목상 상태를 보여 주는 구역입니다. 이 사전은 프록시·프로필·DNS 값을 바꾸는 동작을 안내하지 않으며, 바꾸려면 macOS 시스템 설정에서 직접 합니다.",
            "vpn dns+방화벽 vpn+dns")
        add(1, "방화벽·시스템 보호 설정", .mixed, "방화벽·FileVault·Gatekeeper 등 이 Mac의 보호 설정",
            "현재 보호 상태를 읽어 보여 줍니다. 값을 바꾸는 단계가 있더라도 이 사전은 차이를 계산하지 않으며 그 화면에서 별도 확인 뒤에만 바꿉니다.",
            "방화벽 firewall filevault 디스크암호화 gatekeeper sip xprotect 시스템보호 보호설정")
        add(8, "백신 검사", .mixed, "ClamAV 검사 대상과 격리 항목",
            "검사는 보고서를 남기고, 격리·치료는 파일 위치를 바꿀 수 있습니다.",
            "백신 clamav 바이러스 악성코드 멀웨어 랜섬 격리 lulu knockknock")
        add(8, "정기 검사 예약", .change, "백신 정기 검사 일정",
            "예약을 바꾸면 이후 검사가 실행되는 시점이 달라집니다. " + unknownDiff,
            "정기+검사 매주+검사 매일+검사 주기+검사 예약+검사")
        add(WorkPage.protection.rawValue, "보안공지·패치 확인", .read, "CVE·KISA·NVD 공지 목록",
            "공지 목록을 읽기만 합니다.", "취약점 cve 패치 보안공지 kisa nvd 보안패치")
        add(WorkPage.incidentLog.rawValue, "로그·사건함", .read, "수집된 로그와 사건 기록",
            "등록된 로그 원천에서 모은 기록을 읽어 보여 줍니다. 원인을 자동으로 판정하는 기능은 이 사전이 확인하지 못했습니다.",
            "사건함 syslog 로그기록 이벤트로그 침입 이상징후 감사로그")
        add(WorkPage.accessPolicy.rawValue, "접근 정책(IP·국가 차단)", .change, "IP·CIDR·국가 허용·차단 규칙",
            "규칙을 바꾸면 해당 환경의 접속 허용·차단에 영향을 줍니다. ‘격리 접근 정책 · 단일 시험 환경’ 구역이 있어 적용 대상이 시험 환경으로 한정될 수 있습니다. " + unknownDiff,
            "접근정책 cidr 국가차단 ip차단 차단+국가 차단+ip 아이피")
        add(23, "공급망 점검", .mixed, "SBOM·시크릿·취약점 검사 결과",
            "오프라인 검사와 취약점 DB 다운로드는 별도로 승인합니다.", "공급망 sbom syft gitleaks trivy 시크릿 취약점DB 갱신")
        add(25, "조직 정책·감사", .read, "조직 정책 서버 조회(관리자 토큰 필요)",
            "‘정책 서버 조회’ 항목이 있습니다. 조직에 등록한 Mac에서만 쓰며, 관리자에게 받은 토큰 파일이 있어야 조회할 수 있습니다.",
            "조직정책 정책서버 조직+감사")

        // 계정·연결
        add(6, "Git 계정 로그인", .change, "GitHub·GitLab 로그인 계정",
            "계정 연결·해제는 화면에서 확인한 뒤 실행합니다.", "git계정 깃계정 로그인 gh glab 커밋작성자")
        add(17, "SSH 키·접속 설정", .change, "SSH 인증키와 접속 대상",
            "키 생성·등록은 파일과 설정을 바꿉니다. " + unknownDiff, "ssh 공개키 인증키 원격접속 키체인")
        add(9, "업무 계정(메일·캘린더)", .mixed, "macOS 인터넷 계정의 메일·캘린더·연락처·미리알림 접근 범위",
            shown("인터넷 계정 설정…", "계정별 읽기 확인…", "기본 캘린더에 쓰기 허용…") + "계정 자격 증명은 이 사전이 다루지 않으며 화면에서 직접 확인합니다.",
            "메일 캘린더 연락처 미리알림 icloud google exchange 업무계정 인터넷계정")
        add(WorkPage.connectors.rawValue, "외부 서비스 연동", .change, "Jira·Slack·Notion 등 외부 서비스",
            "연동 설정은 서비스별 화면에서 확인한 뒤 적용합니다.", "jira linear notion confluence 외부서비스 slack 연동")
        add(WorkPage.peers.rawValue, "WorkBench 기기 연결", .change, "다른 Mac과의 페어링·동기화",
            "기기 연결은 화면에서 확인한 뒤 적용합니다.", "페어링 기기연결 동기화 서버역할 다른맥")
        add(WorkPage.deviceDesk.rawValue, "기기·공유", .change, "휴대폰 공유와 호스트 이름",
            "공유 설정은 접근 범위를 바꿉니다. " + unknownDiff, "아이폰 iphone 안드로이드 android 모바일 호스트이름")
        add(WorkPage.volumeDesk.rawValue, "스토리지·동기화", .change, "rclone·Restic·Syncthing 등 저장 위치",
            "마운트·동기화 설정은 화면에서 확인한 뒤 적용합니다.", "스토리지 rclone restic syncthing sshfs macfuse 마운트")
        add(WorkPage.serviceHealth.rawValue, "서비스 상태", .read, "등록된 서비스의 실행 상태",
            "서비스 상태를 읽기만 합니다.", "서비스상태 서비스+죽 서비스+멈 서비스+점검")

        // 개발 환경
        add(3, "패키지 관리", .change, "Homebrew 패키지",
            "설치·제거는 이 Mac의 패키지를 바꿉니다. " + unknownDiff, "패키지 homebrew brew 홈브류")
        add(11, "런타임 버전", .change, "Java·Node·Python 설치 버전",
            "버전 변경은 개발 환경을 바꿉니다. " + unknownDiff, "런타임 java node python 자바 파이썬 jdk")
        add(13, "SQL·데이터베이스", .mixed, "데이터베이스 서비스와 SQL 도구",
            "서비스 상태와 도구를 읽습니다. 이 화면은 서비스·컨테이너 화면과 같은 서비스 목록 구성요소를 쓰므로 시작·중지 같은 변경 단추가 있을 수 있습니다. " + unknownDiff,
            "sql 데이터베이스 디비 db mysql postgres")
        add(14, "Docker 컨테이너", .change, "Docker·컨테이너",
            "컨테이너 시작·중지는 화면에서 확인한 뒤 실행합니다.", "docker 도커 컨테이너")
        add(16, "개발 시작", .change, "브랜치·런타임 확인 뒤 Herdr 열기",
            "승인하면 Herdr를 엽니다.", "ghostty 개발시작 고스티")
        add(19, "개발환경 기준 점검", .read, "개발환경 기준 설치 상태",
            "기준 환경과 현재 상태를 읽어 비교합니다.", "개발환경 개발도구")
        add(12, "환경 점검", .read, "프로젝트 환경 체크리스트",
            "필수 항목을 읽어 부족한 것을 표시합니다.", "환경점검 체크리스트 egovframe 스프링")
        add(10, "설치·복원·제거", .change, "이 Mac의 개발 환경 구성",
            "구성 복원·제거는 이 Mac을 바꿉니다. " + unknownDiff, "복원 제거 설치 설정백업 구성비교")
        add(WorkPage.setup.rawValue, "초기 설정 마법사", .change, "새 Mac 시작 설정",
            "단계별로 확인하며 진행합니다.", "마법사 초기설정 새맥 새맥+설정")
        add(5, "필수 저장소 연결", .change, "구성 저장소와 dotfiles",
            "저장소 연결은 화면에서 확인한 뒤 실행합니다.", "구성저장소 chezmoi dotfiles 필수저장소")
        add(WorkPage.remote.rawValue, "원격 저장소·Clone", .change, "GitHub·GitLab 저장소 복제",
            "복제는 새 폴더를 만듭니다. " + unknownDiff, "github gitlab clone 클론 복제 깃허브 sourcetree")
        add(15, "새 프로젝트 만들기", .change, "새 프로젝트 폴더",
            "생성 전에 이름과 위치를 확인합니다.", "새프로젝트 프로젝트+만들 프로젝트+생성 프로젝트+새로")

        // 프로젝트
        add(ProjectSection.tasks, "작업·TODO 보기", .read, "선택한 프로젝트의 작업과 이슈",
            "프로젝트를 선택하면 작업 목록을 읽습니다.", "할일 todo 이슈 작업목록 pr")
        add(ProjectSection.tests, "빌드·테스트", .change, "선택한 프로젝트의 빌드·테스트 명령",
            "명령을 검토하고 승인한 것만 실행합니다.", "빌드 테스트 build")
        add(22, "파일 무결성", .read, "해시·체크섬 검사",
            "파일 해시를 읽어 비교합니다.", "무결성 해시 sha256 체크섬")
        add(24, "문서·산출물", .change, "프로젝트 문서와 인수인계 자료",
            "문서 작성은 파일을 만듭니다. " + unknownDiff, "산출물 인수인계 adr 문서작성")
        add(21, "브랜치·워크트리", .change, "선택한 프로젝트의 브랜치와 워크트리",
            "워크트리 변경은 폴더를 바꿉니다. " + unknownDiff, "워크트리 worktree 브랜치 병합")
        add(ProjectSection.settings, "프로젝트 설정", .change, "시작 화면·즐겨찾기",
            "이 Mac에만 저장되며 프로젝트 파일은 바꾸지 않습니다.", "프로젝트설정 시작화면")
        add(18, "프로젝트 목록", .read, "이 Mac의 프로젝트",
            "프로젝트 목록을 읽습니다.", "프로젝트목록 로컬프로젝트 최근프로젝트")
        add(0, "프로젝트 개요", .read, "선택한 프로젝트의 개요",
            "프로젝트 상태를 읽어 보여 줍니다.", "프로젝트개요 프로젝트현황")

        // LLM·에이전트
        add(WorkPage.macLLM.rawValue, "로컬 LLM 환경", .change, "이 Mac의 로컬 모델과 실행기",
            "모델 설치·삭제는 디스크를 바꿉니다. " + unknownDiff, "로컬llm 로컬모델 ollama gguf lmstudio llama 로컬+모델")
        add(WorkPage.remoteLLM.rawValue, "원격 LLM 환경", .change, "등록된 원격 서버",
            "서버 등록은 화면에서 확인한 뒤 적용합니다.", "원격llm tailscale 터널")
        add(7, "에이전트 실행", .change, "에이전트 실행 설정",
            "실행은 세션 권한 안에서만 진행됩니다.", "에이전트 herdr omp codex claude 클로드 코덱스 hermes copilot")
        add(20, "모델 관리", .change, "모델 제공자 설정",
            "제공자 변경은 화면에서 확인한 뒤 적용합니다.", "모델관리 제공자 provider splash")
        add(WorkPage.usage.rawValue, "구독·사용량", .read, "구독 플랜과 잔여량",
            "사용량을 읽기만 합니다.", "사용량 구독 요금 비용 한도 잔여량")
        add(WorkPage.cooperation.rawValue, "협업·자동 전환", .change, "모델 자동 전환 규칙",
            "규칙 변경은 이후 실행에 영향을 줍니다. " + unknownDiff, "자동전환 라우팅 대체모델 체크포인트 협업")
        add(WorkPage.spaces.rawValue, "Herdr 공간", .change, "Herdr 공간과 모바일 채팅",
            "공간 설정은 화면에서 확인한 뒤 적용합니다.", "herdr herdr공간 에이전트공간 모바일채팅 pwa")
        add(WorkPage.permissions.rawValue, "세션 권한", .change, "에이전트 세션 권한",
            "권한은 자동 복원되지 않으며 직접 다시 허용해야 합니다.", "세션권한 자동승인 전체허용 읽기전용 직접승인 자동완성")
        add(26, "토큰 최적화", .read, "토큰 절감 통계",
            "절감 통계를 읽습니다.", "토큰 rtk codegraph qmd mcp 절감")
        add(27, "벤치마크", .mixed, "모델 비교 측정 이력과 새 측정",
            "측정 이력을 읽고, ‘벤치마크…’ 항목으로 새 측정을 시작할 수 있습니다. 측정에 유료 응답이 쓰이는지는 이 사전이 확인하지 못했으므로 화면의 비용 안내를 따릅니다.",
            "벤치마크 benchmark")
        add(WorkPage.teamRun.rawValue, "OMP 팀·봇", .change, "작업자 오케스트레이션",
            "실행 전에 작업 범위를 확인합니다.", "오케스트레이션 agensh 작업자 마루하루")
        add(28, "원격 서버 도구", .change, "원격 서버 도구 복원",
            "복원은 원격 서버를 바꿀 수 있습니다. " + unknownDiff, "원격도구 원격서버 서버도구")

        // 지식·전문가
        add(WorkPage.knowledgeSearch.rawValue, "통합 검색", .read, "색인된 문서",
            "색인된 문서에서 근거를 찾습니다.", "문서검색 인용 자료검색 통합검색")
        add(WorkPage.knowledgeLibrary.rawValue, "자료 보관함", .change, "컬렉션·태그·메모",
            "분류 정보만 바꾸며 원문은 유지합니다.", "컬렉션 태그 보관함")
        add(WorkPage.knowledgeSources.rawValue, "지식 저장소", .change, "외장 SSD·NAS 저장소",
            "저장소 추가는 색인 대상을 바꿉니다. " + unknownDiff, "ssd nas smb 외장 저장소추가")
        add(WorkPage.knowledgeJobs.rawValue, "색인 작업", .change, "색인 시작·일시 정지",
            "색인 작업만 제어하며 원문은 바꾸지 않습니다.", "색인 인덱싱 재색인")
        add(WorkPage.expert.rawValue, "전문가 진단", .read, "판정과 근거",
            "진단 결과와 근거를 읽습니다.", "전문가 판정 배포준비 재검사")
        add(WorkPage.expertHistory.rawValue, "판정 기록", .read, "이전 판정 비교",
            "기록을 읽기만 합니다.", "판정기록 이전판정")
        add(WorkPage.expertRules.rawValue, "판정 규칙", .change, "규칙 버전·필수 검사",
            "규칙 발행은 이후 판정에 영향을 줍니다. " + unknownDiff, "판정규칙 규칙버전 필수검사")

        // 운영·시스템
        add(WorkPage.monitor.rawValue, "모니터링", .read, "Grafana·Prometheus 등 모니터링 도구",
            "도구 상태를 읽습니다.", "모니터링 grafana prometheus loki zabbix beszel alertmanager")
        add(WorkPage.notify.rawValue, "운영 소통", .change, "Mattermost·Slack 등 알림 채널",
            "알림 채널 변경은 화면에서 확인한 뒤 적용합니다.", "mattermost discord telegram 알림채널 운영소통 ntfy")
        add(WorkPage.backup.rawValue, "백업·복구", .mixed, "운영환경 백업과 복구",
            "백업 목록은 읽고, 복구는 서비스를 바꿉니다. " + unknownDiff, "백업 복구 롤백 backup restore")
        add(WorkPage.services.rawValue, "서비스 시작·중지", .change, "개발환경 서비스",
            "서비스 제어는 화면에서 확인한 뒤 실행합니다.", "서비스+시작 서비스+중지")
        add(WorkPage.jars.rawValue, "eGovFrame JAR", .mixed, "Maven 캐시와 MyBatis 설치",
            "캐시를 확인하고 별도 승인 후 누락된 MyBatis를 추가합니다.", "jar egovframe mybatis 마이바티스")
        add(35, "로그 통합 구성", .change, "로그 저장·수집 도구",
            "대상 사양과 수집 범위를 검토합니다. 설치에는 별도 승인이 필요합니다.", "로그통합 loki alloy 수집기")
        add(35, "인증서 관리 구성", .change, "HTTPS 인증서 관리 도구",
            "설치할 도구만 검토합니다. 인증서를 발급하거나 갱신하지 않습니다.", "인증서관리 caddy certbot https")
        add(WorkPage.macPreferences.rawValue, "이 Mac 설정", .change, "Finder·Dock·스크린샷 등 시스템 설정",
            "설정 변경 전 값을 화면에서 확인합니다.", "finder 확장자 숨김파일 dock 스크린샷 잠자기 전체디스크 손쉬운사용 프리셋")
        add(WorkPage.management.rawValue, "환경 개요", .read, "최근 변경과 복구 기록",
            "기록을 읽기만 합니다.", "최근변경 환경개요 변경기록")
        add(WorkPage.app.rawValue, "앱 업데이트·복구", .change, "MARU WorkBench 앱",
            "앱 업데이트·복원은 사용자 승인 뒤에만 진행됩니다.", "앱업데이트 이전버전 성능진단 앱제거 앱복원 업데이트")
        add(4, "점검 보고서", .read, "최근 점검 보고서",
            "보고서를 읽습니다.", "점검보고서 보고서 리포트 report")
        add(WorkPage.sprint.rawValue, "스프린트", .change, "일정·메모·계획서",
            "일정과 메모는 이 Mac에만 저장됩니다.", "스프린트 시간표 빠른메모 노트 계획서 일정 메모 휴지통")
        add(WorkPage.circuitLab.rawValue, "회로·PCB", .change, "KiCad 프로젝트",
            "검사 결과를 읽고, 제조 파일 생성은 별도로 확인합니다.", "회로 pcb kicad erc drc")
        add(WorkPage.visualReview.rawValue, "디자인 시안", .change, "시안 검토 자료",
            "시안 검토 기록을 남깁니다.", "시안 포스터 브랜드 디자인")
        add(WorkPage.bookPress.rawValue, "책 만들기", .change, "원고·EPUB·PDF",
            "출판 파일 생성은 별도로 확인합니다.", "원고 출판 epub 전자책 pdf")

        // MARK: Q01 확장 · 화면에 있는 컨트롤 하나가 동작 하나다.
        // 화면 번호는 컨트롤 제목의 뜻과 MenuGroup.keywords로 정했다. 컨트롤→화면 대응표는 없으므로 통합 때 화면별로 다시 대조한다.
        // 단서는 +로 조건을 묶어 다른 화면 질의와 겹치지 않게 했다. 단일 범용어(설정·검사·연결·목록 등)는 쓰지 않는다.

        // 네트워크
        add(2, "앱별 연결 수 확인", .read, "실행 중인 앱의 TCP 연결 수",
            shown("현재 앱별 연결 수", "앱별 TCP 연결 수") + lookOnly + " 앱별 조회가 꺼져 있으면 화면이 꺼져 있다고 알립니다.",
            "앱별+tcp 앱별+연결수 tcp+연결")
        add(2, "연결 모니터", .read, "이 Mac의 연결 상태 모니터",
            shown("연결 모니터") + lookOnly, "연결모니터 연결+모니터링")
        add(2, "DNS 유형 확인", .read, "이 Mac이 쓰는 DNS 종류",
            shown("DNS 유형") + lookOnly, "dns+유형 dns+종류 dns+확인")
        add(2, "Tailscale·Wi-Fi 상태", .read, "Tailscale 연결과 Wi-Fi 상태 표시",
            shown("Tailscale 및 Wi-Fi") + "제목상 상태를 보여 주는 구역입니다.", "tailscale+상태 tailscale+wifi wifi+상태")

        // 백신·보안
        add(8, "ClamAV 설치·서명 상태", .read, "ClamAV 설치 여부와 바이러스 서명 수정일",
            shown("ClamAV 설치 상태 확인…", "바이러스 서명 수정일") + lookOnly, "clamav+설치 clamav+서명 바이러스서명+수정일")
        add(8, "지금 검사", .mixed, "ClamAV로 지정한 대상을 바로 검사",
            shown("지금 검사") + "검사는 보고서를 남기고, 격리·치료는 파일 위치를 바꿀 수 있습니다. " + unknownDiff,
            "지금+검사 즉시+검사 clamav+지금")
        add(8, "LuLu 연결 정책 설정 열기", .read, "LuLu 설정 화면 열기",
            shown("LuLu 연결 정책", "LuLu 설정 열기…") + "제목상 설정 화면을 여는 동작이며, 규칙 변경은 LuLu에서 직접 합니다.",
            "lulu+설정 lulu+연결정책 lulu+열기")
        add(8, "격리 상태 새로고침", .read, "ClamAV 격리 항목 목록",
            shown("격리 상태 새로고침") + lookOnly, "격리+상태 격리+새로고침 clamav+격리상태")
        add(8, "격리 폴더 열기", .read, "ClamAV 격리 폴더",
            shown("격리 폴더 열기") + "제목상 폴더를 여는 동작입니다.", "격리+폴더 격리폴더+열기 clamav+격리폴더")

        // 접근 정책
        add(WorkPage.accessPolicy.rawValue, "테스트 IP 판정", .read, "활성 정책으로 IP 하나를 시험 판정",
            shown("활성 정책으로 테스트 IP 판정") + lookOnly, "테스트+ip+판정 활성정책+판정 ip+판정")
        add(WorkPage.accessPolicy.rawValue, "접근 규칙 IPv4·IPv6", .change, "IPv4·IPv6 허용·차단 규칙",
            shown("접근 규칙 · IPv4 및 IPv6") + "규칙을 바꾸면 접속 허용·차단에 영향을 줍니다. " + unknownDiff,
            "ipv4 ipv6 접근규칙+편집")
        add(WorkPage.accessPolicy.rawValue, "정책 JSON 내보내기", .change, "접근 정책을 파일로 저장",
            shown("정책 JSON 내보내기…") + unknownDiff, "정책+json+내보내 접근정책+json 정책+내보내기")
        add(WorkPage.accessPolicy.rawValue, "검토한 정책 배포", .change, "검토를 마친 접근 정책 적용",
            shown("검토한 정책 배포…") + "배포한 정책은 이후 접속 허용·차단에 영향을 줍니다. " + unknownDiff,
            "정책+배포 접근정책+배포 검토+정책+배포")
        add(WorkPage.accessPolicy.rawValue, "이전 확정 정책 복원", .change, "직전에 확정한 접근 정책으로 되돌리기",
            shown("이전 확정 정책 복원") + unknownDiff, "이전+정책+복원 정책+복원 접근정책+롤백")

        // Git 계정
        add(6, "GitHub 연결 추가", .change, "GitHub 계정 연결",
            shown("GitHub 연결 추가…") + "계정 자격 증명은 이 사전이 다루지 않습니다. " + unknownDiff,
            "github+연결추가 깃허브+연결+추가 gh+로그인")
        add(6, "GitHub 인증 확인", .read, "GitHub API·SSH 인증 상태",
            shown("GitHub API·SSH 인증 확인…", "GitHub 인증 진단") + lookOnly, "github+인증+확인 깃허브+인증 github+ssh+인증")
        add(6, "GitHub SSH 관리 권한 승인", .change, "GitHub SSH 키 관리 권한",
            shown("GitHub SSH 관리 권한 승인…") + unknownDiff, "github+ssh+권한 깃허브+관리권한")
        add(6, "Git 계정 전환", .change, "사용할 Git 계정 선택",
            shown("계정 전환") + unknownDiff, "git계정+전환 깃계정+전환")
        add(6, "Git 계정 로그아웃", .change, "로그인한 Git 계정 연결 해제",
            shown("로그아웃…") + unknownDiff, "git계정+로그아웃 깃계정+로그아웃 gh+로그아웃")
        add(6, "계정·접근 범위 확인", .read, "Git 계정과 저장소 접근 범위",
            shown("계정 및 접근 확인") + lookOnly, "계정+접근+확인 git계정+접근범위")
        add(6, "GitLab 호스트 선택", .change, "연결할 GitLab 호스트",
            shown("GitLab 호스트") + unknownDiff, "gitlab+호스트 gitlab+셀프호스트")

        // SSH
        add(17, "SSH 연결 확인", .read, "등록된 SSH 접속 대상 연결",
            shown("SSH 연결 확인") + lookOnly + " 대상 서버에 접속을 시도할 수 있습니다.", "ssh+연결확인 ssh+접속+확인")
        add(17, "SSH 인증 시험", .read, "선택한 키로 SSH 인증을 시도",
            shown("SSH 인증 시험") + "대상 서버에 인증을 시도하는 조회 동작입니다.", "ssh+인증시험 ssh+인증+시험")
        add(17, "SSH 별칭 저장", .change, "SSH 접속 대상의 별칭",
            shown("SSH 별칭 저장…") + unknownDiff, "ssh+별칭+저장 ssh+별칭 호스트별칭")
        add(17, "SSH 별칭 해제", .change, "저장한 SSH 별칭",
            shown("별칭 해제…") + unknownDiff, "ssh+별칭+해제 별칭+해제")
        add(17, "공개키 복사", .read, "SSH 공개키를 복사",
            shown("공개키 복사") + "제목상 공개키를 복사하는 동작이며 개인키는 다루지 않습니다.", "공개키+복사 ssh+공개키+복사")
        add(17, "호스트 지문 확인", .read, "접속 대상의 호스트 지문",
            shown("호스트 지문 확인…") + lookOnly, "호스트+지문+확인 ssh+지문")
        add(17, "호스트 지문·보관 키 관리", .change, "저장된 호스트 지문과 보관 키",
            shown("호스트 지문 및 보관 키 관리…") + unknownDiff, "호스트+지문+보관키 지문+보관키+관리")
        add(17, "기존 SSH 키 회수", .change, "더 이상 쓰지 않을 기존 키",
            shown("기존 키 회수…", "회수할 기존 키") + unknownDiff, "기존키+회수 ssh+키+회수")
        add(17, "키체인·에이전트에 키 추가", .change, "SSH 키를 키체인·ssh-agent에 등록",
            shown("키체인·에이전트에 추가…") + unknownDiff, "키체인+에이전트+추가 ssh+키체인+추가")
        add(17, "키체인에서 키 삭제", .change, "키체인에 저장된 SSH 키",
            shown("키체인에서 삭제…") + "삭제한 키는 되돌리지 못할 수 있으니 백업 여부를 먼저 확인합니다. " + unknownDiff,
            "키체인+삭제 ssh+키+삭제")
        add(17, "터미널에서 SSH 키 생성", .change, "터미널로 새 SSH 키 만들기",
            shown("터미널에서 키 생성…") + unknownDiff, "ssh+키+생성 터미널+키생성")
        add(17, "기본 SSH 키 지정", .change, "인증을 거친 뒤 기본으로 쓸 키",
            shown("인증 후 기본 키 지정…") + unknownDiff, "기본키+지정 ssh+기본키 인증+기본키")

        // 업무 계정
        add(9, "인터넷 계정 설정 열기", .read, "macOS 인터넷 계정 설정 화면 열기",
            shown("인터넷 계정 설정…") + "제목상 설정 화면으로 이동하는 동작이며 계정 추가·삭제는 그 화면에서 직접 합니다.",
            "인터넷계정+설정 icloud+계정+설정")
        add(9, "계정별 읽기 확인", .read, "계정별 메일·캘린더 읽기 가능 여부",
            shown("계정별 읽기 확인…") + lookOnly, "계정별+읽기 캘린더+읽기+확인 메일+읽기+확인")
        add(9, "기본 캘린더 쓰기 허용", .change, "기본 캘린더에 이 앱이 일정을 쓰도록 허용",
            shown("기본 캘린더에 쓰기 허용…") + unknownDiff, "캘린더+쓰기+허용 기본캘린더+쓰기")

        // 프로젝트 · 작업·이슈
        add(ProjectSection.tasks, "이슈 조회", .read, "연결한 저장소의 이슈",
            shown("이슈 조회", "Issue·PR 조회") + lookOnly, "이슈+조회 issue+조회")
        add(ProjectSection.tasks, "PR·MR 조회·새로고침", .read, "연결한 저장소의 PR·MR",
            shown("PR·MR 조회", "PR 새로고침") + lookOnly, "pr+mr+조회 pr+새로고침")
        add(ProjectSection.tasks, "이슈 본문·댓글 조회", .read, "선택한 이슈의 본문과 댓글",
            shown("본문·댓글 조회") + lookOnly, "이슈+본문+댓글 본문+댓글+조회")
        add(ProjectSection.tasks, "이슈 작성", .change, "원격 저장소에 새 이슈 올리기",
            shown("이슈 작성…", "이슈 생성·댓글 허용 (건별 승인)") + "원격 서비스에 글이 올라가므로 건별 승인 항목을 확인합니다. " + unknownDiff,
            "이슈+작성 이슈+생성+허용")

        // 프로젝트 · 개발 환경 파일
        add(ProjectSection.tests, "빌드·테스트 명령 보기", .read, "선택한 프로젝트의 빌드·테스트 명령",
            shown("빌드·테스트 명령 보기") + lookOnly, "빌드+테스트+명령 빌드테스트+명령보기")
        add(ProjectSection.tests, "최근 빌드·테스트 이력", .read, "프로젝트별 최근 빌드와 테스트 결과",
            shown("프로젝트별 최근 빌드 및 테스트") + lookOnly, "최근+빌드+테스트 프로젝트+최근빌드")
        add(ProjectSection.tests, "승인 후 테스트 실행", .change, "선택한 프로젝트의 테스트 명령",
            shown("프로젝트 테스트", "승인 후 실행") + "승인한 명령만 실행됩니다. " + unknownDiff, "프로젝트+테스트+실행 빌드+승인후실행")
        add(ProjectSection.settings, "마지막 화면 복원", .change, "이 프로젝트를 다시 열 때 마지막 화면으로 돌아가기",
            shown("이 프로젝트의 마지막 화면 복원") + "이 Mac에만 저장되며 권한·승인은 복원하지 않습니다.", "마지막화면+복원 프로젝트+복원+끄기")
        add(ProjectSection.settings, "재열기 기록 지우기", .change, "이 프로젝트의 재열기 기록",
            shown("이 프로젝트 재열기 기록 지우기") + "프로젝트 파일은 지우지 않습니다.", "재열기+기록+지우기 프로젝트+재열기+기록")
        add(ProjectSection.settings, "복원 기록 지우기", .change, "이 프로젝트의 복원 기록",
            shown("이 프로젝트의 복원 기록 지우기") + "프로젝트 파일은 지우지 않습니다.", "복원+기록+지우기 프로젝트+복원기록")
        add(ProjectSection.settings, "기본 시작 화면 선택", .change, "프로젝트를 열 때 처음 보일 화면",
            shown("기본 시작 화면") + unknownDiff, "기본+시작화면+프로젝트 시작화면+선택")
        add(18, "프로젝트 폴더 추가", .change, "프로젝트 목록에 넣을 폴더",
            shown("프로젝트 폴더 선택…") + unknownDiff, "프로젝트폴더+선택 로컬프로젝트+폴더+추가")
        add(18, "즐겨찾기 프로젝트만 보기", .read, "프로젝트 목록 필터",
            shown("즐겨찾기만") + lookOnly, "즐겨찾기+프로젝트+목록 즐겨찾기만+보기")
        add(18, "사이드바에 고정", .change, "프로젝트를 사이드바에 고정·해제",
            shown("사이드바에 고정", "고정 해제") + unknownDiff, "사이드바+고정 사이드바+고정해제")
        add(15, "만들고 열기", .change, "새 프로젝트 폴더 생성 뒤 열기",
            shown("만들고 열기") + "생성 전에 이름과 위치를 확인합니다. " + unknownDiff, "프로젝트+만들고열기 새프로젝트+열기")
        add(15, "docs 표준 하위 폴더", .change, "새 프로젝트의 docs/ 하위 폴더",
            shown("docs/ 표준 하위 폴더 만들기") + unknownDiff, "docs+하위폴더 프로젝트+docs+폴더")
        add(15, "deliverables.json 만들기", .change, "새 프로젝트의 .maru/deliverables.json",
            shown(".maru/deliverables.json 만들기") + unknownDiff, "deliverables+json maru+deliverables")
        add(21, "워크트리 삭제 검토", .change, "선택한 프로젝트의 워크트리 폴더",
            shown("워크트리 삭제 검토…") + "삭제는 폴더를 지웁니다. " + unknownDiff, "워크트리+삭제 worktree+삭제")
        add(21, "워크트리 양식 조회", .read, "워크트리 생성 양식",
            shown("워크트리 양식 조회") + lookOnly, "워크트리+양식 worktree+양식")
        add(21, "HEAD·추적 브랜치 읽기", .read, "현재 HEAD와 추적 브랜치",
            shown("HEAD 읽기", "추적 브랜치 · 로컬 기준") + lookOnly, "head+읽기 추적브랜치+기준 워크트리+head")
        add(22, "해시 비교", .read, "파일 해시 비교",
            shown("해시 비교") + lookOnly, "해시+비교 sha256+비교")
        add(22, "해시 복사", .read, "파일 해시를 복사",
            shown("해시 복사") + "제목상 해시 문자열을 복사하는 동작입니다.", "해시+복사 sha256+복사")
        add(22, "무결성 검사", .read, "선택한 파일의 무결성",
            shown("무결성 검사") + lookOnly, "무결성+검사 체크섬+검사")
        add(24, "새 ADR 생성", .change, "프로젝트 ADR 문서",
            shown("새 ADR 생성") + unknownDiff, "adr+생성 새adr")
        add(24, "ADR 목록 생성·갱신", .change, "ADR 목록 문서",
            shown("ADR 목록 생성·갱신") + unknownDiff, "adr+목록+갱신 adr+목록+생성")
        add(24, "인수인계서 열기", .read, "프로젝트 인수인계서",
            shown("인수인계서 열기") + "제목상 문서를 여는 동작입니다.", "인수인계서+열기 인수인계+문서+열기")
        add(24, "릴리즈 초안", .change, "릴리즈 노트 초안",
            shown("릴리즈 초안…") + unknownDiff, "릴리즈+초안 릴리즈노트+초안")
        add(24, "필수 산출물 검토 완료", .change, "산출물 검토 완료 표시",
            shown("산출물 검토", "필수 산출물 검토 완료") + unknownDiff, "산출물+검토+완료 필수산출물+검토")
        add(24, "README 미리보기", .read, "프로젝트 README",
            shown("README 미리보기") + lookOnly, "readme+미리보기")

        // 개발 환경
        add(3, "Brewfile 내보내기", .change, "설치된 Homebrew 패키지 목록을 Brewfile로 저장",
            shown("Brewfile 내보내기…") + unknownDiff, "brewfile+내보내 패키지+내보내")
        add(3, "Brewfile·JSON 가져오기", .change, "저장해 둔 패키지 목록 불러오기",
            shown("JSON 또는 Brewfile 가져오기…") + unknownDiff, "brewfile+가져오 패키지+가져오 brewfile+json")
        add(3, "패키지 일괄 설치", .change, "선택한 Homebrew 패키지 여러 개",
            shown("패키지 일괄 설치…") + "설치는 이 Mac의 패키지를 바꿉니다. " + unknownDiff, "패키지+일괄+설치 brew+일괄설치")
        add(3, "개별 패키지 검색", .read, "Homebrew 패키지 이름 검색",
            shown("개별 패키지 검색") + lookOnly, "패키지+검색+개별 brew+패키지검색")
        add(11, "런타임 버전 선택", .change, "Java·Node·Python 사용 버전",
            shown("런타임 버전 선택", "런타임 관리") + unknownDiff, "런타임+버전+선택 런타임+관리+버전")
        add(11, "언어 런타임 관리", .change, "이 Mac의 mise·uv 언어 런타임",
            shown("이 Mac의 언어 런타임 관리…", "mise · 홈 활성", "uv") + unknownDiff, "언어런타임+관리 mise uv+python")
        add(11, "런타임 버전·설정 복원", .change, "저장해 둔 런타임 버전과 설정",
            shown("런타임 버전 및 설정 복원…") + unknownDiff, "런타임+설정+복원 런타임+버전+복원")
        add(16, "개발 터미널 열기", .read, "개발용 터미널 열기",
            shown("개발 터미널 열기", "개발 터미널") + "제목상 터미널을 여는 동작입니다.", "개발터미널+열기 ghostty+터미널+열기")
        add(16, "OMP 함께 시작", .change, "개발 시작 때 OMP도 같이 열기",
            shown("OMP 함께 시작") + unknownDiff, "omp+함께+시작 개발시작+omp")
        add(12, "점검표 저장", .change, "환경 점검 체크리스트 상태",
            shown("점검표 저장…", "점검표 저장") + unknownDiff, "점검표+저장 환경점검+점검표")
        add(12, "직접 점검 완료 표시", .change, "사용자가 직접 확인한 항목 표시",
            shown("직접 점검 완료") + unknownDiff, "직접점검+완료 체크리스트+직접점검")
        add(10, "구성 내보내기", .change, "이 Mac의 개발 구성을 파일로 저장",
            shown("구성 내보내기…") + unknownDiff, "구성+내보내기+개발 개발구성+내보내기")
        add(10, "구성 가져오기", .change, "저장해 둔 개발 구성 불러오기",
            shown("구성 가져오기…") + unknownDiff, "구성+가져오기+개발 개발구성+가져오기")
        add(10, "현재 설정 백업", .change, "이 Mac의 현재 개발 설정",
            shown("현재 설정 백업…") + unknownDiff, "현재설정+백업 설정백업+지금")
        add(10, "설치 되돌리기", .change, "이전 설치 상태로 되돌리기",
            shown("설치 되돌리기…") + unknownDiff, "설치+되돌리기 설치+롤백")
        add(10, "설치 미리보기", .read, "설치할 항목의 변경 미리보기",
            shown("설치 미리보기…", "개발 준비 · 변경 미리보기") + "미리보기는 이 사전이 아니라 그 화면이 계산합니다.", "설치+미리보기 개발준비+변경미리보기")

        // 연결 · 기기·스토리지
        add(WorkPage.peers.rawValue, "지금 동기화", .change, "등록한 다른 Mac과의 동기화",
            shown("지금 동기화") + unknownDiff, "기기+지금동기화 workbench+동기화+지금")
        add(WorkPage.peers.rawValue, "동기화 일시 중지·재개", .change, "다른 Mac과의 동기화 진행",
            shown("동기화 일시 중지", "동기화 재개") + unknownDiff, "동기화+일시중지 동기화+재개")
        add(WorkPage.peers.rawValue, "충돌 양본 비교", .read, "동기화 충돌이 난 양쪽 판본",
            shown("충돌 양본 비교") + lookOnly, "충돌+양본+비교 동기화+충돌+비교")
        add(WorkPage.peers.rawValue, "구성 이전 전송", .change, "새 Mac으로 보낼 구성",
            shown("보낼 구성 선택…", "보낼 내용 미리 보기", "중계기로 전송…") + "전송 전에 내용을 미리 볼 수 있습니다. " + unknownDiff,
            "구성이전+전송 중계기+전송 구성이전+파일")
        add(WorkPage.deviceDesk.rawValue, "iPhone 미러링 열기", .mixed, "iPhone 화면 미러링",
            shown("iPhone 미러링 열기", "Apple 미러링 입력 승인") + "입력 제어는 별도 승인 항목이 있습니다. " + unknownDiff,
            "iphone+미러링 아이폰+미러링 미러링+입력+승인")
        add(WorkPage.deviceDesk.rawValue, "APK 설치", .change, "Android 기기에 APK 설치",
            shown("APK 선택·설치…", "APK 1개 설치 승인") + "설치는 기기를 바꿉니다. " + unknownDiff, "apk+설치 안드로이드+apk+설치")
        add(WorkPage.deviceDesk.rawValue, "공유 시작", .change, "이 Mac의 공유 시작",
            shown("공유 시작") + "공유는 접근 범위를 바꿉니다. " + unknownDiff, "공유+시작+기기 호스트+공유+시작")
        add(WorkPage.deviceDesk.rawValue, "공유 중지", .change, "이 Mac의 공유 중지",
            shown("공유 중지") + unknownDiff, "공유+중지+기기 호스트+공유+중지")
        add(WorkPage.volumeDesk.rawValue, "양방향 동기화", .change, "두 저장 위치의 양방향 동기화",
            shown("양방향 동기화", "선택한 기기와 전체 폴더의 삭제 전파 승인 · 충돌 양본 및 이전 버전 보존") + "삭제 전파는 별도 승인 항목이 있습니다. " + unknownDiff,
            "양방향+동기화+스토리지 syncthing+양방향")
        add(WorkPage.volumeDesk.rawValue, "한 방향 반영", .change, "원본 쪽 변경을 대상에 반영",
            shown("한 방향으로 반영", "차이 확인 · 선택만 적용") + unknownDiff, "한방향+반영+동기화 rclone+한방향")
        add(28, "원격 판본 비교", .read, "원격 서버 도구의 판본 차이",
            shown("원격 판본 비교…", "원격 판본 재조회 및 미리보기") + lookOnly, "원격+판본+비교 서버도구+판본")
        add(28, "원격 결과 확인", .read, "원격 복원 뒤 결과",
            shown("원격 결과 확인") + "결과가 불명확하면 같은 작업을 다시 실행하지 않고 먼저 이 조회로 확인합니다.", "원격+결과+확인 복원+결과+확인")

        // 점검 보고서
        add(4, "보고서 Markdown 내보내기", .change, "점검 보고서를 Markdown 파일로 저장",
            shown("Markdown 내보내기") + unknownDiff, "보고서+markdown 점검+markdown 점검+마크다운")
        add(4, "보고서 TXT 내보내기", .change, "점검 보고서를 텍스트 파일로 저장",
            shown("TXT 내보내기…") + unknownDiff, "보고서+txt 점검+텍스트+내보내기")
        add(4, "점검 기간 보기", .read, "이 Mac 날짜 기준 점검 기간",
            shown("점검 기간 · 이 Mac의 날짜 기준", "기간 보기") + lookOnly, "점검+기간+보기 보고서+기간")
        add(4, "직전 점검과 비교", .read, "저장된 점검 기록과 직전 점검의 차이",
            shown("직전 점검과 비교", "저장된 점검 기록") + lookOnly, "직전+점검+비교 점검기록+비교")
        add(4, "점검일 알림", .change, "다음 점검일 오전 9시 알림",
            shown("다음 점검일 오전 9시에 이 Mac에서 알림") + unknownDiff, "점검일+알림 정기점검+알림")

        // 로그·운영
        add(WorkPage.incidentLog.rawValue, "로그 파일 등록", .change, "수집할 로컬 로그 파일",
            shown("로그 파일 등록…", "로그 원천 · 로컬 파일") + unknownDiff, "로그파일+등록 로그원천+등록")
        add(WorkPage.incidentLog.rawValue, "로그 지금 수집", .change, "등록한 로그 원천의 기록 수집",
            shown("지금 수집", "앱 종료 후 로그 수집") + unknownDiff, "로그+지금+수집 로그+수집+앱종료")
        add(WorkPage.incidentLog.rawValue, "로그 수집 예약", .change, "로그 수집 예약",
            shown("수집 예약…") + unknownDiff, "로그+수집예약 수집+예약+로그")
        add(WorkPage.serviceHealth.rawValue, "서비스 상태 지금 확인", .read, "등록한 서비스의 현재 상태",
            shown("서비스 상태 지금 확인") + lookOnly, "서비스상태+지금확인 서비스+상태+지금")
        add(WorkPage.services.rawValue, "서비스 재시작", .change, "개발환경 서비스",
            shown("재시작…") + "실행 중인 서비스가 잠시 끊깁니다. " + unknownDiff, "서비스+재시작 서비스+다시시작")
        add(WorkPage.services.rawValue, "서비스 강제 종료", .change, "개발환경 서비스",
            shown("강제 종료…") + "저장되지 않은 작업이 사라질 수 있습니다. " + unknownDiff, "서비스+강제종료 서비스+강제+종료")
        add(WorkPage.backup.rawValue, "백업 계획", .change, "운영환경 백업 계획",
            shown("백업 계획…") + unknownDiff, "백업+계획 운영+백업+계획")
        add(WorkPage.backup.rawValue, "복구 검토", .read, "운영환경 복구 대상과 영향",
            shown("복구 검토…") + "복구 실행은 별도 승인 항목입니다.", "복구+검토 백업+복구+검토")
        add(WorkPage.backup.rawValue, "복구 내역 저장", .change, "복구 결과 기록",
            shown("복구 내역 저장") + unknownDiff, "복구내역+저장 복구+내역+저장")
        add(WorkPage.monitor.rawValue, "모니터링 구성", .change, "모니터링 도구 구성",
            shown("모니터링 구성…") + unknownDiff, "모니터링+구성 모니터링도구+구성")
        add(WorkPage.notify.rawValue, "알림 채널 구성", .change, "운영 알림 채널",
            shown("알림 채널 구성…") + unknownDiff, "알림채널+구성 운영소통+채널+구성")
        add(WorkPage.notify.rawValue, "알림 시험 발송", .change, "구성한 채널로 시험 메시지 보내기",
            shown("시험 발송") + "외부 채널로 메시지가 나갑니다. " + unknownDiff, "알림+시험발송 채널+시험발송")
        add(WorkPage.management.rawValue, "전체 변경 기록 보기", .read, "이 Mac의 환경 변경 기록",
            shown("전체 변경 기록 보기", "변경 기록 · 이 Mac") + lookOnly, "전체+변경기록 변경기록+보기")
        add(WorkPage.app.rawValue, "업데이트 확인", .read, "MARU WorkBench 새 판본 확인",
            shown("업데이트 확인") + lookOnly, "업데이트+확인 앱+새판본+확인")
        add(WorkPage.app.rawValue, "업데이트 전 점검", .read, "업데이트 전 앱 상태 점검",
            shown("업데이트 전 점검…") + lookOnly, "업데이트+전점검 업데이트전+점검")
        add(WorkPage.app.rawValue, "이전 버전 복원", .change, "앱을 이전 판본으로 복원",
            shown("이전 버전 복원", "이 판본을 새 사본으로 복원…") + "사용자 승인 뒤에만 진행됩니다. " + unknownDiff, "이전버전+복원 앱+이전판본+복원")
        add(WorkPage.app.rawValue, "앱과 CLI 제거 검토", .change, "MARU WorkBench 앱과 CLI",
            shown("앱과 CLI 제거 검토…") + unknownDiff, "앱+cli+제거 앱제거+검토")
        add(WorkPage.app.rawValue, "앱 서명·버전 확인", .read, "설치된 앱의 서명과 판본",
            shown("서명·버전 확인…", "설치 판본 확인 · 예약 읽기") + lookOnly, "서명+버전+확인 앱+서명+확인")

        // 이 Mac 설정
        add(WorkPage.macPreferences.rawValue, "Dock·Finder 설정", .change, "Dock과 Finder 표시 설정",
            shown("Dock·Finder…") + unknownDiff, "dock+finder+설정 dock+자동숨김")
        add(WorkPage.macPreferences.rawValue, "전체 디스크 접근 권한 설정", .mixed, "전체 디스크 접근 권한",
            shown("전체 디스크 접근 권한 설정…") + "권한은 macOS 설정에서 직접 허용합니다. " + unknownDiff, "전체디스크+접근 전체디스크+권한")
        add(WorkPage.macPreferences.rawValue, "깨어 있기", .change, "잠자기 방지",
            shown("깨어 있기…") + unknownDiff, "깨어있기 잠자기+방지 mac+깨어있기")
        add(WorkPage.macPreferences.rawValue, "설정 프리셋 저장", .change, "이 Mac 설정 프리셋",
            shown("프리셋 저장…", "프리셋 저장") + unknownDiff, "프리셋+저장 설정프리셋+저장")
        add(WorkPage.macPreferences.rawValue, "원래 값으로 복구", .change, "이 앱이 바꾸기 전의 설정 값",
            shown("원래 값으로 복구", "기본값 복원…") + unknownDiff, "원래값+복구 mac설정+원래값 기본값+복원+프리셋")
        add(WorkPage.macPreferences.rawValue, "관리자 승인 후 변경", .change, "관리자 권한이 필요한 설정",
            shown("관리자 승인 후 변경", "관리자 승인 후 적용") + unknownDiff, "관리자승인+변경 관리자승인+적용")

        // 스프린트
        add(WorkPage.sprint.rawValue, "새 스프린트 만들기", .change, "새 스프린트",
            shown("새 스프린트") + unknownDiff, "새스프린트 스프린트+만들기")
        add(WorkPage.sprint.rawValue, "스프린트 복제", .change, "기존 스프린트의 사본",
            shown("스프린트 복제") + unknownDiff, "스프린트+복제")
        add(WorkPage.sprint.rawValue, "스프린트 삭제", .change, "스프린트와 소속 작업·예약",
            shown("스프린트 삭제…", "소속 작업과 예약도 함께 삭제") + "함께 삭제 여부를 고르는 항목이 있습니다. " + unknownDiff, "스프린트+삭제 스프린트+지우기")
        add(WorkPage.sprint.rawValue, "스프린트 작업 등록", .change, "스프린트에 넣을 작업",
            shown("새 작업", "작업 등록") + unknownDiff, "스프린트+작업+등록 새작업+등록")
        add(WorkPage.sprint.rawValue, "스프린트 작업 편집", .change, "스프린트 작업 내용",
            shown("작업 편집") + unknownDiff, "스프린트+작업+편집")
        add(WorkPage.sprint.rawValue, "스프린트 작업 삭제", .change, "스프린트 작업",
            shown("작업 삭제…") + unknownDiff, "스프린트+작업+삭제")
        add(WorkPage.sprint.rawValue, "다음 작업 이어가기", .change, "스프린트에서 다음에 할 작업",
            shown("작업 이어가기") + unknownDiff, "다음작업+이어가기 다음작업+이어하기 스프린트+이어가기")
        add(WorkPage.sprint.rawValue, "새 계획서", .change, "스프린트 계획서",
            shown("새 계획서") + unknownDiff, "새계획서 스프린트+계획서+만들기")
        add(WorkPage.sprint.rawValue, "새 노트", .change, "스프린트 노트",
            shown("새 노트") + unknownDiff, "새노트 스프린트+노트+만들기")
        add(WorkPage.sprint.rawValue, "빠른 메모 저장", .change, "스프린트 빠른 메모",
            shown("메모 저장", "빠른 메모") + unknownDiff, "빠른메모+저장 스프린트+메모+저장")
        add(WorkPage.sprint.rawValue, "시간표 주 이동", .read, "스프린트 시간표의 주",
            shown("이전 주", "이번 주", "다음 주", "주 전체") + lookOnly, "시간표+이전주 시간표+이번주 시간표+다음주")
        add(WorkPage.sprint.rawValue, "시간 예약", .change, "스프린트 시간표의 시간 블록",
            shown("시간 예약") + unknownDiff, "시간예약+스프린트 시간표+시간예약")
        add(WorkPage.sprint.rawValue, "예약 편집", .change, "스프린트 시간표의 예약",
            shown("예약 편집") + unknownDiff, "시간표+예약+편집 스프린트+예약+편집")
        add(WorkPage.sprint.rawValue, "예약 삭제", .change, "스프린트 시간표의 예약",
            shown("예약 삭제…", "선택한 반복 예약의 모든 회차 삭제 · 과거 이력 포함") + "반복 예약은 모든 회차와 과거 이력까지 지우는 선택이 있습니다. " + unknownDiff,
            "시간표+예약+삭제 반복예약+삭제")
        add(WorkPage.sprint.rawValue, "알림 10분 미루기", .change, "스프린트 알림 시각",
            shown("10분 미루기") + unknownDiff, "10분+미루기 스프린트+알림+미루기")
        add(WorkPage.sprint.rawValue, "반복 회차 추가", .change, "반복 예약의 회차",
            shown("반복 회차 추가") + unknownDiff, "반복+회차+추가 시간표+반복+회차")
        add(WorkPage.sprint.rawValue, "반복 회차 제외", .change, "반복 예약 중 한 회차",
            shown("이 회차 제외") + unknownDiff, "이회차+제외 반복+회차+제외")
        add(WorkPage.sprint.rawValue, "휴지통으로 이동", .change, "스프린트 항목",
            shown("휴지통으로 이동") + "휴지통에서 복원할 수 있습니다. " + unknownDiff, "휴지통+이동 스프린트+휴지통+이동")
        add(WorkPage.sprint.rawValue, "휴지통 비우기", .change, "스프린트 휴지통",
            shown("휴지통 비우기…", "영구 삭제…") + "비운 항목은 복원할 수 없습니다. " + unknownDiff, "휴지통+비우기 휴지통+영구삭제")
        add(WorkPage.sprint.rawValue, "휴지통에서 복원", .change, "휴지통의 스프린트 항목",
            shown("원래 위치로 복원", "겹치는 시간 그대로 복원", "시간표에서 다시 예약하기") + unknownDiff, "휴지통+복원 원래위치+복원 겹치는+시간+복원")
        add(WorkPage.sprint.rawValue, "스프린트 개선안 만들기", .mixed, "스프린트 개선 제안",
            shown("개선안 만들기…", "위 내용만 한 번 전송 승인·제안 요청") + "모델로 보내는 단계는 별도 승인 항목을 거칩니다. " + unknownDiff,
            "개선안+만들기 스프린트+개선안 llm+개선안")
        add(WorkPage.sprint.rawValue, "시간 블록 캘린더 파일 저장", .change, "시간 블록을 캘린더 파일로 저장",
            shown("시간 블록 보내기", "캘린더 파일 저장…") + unknownDiff, "시간블록+캘린더 캘린더파일+저장")

        // 지식관리
        add(WorkPage.knowledgeSearch.rawValue, "선택 근거로 질문 보내기", .mixed, "선택한 구절만 근거로 한 질문",
            shown("선택한 구절 · 아래 내용만 근거로 사용합니다", "질문 전송…", "질문 전송 확인…") + "전송 확인 단계가 따로 있습니다. " + unknownDiff,
            "근거+질문+전송 선택구절+질문 질문+전송+확인")
        add(WorkPage.knowledgeSearch.rawValue, "검색 재구성", .change, "지식 검색 색인",
            shown("검색 재구성", "검색 색인이 오래되었습니다") + "원문은 바꾸지 않습니다. " + unknownDiff, "검색+재구성 검색색인+오래 색인+재구성")
        add(WorkPage.knowledgeSearch.rawValue, "발췌와 출처 저장", .change, "검색 결과의 발췌와 출처",
            shown("발췌와 출처 저장") + unknownDiff, "발췌+출처+저장 근거+발췌+저장")
        add(WorkPage.knowledgeSearch.rawValue, "원문 구간 자료함 저장", .change, "선택한 원문 구간",
            shown("선택한 원문 구간을 자료함에 저장") + unknownDiff, "원문구간+자료함 원문+자료함+저장")
        add(WorkPage.knowledgeSearch.rawValue, "출처 복사", .read, "인용 출처",
            shown("출처 복사") + "제목상 출처 문구를 복사하는 동작입니다.", "출처+복사 인용+출처+복사")
        add(WorkPage.knowledgeSearch.rawValue, "프로젝트 QMD 색인 함께 검색", .read, "선택한 프로젝트의 QMD 색인",
            shown("선택한 프로젝트의 QMD 색인에서도 검색") + lookOnly, "qmd+검색+프로젝트 프로젝트+qmd")
        add(WorkPage.knowledgeLibrary.rawValue, "자료함에 추가", .change, "자료 보관함",
            shown("자료함에 추가") + "분류 정보만 바꾸며 원문은 유지합니다. " + unknownDiff, "자료함+추가 지식+자료함+추가")
        add(WorkPage.knowledgeLibrary.rawValue, "분류 저장", .change, "자료의 컬렉션·태그",
            shown("분류 저장", "분류 관리") + "분류 정보만 바꾸며 원문은 유지합니다. " + unknownDiff, "분류+저장+태그 자료+분류+저장 컬렉션+분류+관리")
        add(WorkPage.knowledgeLibrary.rawValue, "자료 삭제", .change, "보관함의 자료 항목",
            shown("자료 삭제") + unknownDiff, "자료삭제+보관함 보관함+삭제")
        add(WorkPage.knowledgeLibrary.rawValue, "북마크 추가", .change, "자료 북마크",
            shown("북마크") + unknownDiff, "북마크+추가 자료+북마크")
        add(WorkPage.knowledgeSources.rawValue, "외장 저장소 추가", .change, "외장 SSD·NAS 폴더",
            shown("저장소 추가…", "보관함 선택") + "추가한 저장소는 색인 대상이 됩니다. " + unknownDiff, "외장ssd+추가 nas+추가 지식저장소+추가")
        add(WorkPage.knowledgeSources.rawValue, "발견한 폴더 연결", .change, "새로 발견한 폴더",
            shown("발견한 폴더 연결…", "후보 폴더") + unknownDiff, "발견한폴더+연결 후보폴더+연결")
        add(WorkPage.knowledgeSources.rawValue, "민감 폴더 파일명만 색인", .change, "민감한 폴더의 색인 범위",
            shown("민감한 폴더 · 파일명만 색인") + unknownDiff, "민감한폴더+색인 파일명만+색인")
        add(WorkPage.knowledgeJobs.rawValue, "색인 비우기", .change, "지식 색인",
            shown("색인 비우기…") + "원문은 지우지 않지만 다시 색인하기 전까지 검색이 비어 있을 수 있습니다. " + unknownDiff, "색인+비우기 지식색인+삭제")
        add(WorkPage.knowledgeJobs.rawValue, "실패한 색인 재실행 검토", .mixed, "실패한 색인 작업",
            shown("실패 작업 재실행 검토…", "실패만 다시 검토…") + "결과를 모르는 작업은 다시 실행하기 전에 상태부터 조회합니다. " + unknownDiff,
            "실패+색인+재실행 색인+실패+재시도")
        add(WorkPage.expert.rawValue, "분야 평가", .mixed, "선택한 분야의 평가",
            shown("선택 분야 평가", "정답으로 평가", "정답 없는 질문으로 평가") + unknownDiff, "선택분야+평가 정답+평가+전문가 정답없는질문+평가")
        add(WorkPage.expert.rawValue, "사전 기준 판정 기록", .change, "사전 기준에 따른 판정",
            shown("사전 기준으로 판정·기록", "판정 저장") + "판정 기록은 추가로만 남는지 이 사전이 확인하지 못했습니다. " + unknownDiff,
            "사전기준+판정 판정+저장+전문가")
        add(WorkPage.expertRules.rawValue, "판정 규칙 비교", .read, "판정 규칙 판본 차이",
            shown("규칙 비교") + lookOnly, "규칙+비교+판정 판정규칙+비교")

        // LLM·에이전트
        add(WorkPage.macLLM.rawValue, "GGUF 파일 추가", .change, "로컬 모델 파일",
            shown("GGUF 파일 추가…") + "디스크에 모델 파일이 늘어납니다. " + unknownDiff, "gguf+추가 gguf+파일+추가")
        add(WorkPage.macLLM.rawValue, "GGUF·LoRA 보관함 열기", .read, "로컬 모델 보관함",
            shown("GGUF · LoRA 보관함 열기") + "제목상 보관함을 여는 동작입니다.", "gguf+lora+보관함 lora+보관함 gguf+보관함")
        add(WorkPage.macLLM.rawValue, "모델 다운로드", .change, "로컬 모델 내려받기",
            shown("모델 다운로드…") + "내려받은 모델은 디스크를 차지합니다. " + unknownDiff, "모델+다운로드+로컬 splash+다운로드")
        add(WorkPage.macLLM.rawValue, "로컬 모델 목록 조회", .read, "이 Mac에 설치된 모델",
            shown("로컬 모델 목록 조회", "설치 모델 조회") + lookOnly, "로컬+모델+목록 설치+모델+조회")
        add(WorkPage.remoteLLM.rawValue, "원격 추론 터널 연결", .change, "원격 LLM 서버로 가는 터널",
            shown("원격 추론 터널 연결…", "SSH 터널 주소 입력") + unknownDiff, "추론터널+연결 원격llm+터널+연결")
        add(WorkPage.remoteLLM.rawValue, "원격 추론 터널 종료", .change, "원격 LLM 터널",
            shown("원격 추론 터널 종료…") + "터널을 쓰는 작업이 끊길 수 있습니다. " + unknownDiff, "추론터널+종료 원격llm+터널+종료")
        add(WorkPage.usage.rawValue, "모델과 잔액 조회", .read, "모델별 사용 가능 잔액",
            shown("모델과 잔액 조회", "사용 가능 잔액") + lookOnly, "잔액+조회 모델+잔액 사용가능+잔액")
        add(WorkPage.cooperation.rawValue, "한도 부족 시 자동 인계", .change, "한도가 떨어졌을 때 다른 모델로 넘기는 규칙",
            shown("한도 부족 시 자동 인계") + unknownDiff, "한도부족+자동인계 한도+자동+인계")
        add(WorkPage.cooperation.rawValue, "작업 체크포인트 저장", .change, "이 Mac에 저장하는 작업 체크포인트",
            shown("작업 체크포인트를 이 Mac에 저장") + unknownDiff, "체크포인트+저장 작업체크포인트+이맥")
        add(WorkPage.spaces.rawValue, "새 Herdr 공간 만들기", .change, "Herdr 공간",
            shown("새 공간 만들기…", "새 공간 만들기") + unknownDiff, "새공간+만들기 herdr+새공간")
        add(WorkPage.spaces.rawValue, "모바일 채팅 QR 표시·가리기", .read, "모바일 채팅 연결 QR 코드",
            shown("모바일 채팅 연결 QR 코드", "QR 가리기") + "QR에는 연결 정보가 담기므로 화면 공유 때 가립니다.", "모바일채팅+qr 채팅+qr+가리기")
        add(WorkPage.permissions.rawValue, "세션 권한 추가", .change, "에이전트 세션 권한",
            shown("권한 추가…") + "권한은 자동 복원되지 않습니다. " + unknownDiff, "세션권한+추가 권한+추가+세션")
        add(WorkPage.permissions.rawValue, "세션 권한 회수", .change, "이미 허용한 세션 권한",
            shown("같은 권한 회수…") + "회수한 권한은 직접 다시 허용해야 합니다. " + unknownDiff, "권한+회수+세션 세션권한+회수")
        add(WorkPage.permissions.rawValue, "미사용 승인 취소", .change, "아직 쓰지 않은 승인",
            shown("미사용 승인 취소", "승인 철회") + unknownDiff, "미사용+승인+취소 세션권한+승인철회")
        add(26, "CodeGraph·문서 인덱스", .change, "프로젝트 코드·문서 인덱스",
            shown("CodeGraph 및 문서 인덱스…") + unknownDiff, "codegraph+인덱스 codegraph+문서")

        // 책 만들기
        add(WorkPage.bookPress.rawValue, "새 책", .change, "새 원고 프로젝트",
            shown("새 책") + unknownDiff, "새책 새책+만들기")
        add(WorkPage.bookPress.rawValue, "장·절 추가", .change, "원고의 장과 절",
            shown("장 추가", "절 추가") + unknownDiff, "원고+장추가 원고+절추가")
        add(WorkPage.bookPress.rawValue, "Markdown 원고 가져오기", .change, "Markdown 파일의 원고",
            shown("Markdown 가져오기…", "Markdown 파일 선택…") + unknownDiff, "markdown+원고+가져오 마크다운+원고+가져오")
        add(WorkPage.bookPress.rawValue, "Apple Books로 열기", .read, "만든 전자책 열기",
            shown("Apple Books로 열기…") + "제목상 다른 앱에서 여는 동작입니다.", "apple+books+열기 애플북스+열기")
        add(WorkPage.bookPress.rawValue, "내지·표지 PDF 열기", .read, "내지·표지 PDF",
            shown("내지 PDF 열기", "표지 PDF 열기") + "제목상 PDF를 여는 동작입니다.", "내지+pdf+열기 표지+pdf+열기")
        add(WorkPage.bookPress.rawValue, "비공개 교정쇄 만들기", .change, "비공개 교정쇄 파일",
            shown("비공개 교정쇄 만들기…") + unknownDiff, "비공개+교정쇄 교정쇄+만들기")
        add(WorkPage.bookPress.rawValue, "교정쇄 폴더 보기", .read, "교정쇄 폴더",
            shown("교정쇄 폴더 보기") + "제목상 폴더를 여는 동작입니다.", "교정쇄+폴더")
        add(WorkPage.bookPress.rawValue, "EPUBCheck 재검사", .mixed, "같은 EPUB의 EPUBCheck 결과",
            shown("같은 EPUB 재검사…", "설치된 EPUBCheck 다시 실행") + "외부 검사 도구를 실행합니다. " + unknownDiff,
            "epubcheck+재검사 epub+재검사 epubcheck+다시실행")
        add(WorkPage.bookPress.rawValue, "제출본 저장", .change, "출판사 제출용 파일",
            shown("제출본 저장…") + unknownDiff, "제출본+저장")
        add(WorkPage.bookPress.rawValue, "제출본 확정", .change, "제출용으로 확정할 파일",
            shown("이 파일 그대로 제출본 확정") + unknownDiff, "제출본+확정")
        add(WorkPage.bookPress.rawValue, "서체 임베딩·인쇄 허가 확인", .change, "서체 사용 허가 기록",
            shown("서체 임베딩 허가", "서체 인쇄 허가") + unknownDiff, "서체+임베딩+허가 서체+인쇄+허가")

        // 회로·PCB
        add(WorkPage.circuitLab.rawValue, "저장본 ERC·DRC 검사", .mixed, "저장된 KiCad 프로젝트의 ERC·DRC",
            shown("저장본 ERC·DRC 검사") + "검사 결과를 읽고, 보고 파일이 생길 수 있습니다. " + unknownDiff, "erc+drc+저장본 erc+drc+검사")
        add(WorkPage.circuitLab.rawValue, "열린 PCB 배치 대조", .read, "열린 PCB와 IPC 배치 비교",
            shown("열린 PCB 배치 대조 (IPC)") + lookOnly, "ipc+배치+대조 pcb+배치+대조")
        add(WorkPage.circuitLab.rawValue, "STEP·3D 렌더", .change, "STEP·3D 결과 파일",
            shown("STEP·3D 렌더") + unknownDiff, "step+3d+렌더 3d+렌더")
        add(WorkPage.circuitLab.rawValue, "앞면·뒷면 조립도", .change, "조립도 파일",
            shown("앞면 조립도", "뒷면 조립도") + unknownDiff, "조립도+앞면 조립도+뒷면 pcb+조립도")
        add(WorkPage.circuitLab.rawValue, "GerbView로 다시 열기", .read, "제조 파일 보기",
            shown("GerbView로 다시 열기") + "제목상 다른 앱에서 여는 동작입니다.", "gerbview 거버+열기")
        add(WorkPage.circuitLab.rawValue, "회로도 사본 열기", .read, "회로도 사본",
            shown("회로도 사본 열기") + "제목상 사본을 여는 동작이며 원본은 바꾸지 않는 사본입니다.", "회로도+사본 회로도+열기")
        add(WorkPage.circuitLab.rawValue, "제조 후보 생성", .change, "제조용 후보 파일",
            shown("제조 후보 생성…") + unknownDiff, "제조+후보+생성 제조후보")
        add(WorkPage.circuitLab.rawValue, "제조본 확정", .change, "제조용으로 확정할 파일",
            shown("제조본 확정…") + unknownDiff, "제조본+확정 제조본+kicad")
        add(WorkPage.circuitLab.rawValue, "설계 조건·근거 사본 저장", .change, "사본의 설계 조건과 근거",
            shown("사본에 설계 조건·근거 저장") + unknownDiff, "설계조건+근거+저장 사본+설계조건")

        // 디자인 시안
        add(WorkPage.visualReview.rawValue, "FIG 사본 저장·Figma 대조", .change, "FIG 사본과 Figma 재열기 대조",
            shown("FIG 사본 저장·Figma 재열기 대조…") + unknownDiff, "fig+사본+figma figma+재열기+대조")
        add(WorkPage.visualReview.rawValue, "FigCraft 사본 저장·비교", .change, "새 FigCraft 사본",
            shown("새 FigCraft 사본 저장·비교…") + unknownDiff, "figcraft+사본 figcraft+비교")
        add(WorkPage.visualReview.rawValue, "MP4 생성", .change, "시안 영상 파일",
            shown("MP4 생성…") + unknownDiff, "mp4+생성 시안+mp4")
        add(WorkPage.visualReview.rawValue, "QuickTime Player 열기", .read, "만든 영상 보기",
            shown("QuickTime Player 열기") + "제목상 다른 앱에서 여는 동작입니다.", "quicktime+열기 quicktime+player")
        add(WorkPage.visualReview.rawValue, "브라우저 시험용 확장 저장", .change, "Chromium·Firefox 시험용 확장 파일",
            shown("Chromium 시험용 확장 저장…", "Firefox 시험용 확장 저장…") + unknownDiff, "chromium+확장 firefox+확장 시험용+확장")
        add(WorkPage.visualReview.rawValue, "고정 출력 저장", .change, "시안의 고정 출력",
            shown("고정 출력 저장…", "기존 출력 고정…") + unknownDiff, "고정출력+저장 기존출력+고정")

        // 원격 저장소
        add(WorkPage.remote.rawValue, "URL로 복제", .change, "주소로 저장소 복제",
            shown("URL로 복제…") + "복제는 새 폴더를 만듭니다. " + unknownDiff, "url+복제 clone+url")
        add(WorkPage.remote.rawValue, "다른 위치에 복제", .change, "지정한 폴더에 저장소 복제",
            shown("다른 위치에 복제…", "표시된 경로에 복제…") + unknownDiff, "다른위치+복제 clone+다른위치")
        add(WorkPage.remote.rawValue, "얕은 복제(깊이 1)", .change, "최근 커밋만 받는 복제",
            shown("최근 커밋만 받기 (깊이 1)") + unknownDiff, "clone+깊이1 최근커밋+복제")
        add(WorkPage.remote.rawValue, "서브모듈 포함 복제", .change, "같은 서버의 직접 서브모듈",
            shown("같은 서버의 직접 서브모듈 포함") + unknownDiff, "서브모듈+복제 clone+서브모듈")
        add(WorkPage.remote.rawValue, "복제 내용 확인", .read, "복제할 대상과 경로",
            shown("복제 내용 확인…") + lookOnly, "복제+내용+확인 clone+내용확인")
        add(WorkPage.remote.rawValue, "GitHub 비공개 저장소 최초 게시", .change, "새 GitHub 비공개 저장소",
            shown("GitHub 비공개 저장소로 최초 게시…", "비공개로 생성 및 게시") + "외부 서비스에 코드가 올라갑니다. " + unknownDiff,
            "github+비공개+게시 깃허브+최초게시")
        add(WorkPage.remote.rawValue, "GitHub 원격 확인", .read, "GitHub 원격 연결",
            shown("GitHub 원격 확인") + lookOnly, "github+원격+확인 깃허브+원격확인")

        return list
    }()
}
