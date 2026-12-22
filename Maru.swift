import SwiftUI
import AppKit

// Command Line Tools ships the State wrapper but not Xcode's SwiftUIMacros plugin.
typealias ViewState<Value> = SwiftUI.State<Value>

func query(_ command:String,_ extra:[String]=[],input:String? = nil, progress:(@Sendable (Int)->Void)? = nil) throws -> String {
    let p = Process(), pipe = Pipe()
    p.executableURL = Bundle.main.resourceURL!.appendingPathComponent("maru")
    p.arguments = [command]+extra
    p.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
    let detail = ["ssh","ai","ops","office","network","av","tasks","open","start","packages","runtime","studio","baseline","models","configure","assistants","security",
                  "agent-hub","project-overview","project-trees","project-tasks","project-check","integrity","deliverables","doc-export"].contains(command)
    if detail { p.standardError = pipe }
    p.standardOutput = pipe
    let request = Pipe()
    if input != nil { p.standardInput = request }
    if progress != nil {
        var env = ProcessInfo.processInfo.environment
        env["MARU_BATCH_PROGRESS"] = "1"
        p.environment = env
    }
    try p.run()
    if let value = input {
        try request.fileHandleForWriting.write(contentsOf:Data(value.utf8))
        try request.fileHandleForWriting.close()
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
    return String(decoding:data, as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
}

@MainActor final class Model:ObservableObject {
    @Published var projectPath:String?
    @Published var creating = false
    @Published var studioRefresh = 0
    @Published var diagnostics: NetworkState?
    @Published var palette = false
    @Published var cursor = 0
    @Published var command = "" { didSet { cursor = 0 } }
    func moveCursor(_ delta:Int) {
        cursor = max(0,min(cursor+delta,MenuGroup.results(command).count-1))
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
        let keepProject = ProjectSection.contains(route) && ProjectSection.contains(tab ?? 18)
        let target = Destination(route:route,path:path ?? (keepProject ? projectPath:nil))
        if target != current {
            previous = Array((previous + [current]).suffix(50))
            upcoming = []
        }
        present(target)
    }
    func showPalette() {
        command = ""
        palette = true
    }
    @Published var fleet = "등록 상태 확인 중"
    static func fleetLabel(_ raw:String) -> String {
        guard let data = try? JSONSerialization.jsonObject(with:Data(raw.utf8)) as? [String:Any],
              let rows = data["rows"] as? [[String:Any]] else { return "기기 정보 조회 불가" }
        let titles = rows.compactMap { $0["title"] as? String }
        return titles.first{$0.hasPrefix("Splash · ")}.map{$0+" 등록"} ?? titles.first{$0.hasPrefix("omp · ")}.map{$0+" 등록"} ?? "Brain 미등록"
    }
    @Published var report = ""
    @Published var tools = ""
    @Published var readiness = ""
    @Published var file:URL?
    @Published var busy = false
    @Published var error = ""
    var rows:[[String]] {
        report.components(separatedBy:"\n").filter{$0.hasPrefix("| ")}.dropFirst(2).map{
            $0.split(separator:"|").map{$0.trimmingCharacters(in:.whitespaces)}
        }.filter{$0.count == 2}
    }
    static func issue(_ value:String)->String? {
        if value.contains("비활성") {return "비활성"}
        if value.contains("불가") {return "조회 불가"}
        if value.contains("업데이트 필요") {return "업데이트 필요"}
        return nil
    }
    var attention:[[String]] {
        rows.filter { Self.issue($0[1]) != nil }
    }
    var summary:String {
        if busy {return "점검 중…"}
        if !error.isEmpty {return "점검 실패"}
        if rows.isEmpty {return "점검 대기"}
        let issues = rows.compactMap { Self.issue($0[1]) }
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
    func refresh(using read:@escaping Read = {try query($0,$1)}) {
        guard !busy else{return}
        busy = true
        error = ""
        Task {
            defer { busy = false }
            let inventory = Task.detached { try? read("tools",[]) }
            let devices = Task.detached { try? read("studio",["fleet","status"]) }
            let reportTask = Task.detached {
                let url = URL(fileURLWithPath:try read("report",[]))
                return (url,try String(contentsOf:url,encoding:.utf8))
            }
            tools = await inventory.value ?? ""
            fleet = Self.fleetLabel(await devices.value ?? "")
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
    var result = ["프로젝트 개요","시스템 보호 설정","네트워크","개발 도구","점검 보고서","저장소","GitHub 및 Git","에이전트 실행","백신 검사","인터넷 계정","설치 및 운영","개발 런타임"]
    result += StudioPage.items.prefix(6).map(\.title) + ["프로젝트 모음","환경 기준 점검"]
    result += StudioPage.items.dropFirst(6).map(\.title) + ["벤치마크","서버 도구 복원"]
    result[12] = "환경 점검"
    return result + EnvironmentTab.items.map(\.label) + ["작업 및 TODO","빌드 및 테스트","프로젝트 설정"]
}()
let icons:[String] = {
    var result = ["rectangle.grid.2x2","lock.shield","network","hammer","doc.text","folder.badge.gearshape","arrow.triangle.branch","list.bullet.rectangle","shield.lefthalf.filled","briefcase","shippingbox","chevron.left.forwardslash.chevron.right"]
    result += StudioPage.items.prefix(6).map(\.icon) + ["square.grid.2x2","checklist"]
    result += StudioPage.items.dropFirst(6).map(\.icon) + ["chart.bar","server.rack"]
    result[12] = "checklist"
    return result + EnvironmentTab.items.map(\.icon) + ["checkmark.square","hammer","gearshape"]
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
    private static func environment(_ profile:String,_ title:String,_ icon:String) -> MenuGroup {
        let tabs = EnvironmentTab.items.enumerated().filter { $0.element.profile == profile }
        return MenuGroup(title,icon,tabs.map { EnvironmentTab.start + $0.offset },tabs.map { $0.element.label })
    }
    static let git = MenuGroup("Git","arrow.triangle.branch",[6,5],["계정 및 인증","저장소 연결"])
    // Keep both leaf routes addressable by search and navigation history.
    var destinations:[(route:Int,label:String)] {
        var result:[(Int,String)]=[]
        for (route,label) in zip(routes,labels) {
            if route == Self.git.id {
                for (leaf,name) in zip(Self.git.routes,Self.git.labels) { result.append((leaf,label+" "+name)) }
            } else {
                result.append((route,label))
                if route == 18 {
                    result += ProjectSection.routes.map { ($0,pages[$0]) }
                }
                if route == 10 { result.append((28,pages[28])) }
            }
        }
        return result
    }
    static func parent(_ route:Int) -> Int {
        if ProjectSection.contains(route) {return 18}
        if route == 28 {return 10}
        return git.routes.contains(route) ? git.id : route
    }
    static let all:[MenuGroup] = [
        .init("프로젝트","folder",[18],["프로젝트 목록"]),
        .init("개발 환경","hammer",[3,11,16,13,14],["패키지","런타임","터미널","데이터베이스","컨테이너"]),
        environment("si","실행환경","play.rectangle"),
        environment("public","운영환경","server.rack"),
        environment("llm","로컬 LLM 환경","cpu"),
        .init("에이전트","person.2",[7,20,26,27],["에이전트 실행","모델 관리","토큰 최적화","벤치마크"]),
        .init("연결","network",[2,17,9],["네트워크","SSH 설정","업무 계정"]),
        .init("보안","lock.shield",[8,23,4,1],["보안","공급망","보고서","시스템"]),
        .init("관리","slider.horizontal.3",[19,10,git.id,25],["환경 기준","설치 및 복원",git.title,"조직 정책"])
    ]
    static let keywords = [26:"RTK Context Mode QMD CodeGraph MCP 인덱스 절감 통계",27:"내 문제 풀이 비교 근거 검색 코딩 자동 수정 Qwen4 JavaScript 측정 이력", 3:"Homebrew brew", 8:"ClamAV 예약 정기 검사 격리 치료 알림 LuLu KnockKnock BlockBlock OverSight", 9:"iCloud Google Exchange 메일 캘린더 연락처 미리알림 메모",
        1:"방화벽 FileVault Gatekeeper SIP XProtect", 23:"Syft Gitleaks Trivy SBOM", 4:"날짜 기간 경고 Markdown 마크다운",
        28:"Home Brain 서버 복구", 19:"개발환경 실행환경 운영환경 로컬 LLM 환경 Brain eGovFrame 모니터링 운영 소통 Grafana Prometheus Uptime Kuma Beszel Loki Alloy Zabbix Alertmanager Mattermost ntfy Slack Teams Discord Telegram Matrix Element WAS DB 백업 보안 최적화 작업대 모델 보관함 GGUF LoRA",
        11:"Java Node Python 자바 JDK 17 21 설치 버전 변경", 15:"새 프로젝트 생성 eGovFrame Spring", 12:"Java 점검 환경 진단 체크리스트 eGovFrame Spring", 10:"설치 제거 복원 업데이트", 6:"로그인 인증 GitHub", 7:"Herdr OMP Muse Meta 뮤즈 ChatGPT dots Claude Duet AI 비서 연동 Codex Hermes", 13:"SQL", 14:"Docker", 16:"Ghostty", 20:"Splash LLM",
        21:"브랜치 작업 시작 병합",22:"파일 반입 해시 SHA256SUMS",24:"문서 검색 ADR 인수인계 제출",ProjectSection.tasks:"작업 목록 이슈 PR"]
    static func results(_ input:String)->[Int] {
        let term = input.trimmingCharacters(in:.whitespacesAndNewlines)
        if term.isEmpty {return [18,15,11,20,7,10,1,4]}
        return matches(term)
    }
    static func matches(_ term:String) -> [Int] {
        let found:[Int] = all.flatMap { group in
            group.destinations.compactMap { route,label in
                let text = [group.title, label, pages[route], keywords[route] ?? EnvironmentTab.at(route)?.keywords ?? ""].joined(separator:" ")
                return text.localizedCaseInsensitiveContains(term) ? route : nil
            }
        }
        return (keywords[15]?.localizedCaseInsensitiveContains(term) == true ? [15] : []) + found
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
 @Environment(\.openSettings) private var openSettings
 @StateObject var standards=Standards()
 @StateObject var execution=Standards()
 @StateObject var production=Standards()
 @StateObject var inference=Standards()
 func checks(_ tab:EnvironmentTab) -> Standards {
    switch tab.profile {
    case "llm": return inference
    case "public": return production
    default: return execution
    }
 }
 func manage(_ index:Int,_ profile:String) {
    if index==10 { ops.profile=profile }
    if index==7 { assistants.choice=profile }
    if index==11 { runtimes.folder=nil }
    m.navigate(index)
 }
 @StateObject var assistants=AssistantModel()
 @StateObject var portfolio=Portfolio()
 @StateObject var repos=Repos()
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
    case 19:
        StandardsPanel(model:standards,navigate:manage)
    case EnvironmentTab.start...:
        if let tab = EnvironmentTab.at(selected) {
            EnvironmentPanel(tab:tab,model:checks(tab),refresh:m.studioRefresh,navigate:manage)
        }
    case 12...17,20...26:
        if let page = StudioPage.at(selected) {
            StudioPanel(page:page,refresh:m.studioRefresh,initialFolder:m.projectPath,openReports:{jump(4)})
        }
    case 11: RuntimePanel(model:runtimes)
    case 10: OperationsPanel(ops:ops)
    case 9: OfficePanel(office:office)
    case 8:
        AntivirusPanel(av:av){jump(3)}
    case 7: AgentHub(w:agents,assistants:assistants,initialFolder:m.projectPath).disabled(packages.busy)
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
    case 6: GitHubPanel(model:gh)
    case 5: RepositoryConnections(repos:repos)
    default:
        SystemProtection(model:m)
    }
 }
 var group:MenuGroup { MenuGroup.all.first{$0.routes.contains(MenuGroup.parent(selected))} ?? MenuGroup.all[0] }
 func jump(_ route:Int) {
    if selected != route {m.navigate(route)}
 }
 var sidebar:some View {
    List(selection:Binding<Int?>(get:{group.id},set:{ if let id=$0 {jump(id)} })) {
        ForEach(MenuGroup.all) { item in
            Label(item.title,systemImage:item.symbol)
                .badge(item.id == 8 ? m.attention.count : 0)
                .tag(item.id)
        }
    }.listStyle(.sidebar).environment(\.defaultMinListRowHeight,32)
     .safeAreaInset(edge:.bottom) {
        VStack(spacing:0) {
            Divider()
            Button {openSettings()} label:{
                Label("설정…",systemImage:"gearshape").frame(maxWidth:.infinity,alignment:.leading)
                    .padding(.horizontal,18).padding(.vertical,13).contentShape(Rectangle())
            }.buttonStyle(.plain)
        }
     }.navigationSplitViewColumnWidth(min:154,ideal:180,max:228)
 }
 var commandPalette:some View {
    let hits = MenuGroup.results(m.command)
    let target = hits.indices.contains(m.cursor) ? hits[m.cursor] : hits.first
    return VStack(alignment:.leading,spacing:12) {
        HStack {
            Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
            TextField("작업 또는 도구 검색",text:$m.command)
                .font(.title3).textFieldStyle(.plain)
                .onKeyPress(.upArrow) { m.moveCursor(-1); return .handled }
                .onKeyPress(.downArrow) { m.moveCursor(1); return .handled }
                .onSubmit { if let route=target {m.navigate(route)} }
            Button("닫기"){m.palette=false}.keyboardShortcut(.cancelAction)
        }
        Divider()
        Text(hits.isEmpty ? "검색 결과 없음" : "작업 화면 열기 · 변경 전 별도 확인").foregroundStyle(.secondary)
        ScrollViewReader { proxy in
        ScrollView {
            VStack(spacing:4) {
                ForEach(hits,id:\.self) { route in
                    Button {m.navigate(route)} label:{
                        HStack {
                            Label(route == 15 ? "새 프로젝트" : pages[route],systemImage:icons[route])
                            Spacer()
                            if let index=MenuGroup.git.routes.firstIndex(of:route) {
                                Text("관리 › Git › "+MenuGroup.git.labels[index]).foregroundStyle(.secondary)
                            } else {
                                Text(MenuGroup.all.first{$0.routes.contains(MenuGroup.parent(route))}?.title ?? "").foregroundStyle(.secondary)
                            }
                            if route == target { Image(systemName:"return").accessibilityHidden(true) }
                        }.padding(9).contentShape(Rectangle())
                         .background(Color.accentColor.opacity(route == target ? 0.12 : 0),in:RoundedRectangle(cornerRadius:8))
                    }.buttonStyle(.plain).id(route)
                     .accessibilityAddTraits(route == target ? .isSelected : [])
                }
            }
        }.onChange(of:target) { _,id in if let id { proxy.scrollTo(id) } }
        }
    }.padding(20).frame(width:500,height:420)
 }
 func reload(_ route:Int, manual:Bool = false, from oldRoute:Int? = nil) {
    if ProjectSection.contains(route) {
        if manual || portfolio.snapshot == nil || oldRoute == 21 || oldRoute.map({!ProjectSection.contains($0) && $0 != 18}) == true {
            portfolio.refresh()
        }
        return
    }
    switch route {
    case 3:
        m.loadReadiness()
        packages.perform("packages",["list"])
        if manual { m.refresh() }
    case 5: repos.reload()
    case 6: gh.load()
    case 7:
        assistants.run()
        if manual { agents.hubRefresh += 1 }
    case 8: av.run()
    case 9: office.load()
    case 10: ops.load()
    case 11:
        if !manual { runtimes.folder=m.projectPath }
        runtimes.load()
    case 18: portfolio.refresh()
    case 27,28: if manual { m.studioRefresh += 1 }
    case 19: standards.load()
    case EnvironmentTab.start...:
        if let tab = EnvironmentTab.at(route) {
            if manual { m.studioRefresh += 1 }
            let model = checks(tab)
            let sameEnvironment = oldRoute.flatMap(EnvironmentTab.at)?.profile == tab.profile
            if tab.needsChecks && (!sameEnvironment || model.report == nil) {
                model.load(tab.profile)
            }
        }
    case 12...17,20...26:
        if manual { m.studioRefresh += 1 }
    default:
        if manual { m.refresh() }
    }
 }
 var body:some View {
    NavigationSplitView{
        sidebar
    } detail:{
        VStack(spacing:0) {
            if group.routes.count > 1 {
                Picker("세부 작업",selection:Binding<Int>(get:{MenuGroup.parent(selected)},set:{jump($0)})) {
                    ForEach(Array(zip(group.routes,group.labels)),id:\.0) { route,label in
                        Text(label).tag(route)
                    }
                }.labelsHidden().pickerStyle(.segmented).padding(.horizontal,20).padding(.vertical,10)
                if selected == 10 || selected == 28 {
                    Picker("설치 및 복원",selection:Binding(get:{selected},set:jump)) {
                        Text("이 Mac").tag(10)
                        Text("서버 도구 복원").tag(28)
                    }.pickerStyle(.segmented).labelsHidden().frame(width:300).padding(.bottom,10)
                }
                if MenuGroup.git.routes.contains(selected) {
                    HStack {
                        Label("Git",systemImage:MenuGroup.git.symbol).font(.headline)
                        Spacer()
                        Picker("Git 하위 메뉴",selection:Binding(get:{selected},set:jump)) {
                            ForEach(Array(zip(MenuGroup.git.routes,MenuGroup.git.labels)),id:\.0) { route,label in
                                Text(label).tag(route)
                            }
                        }.pickerStyle(.segmented).labelsHidden().frame(width:270)
                    }.padding(.horizontal,22).padding(.bottom,10)
                }
                Divider()
            }
        if selected == 18 || ProjectSection.contains(selected) {
            projectContent
        } else {
        Form{
            if [1,2,4].contains(selected) && !m.error.isEmpty {Label(m.error,systemImage:"exclamationmark.triangle")}
            content
        }.formStyle(.grouped).id(selected)
        }
        }.navigationTitle(group.title).onChange(of:selected){old,page in
            reload(page,from:old)
        }
        .toolbar {
            ToolbarItemGroup {
                Button("이전",systemImage:"chevron.left"){m.travel(back:true)}.disabled(m.previous.isEmpty).keyboardShortcut("[")
                Button("다음",systemImage:"chevron.right"){m.travel(back:false)}.disabled(m.upcoming.isEmpty).keyboardShortcut("]")
                Button("작업 검색",systemImage:"magnifyingglass"){m.showPalette()}.keyboardShortcut("k").help("작업 검색 (⌘K)")
                if m.busy {ProgressView("이 Mac 점검 중").labelsHidden().controlSize(.small)}
                if !ProjectSection.contains(selected) || selected == 0 || m.projectPath == nil {
                    Button("새로고침",systemImage:"arrow.clockwise"){reload(selected,manual:true)}
                        .keyboardShortcut("r").disabled(m.busy).help("현재 화면 새로고침 (⌘R)")
                }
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
    .onAppear {
        NSApp.applicationIconImage = Self.artwork
        locations.update()
        if m.file==nil {m.refresh()}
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
    if CommandLine.arguments.dropFirst().first == "--weekly-scan" {
        do { _ = try query("av", ["weekly"]); exit(0) }
        catch { exit(2) }
    }
 }
 @StateObject var m=Model()
 @StateObject var locations=Locations()
 @Environment(\.openWindow) var open
 var body:some Scene {
    Window("MARU WorkBench",id:"main"){Board(m:m,locations:locations)}.defaultSize(width:930,height:710)
        .commands {
            CommandGroup(replacing:.newItem) {
                Button("새 프로젝트"){open(id:"main"); m.navigate(15)}.keyboardShortcut("n")
                Button("프로젝트 모음"){open(id:"main"); m.navigate(18)}.keyboardShortcut("o")
            }
        }
    Settings {ProjectSettings(locations:locations)}
    MenuBarExtra("MARU WorkBench",systemImage:"mountain.2"){
        Text(m.summary)
        Button("MARU WorkBench 열기"){open(id:"main");NSApp.activate(ignoringOtherApps:true)}
        Button("다시 점검"){m.refresh()}.disabled(m.busy)
        Divider()
        Button("종료"){NSApp.terminate(nil)}
    }
 }
}
