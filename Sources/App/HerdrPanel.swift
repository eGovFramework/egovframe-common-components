import SwiftUI
import AppKit
import CoreImage.CIFilterBuiltins

private struct SpaceList: Decodable, Equatable {
    struct Agent: Decodable, Identifiable, Equatable {
        let id, name, kind, state:String
    }
    struct Project: Decodable, Identifiable, Equatable {
        let id, name, group, path, space, permission:String
        let running, working:Int
        let predictions:Bool
        let agents, spaceAgents:[Agent]
        var label:String {
            let category = ["personal":"개인","si":"SI","public":"공공기관"][group] ?? group
            return "\(category) · \(name)"
        }
    }
    let projects:[Project]
    let online:Bool
    let message:String
}

@MainActor final class HerdrModel:ObservableObject {
    static let shared = HerdrModel()
    @Published fileprivate var list:SpaceList?
    @Published private(set) var activity = ""
    @Published private(set) var issue = ""
    private var reading = false
    private var readError = false
    private var generation = 0
    private var counts = [String:(Int,Int)]()
    private var lastRead = Date.distantPast
    func count(_ path:String) -> (Int,Int)? { counts[path] }
    func observe(list:Bool = false) async {
        // Keep cold startup free of Herdr subprocesses until the feature is opened.
        if list && !UserDefaults.standard.bool(forKey:"herdrTracking") { return }
        while !Task.isCancelled {
            if Date().timeIntervalSince(lastRead)>2 { await load(["list"]) }
            let interval = ProcessInfo.processInfo.isLowPowerModeEnabled ? 30 : (list ? 12:6)
            do { try await Task.sleep(for:.seconds(interval)) } catch { return }
        }
    }
    func update(_ args:[String] = ["list"]) { Task { await load(args) } }
    private func load(_ args:[String]) async {
        let read = args == ["list"]
        guard activity.isEmpty, !read || !reading else { return }
        if read { reading = true } else { activity = args.first == "sync" ? "공간 연결 중…":"실행 중…" }
        defer { if read { reading = false } else { activity = "" } }
        generation += 1
        let version = generation
        do {
            let value = try await Task.detached(priority:.utility) {
                try JSONDecoder().decode(SpaceList.self,from:queryData("spaces",args))
            }.value
            guard version == generation else { return }
            lastRead = Date()
            if value != list {
                counts.removeAll(keepingCapacity:true)
                for p in value.projects where p.running>0 { counts[p.path] = (p.running,p.working) }
                list = value
            }
            if !read || readError { issue = ""; readError = false }
        } catch {
            guard version == generation else { return }
            if read { counts.removeAll(); list = nil }
            readError = read
            issue = error.localizedDescription
        }
    }
    func dismiss() { issue = "" }
}

struct HerdrBadge:View {
    let path:String
    @AppStorage("herdrTracking") private var tracking = false
    @ObservedObject private var model = HerdrModel.shared
    var body:some View {
        if tracking, let (running,working) = model.count(path) {
            Label("\(running)개 실행 · \(working)개 작업 중",systemImage:"person.2.fill")
                .font(.caption).foregroundStyle(Color.accentColor).fixedSize()
        }
    }
}

@MainActor private final class MobileShare:ObservableObject {
    static let shared = MobileShare()
    @Published var url = ""
    @Published var issue = ""
    @Published var running = false
    @Published var stopping = false
    private var process:Process?
    private var termination:NSObjectProtocol?
    func start() {
        guard process == nil else { return }
        let server = Process(), output = Pipe()
        server.executableURL = Bundle.main.resourceURL!.appendingPathComponent("maru")
        server.currentDirectoryURL = FileManager.default.homeDirectoryForCurrentUser
        server.arguments = ["spaces","serve"]
        server.standardOutput = output
        server.standardError = output
        issue = ""
        do { try server.run() } catch { issue = error.localizedDescription; return }
        process = server
        running = true
        termination = NotificationCenter.default.addObserver(forName:NSApplication.willTerminateNotification,object:nil,queue:.main) { _ in
            if server.isRunning { server.terminate() }
        }
        Task.detached {
            let reader = output.fileHandleForReading
            var data = Data()
            while true {
                let chunk = reader.availableData
                if chunk.isEmpty { break }
                data.append(chunk)
                if let end = data.firstIndex(of:10) {
                    let first = String(decoding:data[..<end],as:UTF8.self)
                    if let address = URL(string:first), address.scheme == "https", address.host != nil {
                        await MainActor.run { self.url = first }
                        data.removeSubrange(...end)
                    }
                }
                if data.count > 4096 { data = Data(data.suffix(4096)) }
            }
            server.waitUntilExit()
            await self.finished(String(decoding:data.suffix(420),as:UTF8.self))
        }
    }
    func stop() {
        stopping = true
        if let process, process.isRunning { process.terminate() }
    }
    private func finished(_ error:String) {
        if let termination { NotificationCenter.default.removeObserver(termination) }
        if !stopping { issue = error.isEmpty ? "모바일 연결이 종료되었습니다. Tailscale 상태를 확인하세요.":error }
        process = nil; url = ""; running = false; stopping = false
    }
}

