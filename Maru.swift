import SwiftUI
import AppKit

func query(_ command:String,_ extra:[String]=[],input:String? = nil, progress:(@Sendable (Int)->Void)? = nil) throws -> String {
    let p = Process(), pipe = Pipe()
    p.executableURL = Bundle.main.resourceURL!.appendingPathComponent("maru")
    p.arguments = [command]+extra
    p.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
    let detail = ["ssh","ai","ops","office","network","av","tasks","open","start","packages","runtime","studio","baseline","models","configure","assistants"].contains(command)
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
    @Published var previous:[Int] = []
    @Published var upcoming:[Int] = []
    private var restoring = false
    @Published var tab:Int? = 18 {
        didSet {
            guard let oldValue, oldValue != tab, !restoring else { return }
            previous = Array((previous + [oldValue]).suffix(50))
            upcoming = []
        }
    }
    func travel(back:Bool) {
        guard let current=tab, let next = back ? previous.popLast() : upcoming.popLast() else {return}
        if back { upcoming.append(current) } else { previous.append(current) }
        restoring = true
        navigate(next)
        restoring = false
    }
    func navigate(_ route:Int) {
        palette = false
        if route == 15 {
            tab = 18
            creating = true
            return
        }
        projectPath = nil
        tab = route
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
let pages = ["개요","보안 설정","네트워크","개발 도구","점검 보고서","저장소","GitHub 및 Git","에이전트 작업","백신 검사","업무 및 복구","설치 및 운영","개발 런타임"] + StudioPage.items.prefix(6).map{$0.title} + ["프로젝트 모음","환경 기준 점검"] + StudioPage.items.dropFirst(6).map{$0.title} + ["AX 작업 공간","AI 비서 연동"] + EnvironmentTab.items.map(\.label)
let icons = ["rectangle.grid.2x2","lock.shield","network","hammer","doc.text","folder.badge.gearshape","arrow.triangle.branch","list.bullet.rectangle","shield.lefthalf.filled","briefcase","shippingbox","chevron.left.forwardslash.chevron.right"] + StudioPage.items.prefix(6).map{$0.icon} + ["square.grid.2x2","checklist"] + StudioPage.items.dropFirst(6).map{$0.icon} + ["rectangle.3.group","bubble.left.and.bubble.right"] + EnvironmentTab.items.map(\.icon)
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
            } else { result.append((route,label)) }
        }
        return result
    }
    static func parent(_ route:Int) -> Int {
        git.routes.contains(route) ? git.id : route
    }
    static let all:[MenuGroup] = [
        .init("프로젝트","folder",[18,12,22,24],["목록","Java 점검","파일 반입","문서"]),
        .init("개발 환경","hammer",[3,11,16,13,14],["패키지","런타임","터미널","데이터베이스","컨테이너"]),
        environment("si","실행환경","play.rectangle"),
        environment("public","운영환경","server.rack"),
        environment("llm","로컬 LLM 환경","cpu"),
        .init("에이전트","person.2",[7,21,20,26,28],["Herdr · OMP","워크트리","기기 및 로컬 AI","토큰 최적화","AI 비서 연동"]),
        .init("연결","network",[2,17,9],["네트워크","SSH 및 앱","업무 계정"]),
        .init("보안","lock.shield",[1,8,23,4],["시스템","백신","공급망","보고서"]),
        .init("관리","slider.horizontal.3",[19,10,git.id,25],["환경 기준","설치 및 복원",git.title,"조직 정책"])
    ]
    static let keywords = [26:"RTK Context Mode QMD CodeGraph MCP 서버 복구 문제 풀이 근거 검색 벤치마크 Brain 코딩 자동 수정 Qwen4 JavaScript", 3:"Homebrew brew", 8:"ClamAV", 9:"Outlook Proton Google",
        28:"Muse Meta 뮤즈 ChatGPT dots Claude Duet 비서", 19:"개발환경 실행환경 운영환경 로컬 LLM 환경 Brain eGovFrame 모니터링 운영 소통 Grafana Prometheus Uptime Kuma Beszel Loki Alloy Zabbix Alertmanager Mattermost ntfy Slack Teams Telegram Discord Matrix Element WAS DB 백업 보안 최적화 작업대 모델 보관함 GGUF LoRA",
        11:"Java Node Python 자바 JDK 17 21 설치 버전 변경", 15:"새 프로젝트 생성 eGovFrame Spring", 12:"Java 환경 진단", 10:"설치 제거 복원 업데이트", 6:"로그인 인증 GitHub", 7:"작업 시작", 13:"SQL", 14:"Docker", 16:"Ghostty", 20:"Splash LLM"]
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
    if index==28 { assistants.choice=profile }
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
 var date:String {m.report.components(separatedBy:"\n").dropFirst(2).first ?? "점검 대기"}
 var tools:[[String]] {m.tools.components(separatedBy:"\n").map{$0.components(separatedBy:"\t")}.filter{$0.count == 2}}
 func security(_ r:[String])->some View {
    LabeledContent(r[0]){
        if r[1] == "활성" {Label("활성",systemImage:"checkmark.circle.fill").foregroundStyle(.green)}
        else if Model.issue(r[1]) != nil{Label(r[1],systemImage:"exclamationmark.triangle.fill").foregroundStyle(.orange)}
        else {Text(r[1]).foregroundStyle(.secondary)}
    }
 }
 @ViewBuilder var content:some View {
    switch selected {
    case 1:
        Section {
            HStack(spacing:14) {
                Image(systemName:"lock.shield").font(.largeTitle).foregroundStyle(Color.accentColor)
                VStack(alignment:.leading,spacing:4) {
                    Text(m.summary).font(.headline)
                    Text(date).font(.callout).foregroundStyle(.secondary)
                }
            }.padding(.vertical,6)
        }
        Section("macOS 보호 설정"){ForEach(Array(m.rows.prefix(4)),id:\.self){security($0)}}
        Section("보안 도구"){ForEach(Array(m.rows.dropFirst(4)),id:\.self){security($0)}}
        Text("XProtect 배포 버전은 마지막 조회 기준입니다. ClamAV는 로컬 명령 실행과 서명 버전을 확인합니다. 검사 결과는 ClamAV에서 확인하세요.").foregroundStyle(.secondary)
    case 2: NetworkPanel(model:m)
    case 28: AssistantPanel(model:assistants)
    case 19:
        StandardsPanel(model:standards,navigate:manage)
    case EnvironmentTab.start...:
        if let tab = EnvironmentTab.at(selected) {
            EnvironmentPanel(tab:tab,model:checks(tab),refresh:m.studioRefresh,navigate:manage)
        }
    case 12...17,20...26:
        if let page = StudioPage.at(selected) { StudioPanel(page:page,refresh:m.studioRefresh,initialFolder:m.projectPath) }
    case 11: RuntimePanel(model:runtimes)
    case 10: OperationsPanel(ops:ops)
    case 9: OfficePanel(office:office)
    case 8: AntivirusPanel(av:av){jump(3)}
    case 7: TaskPanel(w:agents).disabled(packages.busy)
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
        Section("최근 보고서"){Text(m.report).font(.body.monospaced()).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)}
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
                .badge(item.id == 1 ? m.attention.count : 0)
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
                                Text(MenuGroup.all.first{$0.routes.contains(route)}?.title ?? "").foregroundStyle(.secondary)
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
    switch route {
    case 3:
        m.loadReadiness()
        packages.perform("packages",["list"])
        if manual { m.refresh() }
    case 5: repos.reload()
    case 6: gh.load()
    case 7: break // Task listing runs repository code and needs an explicit action.
    case 8: av.run()
    case 9: office.load()
    case 10: ops.load()
    case 11: runtimes.load()
    case 18: portfolio.refresh()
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
    case 28: assistants.run()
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
        if selected == 18 {
            PortfolioPanel(model:portfolio,locations:locations,navigate:{index,path in
                if let path {portfolio.record(path)}
                if index == 11 {runtimes.folder=path}
                else {m.projectPath=path}
                m.tab=index
            },create:{m.creating=true})
        } else {
        Form{
            if [1,2,4].contains(selected) && !m.error.isEmpty {Label(m.error,systemImage:"exclamationmark.triangle")}
            content
        }.formStyle(.grouped).id(selected)
        }
        }.navigationTitle(group.title).onChange(of:selected){old,page in
            if StudioPage.at(page) == nil { m.projectPath=nil }
            reload(page,from:old)
        }
        .toolbar {
            ToolbarItemGroup {
                Button("이전",systemImage:"chevron.left"){m.travel(back:true)}.disabled(m.previous.isEmpty).keyboardShortcut("[")
                Button("다음",systemImage:"chevron.right"){m.travel(back:false)}.disabled(m.upcoming.isEmpty).keyboardShortcut("]")
                Button("작업 검색",systemImage:"magnifyingglass"){m.showPalette()}.keyboardShortcut("k").help("작업 검색 (⌘K)")
                if m.busy {ProgressView("이 Mac 점검 중").labelsHidden().controlSize(.small)}
                if selected != 7 {
                    Button("새로고침",systemImage:"arrow.clockwise"){reload(selected,manual:true)}
                        .keyboardShortcut("r").disabled(m.busy).help("현재 화면 새로고침 (⌘R)")
                }
                if selected == 4 {
                    Button("Finder에서 보기",systemImage:"folder"){
                        if let f=m.file {NSWorkspace.shared.activateFileViewerSelecting([f])}
                    }.disabled(m.file==nil).help("최근 보고서를 Finder에서 보기")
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
            portfolio.expanded=nil
            if selected == 18 {portfolio.refresh()}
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
