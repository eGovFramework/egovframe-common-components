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

private func runCommand(_ p:Process,_ command:String,_ extra:[String],input:String?,progress:(@Sendable (Int)->Void)?) throws -> Data {
    let monitor = PerformanceMonitor.shared
    let start = ProcessInfo.processInfo.systemUptime
    monitor.started(command)
    defer { monitor.finished(command,seconds:ProcessInfo.processInfo.systemUptime-start) }
    let pipe = Pipe()
    p.executableURL = Bundle.main.resourceURL!.appendingPathComponent("maru")
    p.arguments = [command]+extra
    p.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
    let detail = ["ssh","ai","ops","office","network","av","tasks","open","start","packages","runtime","studio","baseline","models","configure","assistants","security",
                   "git-accounts","remote-browser","git-clone","essential","package-catalog","service-center","relay",
                   "spaces","session-permissions","agent-hub","project-overview","project-trees","project-tasks","project-check","integrity","deliverables","doc-export"].contains(command)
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
    guard p.terminationStatus == 0 else { throw NSError(domain:"MARU", code:Int(p.terminationStatus), userInfo:[NSLocalizedDescriptionKey:detail ? String(decoding:data,as:UTF8.self) : "명령 실행 실패"]) }
    return data
}

@MainActor final class Model:ObservableObject {
    @Published var projectPath:String?
    @Published var creating = false
    @Published var setup = false
    var checkedSetup = false
    @Published var remoteHost = "github.com"
    @Published var studioRefresh = 0
    @Published var diagnostics: NetworkState?
    @Published var palette = false
    @Published var cursor = 0
    @Published var command = "" { didSet { cursor = 0 } }
    func moveCursor(_ delta:Int) {
        cursor = max(0,min(cursor+delta,searchRoutes.count-1))
    }
    struct Destination:Equatable {
        let route:Int
        let path:String?
    }
    @Published var previous:[Destination] = []
    @Published var upcoming:[Destination] = []
    @Published var tab:Int? = 18
    private var current:Destination { Destination(route:tab ?? 18,path:projectPath) }
    private func present(_ target:Destination) {
        palette = false
        projectPath = target.path
        tab = target.route
    }
    func travel(back:Bool) {
        guard let next = back ? previous.popLast() : upcoming.popLast() else {return}
        if back { upcoming.append(current) } else { previous.append(current) }
        present(next)
    }
    func navigate(_ route:Int, path:String? = nil) {
        if route == 15 {
            navigate(18)
            creating = true
            return
        }
        // A contextual tool can hand the same project to the next screen. Global pages end the chain.
        let contextual = ProjectSection.contains(route) || [3,7,11,13,14,16,20,23,26,27,61,62,
            WorkPage.spaces.rawValue,WorkPage.permissions.rawValue].contains(route)
        let target = Destination(route:route,path:path ?? (contextual ? projectPath:nil))
        if target != current {
            if previous.count == 50 { previous.removeFirst() }
            previous.append(current)
            upcoming = []
        }
        present(target)
    }
    func showPalette() {
        command = ""
        palette = true
    }
    // Recent destinations are kept in memory. Do not list private project paths.
    var searchRoutes:[Int] {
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
            if ![1,2,4,8].contains(tab ?? 18) {
                try? await Task.sleep(nanoseconds:ProcessInfo.processInfo.isLowPowerModeEnabled ? 2_000_000_000 : 450_000_000)
            }
            if !busy && file == prior?.0 { refresh() }
        }
    }

    func refresh(using read:@escaping Read = {try query($0,$1)}) {
        guard !busy else{return}
        busy = true
        error = ""
        Task {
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
    var result = ["프로젝트 개요","시스템 보호 설정","네트워크","패키지","점검 보고서","필수 저장소","Git 계정","에이전트 실행","백신 검사","인터넷 계정","설치 및 복원","런타임"]
    result += StudioPage.items.prefix(6).map(\.title) + ["로컬 프로젝트","환경 점검"]
    result += StudioPage.items.dropFirst(6).map(\.title) + ["벤치마크","서버 도구 복원"]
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
    let routes:[Int]
    let labels:[String]
    var id:Int {routes[0]}
    init(_ title:String,_ symbol:String,_ routes:[Int],_ labels:[String]) {
        self.title=title
        self.symbol=symbol
        self.routes=routes
        self.labels=labels
    }
    var destinations:[(route:Int,label:String)] {
        var result = Array(zip(routes,labels))
        if id == 18 { result += ProjectSection.routes.map { ($0,pages[$0]) } }
        if id == 10 { result += [28,WorkPage.setup.rawValue].map { ($0,pages[$0]) } }
        return result
    }
    static func parent(_ route:Int) -> Int {
        if ProjectSection.contains(route) {return 18}
        if route == 28 || route == WorkPage.setup.rawValue {return 10}
        return route
    }
    static let all:[MenuGroup] = {
        let tools = ToolArea.tools.flatMap(\.routes)
        let labels = ToolArea.tools.flatMap { item in item.routes.map { item.title+" "+pages[$0] } }
        return [
            .init("프로젝트","folder",[18,WorkPage.remote.rawValue,6],["로컬 프로젝트","원격 저장소","Git 계정"]),
            .init("개발/운영도구","hammer",tools,labels),
            .init("로컬 LLM 환경","cpu",ToolArea.llm.routes,ToolArea.llm.routes.map { pages[$0] }),
            .init("에이전트","person.2",[7,WorkPage.spaces.rawValue,WorkPage.permissions.rawValue,61,62,20,26,27],["실행","Herdr 공간","세션 권한","구독 및 사용량","협업 및 자동 전환","모델 관리","토큰 최적화","벤치마크"]),
            .init("연결","network",[2,17,9],["네트워크","SSH 설정","업무 계정"]),
            .init("보안","lock.shield",[8,23,4,1],["보안","공급망","보고서","시스템"]),
            .init("관리","slider.horizontal.3",[10,5,25,WorkPage.app.rawValue],["설치 및 복원","필수 저장소","조직 정책","앱 관리"])
        ]
    }()
    static let keywords = [26:"RTK Context Mode QMD CodeGraph MCP 인덱스 절감 통계",27:"내 문제 풀이 비교 근거 검색 코딩 자동 수정 Qwen4 JavaScript 측정 이력", 3:"Homebrew brew", 8:"ClamAV 예약 정기 검사 격리 치료 알림 LuLu KnockKnock BlockBlock OverSight", 9:"iCloud Google Exchange 메일 캘린더 연락처 미리알림 메모",
        1:"방화벽 FileVault Gatekeeper SIP XProtect", 23:"Syft Gitleaks Trivy SBOM", 4:"날짜 기간 경고 Markdown 마크다운",
        61:"플랜 잔여량 한도 비용 요금 Claude Copilot",62:"라우팅 대체 모델 인계 체크포인트 예비량 복구",
        WorkPage.spaces.rawValue:"모바일 채팅 Tailscale PWA 자동완성 에이전트 공간 동기화 Spaces Agents 관리형 Herdr",
        WorkPage.permissions.rawValue:"자동 승인 전체 허용 개발 권한 읽기 전용 직접 승인 자동 완성 자동완성 추천",
        28:"Home Brain 서버 복구",19:"환경 기준 개발 도구",WorkPage.execution.rawValue:"환경 기준 eGovFrame WAS DB",WorkPage.operations.rawValue:"환경 기준",WorkPage.llm.rawValue:"환경 기준 Brain",
        WorkPage.monitor.rawValue:"Grafana Prometheus Uptime Kuma Beszel Loki Alloy Zabbix Alertmanager",WorkPage.notify.rawValue:"Mattermost ntfy Slack Teams Discord Telegram Matrix Element",
        WorkPage.remote.rawValue:"GitHub GitLab Clone 복제 Sourcetree 브랜치 커밋",5:"저장소 연결 maru-workbench agent-workbench chezmoi-dotfiles",17:"SSH 인증키 공개키 키체인 GitHub GitLab",WorkPage.app.rawValue:"업데이트 이전 버전 복원",
        11:"Java Node Python 자바 JDK 17 21 설치 버전 변경", 15:"새 프로젝트 생성 eGovFrame Spring", 12:"Java 점검 환경 진단 체크리스트 eGovFrame Spring", 10:"설치 제거 복원", 6:"로그인 인증 GitHub GitLab gh glab", 7:"Herdr OMP Muse Meta 뮤즈 ChatGPT dots Claude Duet AI 비서 연동 Codex Hermes", 13:"SQL", 14:"Docker", 16:"Ghostty", 20:"Splash LLM",
        21:"브랜치 작업 시작 병합",22:"파일 반입 해시 SHA256SUMS",24:"문서 검색 ADR 인수인계 제출",ProjectSection.tasks:"작업 목록 이슈 PR"]
    static func results(_ input:String)->[Int] {
        let term = input.trimmingCharacters(in:.whitespacesAndNewlines)
        if term.isEmpty {return [18,15,11,20,7,10,1,4]}
        return matches(term)
    }
    static func matches(_ term:String) -> [Int] {
        let words = term.split(whereSeparator:\.isWhitespace).map(String.init)
        return searchIndex.compactMap { entry in
            words.allSatisfy { entry.text.localizedCaseInsensitiveContains($0) } ? entry.route : nil
        }
    }
    private static let searchIndex:[(route:Int,text:String)] = {
        var entries = [(15,keywords[15] ?? "새 프로젝트")]
        for group in all {
            for (route,label) in group.destinations {
                let aliases = keywords[route] ?? EnvironmentTab.at(route)?.keywords ?? ""
                entries.append((route,[group.title,label,pages[route],aliases].joined(separator:" ")))
            }
        }
        return entries
    }()
    static func owner(of route:Int) -> MenuGroup {
        all.first { $0.routes.contains(parent(route)) } ?? all[0]
    }
}

struct Board:View {
 private static let artwork: NSImage = {
    if let url = Bundle.main.url(forResource:"MaruMoon",withExtension:"icns"),
       let image = NSImage(contentsOf:url) { return image }
    return NSApplication.shared.applicationIconImage
 }()
 @ObservedObject var m:Model
 @ObservedObject var locations:Locations
 @FocusState private var searchFocused:Bool
 @StateObject var standards=Standards()
 @StateObject var execution=Standards()
 @StateObject var production=Standards()
 @StateObject var inference=Standards()
 func manage(_ index:Int,_ profile:String) {
    if index==10 { installSelection(profile,[]); return }
    if index==7 { assistants.choice=profile }
    if index==11 { runtimes.folder=nil }
    m.navigate(index)
 }
 @StateObject var assistants=AssistantModel()
 @StateObject var portfolio=Portfolio()
 @StateObject var runtimes=RuntimeModel()
 @StateObject var ops=Operations()
 @StateObject var office=OfficeModel()
 @StateObject var av=Antivirus()
 @StateObject var packages=Workspace()
 @StateObject var agents=Workspace()
 @StateObject var gh=GitHubModel()
 var selected:Int {m.tab ?? 18}
 var tools:[[String]] {m.tools.components(separatedBy:"\n").map{$0.components(separatedBy:"\t")}.filter{$0.count == 2}}
 @ViewBuilder var content:some View {
    switch selected {
    case 1: SystemProtection(model:m)
    case 4: SecurityReports(model:m)
    case 2: NetworkPanel(model:m)
    case 27,28:
        StudioPanel(page:StudioPage.at(26)!,refresh:m.studioRefresh,initialFolder:m.projectPath,mode:selected == 27 ? "bench":"servers")
    case WorkPage.remote.rawValue:
        RemoteBrowser(initialHost:m.remoteHost,accounts:{jump(6)},openProject:{openProject(0,$0)})
    case WorkPage.setup.rawValue: essentials
    case WorkPage.app.rawValue: AppMaintenance(ops:ops,model:m)
    case 61,62: RelayPanel(route:selected,project:m.projectPath)
    case WorkPage.spaces.rawValue: HerdrPanel(initialPath:m.projectPath)
    case WorkPage.permissions.rawValue: SessionPermissions(initialPath:m.projectPath,refresh:m.studioRefresh)
    case 19,EnvironmentTab.start...:
        if let area = ToolArea.containing(selected) { toolContent(area) }
    case 12...17,20...26:
        if let page = StudioPage.at(selected) {
            StudioPanel(page:page,refresh:m.studioRefresh,initialFolder:m.projectPath,openReports:{jump(4)})
            if selected == 16 { TerminalDiagnostics() }
            if selected == 13 || selected == 14 {
                ServiceCenter(profile:"personal",category:page.key)
            }
        }
    case 11: RuntimePanel(model:runtimes)
    case 10: OperationsPanel(ops:ops)
    case 9: OfficePanel(office:office)
    case 8:
        AntivirusPanel(av:av){jump(3)}
    case 7: AgentHub(w:agents,assistants:assistants,initialFolder:m.projectPath) { path in
        openProject(WorkPage.spaces.rawValue,path)
    }.disabled(packages.busy)
    case 3:
        ToolPanel(w:packages,m:m).disabled(agents.busy)
        if m.loadingReadiness { ProgressView("저장소 확인 중") }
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
 var sidebar:some View {
    List(selection:Binding<Int?>(get:{group.id},set:{ if let id=$0 {jump(id)} })) {
        Section("작업 공간") { sidebarRows(MenuGroup.all.prefix(4)) }
        Section("이 Mac") { sidebarRows(MenuGroup.all.dropFirst(4)) }
    }.listStyle(.sidebar)
     .safeAreaInset(edge:.bottom,spacing:0) {
        VStack(spacing:0) {
            Divider()
            SettingsLink { Label("설정…",systemImage:"gearshape") }
                .buttonStyle(.plain).help("설정 (⌘,)")
                .frame(maxWidth:.infinity,alignment:.leading).padding(.horizontal,18).padding(.vertical,12)
        }
     }.navigationSplitViewColumnWidth(min:158,ideal:184,max:240)
 }
 func sidebarRows(_ items:ArraySlice<MenuGroup>) -> some View {
    ForEach(items.indices,id:\.self) { index in
        let item=items[index]
        Label(item.title,systemImage:item.symbol)
            .badge(item.id == 8 ? m.attention.count : 0)
            .tag(item.id)
            .help(item.title + " (⌘\(index + 1))")
    }
 }
 var commandPalette:some View {
    let hits = m.searchRoutes
    let target = hits.indices.contains(m.cursor) ? hits[m.cursor] : hits.first
    return VStack(alignment:.leading,spacing:12) {
        HStack {
            Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
            TextField("작업 또는 도구 검색",text:$m.command)
                .font(.title3).textFieldStyle(.plain).focused($searchFocused)
                .onAppear { searchFocused=true }
                .onKeyPress(.upArrow) { m.moveCursor(-1); return .handled }
                .onKeyPress(.downArrow) { m.moveCursor(1); return .handled }
                .onSubmit { if let route=target {m.navigate(route)} }
            if !m.command.isEmpty {
                Button("검색어 지우기",systemImage:"xmark.circle.fill"){m.command="";searchFocused=true}
                    .labelStyle(.iconOnly).buttonStyle(.plain).foregroundStyle(.secondary)
            }
            Button("닫기"){m.palette=false}.keyboardShortcut(.cancelAction)
        }
        Divider()
        if hits.isEmpty {
            ContentUnavailableView.search(text:m.command)
        } else {
        Text(m.command.isEmpty ? "최근 화면 및 주요 작업" : "검색 결과 \(hits.count)개")
            .font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
        ScrollViewReader { proxy in
        ScrollView {
            LazyVStack(spacing:2) {
                ForEach(hits,id:\.self) { route in
                    Button {m.navigate(route)} label:{
                        HStack {
                            Label(route == 15 ? "새 프로젝트" : pages[route],systemImage:icons[route])
                            Spacer()
                            Text(ToolArea.containing(route)?.title ?? MenuGroup.owner(of:route).title).foregroundStyle(.secondary)
                            if route == target { Image(systemName:"return").accessibilityHidden(true) }
                        }.padding(9).contentShape(Rectangle())
                         .background(Color.accentColor.opacity(route == target ? 0.12 : 0),in:RoundedRectangle(cornerRadius:8))
                    }.buttonStyle(.plain).id(route)
                     .accessibilityAddTraits(route == target ? .isSelected : [])
                }
            }
        }.onChange(of:target) { _,id in if let id { proxy.scrollTo(id) } }
        }
        }
    }.padding(20).frame(width:500,height:420)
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
    case 5,6,WorkPage.remote.rawValue,WorkPage.setup.rawValue: break
    case 7:
        assistants.run()
        if manual { agents.hubRefresh += 1 }
    case 8: av.run()
    case 9: office.load()
    case 10,WorkPage.app.rawValue: ops.load()
    case 11:
        if !manual { runtimes.folder=m.projectPath }
        runtimes.load(force:manual)
    case 18: portfolio.refresh()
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
    case 10,WorkPage.app.rawValue: return ops.busy
    case 11: return runtimes.busy
    case 18,0: return portfolio.busy
    default: return false
    }
 }
 var body:some View {
    NavigationSplitView{
        sidebar
    } detail:{
        VStack(spacing:0) {
            if !ProjectSection.contains(selected) || m.projectPath == nil {
                VStack(spacing:4) { header }.padding(.horizontal,20).padding(.vertical,10)
                Divider()
            }
        if selected == 18 || ProjectSection.contains(selected) {
            projectContent
        } else {
        Form{
            if [1,2,4].contains(selected) && !m.error.isEmpty {Label(m.error,systemImage:"exclamationmark.triangle")}
            content
        }.formStyle(.grouped).environment(\.workbenchRefresh,m.studioRefresh).id(selected)
        }
        }.navigationTitle(group.title).onChange(of:selected){old,page in
            PerformanceMonitor.shared.beginScreen(pages[page])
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
                if m.busy {ProgressView("이 Mac 점검 중").labelsHidden().controlSize(.small)}
                if !ProjectSection.contains(selected) || selected == 0 || m.projectPath == nil {
                    Button("새로고침",systemImage:"arrow.clockwise"){reload(selected,manual:true)}
                        .keyboardShortcut("r").disabled(refreshBusy).help("현재 화면 새로고침 (⌘R)")
                }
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
        } else {commandPalette}
    }
    .frame(minWidth:810,minHeight:540)
    .sheet(isPresented:$m.setup){ recoverySheet }
    .task {
        guard !m.checkedSetup else {return}
        m.checkedSetup=true
        if await EssentialPanel.needsSetup(), selected == 18, !m.creating, !m.palette {m.setup=true}
    }
    .onAppear {
        NSApp.applicationIconImage = Self.artwork
        locations.update()
        PerformanceMonitor.shared.firstFrame()
        m.scheduleCheck()
        if selected != 18 || locations.current != nil {reload(selected)}
        NSApp.activate(ignoringOtherApps:true)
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
                portfolio.snapshot=nil
            }
            if selected == 18 || ProjectSection.contains(selected) {portfolio.refresh()}
        }
    }
 }
}
@main struct Maru:App {
 init() {
    PerformanceMonitor.shared.start()
    if CommandLine.arguments.dropFirst().first == "--weekly-scan" {
        do { _ = try query("av", ["weekly"]); exit(0) }
        catch { exit(2) }
    }
 }
 @StateObject var m=Model()
 @StateObject var locations=Locations()
 @Environment(\.openWindow) var open
 private var presenting:Bool { m.creating || m.palette || m.setup }
 var body:some Scene {
    Window("MARU WorkBench",id:"main"){Board(m:m,locations:locations)}.defaultSize(width:930,height:710)
        .commands {
            SidebarCommands()
            CommandMenu("이동") {
                Button("이전 화면"){open(id:"main");m.travel(back:true)}.keyboardShortcut("[").disabled(m.previous.isEmpty || presenting)
                Button("다음 화면"){open(id:"main");m.travel(back:false)}.keyboardShortcut("]").disabled(m.upcoming.isEmpty || presenting)
                Divider()
                Button("작업 검색…"){open(id:"main");m.showPalette()}.keyboardShortcut("k").disabled(presenting)
                Divider()
                ForEach(MenuGroup.all.indices,id:\.self) { index in
                    let item = MenuGroup.all[index]
                    Button(item.title){open(id:"main");m.navigate(item.id)}
                        .keyboardShortcut(KeyEquivalent(Character(String(index+1)))).disabled(presenting)
                }
            }
            CommandGroup(replacing:.newItem) {
                Button("새 프로젝트…"){open(id:"main"); m.navigate(15)}.keyboardShortcut("n").disabled(presenting)
                Button("프로젝트 모음"){open(id:"main"); m.navigate(18)}.keyboardShortcut("o").disabled(presenting)
            }
        }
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