private struct MobileControls:View {
    @ObservedObject private var share = MobileShare.shared
    @ViewState private var asking = false
    private func code(_ text:String) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(text.utf8)
        guard let image = filter.outputImage else { return nil }
        let rep = NSCIImageRep(ciImage:image.transformed(by:.init(scaleX:4,y:4)))
        let result = NSImage(size:rep.size); result.addRepresentation(rep); return result
    }
    var body:some View {
        Section("모바일 채팅 · Tailscale") {
            HStack {
                VStack(alignment:.leading,spacing:6) {
                    if share.running {
                        if share.stopping { Text("연결 종료 중…") }
                        else if share.url.isEmpty { ProgressView("보안 주소 확인 중…").controlSize(.small) }
                        else {
                            Text(share.url).textSelection(.enabled).font(.callout.monospaced())
                            Button("주소 복사") { NSPasteboard.general.clearContents(); NSPasteboard.general.setString(share.url,forType:.string) }
                            Text("휴대폰에서 QR을 열고 ‘홈 화면에 추가’를 선택하세요.").foregroundStyle(.secondary)
                        }
                    } else {
                        Text("내 계정으로 Tailscale에 연결된 기기에서 개인 프로젝트의 AI 도구를 사용합니다.")
                        Text("별도 로그인 없이 연결 · 앱 종료 시 공유 중지").foregroundStyle(.secondary)
                    }
                }
                Spacer()
                if !share.url.isEmpty, let image = code(share.url) {
                    Image(nsImage:image).interpolation(.none).resizable().frame(width:112,height:112).padding(12).background(.white)
                }
                if share.running { Button("공유 중지",role:.destructive){share.stop()}.disabled(share.stopping) }
                else { Button("모바일 연결…"){asking=true} }
            }
            if !share.issue.isEmpty { Text(share.issue).foregroundStyle(.orange).textSelection(.enabled) }
        }.confirmationDialog("이 Mac에서 모바일 채팅을 시작할까요?",isPresented:$asking,titleVisibility:.visible) {
            Button("공유 시작"){share.start()}
        } message: {
            Text("같은 Tailscale 계정의 기기에서 개인 저장소 목록을 보고 전용 에이전트를 실행·사용할 수 있습니다. 요청에 따라 코드가 AI 제공자에게 전달될 수 있습니다. 공유를 중지해도 Herdr 작업은 유지됩니다.")
        }
    }
}

private struct SpaceAgents:View {
    let project:SpaceList.Project
    private static let states = ["working":"작업 중","idle":"입력 대기","done":"완료","blocked":"확인 필요","unknown":"상태 미확인"]
    var body:some View {
        if !project.spaceAgents.isEmpty {
            DisclosureGroup("Agents · 이 공간 \(project.spaceAgents.count)개") {
                ForEach(project.spaceAgents) { agent in
                    HStack {
                        Label(agent.name,systemImage:"terminal").lineLimit(1).truncationMode(.middle)
                        Spacer()
                        Text(Self.states[agent.state] ?? agent.state).foregroundStyle(.secondary)
                    }
                }
            }
        }
    }
}

