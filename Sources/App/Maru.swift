import SwiftUI
import AppKit

// Command Line Tools ships the State wrapper but not Xcode's SwiftUIMacros plugin.
typealias ViewState<Value> = SwiftUI.State<Value>

func query(_ command:String,_ extra:[String]=[],input:String? = nil, progress:(@Sendable (Int)->Void)? = nil) throws -> String {
    let data = try queryData(command,extra,input:input,progress:progress)
    return String(decoding:data, as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
}

func queryData(_ command:String,_ extra:[String]=[],input:String? = nil, progress:(@Sendable (Int)->Void)? = nil) throws -> Data {
    try WorkbenchCache.shared.read(command,extra,eligible:input == nil && progress == nil) {
        try runCommand(Process(),command,extra,input:input,progress:progress)
    }
}

// Dedicated, unshared read processes only. Never terminate a write or another view's read.
func remoteRead(_ action:String, input:String) async throws -> Data {
    let process = Process()
    return try await withTaskCancellationHandler {
        try Task.checkCancellation()
        let result = try await Task.detached {
            try runCommand(process,"remote-browser",[action],input:input,progress:nil)
        }.value
        try Task.checkCancellation()
        return result
    } onCancel: {
        if process.isRunning { process.terminate() }
    }
}

func runCommand(_ p:Process,_ command:String,_ extra:[String],input:String?,progress:(@Sendable (Int)->Void)?) throws -> Data {
    let monitor = PerformanceMonitor.shared
    let start = ProcessInfo.processInfo.systemUptime
    let projectRun = command == "project-check" && extra.first == "run"
    monitor.started(command,projectRun:projectRun)
    defer { monitor.finished(command,projectRun:projectRun,seconds:ProcessInfo.processInfo.systemUptime-start) }
    let pipe = Pipe()
    p.executableURL = Bundle.main.resourceURL!.appendingPathComponent("maru")
    p.arguments = [command]+extra
    p.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
    let detail = ["ssh","ai","ops","office","network","av","tasks","open","start","packages","runtime","studio","baseline","models","configure","assistants","security",
                   "git-accounts","remote-browser","git-clone","essential","package-catalog","service-center","relay",
                   "sprint-guard","sprint-proposal","sprint-github","sprint-remote",
                   "policy-trial","operations-feed","node","book-press","circuit-lab","volume-desk","team-run","device-desk",
                   "capabilities","spaces","session-permissions","agent-hub","project-overview","project-trees","project-tasks","project-check","integrity","deliverables","doc-export"].contains(command)
    if detail { p.standardError = pipe }
    p.standardOutput = pipe
    let inventory = command == "studio" && extra == ["inventory"] && input == nil
    let payload = inventory ? PortfolioStackCache.shared.input : input
    let request = payload == nil ? nil : Pipe()
    if let request { p.standardInput = request }
    if progress != nil || inventory {
        var env = ProcessInfo.processInfo.environment
        if progress != nil { env["MARU_BATCH_PROGRESS"] = "1" }
        if inventory && payload != nil { env["MARU_INVENTORY_CACHE"] = "1" }
        p.environment = env
    }
    try p.run()
    if let value = payload, let request {
        defer { try? request.fileHandleForWriting.close() }
        try request.fileHandleForWriting.write(contentsOf:Data(value.utf8))
    }
    var data = Data()
    if let progress {
        var pending = Data()
        while true {
            let part = pipe.fileHandleForReading.availableData
            if part.isEmpty { break }
            pending.append(part)
            while let end = pending.firstIndex(of:10) {
                let line = String(decoding:pending[..<end],as:UTF8.self)
                if line.hasPrefix("@maru:"), let completed = Int(line.dropFirst(6)) {
                    progress(completed)
                } else { data.append(pending[...end]) }
                pending.removeSubrange(...end)
            }
        }
        data.append(pending)
    } else {
        data = pipe.fileHandleForReading.readDataToEndOfFile()
    }
    p.waitUntilExit()
    return try commandOutput(data, status:p.terminationStatus, detail:detail,
                             projectRun:projectRun && p.terminationReason == .exit)
}

func commandOutput(_ data: Data, status: Int32, detail: Bool, projectRun: Bool) throws -> Data {
    // A failed build still has a receipt; approval and launch errors do not.
    if status == 0 || (projectRun && status == ProjectCommandResult.failedExit) { return data }
    throw NSError(domain:"MARU", code:Int(status), userInfo:[
        NSLocalizedDescriptionKey:detail ? String(decoding:data,as:UTF8.self) : "명령 실행 실패"
    ])
}

@MainActor final class Model:ObservableObject {
    @Published var projectPath:String?
    @Published var creating = false
    private(set) var repository:String?
    @Published var remoteHost = "github.com"
    @Published var studioRefresh = 0
    @Published var peerTab = 0
    @Published var diagnostics: NetworkState?
    @Published var palette = false
    @Published var cursor = 0
    @Published var command = "" { didSet { cursor = 0 } }
    @Published var searchScope = "" { didSet { cursor = 0 } }
    func moveCursor(_ delta:Int) {
        cursor = max(0,min(cursor+delta,searchRoutes.count-1))
    }
    struct Destination:Equatable {
        let route:Int
        let path:String?
        let repository:String?
        let remote:Bool
    }
    @Published var previous:[Destination] = []
    @Published var upcoming:[Destination] = []
    @Published private(set) var tab:Int? = Model.home
    // 홈 화면: 앱 첫 실행 시 스프린트(오늘)가 기본. 프로젝트 복원(resume)은 프로젝트 라우트에서 동작하므로 충돌하지 않는다.
    static let home = WorkPage.sprint.rawValue
    private let defaults: UserDefaults?
    @Published private(set) var remoteLLM = false
    private var agentRoutes = [false:7, true:7]
    var llmPage: WorkPage { remoteLLM ? .remoteLLM : .macLLM }
    private static func agentKey(_ remote:Bool) -> String { remote ? "remoteAgentRoute" : "lastAgentRoute" }
    // 고급 기능 스위치. 꺼져 있으면 전문·고급 화면이 사이드바·메뉴에서 감춰진다.
    @Published var advanced: Bool {
        didSet { defaults?.set(advanced, forKey: "advancedFeatures") }
    }

    init(defaults: UserDefaults? = nil, advancedDefault: Bool = true) {
        self.defaults = defaults
        guard let defaults else { advanced = advancedDefault; return }
        remoteLLM = defaults.bool(forKey:"remoteLLMSelected")
        // 기존 사용자는 경험을 유지(기본 ON), 신규 사용자는 기본 OFF. 스위치로 언제든 되돌린다.
        if defaults.object(forKey:"advancedFeatures") == nil { advanced = advancedDefault }
        else { advanced = defaults.bool(forKey:"advancedFeatures") }
        for remote in [false,true] {
            let saved = defaults.integer(forKey:Self.agentKey(remote))
            guard MenuGroup.agent.routes.contains(saved) else { continue }
            agentRoutes[remote] = saved
            if remote == remoteLLM && defaults.bool(forKey:"resumeAgent") { tab = saved }
        }
    }
    func navigateMenu(_ id:Int) {
        switch id {
        case MenuGroup.agent.id: navigate(agentRoutes[remoteLLM] ?? 7)
        case WorkPage.macLLM.rawValue: navigate(llmPage.rawValue)
        default: navigate(id)
        }
    }
    func selectEnvironment(_ page:WorkPage) {
        guard page != llmPage else { return }
        let remote = page == .remoteLLM
        if let tab, MenuGroup.agent.routes.contains(tab) {
            navigate(agentRoutes[remote] ?? 7,remote:remote)
        } else {
            navigate(page.rawValue)
        }
    }
    private var current:Destination {
        Destination(route:tab ?? Model.home,path:projectPath,repository:repository,remote:remoteLLM)
    }
    func resumeProject(_ paths: [String]) {
        guard let defaults, (tab == 18 || tab == Model.home), previous.isEmpty, upcoming.isEmpty,
              let identity = defaults.string(forKey: "resumeProjectID") else { return }
        var route = defaults.integer(forKey: "resumeProjectRoute")
        guard ProjectSection.contains(route),
              let path = paths.first(where: { ExpertTarget.digest($0) == identity }) else {
            defaults.removeObject(forKey: "resumeProjectID")
            return
        }
        let memory = ProjectMemory(path, defaults: defaults)
        if memory.enabled { route = memory.saved.map { ProjectSection.contains($0.route) ? $0.route : 0 } ?? 0 }
        navigate(route, path: path)
    }
    private func present(_ target:Destination) {
        palette = false
        projectPath = target.path
        repository = target.repository
        if remoteLLM != target.remote {
            remoteLLM = target.remote
            defaults?.set(remoteLLM,forKey:"remoteLLMSelected")
        }
        if MenuGroup.agent.routes.contains(target.route) {
            agentRoutes[remoteLLM] = target.route
            defaults?.set(target.route,forKey:Self.agentKey(remoteLLM))
            defaults?.set(true,forKey:"resumeAgent")
        } else if let tab, MenuGroup.agent.routes.contains(tab) {
            defaults?.set(false,forKey:"resumeAgent")
        }
        if let defaults, let path = target.path, ProjectSection.contains(target.route) {
            defaults.set(ExpertTarget.digest(path), forKey: "resumeProjectID")
            defaults.set(target.route, forKey: "resumeProjectRoute")
        } else {
            defaults?.removeObject(forKey: "resumeProjectID")
        }
        tab = target.route
    }
    func travel(back:Bool) {
        guard let next = back ? previous.popLast() : upcoming.popLast() else {return}
        if back { upcoming.append(current) } else { previous.append(current) }
        present(next)
    }
    func navigate(_ route:Int, path:String? = nil, repository:String? = nil, remote:Bool? = nil) {
        if route == 15 {
            navigate(18)
            creating = true
            return
        }
        // A contextual tool can hand the same project to the next screen. Global pages end the chain.
        let contextual = ProjectSection.contains(route) || ProjectViewState.related(route) || route == WorkPage.sprint.rawValue
        let scope: Bool
        if route == WorkPage.macLLM.rawValue { scope = false }
        else if route == WorkPage.remoteLLM.rawValue || ToolArea.llm.routes.contains(route) { scope = true }
        else { scope = remote ?? remoteLLM }
        let target = Destination(route:route,path:path ?? (contextual ? projectPath:nil),
                                 repository:route == 5 ? repository:nil,remote:scope)
        if target != current {
            if previous.count == 50 { previous.removeFirst() }
            previous.append(current)
            upcoming = []
        }
        present(target)
    }
    func showPalette() {
        searchScope = ""
        command = ""
        palette = true
    }
    // Recent destinations are kept in memory. Do not list private project paths.
    var searchRoutes:[Int] {
        if !searchScope.isEmpty {
            return MenuGroup.matches(command).filter {
                searchScope == MenuGroup.agent.title ? MenuGroup.agent.routes.contains($0) : MenuGroup.scope($0) == searchScope
            }
        }
        if !command.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty {
            return MenuGroup.results(command)
        }
        var routes:[Int] = []
        for item in previous.reversed() where item.route != tab && !routes.contains(item.route) {
            routes.append(item.route)
            if routes.count == 4 { break }
        }
        for route in MenuGroup.results("") where !routes.contains(route) {
            routes.append(route)
            if routes.count == 8 { break }
        }
        return routes
    }
    @Published var report = "" {
        didSet {
            rows = report.split(separator:"\n").lazy.filter{$0.hasPrefix("| ")}.dropFirst(2).compactMap {
                let parts = $0.split(separator:"|").map{$0.trimmingCharacters(in:.whitespaces)}
                return parts.count == 2 ? parts : nil
            }
            attention = rows.filter { Self.issue($0[1]) != nil }
        }
    }
    private(set) var rows:[[String]] = []
    private(set) var attention:[[String]] = []
    @Published var tools = ""
    @Published var readiness = ""
    @Published var file:URL?
    @Published var busy = false
    @Published var error = ""
    static func issue(_ value:String)->String? {
        if value.contains("비활성") {return "비활성"}
        if value.contains("불가") {return "조회 불가"}
        if value.contains("업데이트 필요") {return "업데이트 필요"}
        return nil
    }
    var summary:String {
        if busy {return "점검 중…"}
        if !error.isEmpty {return "점검 실패"}
        if rows.isEmpty {return "점검 대기"}
        let issues = attention.compactMap { Self.issue($0[1]) }
        if issues.isEmpty {return "\(rows.count)개 항목 확인 완료"}
        return ["비활성","조회 불가","업데이트 필요"].compactMap { key -> String? in
            let count = issues.filter { $0 == key }.count
            return count > 0 ? "\(key) \(count)" : nil
        }.joined(separator:"  ·  ")
    }
    typealias Read = @Sendable (String,[String]) throws -> String
    @Published var loadingReadiness = false
    func loadReadiness(using read:@escaping Read = {try query($0,$1)}) {
        guard !loadingReadiness else {return}
        loadingReadiness = true
        Task {
            readiness = await Task.detached {
                (try? read("readiness",[])) ?? ""
            }.value
            loadingReadiness = false
        }
    }
    private var loadingTools = false
    func loadTools() {
        guard !loadingTools else {return}
        loadingTools = true
        Task {
            tools = await Task.detached(priority:.utility) { (try? query("tools")) ?? "" }.value
            loadingTools = false
        }
    }

    private var scheduled = false
    func scheduleCheck() {
        guard !scheduled, !busy, file == nil else {return}
        scheduled = true
        Task {
            let prior = await Task.detached(priority:.utility) { () -> (URL,String)? in
                guard let path = try? query("network",["latest"]), !path.isEmpty else {return nil}
                let fd = Darwin.open(path,O_RDONLY | O_NOFOLLOW | O_NONBLOCK)
                guard fd >= 0 else {return nil}
                defer { Darwin.close(fd) }
                var info = stat()
                guard fstat(fd,&info) == 0, info.st_mode & S_IFMT == S_IFREG, info.st_uid == getuid(),
                      info.st_size <= 1024*1024,
                      let data = try? FileHandle(fileDescriptor:fd,closeOnDealloc:false).read(upToCount:1024*1024),
                      let text = String(data:data,encoding:.utf8) else {return nil}
                return (URL(fileURLWithPath:path),text)
            }.value
            guard !busy, file == nil else {return}
            if let prior { file = prior.0; report = prior.1 }
            // Keep the first project listing ahead of background system diagnostics.
            if ![1,2,4,8].contains(tab ?? Model.home) {
                try? await Task.sleep(nanoseconds:ProcessInfo.processInfo.isLowPowerModeEnabled ? 2_000_000_000 : 450_000_000)
            }
            // Entering management must not launch the report writer or network diagnostics.
            let route = tab ?? Model.home
            guard route != 25, MenuGroup.owner(of:route).id != WorkPage.management.rawValue else { return }
            guard !busy, file == prior?.0, await EnergyBudget.shared.admit(.diagnostics) else { return }
            let current = tab ?? Model.home
            guard !busy, file == prior?.0, current != 25, MenuGroup.owner(of: current).id != WorkPage.management.rawValue else {
                EnergyBudget.shared.finish(.diagnostics)
                return
            }
            refresh()
        }
    }

    func refresh(using read:@escaping Read = {try query($0,$1)}) {
        EnergyBudget.shared.cancel(.diagnostics)
        guard !busy else{return}
        busy = true
        error = ""
        Task {
            defer { EnergyBudget.shared.finish(.diagnostics) }
            defer { busy = false }
            let reportTask = Task.detached(priority:.utility) {
                let url = URL(fileURLWithPath:try read("report",[]))
                return (url,try String(contentsOf:url,encoding:.utf8))
            }
            do {
                let (url,text) = try await reportTask.value
                file = url
                report = text
                if rows.isEmpty {error = "보고서 형식을 확인해 주세요."}
            } catch {self.error = "새 점검 실패 · 이전 결과가 표시될 수 있습니다."}
            // The report command updates network history. Read it only after collection.
            diagnostics = await Task.detached {
                try? JSONDecoder().decode(NetworkState.self,from:Data(read("network",["status"]).utf8))
            }.value
        }
    }
}
let pages:[String] = {
    var result = ["프로젝트 개요","시스템 보호 설정","네트워크","패키지","점검 보고서","구성 저장소","Git 계정","에이전트 실행","백신 검사","인터넷 계정","개발 환경","런타임"]
    result += StudioPage.items.prefix(6).map(\.title) + ["로컬 프로젝트","환경 점검"]
    result += StudioPage.items.dropFirst(6).map(\.title) + ["벤치마크","원격 도구"]
    result[12] = "환경 점검"
    return result + EnvironmentTab.items.map(\.label) + ["작업 및 TODO","빌드 및 테스트","프로젝트 설정"] + WorkPage.allCases.map(\.title)
}()
let icons:[String] = {
    var result = ["rectangle.grid.2x2","lock.shield","network","hammer","doc.text","folder.badge.gearshape","arrow.triangle.branch","list.bullet.rectangle","shield.lefthalf.filled","briefcase","shippingbox","chevron.left.forwardslash.chevron.right"]
    result += StudioPage.items.prefix(6).map(\.icon) + ["square.grid.2x2","checklist"]
    result += StudioPage.items.dropFirst(6).map(\.icon) + ["chart.bar","server.rack"]
    result[12] = "checklist"
    return result + EnvironmentTab.items.map(\.icon) + ["checkmark.square","hammer","gearshape"] + WorkPage.allCases.map(\.icon)
}()
struct MenuGroup: Identifiable {
    let title, symbol:String
    var routes:[Int]
    var labels:[String]
    var id:Int {routes[0]}
    let shortcut: Character?
    init(_ title:String,_ symbol:String,_ routes:[Int],_ labels:[String], shortcut:Character? = nil) {
        self.shortcut=shortcut
        self.title=title
        self.symbol=symbol
        self.routes=routes
        self.labels=labels
    }
    var destinations:[(route:Int,label:String)] {
        var result = Array(zip(routes,labels))
        if id == 18 { result += ProjectSection.routes.map { ($0,pages[$0]) } }
        if id == WorkPage.management.rawValue { result.append((WorkPage.setup.rawValue,WorkPage.setup.title)) }
        return result
    }
    static func parent(_ route:Int) -> Int {
        if ProjectSection.contains(route) {return 18}
        if route == WorkPage.setup.rawValue {return 10}
        return route
    }
    static let agentAreas = [
        MenuGroup("실행과 세션","terminal",[7,WorkPage.spaces.rawValue,WorkPage.permissions.rawValue],
                  ["실행","Herdr 공간","세션 권한"]),
        MenuGroup("모델과 협업","person.2",[20,WorkPage.usage.rawValue,WorkPage.cooperation.rawValue,WorkPage.teamRun.rawValue],
                  ["모델 관리","구독 및 사용량","협업 및 자동 전환",WorkPage.teamRun.title]),
        MenuGroup("최적화와 평가","chart.bar",[26,27],["토큰 최적화","벤치마크"])
    ]
    static let agent = MenuGroup("에이전트","person.2",agentAreas.flatMap(\.routes),agentAreas.flatMap(\.labels),shortcut:"4")
    static let knowledgeRoutes:[Int] = [WorkPage.knowledgeSearch,.knowledgeLibrary,.knowledgeSources,.knowledgeJobs].map(\.rawValue)
    static let expertRoutes = [WorkPage.expert,.expertHistory,.expertRules].map(\.rawValue)
    // 고급 기능 OFF일 때 감출 라우트. 검색·단축키·고정·즐겨찾기는 이 목록과 무관하게 동작한다.
    static func hides(_ route:Int) -> Bool { advancedRoutes.contains(route) }
    static let advancedRoutes: [Int] = [
        WorkPage.circuitLab.rawValue, WorkPage.visualReview.rawValue, WorkPage.bookPress.rawValue,
        22, 23, 24, 25, 26, 27, 28, 40, 41, 42, 57, 58, 60, 69, 78, 82
    ]
    // 그룹 재편: 전문가시스템+지식관리시스템은 "지식·판단"으로 통합. 에이전트는 LLM 환경 그룹 안.
    static let mergedKnowledge = MenuGroup("지식·판단","books.vertical",knowledgeRoutes + expertRoutes,(knowledgeRoutes + expertRoutes).map { pages[$0] },shortcut:"8")
    static let workspaces:[MenuGroup] = {
        let tools = ToolArea.tools.flatMap(\.routes)
        let labels = ToolArea.tools.flatMap { item in item.routes.map { item.title+" "+pages[$0] } }
        let llm = [WorkPage.macLLM.rawValue,WorkPage.remoteLLM.rawValue] + ToolArea.llm.routes
        let llmLabels = ["로컬 LLM","원격 LLM"] + ToolArea.llm.routes.map { ToolArea.llm.title+" "+pages[$0] }
        return [
            .init("프로젝트","folder",[18,WorkPage.sprint.rawValue,WorkPage.remote.rawValue,6,WorkPage.circuitLab.rawValue,WorkPage.visualReview.rawValue,WorkPage.bookPress.rawValue],["로컬 프로젝트","스프린트","원격 저장소","Git 계정","회로·PCB","디자인","책 만들기"],shortcut:"1"),
            .init("개발/운영도구","hammer",tools,labels,shortcut:"2"),
            .init("LLM 환경","cpu",llm + agent.routes,llmLabels + agent.labels,shortcut:"3"),
            mergedKnowledge
        ]
    }()
    static let machine:[MenuGroup] = {
        let management = [WorkPage.management.rawValue,10,WorkPage.macPreferences.rawValue,WorkPage.deviceDesk.rawValue,
                          WorkPage.volumeDesk.rawValue,WorkPage.serviceHealth.rawValue,5,28,WorkPage.app.rawValue]
        return [
            .init("연결","network",[2,WorkPage.peers.rawValue,17,9,WorkPage.connectors.rawValue],["네트워크","WorkBench 기기","SSH 설정","업무 계정","외부 서비스"],shortcut:"5"),
            .init("보안","lock.shield",[8,WorkPage.protection.rawValue,WorkPage.incidentLog.rawValue,WorkPage.accessPolicy.rawValue,23,4,1,25],
                  ["보안","보안공지·패치","로그·사건함","접근 정책","공급망","보고서","시스템",pages[25]],shortcut:"6"),
            .init("관리","slider.horizontal.3",management,management.map { pages[$0] },shortcut:"7")
        ]
    }()
    static let menu = workspaces + machine
    static let shortcuts = menu + [agent]
    static let all = menu
    // 메뉴 막대용: 그룹 항목 + 단축키. 단축키가 유지되는 한 그룹은 감추지 않는다(단축키 동작 보장).
    static func menuItems(advanced:Bool) -> [MenuGroup] {
        shortcuts
    }
    // 그룹이 고급 기능에 속하는지: 그 그룹의 라우트가 고급 목록과 겹치면 항목만 걸러낸다.
    static func advancedRoutesOf(_ group:MenuGroup) -> [Int] {
        group.routes.filter { hides($0) }
    }
    static func sidebarID(_ route:Int) -> Int { owner(of:route).id }
    static let keywords = [26:"RTK Context Mode QMD CodeGraph MCP 인덱스 절감 통계",27:"내 문제 풀이 비교 근거 검색 코딩 자동 수정 원격 LLM JavaScript 측정 이력", 3:"Homebrew brew", 8:"ClamAV 예약 정기 검사 격리 치료 알림 LuLu KnockKnock BlockBlock OverSight", 9:"iCloud Google Exchange 메일 캘린더 연락처 미리알림 메모",
        1:"방화벽 FileVault Gatekeeper SIP XProtect", 23:"Syft Gitleaks Trivy SBOM", 4:"날짜 기간 경고 Markdown 마크다운",
        61:"플랜 잔여량 한도 비용 요금 Claude Copilot",62:"라우팅 대체 모델 인계 체크포인트 예비량 복구",
        WorkPage.macLLM.rawValue:"이 Mac 로컬 LLM 환경 Ollama LM Studio llama.cpp Splash 설치 모델 다운로드 GGUF 파일 추가 보관함",
        WorkPage.remoteLLM.rawValue:"원격 LLM 환경 등록 서버 Tailscale 터널",
        WorkPage.expert.rawValue:"배포 준비 개발환경 네트워크 모델 실행 진단 판정 근거 재검사",
        WorkPage.expertHistory.rawValue:"이전 판정 비교 기록",
        WorkPage.expertRules.rawValue:"판정 규칙 버전 발행 유효 기간 필수 검사",
        WorkPage.knowledgeSearch.rawValue:"문서 검색 인용 근거 바구니",
        WorkPage.knowledgeLibrary.rawValue:"즐겨찾기 가상 컬렉션 태그 메모",
        WorkPage.knowledgeSources.rawValue:"저장소 추가 외장 SSD NAS SMB 폴더 다시 연결",
        WorkPage.knowledgeJobs.rawValue:"색인 시작 갱신 일시 정지 재시도",
        WorkPage.spaces.rawValue:"모바일 채팅 Tailscale PWA 자동완성 에이전트 공간 동기화 Spaces Agents 관리형 Herdr",
        WorkPage.permissions.rawValue:"자동 승인 전체 허용 개발 권한 읽기 전용 직접 승인 자동 완성 자동완성 추천",
        WorkPage.management.rawValue:"최근 변경 복구 기록 환경 구성 다시 확인",
        WorkPage.peers.rawValue:"기기 연결 동기화 서버 역할 태그 충돌 해결함 구성 이전 페어링",
        WorkPage.setup.rawValue:"새 Mac 시작 설정 마법사",
        WorkPage.protection.rawValue:"CVE KISA NVD 공지 SBOM 취약점 패치",
        WorkPage.incidentLog.rawValue:"syslog SA 감사 ntfy 이벤트 알림",
        WorkPage.accessPolicy.rawValue:"IP 국가 CIDR 허용 차단",
        WorkPage.deviceDesk.rawValue:"iPhone Android 모바일 공유 호스트 이름",
        WorkPage.serviceHealth.rawValue:"서비스 상태 실행 최근 종료 기기 점검",
        WorkPage.volumeDesk.rawValue:"rclone SCP SMB SSHFS macFUSE Restic Syncthing 스토리지 백업 동기화",
        WorkPage.teamRun.rawValue:"마루 하루 Agensh 작업자 오케스트레이션",
        WorkPage.circuitLab.rawValue:"KiCad ERC DRC 제조",
        WorkPage.visualReview.rawValue:"시안 웹 포스터 브랜드",
        WorkPage.bookPress.rawValue:"원고 출판 EPUB 전자책 PDF",
        25:"조직 정책 관리 감사",28:"원격 서버 도구 복원 복구",19:"환경 기준 개발 도구",WorkPage.execution.rawValue:"환경 기준 eGovFrame WAS DB",WorkPage.operations.rawValue:"환경 기준",WorkPage.llm.rawValue:"환경 기준 원격 SSH",
        WorkPage.monitor.rawValue:"Grafana Prometheus Uptime Kuma Beszel Loki Alloy Zabbix Alertmanager",WorkPage.notify.rawValue:"Mattermost ntfy Slack Teams Discord Telegram Matrix Element",
        WorkPage.remote.rawValue:"GitHub GitLab Clone 복제 Sourcetree 브랜치 커밋",5:"필수 저장소 연결 maru-workbench agent-workbench chezmoi-dotfiles",17:"SSH 인증키 공개키 키체인 GitHub GitLab",WorkPage.app.rawValue:"앱 관리 업데이트 이전 버전 복원 성능 진단 제거",
        11:"Java Node Python 자바 JDK 17 21 설치 버전 변경", 15:"새 프로젝트 생성 eGovFrame Spring", 12:"Java 점검 환경 진단 체크리스트 eGovFrame Spring", 10:"설치 및 복원 이 Mac 제거 터미널 설정 백업 기준 구성 비교", 6:"로그인 인증 GitHub GitLab gh glab", 7:"Herdr OMP Muse Meta Model API 뮤즈 ChatGPT dots Claude Duet AI 비서 연동 Codex Hermes Antigravity agy GitHub Copilot NVIDIA NIM", 13:"SQL", 14:"Docker", 16:"Ghostty", 20:"Splash LLM OMP 제공자",
        WorkPage.sprint.rawValue:"오늘 홈 대시보드 예약 다음 작업 이어하기 시간표 주간 알림 계획서 빠른 메모 노트 자료함 LLM 개선안 제안 승인 휴지통 일괄 삭제 복원",
        WorkPage.macPreferences.rawValue:"macOS 시스템 설정 Finder 확장자 숨김 파일 Dock 자동 숨김 스크린샷 잠자기 전원 전체 디스크 손쉬운 사용 알림 프리셋 복원 AppleShowAllExtensions com.apple.dock autohide",
        WorkPage.connectors.rawValue:"캘린더 미리 알림 GitHub Jira Linear GitLab Slack Teams Notion Confluence Drive Graph 메일 연동 동기화",
        21:"브랜치 작업 시작 병합",22:"파일 반입 해시 SHA256SUMS",24:"문서 검색 ADR 인수인계 제출",ProjectSection.tasks:"작업 목록 이슈 PR"]
    static func scope(_ route:Int) -> String {
        if let area = ToolArea.tools.first(where: { $0.routes.contains(route) }) { return area.title }
        return owner(of:route).title
    }
    static let scopes = shortcuts.flatMap { group in
        group.id == ToolArea.development.overview ? ToolArea.tools.map(\.title) : [group.title]
    }
    static func results(_ input:String)->[Int] {
        let term = input.trimmingCharacters(in:.whitespacesAndNewlines)
        if term.isEmpty {return [18,15,11,20,7,WorkPage.management.rawValue,1,4]}
        return matches(term)
    }
    static func matches(_ term:String) -> [Int] {
        let words = term.prefix(200).split(whereSeparator:\.isWhitespace).prefix(32).map(String.init)
        let phrase = words.joined(separator:" ")
        var exact = [Int](), direct = [Int](), related = [Int]()
        for entry in searchIndex {
            if pages[entry.route] == phrase {
                exact.append(entry.route)
            } else if words.allSatisfy({ entry.title.localizedCaseInsensitiveContains($0) }) {
                direct.append(entry.route)
            } else if words.allSatisfy({ entry.text.localizedCaseInsensitiveContains($0) }) {
                related.append(entry.route)
            }
        }
        exact.append(contentsOf:direct)
        exact.append(contentsOf:related)
        if exact.isEmpty && !words.isEmpty { return ActionCatalog.matches(term) }
        return exact
    }
    // 검색 별칭: 옛 그룹 이름(전문가시스템·지식관리시스템)을 옛 소속 라우트의 검색 텍스트에 붙인다.
    // 통합 그룹 "지식·판단" 안에서 라우트별 소속을 유지해 옛 이름 검색이 같은 항목들로 동작한다.
    static func searchAlias(_ route:Int) -> String? {
        if expertRoutes.contains(route) { return "전문가시스템" }
        if knowledgeRoutes.contains(route) { return "지식관리시스템" }
        return nil
    }
    private static let searchIndex:[(route:Int,title:String,text:String)] = {
        var entries = [(15,"새 프로젝트",keywords[15] ?? "새 프로젝트")]
        for group in all {
            for (route,label) in group.destinations {
                let aliases = keywords[route] ?? EnvironmentTab.at(route)?.keywords ?? ""
                let title = label + " " + pages[route]
                let area = agentAreas.first { $0.routes.contains(route) }
                let path = area.map { group.title + " " + agent.title + " " + $0.title } ?? group.title
                let alias = searchAlias(route)
                var text = [path,title,aliases].joined(separator:" ")
                if let alias { text += " " + alias }
                entries.append((route,title,text))
            }
        }
        return entries
    }()
    static func owner(of route:Int) -> MenuGroup {
        all.first { $0.routes.contains(parent(route)) } ?? all[0]
    }
}

struct Board:View {
    @Environment(\.openWindow) private var openWindow
 private static let artwork: NSImage = {
    if let url = Bundle.main.url(forResource:"MaruMoon",withExtension:"icns"),
       let image = NSImage(contentsOf:url) { return image }
    return NSApplication.shared.applicationIconImage
 }()
 @ObservedObject var m:Model
 @ObservedObject var locations:Locations
 @StateObject private var pins = WorkbenchPins()
 @StateObject var standards=Standards()
 @StateObject var execution=Standards()
 @StateObject var production=Standards()
 @StateObject var inference=Standards()
 func manage(_ index:Int,_ profile:String) {
    if index==10 { installSelection(profile,[]); return }
    if index==7 {
        assistants.choice=profile
        assistants.openOnArrival = true
    }
    if index==11 { runtimes.folder=nil }
    m.navigate(index)
 }
 @StateObject var assistants=AssistantModel()
 @StateObject var portfolio=Portfolio()
 @StateObject var sprint = SprintStore()
 @StateObject private var expert = ExpertSession()
 @StateObject var runtimes=RuntimeModel()
 @StateObject var ops=Operations()
 @StateObject var office=OfficeModel()
 @StateObject var av=Antivirus()
 @StateObject var packages=Workspace()
 @StateObject var agents=Workspace()
 @StateObject var gh=GitHubModel()
 var selected:Int {m.tab ?? Model.home}
 var tools:[[String]] {m.tools.components(separatedBy:"\n").map{$0.components(separatedBy:"\t")}.filter{$0.count == 2}}
 @ViewBuilder var content:some View {
    switch selected {
    case WorkPage.expert.rawValue...WorkPage.expertRules.rawValue:
        ExpertPanel(route:selected, session:expert, store:sprint, projects:portfolio.snapshot?.projects ?? [],
                    initialPath:m.projectPath, navigate:jump)
    case WorkPage.knowledgeSearch.rawValue...WorkPage.knowledgeJobs.rawValue:
        KnowledgePanel(section:selected - WorkPage.knowledgeSearch.rawValue,store:sprint,
                       projects:portfolio.snapshot?.projects ?? [],navigate:jump)
    case WorkPage.sprint.rawValue:
        SprintDashboard(store:sprint,projects:portfolio.snapshot?.projects ?? [],navigate:jump)
            .environmentObject(m)
            .onChange(of: [sprint.section.rawValue, sprint.selectedTask?.uuidString, sprint.selectedNote?.uuidString], initial: true) {
                if let path = m.projectPath, portfolio.snapshot?.projects.contains(where: { $0.path == path }) == true {
                    ProjectMemory(path).recordSprint(sprint)
                }
            }
    case WorkPage.macPreferences.rawValue:
        MacPreferencesPanel(navigate:jump).environmentObject(m)
    case WorkPage.connectors.rawValue:
        SprintServices(store:sprint,projects:portfolio.snapshot?.projects ?? [])
    case 1: SystemProtection(model:m)
    case 4: SecurityReports(model:m)
    case 2: NetworkPanel(model:m)
    case 27,28:
        StudioPanel(page:StudioPage.at(26)!,refresh:m.studioRefresh,initialFolder:m.projectPath,mode:selected == 27 ? "bench":"servers")
    case WorkPage.remote.rawValue:
        RemoteBrowser(initialHost:m.remoteHost,accounts:{jump(6)},openProject:{openProject(0,$0)})
    case WorkPage.management.rawValue:
        ManagementOverview(ops:ops,store:sprint,office:office,navigate:jump).environmentObject(m)
    case WorkPage.setup.rawValue:
        GettingStarted(ops: ops, navigate: jump, install: installSelection)
        essentials
    case WorkPage.app.rawValue: AppMaintenance(ops:ops,model:m)
    case 61,62: RelayPanel(route:selected,project:m.projectPath,navigate:jump)
    case WorkPage.spaces.rawValue: HerdrPanel(initialPath:m.projectPath,navigate:openProject)
    case WorkPage.permissions.rawValue: SessionPermissions(initialPath:m.projectPath,refresh:m.studioRefresh)
    case WorkPage.macLLM.rawValue,WorkPage.remoteLLM.rawValue:
        LLMEnvironment(remote:selected == WorkPage.remoteLLM.rawValue,refresh:m.studioRefresh,navigate:jump)
    case 19,EnvironmentTab.start...:
        if let area = ToolArea.containing(selected) { toolContent(area) }
    case 25:
        OrganizationPolicy(refresh:m.studioRefresh)
    case 12...17,20...26:
        if let page = StudioPage.at(selected) {
            StudioPanel(page:page,refresh:m.studioRefresh,initialFolder:m.projectPath,openReports:{jump(4)})
                .environment(\.remoteModelRegistration,m.remoteLLM)
            if selected == 16 { TerminalDiagnostics() }
            if selected == 13 || selected == 14 {
                ServiceCenter(profile:"personal",category:page.key)
            }
        }
    case 11: RuntimePanel(model:runtimes)
    case 10: OperationsPanel(ops:ops,navigate:jump)
    case 9: OfficePanel(office:office)
    case 8:
        AntivirusPanel(av:av){jump(3)}
    case 7: AgentHub(w:agents,assistants:assistants,initialFolder:m.projectPath,navigate:openProject,remote:m.remoteLLM)
        .disabled(packages.busy)
    case 3:
        ToolPanel(w:packages,m:m).disabled(agents.busy)
        if m.loadingReadiness { WBInlineProgress("저장소 확인 중…") }
        else if m.readiness.isEmpty { Text("저장소 상태를 확인할 수 없습니다.") }
        ForEach(m.readiness.components(separatedBy:"@").filter{!$0.isEmpty},id:\.self){group in
            let rows=group.split(separator:"\n").map(String.init)
            DisclosureGroup(rows.first=="agents-workbench" ? "agent-workbench" : "chezmoi-dotfiles"){
                ForEach(Array(rows.dropFirst()),id:\.self){row in
                    let cols=row.components(separatedBy:"\t")
                    if cols.count==2 {LabeledContent(cols[0],value:cols[1])} else {Text(row)}
                }
            }
        }
        DisclosureGroup("명령어 위치"){ForEach(tools,id:\.self){r in LabeledContent(r[0]){Text(r[1]).font(.body.monospaced()).textSelection(.enabled)}}}
    case 6:
        GitAccountsPanel(remote:{ m.remoteHost=$0; jump(WorkPage.remote.rawValue) },ssh:{jump(17)},packages:{jump(3)})
    case 5:
        essentials
        GitHubPanel(model:gh)
    default:
        SystemProtection(model:m)
    }
 }
 var group:MenuGroup { MenuGroup.owner(of:selected) }
 func jump(_ route:Int) {
    if selected != route {m.navigate(route)}
 }
 func reload(_ route:Int, manual:Bool = false, from oldRoute:Int? = nil) {
    if manual { WorkbenchCache.shared.invalidate() }
    if ProjectSection.contains(route) {
        if manual || portfolio.snapshot == nil || oldRoute == 21 || oldRoute.map({!ProjectSection.contains($0) && $0 != 18}) == true {
            portfolio.refresh()
        }
        return
    }
    if manual { m.studioRefresh += 1 }
    if let area=ToolArea.containing(route) {
        let model=checks(area)
        if route == area.routes.last { model.profile=area.id; return }
        if route == area.overview || EnvironmentTab.at(route)?.needsChecks == true ||
            [WorkPage.monitor,.notify,.backup].contains(where:{$0.rawValue==route}) {
            if manual || model.report == nil || oldRoute.flatMap(ToolArea.containing)?.id != area.id ||
               route == area.overview || oldRoute == area.routes.last {
                model.load(area.id,force:manual)
            }
            return
        }
    }
    switch route {
    case 3:
        m.loadReadiness()
        m.loadTools()
    case 5,6,WorkPage.remote.rawValue,WorkPage.setup.rawValue,WorkPage.macLLM.rawValue,WorkPage.remoteLLM.rawValue: break
    case 7:
        assistants.run()
        if manual { agents.hubRefresh += 1 }
    case 8: av.run()
    case 9: office.load()
    case 10,WorkPage.management.rawValue,WorkPage.app.rawValue: ops.load()
    case 11:
        if !manual { runtimes.folder=m.projectPath }
        runtimes.load(force:manual)
    case 18: portfolio.refresh()
    case WorkPage.expert.rawValue...WorkPage.expertRules.rawValue:
        if manual || oldRoute.map(MenuGroup.expertRoutes.contains) != true {
            expert.reload()
            sprint.reload()
            if manual || portfolio.snapshot == nil { portfolio.refresh() }
        }
    case WorkPage.knowledgeSearch.rawValue...WorkPage.knowledgeJobs.rawValue:
        if manual || oldRoute.map(MenuGroup.knowledgeRoutes.contains) != true {
            sprint.reload()
            if manual || portfolio.snapshot == nil { portfolio.refresh() }
        }
    case WorkPage.sprint.rawValue, WorkPage.connectors.rawValue, WorkPage.peers.rawValue:
        sprint.reload()
        if manual || portfolio.snapshot == nil { portfolio.refresh() }
    case WorkPage.macPreferences.rawValue: break // MacPreferencesPanel handles local reads and refresh.
    case WorkPage.spaces.rawValue: if manual { HerdrModel.shared.update() }
    case WorkPage.permissions.rawValue: break
    case 12...17,20...28,EnvironmentTab.start...: break
    default:
        if manual { m.refresh() }
    }
 }
 private var refreshBusy:Bool {
    switch selected {
    case 1,2,4: return m.busy
    case 3: return packages.busy || m.loadingReadiness
    case 7: return agents.busy || assistants.busy
    case 8: return av.busy
    case 9: return office.busy
    case 10,WorkPage.management.rawValue,WorkPage.app.rawValue: return ops.busy
    case 11: return runtimes.busy
    case 18,0: return portfolio.busy
    default: return false
    }
 }
 var body:some View {
    NavigationSplitView{
        WorkbenchSidebar(model:m,portfolio:portfolio,pins:pins,artwork:Self.artwork,open:openProject)
    } detail:{
        VStack(spacing:0) {
            if !ProjectSection.contains(selected) || m.projectPath == nil {
                VStack(alignment:.leading,spacing:6) { header }
                    .frame(maxWidth:.infinity,alignment:.leading)
                    .padding(.horizontal,16).padding(.vertical,9)
                    .background(Color(nsColor:.windowBackgroundColor))
                Divider()
            }
        if let page = WorkPage(rawValue:selected), page.rawValue >= WorkPage.serviceHealth.rawValue {
            RenewalWorkspace(page:page, sprint:sprint, project:m.projectPath)
                .id(page).environment(\.workbenchRefresh,m.studioRefresh)
        } else if selected == WorkPage.peers.rawValue {
            PeerWorkspace(sync:PeerSync.shared,store:sprint,projects:portfolio.snapshot?.projects ?? [],ops:ops,navigate:jump,tab:$m.peerTab)
        } else if selected == 18 || ProjectSection.contains(selected) {
            projectContent
        } else {
        Form{
            if [2,4].contains(selected) && !m.error.isEmpty {
                WBRecovery(title:"Mac 점검 실패",detail:m.error){m.refresh()}.disabled(m.busy)
            }
            content
        }.formStyle(.grouped).centeredLoading().environment(\.workbenchRefresh,m.studioRefresh)
            .id(MenuGroup.agent.routes.contains(selected) && m.remoteLLM ? -selected : selected)
        }
        }.background(Color(nsColor:.windowBackgroundColor))
        .navigationTitle(pages[selected])
        .navigationSubtitle(MenuGroup.context(selected,remote:m.remoteLLM))
        .onChange(of:selected){old,page in
            PerformanceMonitor.shared.beginScreen(pages[page])
            if ProjectViewState.related(page), let path = m.projectPath,
               portfolio.snapshot?.projects.contains(where: { $0.path == path }) == true {
                ProjectMemory(path).update { $0.relatedRoute = page }
            }
            reload(page,from:old)
        }
        .toolbar {
            ToolbarItemGroup(placement:.navigation) {
                Button("이전",systemImage:"chevron.left"){m.travel(back:true)}
                    .disabled(m.previous.isEmpty).help("이전 화면 (⌘[)")
                Button("다음",systemImage:"chevron.right"){m.travel(back:false)}
                    .disabled(m.upcoming.isEmpty).help("다음 화면 (⌘])")
            }
            ToolbarItemGroup(placement:.primaryAction) {
                Button("프로젝트 작업표", systemImage:"checklist") { openWindow(id:"project-sheet") }
                    .help("Python 프로젝트 작업표 (⌥⌘T)")
                WorkbenchFlow(model:m,expert:expert,sprint:sprint)
                ActivityButton(open:openProject,ops:ops)
            }
            if !ProjectSection.contains(selected) || selected == 0 || m.projectPath == nil {
                ToolbarItem(id:"refresh",placement:.primaryAction) {
                    Button("새로고침",systemImage:"arrow.clockwise"){reload(selected,manual:true)}
                        .keyboardShortcut("r").disabled(refreshBusy).help("현재 화면 새로고침 (⌘R)")
                }
            }
            ToolbarItem(id:"pin",placement:.primaryAction) {
                WBPinButton(pins:pins,route:selected)
            }
            ToolbarItem(id:"search",placement:.primaryAction) {
                Button("작업 검색",systemImage:"magnifyingglass"){m.showPalette()}.help("작업 검색 (⌘K)")
            }
        }
    }.sheet(isPresented:Binding(get:{m.palette || m.creating},set:{show in
        if !show {m.palette=false; m.creating=false}
    })) {
        if m.creating {
        NewProject(locations:locations){name in
            m.creating=false
            if let name {portfolio.search=name;portfolio.scope="all";portfolio.refresh()}
        }
        } else {WorkbenchPalette(model:m,pins:pins).environmentObject(m)}
    }
    .environmentObject(sprint)
    .environmentObject(expert)
    .wbDensityFromSettings()
    .task { await OperationsEvent.runScheduled(sprint) }
    .background {
        SprintReminderHost(store:sprint) {
            sprint.section = .today
            m.navigate(WorkPage.sprint.rawValue)
        }
    }
    .frame(minWidth:810,minHeight:540)
    .tint(.accentColor)
    .onAppear {
        NSApp.applicationIconImage = Self.artwork
        KnowledgeStore.shared.start()
        PeerSync.shared.bind(sprint)
        PeerSync.shared.setProjects(portfolio.snapshot?.projects ?? [])
        locations.update()
        PerformanceMonitor.shared.firstFrame()
        m.scheduleCheck()
        if selected != 18 || locations.current != nil {reload(selected)}
        NSApp.activate(ignoringOtherApps:true)
    }.onChange(of:portfolio.snapshot?.projects) { _,projects in
        PeerSync.shared.setProjects(projects ?? [])
        if let projects { m.resumeProject(projects.map(\.path)) }
    }.onChange(of:locations.error){_,error in
        if selected == 18 && !error.isEmpty {portfolio.refresh()}
    }.onChange(of:locations.current?.root){old,new in
        if old != new {
            portfolio.search=""
            portfolio.scope="all"
            if let old, old != new {
                m.previous.removeAll()
                m.upcoming.removeAll()
                if m.projectPath != nil { m.navigate(18); m.previous.removeAll() }
                portfolio.resetRoot()
            }
            if selected == 18 || ProjectSection.contains(selected) {portfolio.refresh()}
        }
    }
 }
}
@main struct Maru:App {
 init() {
    if CommandLine.arguments.dropFirst().first == "--incident-check" { IncidentMonitor.runAgent() }
    PerformanceMonitor.shared.start()
    if CommandLine.arguments.dropFirst().first == "--weekly-scan" {
        do { _ = try query("av", ["weekly"]); exit(0) }
        catch { exit(2) }
    }
    SprintReminderHost.installDelegate()
    let model = Model(defaults: .standard)
    let defaults = UserDefaults.standard
    let previous = Bundle.main.bundleIdentifier.flatMap { defaults.persistentDomain(forName: $0) } ?? [:]
    let used = previous.keys.contains { !$0.hasPrefix("NS") && !$0.hasPrefix("Apple") } ||
        FileManager.default.fileExists(atPath: FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support/MARU WorkBench/sprints/workspace.sqlite3").path)
    if SetupChoices.firstLaunch(defaults: defaults, hasHistory: used) {
        model.navigate(WorkPage.setup.rawValue)
    }
    _m = StateObject(wrappedValue: model)
 }
 @StateObject var m: Model
 @StateObject var locations=Locations()
 @StateObject private var workSheet = ProjectSheetModel()
 @FocusedValue(\.projectSheet) private var focusedSheet
 @Environment(\.openWindow) var open
 private var presenting:Bool { m.creating || m.palette }
 var body:some Scene {
    Window("MARU WorkBench",id:"main"){
        Board(m:m,locations:locations).environmentObject(workSheet)
    }.defaultSize(width:1120,height:780)
        .commands {
            SidebarCommands()
            CommandMenu("이동") {
                Button("이전 화면"){open(id:"main");m.travel(back:true)}.keyboardShortcut("[").disabled(m.previous.isEmpty || presenting)
                Button("다음 화면"){open(id:"main");m.travel(back:false)}.keyboardShortcut("]").disabled(m.upcoming.isEmpty || presenting)
                Divider()
                Button("작업 검색…"){open(id:"main");m.showPalette()}.keyboardShortcut("k").disabled(presenting)
                Divider()
                ForEach(MenuGroup.menuItems(advanced:m.advanced)) { item in
                    if let key = item.shortcut {
                        Button(item.title) {
                            open(id:"main"); m.navigateMenu(item.id)
                        }.keyboardShortcut(KeyEquivalent(key)).disabled(presenting)
                    }
                }
                // 그룹 하위 메뉴: 각 그룹 안 항목으로 바로 이동. 그룹은 유지하고 항목만 고급 필터로 거른다.
                Menu("작업 공간") {
                    ForEach(MenuGroup.workspaces) { group in
                        Menu(group.title) {
                            ForEach(group.destinations.filter { m.advanced || !MenuGroup.hides($0.route) }, id: \.route) { destination in
                                Button(destination.label) { open(id:"main"); m.navigate(destination.route) }
                            }
                        }
                    }
                }
                Menu("이 Mac") {
                    ForEach(MenuGroup.machine) { group in
                        Menu(group.title) {
                            ForEach(group.destinations.filter { m.advanced || !MenuGroup.hides($0.route) }, id: \.route) { destination in
                                Button(destination.label) { open(id:"main"); m.navigate(destination.route) }
                            }
                        }
                    }
                }
            }
            CommandGroup(replacing:.newItem) {
                Button("새 프로젝트…"){open(id:"main"); m.navigate(15)}.keyboardShortcut("n").disabled(presenting)
                Button("프로젝트 작업표"){open(id:"project-sheet")}
                    .keyboardShortcut("t", modifiers:[.command,.option])
                if let focusedSheet {
                    Button("프로젝트 열기…"){ focusedSheet.chooseFolder() }.keyboardShortcut("o")
                        .disabled(focusedSheet.submitting)
                } else {
                    Button("프로젝트 모음"){open(id:"main"); m.navigate(18)}.keyboardShortcut("o").disabled(presenting)
                }
                Button("스프린트"){open(id:"main"); m.navigate(WorkPage.sprint.rawValue)}
                    .keyboardShortcut("s",modifiers:[.command,.shift]).disabled(presenting)
            }
        }
    Window("프로젝트 작업표", id: "project-sheet") { ProjectSheet(model: workSheet) }
        .defaultSize(width: 940, height: 750)
    Window("북마크", id: "bookmarks") { BookmarkWorkspace() }
        .defaultSize(width: 1000, height: 680)
    Settings {ProjectSettings(locations:locations)}
    MenuBarExtra("MARU WorkBench",systemImage:"terminal"){
        Text(m.summary)
        Button("MARU WorkBench 열기"){open(id:"main");NSApp.activate(ignoringOtherApps:true)}
        Button("이 Mac 다시 점검"){m.refresh()}.disabled(m.busy)
        Divider()
        Button("종료"){NSApp.terminate(nil)}
    }
 }
}
