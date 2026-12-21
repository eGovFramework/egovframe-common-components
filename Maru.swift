import SwiftUI
import AppKit

func query(_ command:String,_ extra:[String]=[],input:String? = nil) throws -> String {
    let p = Process(), pipe = Pipe()
    p.executableURL = Bundle.main.resourceURL!.appendingPathComponent("maru")
    p.arguments = [command]+extra
    p.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
    let detail = ["ops","office","network","av","tasks","open","start","packages","runtime","studio","baseline"].contains(command)
    if detail { p.standardError = pipe }
    p.standardOutput = pipe
    let request = Pipe()
    if input != nil { p.standardInput = request }
    try p.run()
    if let value = input {
        try request.fileHandleForWriting.write(contentsOf:Data(value.utf8))
        try request.fileHandleForWriting.close()
    }
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    guard p.terminationStatus == 0 else { throw NSError(domain:"MARU", code:Int(p.terminationStatus), userInfo:[NSLocalizedDescriptionKey:detail ? String(decoding:data,as:UTF8.self) : "명령 실행 실패"]) }
    return String(decoding:data, as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
}

@MainActor final class Model:ObservableObject {
    @Published var projectPath:String?
    @Published var menuQuery = ""
    @Published var english = false
    @Published var studioRefresh = 0
    @Published var diagnostics: NetworkState?
    @Published var tab:Int? = 0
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
    var attention:[[String]] {
        rows.filter { $0[1].contains("비활성") || $0[1].contains("불가") }
    }
    var summary:String {
        if busy {return "점검 중…"}
        if !error.isEmpty {return "점검 실패"}
        if rows.isEmpty {return "점검 대기"}
        return "비활성 \(rows.filter{$0[1].contains("비활성")}.count)  ·  조회 불가 \(rows.filter{$0[1].contains("불가")}.count)"
    }
    func refresh(){
        guard !busy else{return}
        busy = true; error = ""
        Task {
            defer { busy = false }
            do {
                let result = try await Task.detached {
                    let url = URL(fileURLWithPath:try query("report"))
                    return (url,try String(contentsOf:url,encoding:.utf8),try query("tools"),try query("readiness"),try JSONDecoder().decode(NetworkState.self,from:Data(query("network",["status"]).utf8)))
                }.value
                file = result.0; report = result.1; tools = result.2; readiness = result.3; diagnostics = result.4
                if rows.isEmpty {error = "보고서 형식을 확인해 주세요."}
            } catch {self.error = "새 점검 실패 · 이전 결과가 표시될 수 있습니다."}
        }
    }
}
let pages = ["개요","보안 설정","네트워크","개발 도구","점검 보고서","저장소","GitHub 및 Git","에이전트 작업","백신 검사","업무 및 복구","설치 및 운영","개발 런타임"] + StudioPage.items.prefix(6).map{$0.title} + ["프로젝트 모음","환경 기준 점검"] + StudioPage.items.dropFirst(6).map{$0.title} + ["AX 작업 공간"]
let icons = ["rectangle.grid.2x2","lock.shield","network","hammer","doc.text","folder.badge.gearshape","arrow.triangle.branch","list.bullet.rectangle","shield.lefthalf.filled","briefcase","shippingbox","chevron.left.forwardslash.chevron.right"] + StudioPage.items.prefix(6).map{$0.icon} + ["square.grid.2x2","checklist"] + StudioPage.items.dropFirst(6).map{$0.icon} + ["rectangle.3.group"]
struct MenuGroup: Identifiable {
    let section, title: String
    let routes: [Int]
    let labels: [String]
    var id: Int { routes[0] }

    init(_ section:String, _ title:String, _ routes:[Int], _ labels:[String] = []) {
        self.section = section
        self.title = title
        self.routes = routes
        self.labels = labels.isEmpty ? [title] : labels
    }

    static let all: [MenuGroup] = [
        .init("작업 공간","개요",[0]),
        .init("작업 공간","프로젝트",[18,15,12,22],["모음","새 프로젝트","eGovFrame · Spring","공공·SI"]),
        .init("작업 공간","AX 작업 공간",[26,20,21,7],["안내","기기 및 로컬 AI","에이전트 실행","Herdr · OMP"]),
        .init("작업 공간","지식 및 산출물",[24]),
        .init("개발 환경","개발 도구",[3,11,16],["패키지","개발 런타임","터미널과 테마"]),
        .init("개발 환경","로컬 서비스",[13,14],["데이터베이스","컨테이너"]),
        .init("개발 환경","Git 및 저장소",[5,6],["저장소 연결","GitHub 및 Git"]),
        .init("운영","환경 관리",[19,10,25],["환경 기준 점검","설치 및 운영","조직 정책 및 감사"]),
        .init("운영","네트워크",[2,17],["연결 진단","SSH 및 연결 도구"]),
        .init("운영","보안",[1,8,23],["보안 설정","백신 검사","공급망 및 보고서"]),
        .init("운영","업무 및 복구",[9]),
        .init("운영","점검 보고서",[4])
    ]
    static let keywords = [3:"Homebrew brew", 8:"ClamAV", 9:"Outlook Proton Google",
        11:"Java Node Python", 13:"SQL", 14:"Docker", 16:"Ghostty", 20:"Splash LLM"]
    static func matches(_ term:String) -> [Int] {
        all.flatMap { group in
            zip(group.routes, group.labels).compactMap { route, label in
                let text = [group.title, label, pages[route], keywords[route] ?? ""].joined(separator:" ")
                return text.localizedCaseInsensitiveContains(term) ? route : nil
            }
        }
    }
}

struct Board:View {
 private static let artwork: NSImage = {
    if let url = Bundle.main.url(forResource:"MaruMoon",withExtension:"icns"),
       let image = NSImage(contentsOf:url) { return image }
    return NSApplication.shared.applicationIconImage
 }()
 @ObservedObject var m:Model
 @StateObject var standards=Standards()
 @StateObject var portfolio=Portfolio()
 @StateObject var repos=Repos()
 @StateObject var runtimes=RuntimeModel()
 @StateObject var ops=Operations()
 @StateObject var office=OfficeModel()
 @StateObject var av=Antivirus()
 @StateObject var w=Workspace()
 @StateObject var gh=GitHubModel()
 var selected:Int {m.tab ?? 0}
 var date:String {m.report.components(separatedBy:"\n").dropFirst(2).first ?? "점검 대기"}
 var tools:[[String]] {m.tools.components(separatedBy:"\n").map{$0.components(separatedBy:"\t")}.filter{$0.count == 2}}
 var network:[[String]] {(m.report.components(separatedBy:"~~~").dropFirst().first ?? "").components(separatedBy:"\n").map{$0.components(separatedBy:"=")}.filter{$0.count==2}}
 func value(_ key:String)->String {network.first{$0[0]==key}?[1] ?? "unavailable"}
 func display(_ value:String)->String {value == "unavailable" ? "조회 불가":value}
 func link(_ i:Int,_ detail:String,_ color:Color)->some View {
    Button {jump(i)} label:{
        HStack(spacing:14){
            Image(systemName:icons[i]).font(.title3).foregroundStyle(.white).frame(width:36,height:36).background(color.gradient,in:RoundedRectangle(cornerRadius:9))
            VStack(alignment:.leading,spacing:4){Text(pages[i]).font(.headline);Text(detail).foregroundStyle(.secondary)}
            Spacer()
            Image(systemName:"chevron.right").foregroundStyle(.tertiary)
        }.padding(.vertical,6).contentShape(Rectangle())
    }.buttonStyle(.plain)
 }
 func security(_ r:[String])->some View {
    LabeledContent(r[0]){
        if r[1] == "활성" {Label("활성",systemImage:"checkmark.circle.fill").foregroundStyle(.green)}
        else if r[1].contains("비활성"){Label(r[1],systemImage:"exclamationmark.triangle.fill").foregroundStyle(.orange)}
        else {Text(r[1]).foregroundStyle(.secondary)}
    }
 }
 @ViewBuilder var content:some View {
    switch selected {
    case 0:
        Section {
            HStack(spacing:18){
                Image(nsImage:Self.artwork).resizable().frame(width:78,height:78).accessibilityHidden(true)
                VStack(alignment:.leading,spacing:5){
                    HStack { Text("MARU WorkBench").font(.title.bold()); Text(Bundle.main.infoDictionary?["CFBundleShortVersionString"] as? String ?? "").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                    Text("macOS \(display(value("macOS")))   ·   Apple Silicon").foregroundStyle(.secondary)
                    Text(date).font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                }
            }.padding(.vertical,8)
        }
        if !m.attention.isEmpty {
            Section("확인이 필요한 항목") {
                ForEach(Array(m.attention.prefix(3)),id:\.self){security($0)}
                Button("보안 설정 전체 보기 (\(m.attention.count)건 확인 필요)") { jump(1) }
            }
        }
        Section("최근 점검") {
            if m.attention.isEmpty { link(1,m.summary,.teal) }
            link(2,"기본 IPv4 인터페이스  ·  "+display(value("default.inet")),.blue)
            link(3,tools.isEmpty ? "명령어 조회 대기" : "명령어 \(tools.count)개 중 \(tools.filter{$0[1].hasPrefix("/")}.count)개 확인",.indigo)
            link(8,"ClamAV  ·  "+(tools.first{$0[0]=="clamscan"}?[1] ?? "미확인"),.teal)
        }
        Section("바로 시작") {
            HStack {
                Button("프로젝트 열기",systemImage:"folder"){jump(18)}
                Button("AX 작업 공간",systemImage:icons[26]){jump(26)}
            }
        }
    case 1:
        Section("macOS 보호 설정"){ForEach(Array(m.rows.prefix(4)),id:\.self){security($0)}}
        Section("보안 도구"){ForEach(Array(m.rows.dropFirst(4)),id:\.self){security($0)}}
        Text("설치 기록과 명령어 위치만으로 백신의 실행 상태나 최신 여부를 판단할 수 없습니다.").foregroundStyle(.secondary)
    case 2: NetworkPanel(model:m)
    case 19:
        StandardsPanel(model:standards) { index,profile in
            if index==10 { ops.profile=profile }
            if index==11 { runtimes.folder=nil }
            m.tab=index
        }
    case 18:
        PortfolioPanel(model:portfolio) { index,path in
            if index==11 { runtimes.folder=path }
            else { m.projectPath=path }
            m.tab=index
        }
    case 26: AXHub(model:m)
    case 12...17,20...25:
        if let page = StudioPage.at(selected) { StudioPanel(page:page,refresh:m.studioRefresh,initialFolder:m.projectPath) }
    case 11: RuntimePanel(model:runtimes)
    case 10: OperationsPanel(ops:ops)
    case 9: OfficePanel(office:office)
    case 8: AntivirusPanel(av:av)
    case 7: TaskPanel(w:w)
    case 3:
        ToolPanel(w:w,m:m)
        ForEach(m.readiness.components(separatedBy:"@").filter{!$0.isEmpty},id:\.self){group in
            let rows=group.split(separator:"\n").map(String.init)
            Section(rows.first=="agents-workbench" ? "agent-workbench" : "chezmoi-dotfiles"){
                ForEach(Array(rows.dropFirst()),id:\.self){row in
                    let cols=row.components(separatedBy:"\t")
                    if cols.count==2 {LabeledContent(cols[0],value:cols[1])} else {Text(row)}
                }
            }
        }
        Text("Brewfile 숫자는 설치 수가 아닌 패키지 선언 수입니다.").foregroundStyle(.secondary)
        Section("명령어 위치"){ForEach(tools,id:\.self){r in LabeledContent(r[0]){Text(r[1]).font(.body.monospaced()).textSelection(.enabled)}}}
        Text("앱에서 사용하는 검색 경로 기준입니다. 터미널 환경과 다를 수 있습니다.").foregroundStyle(.secondary)
    case 6: GitHubPanel(model:gh)
    case 5:
        RepoPanel(r:repos,i:0)
        RepoPanel(r:repos,i:1)
        Text("leejongyoung 계정의 GitHub 원격 주소를 확인합니다. AI 저장소는 agent-workbench 이름도 지원합니다. 복제 후 설정과 스크립트는 실행하지 않습니다.").foregroundStyle(.secondary)
        Text("브랜치와 변경 목록은 마지막 로컬 Git 상태 기준입니다. 새로고침은 원격 변경을 가져오지 않습니다.").foregroundStyle(.secondary)
    default:
        Section("최근 보고서"){Text(m.report).font(.body.monospaced()).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading)}
    }
 }
 var group:MenuGroup { MenuGroup.all.first{$0.routes.contains(selected)} ?? MenuGroup.all[0] }
 var term:String { m.menuQuery.trimmingCharacters(in:.whitespacesAndNewlines) }
 func jump(_ route:Int) {
    m.menuQuery = ""
    m.projectPath = nil
    m.tab = route
 }
 @ViewBuilder var sidebar:some View {
    VStack(spacing:0) {
        HStack {
            Image(systemName:"magnifyingglass").foregroundStyle(.secondary)
            TextField("메뉴 검색",text:$m.menuQuery).textFieldStyle(.plain)
                .onSubmit { if let first = MenuGroup.matches(term).first { jump(first) } }
            if !m.menuQuery.isEmpty {
                Button("지우기",systemImage:"xmark.circle.fill"){m.menuQuery=""}
                    .labelStyle(.iconOnly).buttonStyle(.plain)
            }
        }.padding(7).background(.quaternary,in:RoundedRectangle(cornerRadius:8)).padding(10)
        if term.isEmpty {
            List(selection:Binding<Int?>(get:{group.id},set:{ if let id=$0, id != group.id {jump(id)} })) {
                ForEach(["작업 공간","개발 환경","운영"],id:\.self) { section in
                    Section(section) {
                        ForEach(MenuGroup.all.filter{$0.section==section}) { item in
                            Label(item.title,systemImage:icons[item.id]).tag(item.id)
                        }
                    }
                }
            }.listStyle(.sidebar)
        } else {
            let hits = MenuGroup.matches(term)
            List(hits,id:\.self) { route in
                Button {jump(route)} label:{
                    Label(pages[route],systemImage:icons[route]).frame(maxWidth:.infinity,alignment:.leading).contentShape(Rectangle())
                }.buttonStyle(.plain)
            }.listStyle(.sidebar).overlay { if hits.isEmpty { Text("검색 결과 없음").foregroundStyle(.secondary) } }
        }
    }.navigationSplitViewColumnWidth(min:175,ideal:195,max:240)
 }
 func reload(_ route:Int, manual:Bool = false) {
    switch route {
    case 3:
        w.perform("packages",["list"])
        if manual { m.refresh() }
    case 5: repos.reload()
    case 6: gh.load()
    case 7,26: break // Task listing runs repository code and needs an explicit action.
    case 8: av.run()
    case 9: office.load()
    case 10: ops.load()
    case 11: runtimes.load()
    case 18: portfolio.refresh()
    case 19: standards.load()
    case 12...17,20...25:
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
                Picker("세부 작업",selection:Binding<Int>(get:{selected},set:{jump($0)})) {
                    ForEach(Array(zip(group.routes,group.labels)),id:\.0) { route,label in
                        Text(label).tag(route)
                    }
                }.labelsHidden().pickerStyle(.segmented).padding(.horizontal,20).padding(.vertical,10)
                Divider()
            }
        Form{
            if !m.error.isEmpty {Label(m.error,systemImage:"exclamationmark.triangle")}
            content
        }.formStyle(.grouped)
        }.navigationTitle(group.title).onChange(of:selected){_,page in
            if StudioPage.at(page) == nil { m.projectPath=nil }
            reload(page)
        }
        .toolbar {
            ToolbarItemGroup {
                if m.busy {ProgressView().controlSize(.small)}
                if selected != 26 && selected != 7 {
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
    }.frame(minWidth:760,minHeight:590).onAppear{NSApp.applicationIconImage = Self.artwork; if m.file==nil {m.refresh()};NSApp.activate(ignoringOtherApps:true)}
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
 @Environment(\.openWindow) var open
 var body:some Scene {
    Window("MARU WorkBench",id:"main"){Board(m:m)}.defaultSize(width:930,height:710)
    MenuBarExtra("MARU WorkBench",systemImage:"mountain.2"){
        Text(m.summary)
        Button("MARU WorkBench 열기"){open(id:"main");NSApp.activate(ignoringOtherApps:true)}
        Button("다시 점검"){m.refresh()}.disabled(m.busy)
        Divider()
        Button("종료"){NSApp.terminate(nil)}
    }
 }
}