struct ManagedHerdr:View {
    let path:String
    let terminal:String?
    let openSpaces:(String)->Void
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var model = HerdrModel.shared
    var body:some View {
        Section("관리형 Herdr") {
            let project = model.list?.projects.first(where:{$0.path==path})
            HStack {
                if let project {
                    VStack(alignment:.leading,spacing:4) {
                        Text(project.space.isEmpty ? "실행할 때 프로젝트 공간을 만듭니다.":"Space · \(project.space)")
                        Text("프로젝트 전체 \(project.running)개 실행 · \(project.working)개 작업 중").foregroundStyle(.secondary)
                    }
                } else if path.isEmpty {
                    Text("위에서 프로젝트를 선택하세요.").foregroundStyle(.secondary)
                } else if model.list != nil {
                    Text("Herdr 공간에 연결하려면 프로젝트 모음에 등록하세요.")
                } else if model.issue.isEmpty {
                    ProgressView("공간 확인 중…").controlSize(.small)
                }
                Spacer()
                Button("Spaces · Agents"){openSpaces(path)}.disabled(project == nil)
                Button("관리형 Herdr 실행") {
                    if let terminal, let project {model.update(["open",project.id,terminal])}
                }.buttonStyle(.borderedProminent).disabled(terminal == nil || project == nil)
            }
            if let project {SpaceAgents(project:project)}
            if !model.issue.isEmpty {Text(model.issue).foregroundStyle(.orange)}
            if !model.activity.isEmpty {ProgressView(model.activity).controlSize(.small)}
        }.disabled(!model.activity.isEmpty)
        .task(id:phase == .active && !path.isEmpty) {
            if phase == .active && !path.isEmpty {await model.observe()}
        }
    }
}

struct HerdrPanel:View {
    let initialPath:String?
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var model = HerdrModel.shared
    @AppStorage("workspaceTerminal") private var terminal:String?
    @AppStorage("herdrTracking") private var tracking = true
    @ViewState private var selection = ""
    @ViewState private var action:[String] = []
    private var projects:[SpaceList.Project] { model.list?.projects ?? [] }
    private var selected:SpaceList.Project? { projects.first { $0.path == selection } }
    private var missing:Int { projects.filter { $0.space.isEmpty }.count }
    var body:some View {
        Section("프로젝트와 공간") {
            HStack {
                Label(model.list?.online == true ? "Herdr 연결됨":"Herdr 공간",systemImage:"rectangle.3.group")
                Spacer()
                Text("프로젝트 \(projects.count)개 · 에이전트 \(projects.reduce(0){$0+$1.running})개 실행").monospacedDigit()
                Button("목록 새로고침",systemImage:"arrow.clockwise"){model.dismiss(); model.update()}.labelStyle(.iconOnly)
            }
            if let message=model.list?.message, !message.isEmpty { Text(message).foregroundStyle(.secondary) }
            if !model.issue.isEmpty { HStack { Text(model.issue).foregroundStyle(.orange).textSelection(.enabled); Spacer(); Button("닫기"){model.dismiss()} } }
            if !model.activity.isEmpty { ProgressView(model.activity).controlSize(.small) }
            Toggle("프로젝트 목록에 Herdr 에이전트 수 표시",isOn:$tracking)
            HStack {
                Picker("저장소",selection:$selection) {
                    Text("프로젝트 선택").tag("")
                    ForEach(projects) { p in Text(p.label+" · \(p.running)개 실행").tag(p.path) }
                }
                Button("미연결 \(missing)개 동기화…"){action=["sync"]}.disabled(missing==0)
            }
            if let p = selected {
                Text(verbatim:p.path).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                HStack {
                    Text(p.space.isEmpty ? "미연결":"공간 \(p.space) · \(p.working)개 작업 중")
                    Spacer()
                    Button("관리형 Herdr 실행"){ if let terminal { model.update(["open",p.id,terminal]) } }.disabled(terminal==nil)
                }
                SpaceAgents(project:p)
                ManagedTerminalChoice(selection:$terminal)
                if p.group=="personal" {
                    HStack {
                        Text("채팅용 에이전트 · \(p.permission)")
                        Spacer()
                        ForEach(["omp","claude","codex"],id:\.self) { kind in
                            Button(kind=="omp" ? "OMP 시작…":kind.capitalized+" 시작…"){action=["start",p.id,kind,p.permission,p.predictions ? "on":"off"]}
                        }
                    }
                }
            }
        }.disabled(!model.activity.isEmpty)
        .task(id:phase) {
            if model.list == nil && phase != .active { model.update() }
            if UserDefaults.standard.object(forKey:"herdrTracking")==nil { tracking=true; UserDefaults.standard.set(true,forKey:"herdrTracking") }
            if phase == .active { await model.observe() }
        }
        .onChange(of:projects.map(\.path),initial:true){ _,paths in
            if !paths.contains(selection) { selection = initialPath.flatMap { paths.contains($0) ? $0:nil } ?? "" }
        }
        .onChange(of:initialPath){_,path in selection=path ?? ""}
        .confirmationDialog(action.first=="sync" ? "미연결 프로젝트의 공간을 만들까요?":"새 채팅 에이전트를 시작할까요?",isPresented:Binding(get:{!action.isEmpty},set:{if !$0 { action=[] }}),titleVisibility:.visible,presenting:action.isEmpty ? nil:action) { args in
            Button(args.first=="sync" ? "공간 동기화":"시작"){model.update(args)}
        } message:{ args in
            Text(args.first=="sync" ? "저장소마다 터미널을 시작하므로 메모리와 셸 초기화 자원을 사용합니다. 기존 공간을 닫지 않습니다.":"\(args[2]) · \(args[3])\n전체 허용은 파일 삭제와 명령 실행도 자동 승인합니다. 모델 사용량이 차감될 수 있고, 입력 및 프로젝트 자료가 제공자에게 전달될 수 있습니다.")
            if args.first=="start", args[2]=="omp", args[4]=="on" {
                Text("다음 요청 추천을 위해 답변마다 대화 전체를 모델에 한 번 더 전송합니다.")
            }
        }
        if let p=selected, p.group=="personal" { SpaceComposer(project:p).id(p.id) }
        MobileControls()
    }
}

private struct SpaceComposer:View {
    struct Answer:Decodable { let text,state:String }
    struct Memory:Decodable {
        struct Entry:Identifiable,Decodable {let id,agent,text,state:String; let at:Double}
        let enabled:Bool
        let items:[Entry]
    }
    @ViewState private var memory:Memory?
    @ViewState private var recalling = false
    @ViewState private var deleting = false
    @ViewState private var memoryIssue = ""
    private func recall(_ action:String) async {
        guard !recalling else {return}
        recalling = true
        defer { recalling=false }
        let id=project.id
        do {
            memory = try await Task.detached {
                try JSONDecoder().decode(Memory.self,from:queryData("spaces",["memory",id,action]))
            }.value
            memoryIssue=""
        } catch {memoryIssue=error.localizedDescription}
    }
    let project:SpaceList.Project
    @ViewState private var agent = ""
    @ViewState private var draft = ""
    @ViewState private var previous = ""
    @ViewState private var reply = ""
    @ViewState private var issue = ""
    @ViewState private var sending = false
    @ViewState private var suggestions:[String] = []
    @FocusState private var focused:Bool
    private var ready:Bool { project.agents.contains { $0.id==agent && ["idle","done"].contains($0.state) } }
    var body:some View {
        Section("이 프로젝트의 작업 기억") {
            HStack {
                if let memory {
                    Toggle("요청과 다음 추천 기억",isOn:Binding(get:{memory.enabled},set:{on in
                        if on { Task { await recall("enable") } } else { deleting=true }
                    }))
                }
                Spacer()
                Button("기억 새로고침",systemImage:"arrow.clockwise"){Task {await recall("status")}}.labelStyle(.iconOnly)
            }
            Text("최근 요청과 추천을 이 Mac에 저장하고, 직접 전송한 추천을 비슷한 상황에 우선 제안합니다. 민감한 내용은 입력하지 마세요.").foregroundStyle(.secondary).font(.caption)
            if !memoryIssue.isEmpty {Text(memoryIssue).foregroundStyle(.orange)}
            if let memory, !memory.items.isEmpty {
                Text("복원은 입력창만 채웁니다. 완료 미확인 요청은 실행 여부를 먼저 확인하세요.").font(.caption)
                ForEach(memory.items){item in
                    HStack {
                        VStack(alignment:.leading){
                            Text((item.state=="next" ? "다음 추천":"완료 미확인")+" · "+item.agent.suffix(4)+" · "+Date(timeIntervalSince1970:item.at).formatted()).font(.caption).foregroundStyle(.secondary)
                            Text(verbatim:item.text).lineLimit(3).textSelection(.enabled)
                        }
                        Spacer()
                        Button("입력창에 복원"){draft=item.text;focused=true}.disabled(!ready || !draft.isEmpty)
                    }
                }
            }
        }.disabled(recalling || sending)
        .task {await recall("status")}
        .confirmationDialog("기억을 끄고 이 프로젝트의 기록을 지울까요?",isPresented:$deleting,titleVisibility:.visible) {
            Button("끄고 기록 삭제",role:.destructive){Task {await recall("disable")}}
        }
        if !project.agents.isEmpty { chat }
    }
    private var chat:some View {
        Section("Herdr 채팅") {
            Picker("에이전트",selection:$agent) {
                ForEach(project.agents){a in Text(a.name+" · "+a.state).tag(a.id)}
            }.disabled(sending)
            .onChange(of:project.agents.map(\.id),initial:true){_,ids in if !ids.contains(agent){ agent=ids.first ?? "" } }
            .onChange(of:agent){_,_ in previous=""; draft=""; reply=""; suggestions=[]; issue="" }
            if !reply.isEmpty { ScrollView { Text(verbatim:reply).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }.frame(maxHeight:200) }
            if !issue.isEmpty { Text(issue).foregroundStyle(.orange) }
            HStack {
                TextField("요청 입력 · @파일 또는 /작업",text:$draft,axis:.vertical).lineLimit(1...6).focused($focused)
                    .onKeyPress(.tab){ guard let first=suggestions.first else {return .ignored}; accept(first); return .handled }
                Button(sending ? "대기 중…":"보내기"){send()}.keyboardShortcut(.return,modifiers:.command)
                    .disabled(!ready || sending || draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || draft.count>4000)
            }.disabled(sending)
            .task(id:[draft,reply,agent,String(ready),String(sending),String(project.predictions)]) { await complete() }
            if !suggestions.isEmpty {
                ForEach(suggestions,id:\.self){item in Button { accept(item) } label:{Label(item,systemImage:"arrow.turn.down.right").lineLimit(2)}.buttonStyle(.plain).foregroundStyle(.secondary)}
            }
            Text("Tab으로 추천 수락 · ⌘↩ 전송 · 승인과 질문은 Mac의 Herdr에서 확인하세요.").font(.caption).foregroundStyle(.secondary)
        }
    }
    private func accept(_ item:String){draft=item; suggestions=[]; focused=true}
    private func complete() async {
        suggestions=[]
        guard !sending, ready else {return}
        let text=draft, id=project.id, target=agent
        if text.first=="/" {
            suggestions=[("/review","변경 사항의 위험과 누락된 테스트를 검토해줘"),("/plan","구현 단계와 검증 방법을 제안해줘"),("/test","지금 변경을 확인할 테스트를 정리해줘")].filter{$0.0.hasPrefix(text)}.map{$0.1}
            return
        }
        let part = String(text.split(whereSeparator:\.isWhitespace).last ?? "")
        let file = part.hasPrefix("@") && text.hasSuffix(part)
        guard file || (project.predictions && !previous.isEmpty && !reply.isEmpty && text.count<=200) else {return}
        do {
            try await Task.sleep(for:.milliseconds(350))
            let input = file ? String(part.dropFirst()) : String(decoding:try JSONEncoder().encode(["draft":text,"previous":String(previous.suffix(1200)),"reply":String(reply.suffix(1200))]),as:UTF8.self)
            let choices = try await Task.detached {
                let data = try queryData("spaces",file ? ["files",id]:["suggest",id,target],input:input)
                if file { return try JSONDecoder().decode([String].self,from:data).prefix(4).map{String(text.dropLast(part.count))+"@"+$0+" "} }
                return try JSONDecoder().decode([String].self,from:data)
            }.value
            try Task.checkCancellation(); suggestions=choices
            if !file && text.isEmpty && memory?.enabled==true {await recall("status")}
        } catch { if !Task.isCancelled && file {issue=error.localizedDescription} }
    }
    private func send(){
        let text=draft, target=agent, id=project.id
        sending=true; issue=""; suggestions=[]
        Task {
            defer {sending=false; HerdrModel.shared.update()}
            do {
                let result = try await Task.detached { try JSONDecoder().decode(Answer.self,from:queryData("spaces",["prompt",id,target],input:text)) }.value
                guard target==agent else {return}
                previous=text; draft=""; reply=result.text
                if result.state=="blocked" {issue="Herdr에서 승인을 확인하세요."; previous=""}
            } catch { if target==agent {issue=error.localizedDescription} }
            if memory?.enabled==true { await recall("status") }
        }
    }
}
