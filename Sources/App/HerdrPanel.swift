import SwiftUI
import AppKit
import CoreImage.CIFilterBuiltins

struct SpaceList: Decodable, Equatable {
    struct Space: Decodable, Identifiable, Equatable {
        let id,session,workspace,label,project,reason,manual,ticket:String
        let paths,registered:[String]
        let managed:Bool
        let agents:[Agent]
        var stale:Date?
        var title:String { "\(session) · \(label == workspace ? workspace : label + " · " + workspace)" }
        var available:Bool { managed && stale == nil }
    }
    var spaces:[Space]
    let failed:[String]
    struct Agent: Decodable, Identifiable, Equatable {
        let id, name, kind, state:String
        let model,ticket:String?
        var ready: Bool { state == "idle" || state == "done" }
        var displayName: String {
            let tool = ["omp":"OMP", "codex":"Codex", "claude":"Claude Code", "copilot":"GitHub Copilot",
                        "agy":"Antigravity"][kind.lowercased()] ?? kind
            guard name != id, !name.hasPrefix("term_"), !name.hasPrefix("maru-"),
                  name.lowercased() != kind.lowercased() else { return tool }
            return "\(tool) · \(name)"
        }
        var status: String {
            switch state {
            case "working": "작업 중"
            case "idle": "입력 대기"
            case "done": "완료"
            case "blocked": "확인 필요"
            case "unknown": "상태 미확인"
            default: state
            }
        }
    }
    struct Project: Decodable, Identifiable, Equatable {
        let id, name, group, path, space, permission:String
        let personalAllowed:Bool
        let running, working:Int
        let predictions:Bool
        let agents, spaceAgents:[Agent]
        var board: AgentActivity?
        var label:String {
            let category = ProjectCategory.title(group)
            return "\(category) · \(name)"
        }
    }
    let projects:[Project]
    let online:Bool
    let message:String
}

@MainActor final class HerdrModel:ObservableObject {
    static let shared = HerdrModel()
    @Published private(set) var list:SpaceList?
    @Published private(set) var activity = ""
    @Published private(set) var issue = ""
    private var reading = false
    private var pendingRead = false
    private var boardID: String?
    @Published private(set) var readError = false
    @Published fileprivate private(set) var refreshing = false
    private var generation = 0
    private var counts = [String:(Int,Int)]()
    // A local display association is not permission to control a terminal or complete a sprint.
    struct Window: Hashable {
        let space, terminal, name, project: String
        init(_ space: SpaceList.Space, _ agent: SpaceList.Agent) {
            self.space = space.id
            terminal = agent.id
            name = agent.name
            project = space.project
        }
    }
    @Published var displayedTasks = [Window: UUID]()
    private(set) var lastRead = Date.distantPast
    func count(_ path:String) -> (Int,Int)? { readError ? nil : counts[path] }
    func observe(list:Bool = false) async {
        // Keep cold startup free of Herdr subprocesses until the feature is opened.
        if list && !UserDefaults.standard.bool(forKey:"herdrTracking") { return }
        if Date().timeIntervalSince(lastRead)>0.5 { await load(["list"]) }
        while !Task.isCancelled {
            let busy = self.list?.spaces.contains { space in
                space.agents.contains { $0.state == "working" || $0.state == "blocked" }
            } == true || self.list?.projects.contains { $0.working > 0 } == true
            let delay: Double = busy ? 1 : (self.list?.online == true ? 2 : 5)
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            if Date().timeIntervalSince(lastRead) >= delay - 0.1 { await load(["list"]) }
        }
    }
    func monitor(_ projectID: String, expanded: Bool) {
        if expanded {
            guard boardID != projectID else { return }
            boardID = projectID
            update()
        } else if boardID == projectID {
            boardID = nil
        }
    }
    func update(_ args:[String] = ["list"]) {
        if args == ["list"] {
            if reading || !activity.isEmpty { pendingRead = true; return }
            guard !refreshing else { return }
            refreshing = true
            Task { await load(args); refreshing = false }
        } else { Task { await load(args) } }
    }
    private func load(_ args:[String]) async {
        let read = args == ["list"]
        guard activity.isEmpty, !read || !reading else { return }
        if read { reading = true } else { activity = args.first == "sync" ? "공간 연결 중…":"실행 중…" }
        defer {
            if read { reading = false } else { activity = "" }
            if pendingRead && !reading && activity.isEmpty {
                pendingRead = false
                Task { await load(["list"]) }
            }
        }
        generation += 1
        let version = generation
        // A pane can disappear between CLI calls. Request both projections
        // together; a mutation returns only the inventory, so refresh afterwards.
        let request = read ? boardID.map { ["list", $0] } ?? args : args
        if !read && boardID != nil { pendingRead = true }
        do {
            var value = try await Task.detached(priority:.utility) {
                try JSONDecoder().decode(SpaceList.self,from:queryData("spaces",request))
            }.value
            guard version == generation else { return }
            if !value.failed.isEmpty, let previous = list {
                for var space in previous.spaces where value.failed.contains(space.session) {
                    space.stale = space.stale ?? lastRead
                    value.spaces.append(space)
                }
            }
            lastRead = Date()
            if value != list {
                if !displayedTasks.isEmpty {
                    let live = Set(value.spaces.flatMap { space in
                        space.agents.map { Window(space, $0) }
                    })
                    displayedTasks = displayedTasks.filter { live.contains($0.key) }
                }
                counts.removeAll(keepingCapacity:true)
                for p in value.projects where p.running>0 { counts[p.path] = (p.running,p.working) }
                list = value
            }
            if !read || readError { issue = ""; readError = false }
        } catch {
            guard version == generation else { return }
            // Keep the selected project and unsent chat intact through polling failures.
            if read { readError = true }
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
    private var userSwitch:NSObjectProtocol?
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
        userSwitch = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.sessionDidResignActiveNotification, object: nil, queue: .main
        ) { [weak self] _ in
            Task { @MainActor in self?.stop() }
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
        if let userSwitch { NSWorkspace.shared.notificationCenter.removeObserver(userSwitch) }
        if !stopping { issue = error.isEmpty ? "모바일 연결이 종료되었습니다. Tailscale 상태를 확인하세요.":error }
        process = nil; url = ""; running = false; stopping = false
    }
}

private struct MobileControls:View {
    let protectingDraft: Bool
    let selectProject: (String, String) -> Void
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
        Section {
            HStack(spacing: 12) {
                WBIcon("iphone", tint: share.running ? .teal : .secondary)
                VStack(alignment: .leading, spacing: 4) {
                    Text(share.stopping ? "공유 종료 중…" : !share.running ? "공유 꺼짐" : share.url.isEmpty ? "연결 준비 중" : "공유 중")
                        .font(.headline)
                    Text("같은 Tailscale 계정과 기기 확인 번호를 대조합니다. 상태 조회와 개인 채팅을 구분해 허용하세요.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                if share.running {
                    Button(role: .destructive) { share.stop() } label: {
                        Label("공유 중지", systemImage: "stop.fill")
                    }.disabled(share.stopping).fixedSize()
                } else {
                    Button("모바일 연결…", systemImage: "link") { asking = true }.fixedSize()
                }
            }
            if share.running && !share.stopping {
                if share.url.isEmpty {
                    ProgressView("보안 주소 확인 중…").controlSize(.small)
                } else {
                    HStack(spacing: 16) {
                        if let image = code(share.url) {
                            Image(nsImage:image).interpolation(.none).resizable().frame(width:112,height:112)
                                .padding(12).background(.white).accessibilityLabel("모바일 채팅 연결 QR 코드")
                        }
                        VStack(alignment: .leading, spacing: 8) {
                            Text(verbatim: share.url).textSelection(.enabled).font(.callout.monospaced())
                                .fixedSize(horizontal: false, vertical: true)
                            Button("주소 복사", systemImage: "doc.on.doc") {
                                NSPasteboard.general.clearContents()
                                NSPasteboard.general.setString(share.url,forType:.string)
                            }
                            WBNotice("휴대폰에서 주소를 열고 ‘내 기기 연결 요청’을 누르세요. 두 화면의 확인 번호가 일치해야 허용합니다.")
                        }
                    }
                }
            }
            if !share.issue.isEmpty { WBNotice(share.issue, symbol: "exclamationmark.triangle", tint: .orange).textSelection(.enabled) }
            MobileInbox(sharing: !share.url.isEmpty, protectingDraft: protectingDraft, selectProject: selectProject)
                .disabled(share.stopping)
        } header: {
            WBSectionTitle("모바일 이어보기와 채팅 · Tailscale", symbol: "iphone")
        } footer: {
            Text("앱 종료 시 공유가 중지됩니다. 공유를 중지해도 Herdr 작업은 유지됩니다.")
        }.confirmationDialog("이 Mac에서 모바일 공유를 시작할까요?",isPresented:$asking,titleVisibility:.visible) {
            Button("공유 시작"){share.start()}
        } message: {
            Text("기기 번호를 확인한 뒤 개인 작업의 상태 조회와 Mac 이어보기를 허용합니다. 개인 채팅은 별도 허용이 필요합니다. 공유를 중지하면 기기 승인이 만료되고 이미 시작된 Herdr 작업은 유지됩니다.")
        }
    }
}

private struct SpaceAgents:View {
    let project:SpaceList.Project
    var body:some View {
        if !project.spaceAgents.isEmpty {
            DisclosureGroup {
                ForEach(project.spaceAgents) { agent in
                    HStack {
                        Label(agent.displayName,systemImage:"terminal").lineLimit(1).truncationMode(.middle)
                        Spacer()
                        WBBadge(agent.status, tint: agent.state == "blocked" ? .orange : agent.state == "working" ? .teal : .secondary)
                    }
                }
                if project.spaceAgents.contains(where: { $0.state == "unknown" }) {
                    Text("상태가 확인되지 않은 창은 작업 중인지 대기 중인지 알 수 없습니다. Herdr에서 직접 확인하세요.")
                        .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                }
            } label: {
                HStack {
                    Text("이 공간의 에이전트 \(project.spaceAgents.count)개")
                    if project.spaceAgents.contains(where: { $0.state == "blocked" }) {
                        WBBadge("확인 필요", symbol: "exclamationmark.circle", tint: .orange)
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
        Section {
            let project = model.list?.projects.first(where:{$0.path==path})
            HStack(spacing: 12) {
                WBIcon("rectangle.3.group")
                if let project {
                    VStack(alignment:.leading,spacing:4) {
                        Text(project.space.isEmpty ? "실행할 때 프로젝트 공간을 만듭니다.":"공간 · \(project.space)").font(.headline)
                        Text("프로젝트 전체 \(project.running)개 실행 · \(project.working)개 작업 중").font(.callout).foregroundStyle(.secondary)
                    }
                } else if path.isEmpty {
                    Text("위에서 프로젝트를 선택하세요.").foregroundStyle(.secondary)
                } else if model.list != nil {
                    Text("Herdr 공간에 연결하려면 프로젝트 모음에 등록하세요.")
                } else if model.issue.isEmpty {
                    ProgressView("공간 확인 중…").controlSize(.small)
                }
                Spacer(minLength: 0)
                ViewThatFits(in: .horizontal) {
                    HStack { actions(project) }
                    VStack(alignment: .trailing, spacing: 8) { actions(project) }
                }
            }
            if let project {SpaceAgents(project:project)}
            HerdrIssue(model: model)
            if !model.activity.isEmpty {ProgressView(model.activity).controlSize(.small)}
        } header: {
            WBSectionTitle("관리형 Herdr", symbol: "rectangle.3.group")
        }.disabled(!model.activity.isEmpty)
        .task(id:phase == .active && !path.isEmpty) {
            if phase == .active && !path.isEmpty {await model.observe()}
        }
    }

    @ViewBuilder private func actions(_ project: SpaceList.Project?) -> some View {
        Button("공간과 에이전트", systemImage: "arrow.right") { openSpaces(path) }
            .disabled(project == nil).fixedSize()
        Button("관리형 Herdr 실행", systemImage: "play.fill") {
            if let terminal, let project { model.update(["open",project.id,terminal]) }
        }.buttonStyle(.borderedProminent).disabled(terminal == nil || project == nil || model.readError).fixedSize()
    }
}

struct HerdrIssue: View {
    @ObservedObject var model: HerdrModel

    var body: some View {
        if model.readError {
            WBRecovery(title: model.list == nil ? "공간 목록을 읽을 수 없습니다" : "공간 새로고침 실패 · 이전 목록입니다",
                       detail: model.issue) { model.update() }
                .disabled(model.refreshing)
        } else if !model.issue.isEmpty {
            HStack {
                WBNotice(model.issue, symbol: "exclamationmark.triangle", tint: .orange).textSelection(.enabled)
                Spacer()
                Button("닫기") { model.dismiss() }
            }
        }
    }
}

struct HerdrLaunchControls: View {
    let space: String
    let working: Int
    let personal: Bool
    let ready: Bool
    let openShell: () -> Void
    let openOMP: () -> Void

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            WBNotice(space.isEmpty ? "관리형 실행 시 별도 셸 공간을 만듭니다." : "관리형 실행 대상 \(space) · \(working)개 작업 중",
                     symbol: "rectangle.3.group", tint: space.isEmpty ? .secondary : .teal)
            ViewThatFits(in: .horizontal) {
                HStack { buttons }.fixedSize()
                VStack(alignment: .leading) { buttons }
            }.disabled(!ready)
            Text("셸만 열면 설치된 omp를 직접 실행할 수 있습니다. 기존 탭에 명령을 입력하지 않습니다.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false, vertical:true)
        }
    }

    @ViewBuilder private var buttons: some View {
        Button("관리형 Herdr 실행", systemImage:"play.fill", action:openShell).buttonStyle(.borderedProminent)
        if personal { Button("Herdr에서 OMP 실행…", systemImage:"terminal", action:openOMP) }
    }
}

private struct HerdrActivity: View {
    let project: SpaceList.Project
    @ObservedObject private var model = HerdrModel.shared
    @Environment(\.scenePhase) private var phase
    @ViewState private var expanded = false

    var body: some View {
        let active = phase == .active && expanded
        AgentActivityMonitor(project: project.path, expanded: $expanded, board: project.board,
                             checked: model.lastRead, issue: model.readError ? "공간을 다시 확인하세요." : "") {
            model.update()
        }
        .onChange(of: active, initial: true) { _, visible in model.monitor(project.id, expanded: visible) }
        .onDisappear { model.monitor(project.id, expanded: false) }
        .task(id: active) {
            // HerdrModel owns periodic reads. Keep local tool events responsive
            // without starting a second independent Herdr poll.
            if active { await AgentActivityFeed.watchJournals { model.update() } }
        }
    }
}

struct HerdrPanel:View {
    private static let launchers: [(id:String,name:String,native:Bool)] = [
        ("omp","OMP",false), ("claude","Claude",false), ("codex","Codex",false),
        ("agy","Antigravity",true), ("copilot","GitHub Copilot",true)
    ]
    let initialPath:String?
    let navigate: (Int, String?) -> Void
    @Environment(\.scenePhase) private var phase
    @ObservedObject private var model = HerdrModel.shared
    @AppStorage("workspaceTerminal") private var terminal:String?
    @AppStorage("herdrTracking") private var tracking = true
    @AppStorage("workspaceSpacesEnabled") private var spacesEnabled = true
    @AppStorage("workspaceTimelineEnabled") private var timelineEnabled = true
    @ViewState private var selection = ""
    @ViewState private var action:[String] = []
    @ViewState private var mobileTarget = ""
    @ViewState private var protectingDraft = false
    private var projects:[SpaceList.Project] { model.list?.projects ?? [] }
    private var selected:SpaceList.Project? { projects.first { $0.path == selection } }
    private var missing:Int { projects.reduce(0) { $0 + ($1.space.isEmpty ? 1 : 0) } }

    private var overview: some View {
        Section {
            if let list = model.list {
                let unlinked = missing
                LazyVGrid(columns: [GridItem(.adaptive(minimum: 124))], alignment: .leading, spacing: 12) {
                    WBMetric("전용 세션", value: model.readError ? "미확인" : list.online ? "연결됨" : "연결 안 됨",
                             symbol: "rectangle.3.group", tint: list.online && !model.readError ? .teal : .orange)
                    WBMetric("공간 연결", value: "\(projects.count - unlinked) / \(projects.count)", symbol: "folder")
                    WBMetric("전체 에이전트", value: model.readError || !list.failed.isEmpty ? "미확인" : "\(projects.reduce(0){$0+$1.running})개 실행",
                             symbol: "terminal", tint: .teal)
                }
                if !model.readError && !list.message.isEmpty { WBNotice(list.message) }
                if !model.readError {
                    ViewThatFits(in: .horizontal) {
                        HStack { inventoryActions(unlinked) }.fixedSize()
                        VStack(alignment: .leading, spacing: 8) { inventoryActions(unlinked) }
                    }
                }
            } else if model.issue.isEmpty {
                WBLoading("공간 확인 중…")
            }
            HerdrIssue(model: model)
            if !model.activity.isEmpty { WBInlineProgress(model.activity) }
            Toggle("프로젝트 목록에 에이전트 수 표시",isOn:$tracking)
        } header: {
            WBSectionTitle("프로젝트와 공간", symbol: "rectangle.3.group")
        }.disabled(!model.activity.isEmpty)
    }

    @ViewBuilder private func inventoryActions(_ unlinked: Int) -> some View {
        if model.refreshing {
            WBInlineProgress("목록 새로고침 중…")
        } else {
            Button("목록 새로고침",systemImage:"arrow.clockwise"){model.update()}
        }
        if unlinked > 0 {
            Button("미연결 \(unlinked)개 동기화…", systemImage: "arrow.triangle.2.circlepath"){action=["sync"]}
        }
    }

    private func launcherSection(_ p: SpaceList.Project) -> some View {
        Section {
            if p.agents.isEmpty {
                WBNotice(p.spaceAgents.isEmpty
                         ? "채팅할 에이전트가 없습니다. 아래에서 시작한 뒤 입력 대기 상태가 되면 요청을 보낼 수 있습니다."
                         : "이 공간에 현재 권한과 일치하는 채팅 세션이 없습니다. 기존 터미널은 그대로 두고 새 에이전트를 시작하세요.",
                         symbol: "bubble.left")
            }
            HStack {
                WBBadge(p.permission, symbol: "lock.shield", tint: p.permission == "전체 허용" ? .orange : .indigo)
                Spacer(minLength: 0)
                Button("세션 권한", systemImage: "slider.horizontal.3") { navigate(WorkPage.permissions.rawValue, p.path) }
            }
            LazyVGrid(columns:[GridItem(.adaptive(minimum:150))],alignment:.leading) {
                ForEach(Self.launchers,id:\.id) { tool in
                    Button {
                        action=["start",p.id,tool.id,p.permission,p.predictions ? "on":"off"]
                    } label: {
                        Text(tool.name+" 시작…").frame(maxWidth: .infinity)
                    }.disabled(tool.native && p.permission != "직접 승인")
                }
            }.buttonStyle(.bordered).disabled(model.readError)
            WBNotice("Antigravity·Copilot CLI는 직접 승인에서만 시작합니다.", symbol: "lock")
            WBNotice("OMP·Claude는 도구 활동, 안전한 프로젝트 상대 경로와 보고된 사용량만 이 Mac에 7일간 기록합니다. 대화 내용은 활동 기록에 저장하지 않습니다. 프로젝트 루트에서 maru agents clear로 종료 기록을 지울 수 있습니다.", symbol: "internaldrive")
            DisclosureGroup("OMP 모델 선택 안내") {
                WBNotice("Herdr 자동 선택은 유료 API를 제외합니다. Meta Model API와 NVIDIA NIM은 에이전트 실행 → 직접 실행에서 OMP 모델로 선택하세요.", symbol: "cpu")
                HStack {
                    Button("에이전트 실행", systemImage: "terminal") { navigate(7, p.path) }
                    Button("모델 관리", systemImage: "slider.horizontal.3") { navigate(20, p.path) }
                }
            }
        } header: {
            WBSectionTitle("채팅용 에이전트 시작", symbol: "person.badge.plus")
        }.disabled(!model.activity.isEmpty)
    }

    private var projectSection: some View {
        Section {
            if !projects.isEmpty {
                Picker("저장소",selection:$selection) {
                    Text("프로젝트 선택").tag("")
                    ForEach(projects) { p in
                        let connected = spacesEnabled ? model.list?.spaces.contains { $0.project == p.id } == true : !p.space.isEmpty
                        let count = model.readError || model.list?.failed.isEmpty == false ? "실행 수 미확인" : "\(p.running)개 실행"
                        Text("\(p.label) · \(connected ? "연결됨" : "미연결") · \(count)").tag(p.path)
                    }
                }.font(.headline)
            }
            if let p = selected {
                Text(verbatim:p.path).font(.caption.monospaced()).foregroundStyle(.secondary).textSelection(.enabled)
                if timelineEnabled { HerdrActivity(project: p).id(p.id).disabled(model.readError) }
                if spacesEnabled { WorkspacePanel(project:p).disabled(model.readError) }
                ManagedTerminalChoice(selection:$terminal)
                HerdrLaunchControls(space:p.space, working:p.working, personal:p.personalAllowed,
                                    ready:terminal.flatMap { LaunchTerminal(rawValue: $0) } != nil && !model.readError) {
                    if let terminal { model.update(["open",p.id,terminal]) }
                } openOMP: {
                    if let terminal { action=["start",p.id,"omp",p.permission,p.predictions ? "on":"off",terminal] }
                }
                if !spacesEnabled { SpaceAgents(project:p) }
                if !p.personalAllowed {
                    WBNotice("채팅용 에이전트와 작업 기억은 개인 프로젝트에서만 사용할 수 있습니다.", symbol: "lock")
                }
            } else if model.list != nil {
                WBNotice(projects.isEmpty ? "프로젝트 모음에서 저장소를 등록하세요." : "저장소를 선택해 공간을 열거나 에이전트를 시작하세요.", symbol: "folder")
                if projects.isEmpty { Button("프로젝트 모음", systemImage: "folder") { navigate(18, nil) } }
            }
        } header: {
            WBSectionTitle("프로젝트 열기", symbol: "folder")
        }.disabled(!model.activity.isEmpty)
    }

    var body:some View {
        overview
        .task(id:phase) {
            if UserDefaults.standard.object(forKey:"herdrTracking")==nil { tracking=true; UserDefaults.standard.set(true,forKey:"herdrTracking") }
            if phase == .active { await model.observe() }
        }
        .onChange(of:projects.map(\.path),initial:true){ _,paths in
            if !paths.contains(selection) { selection = initialPath.flatMap { paths.contains($0) ? $0:nil } ?? "" }
        }
        .onChange(of:initialPath){_,path in selection=projects.first { $0.path == path }?.path ?? ""}
        .onChange(of:selection) { _, _ in protectingDraft = false }
        .confirmationDialog(action.first=="sync" ? "미연결 프로젝트의 공간을 만들까요?":"새 채팅 에이전트를 시작할까요?",isPresented:Binding(get:{!action.isEmpty},set:{if !$0 { action=[] }}),titleVisibility:.visible,presenting:action.isEmpty ? nil:action) { args in
            Button(args.first=="sync" ? "공간 동기화":"시작"){model.update(args)}
        } message:{ args in
            if args.first == "sync" {
                Text("저장소마다 터미널을 시작하므로 메모리와 셸 초기화 자원을 사용합니다. 기존 공간을 닫지 않습니다.")
            } else {
                let opening = args.count == 6 ? "선택한 터미널에서 관리형 Herdr와 새 OMP를 엽니다. 질문은 자동으로 보내지 않습니다.\n" : ""
                let warning = args[2] == "omp" && args[4] == "on" ? "\n다음 요청 추천을 위해 답변마다 대화 전체를 모델에 한 번 더 전송합니다." : ""
                let name = projects.first { $0.id == args[1] }?.label ?? args[1]
                let tool = Self.launchers.first { $0.id == args[2] }
                let policy = tool?.native == true ? "이 CLI의 기존 신뢰 설정과 도구 허용 권한이 적용됩니다." : "전체 허용은 파일 삭제와 명령 실행도 자동 승인합니다."
                Text("\(name) · \(tool?.name ?? args[2]) · \(args[3])\n\(opening)\(policy) 모델 사용량이 차감될 수 있고, 입력 및 프로젝트 자료가 제공자에게 전달될 수 있습니다.\(warning)")
            }
        }
        if model.list != nil { projectSection }
        if let p=selected, p.personalAllowed {
            launcherSection(p)
            SpaceComposer(project:p, mobileTarget:$mobileTarget, protectingDraft:$protectingDraft)
                .id(p.id).disabled(model.readError || !model.activity.isEmpty)
        }
        MobileControls(protectingDraft: protectingDraft) { id, agent in
            if !protectingDraft, let project = projects.first(where: { $0.id == id && $0.personalAllowed }) {
                selection = project.path
                mobileTarget = agent
            }
            model.update()
        }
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
    @Binding var mobileTarget: String
    @Binding var protectingDraft: Bool
    @ViewState private var agent = ""
    @ViewState private var draft = ""
    @ViewState private var previous = ""
    @ViewState private var reply = ""
    @ViewState private var issue = ""
    @ViewState private var sending = false
    @ViewState private var suggestions:[String] = []
    @ViewState private var waitingPrediction: EnergyBudget.Work?
    @FocusState private var focused:Bool
    private var selected: SpaceList.Agent? { project.agents.first { $0.id == agent } }
    private var ready:Bool { selected?.ready == true }
    var body:some View {
        if !project.agents.isEmpty || !draft.isEmpty || !reply.isEmpty || sending || !issue.isEmpty { chat }
        Section {
            HStack {
                if let memory {
                    Toggle("요청과 다음 추천 기억",isOn:Binding(get:{memory.enabled},set:{on in
                        if on { Task { await recall("enable") } } else { deleting=true }
                    }))
                }
                Spacer()
                if recalling {
                    WBInlineProgress("기억 갱신 중…")
                } else {
                    Button("기억 새로고침",systemImage:"arrow.clockwise"){Task {await recall("status")}}.help("작업 기억 새로고침")
                }
            }
            WBNotice("켜면 최근 요청과 추천을 이 Mac에 저장하고, 직접 전송한 추천을 비슷한 상황에 우선 제안합니다. 민감한 내용은 입력하지 마세요.", symbol: "internaldrive")
            if !memoryIssue.isEmpty {
                WBNotice(memoryIssue, symbol: "exclamationmark.triangle", tint: .orange).textSelection(.enabled)
            } else if let memory, memory.enabled && memory.items.isEmpty {
                WBNotice("저장된 요청과 추천이 없습니다.", symbol: "clock")
            }
            if let memory, !memory.items.isEmpty {
                DisclosureGroup("저장된 요청과 추천 \(memory.items.count)개 · 입력창에 복원") {
                    WBNotice("복원은 입력창만 채웁니다. 완료 미확인 요청은 실행 여부를 먼저 확인하세요.", tint: .orange)
                    if !ready || !draft.isEmpty {
                        WBNotice("입력 대기 또는 완료 상태의 에이전트를 선택하고 입력창을 비우면 복원할 수 있습니다.", symbol: "bubble.left")
                    }
                    ForEach(memory.items){item in
                        HStack {
                            VStack(alignment:.leading, spacing: 4){
                                Text((item.state=="next" ? "다음 추천":"완료 미확인")+" · "+item.agent.suffix(4)+" · "+Date(timeIntervalSince1970:item.at).formatted()).font(.caption).foregroundStyle(.secondary)
                                Text(verbatim:item.text).lineLimit(3).textSelection(.enabled)
                            }
                            Spacer()
                            Button("입력창에 복원"){draft=item.text;focused=true}.disabled(!ready || !draft.isEmpty)
                                .accessibilityLabel("\(Date(timeIntervalSince1970:item.at).formatted()) 항목 입력창에 복원")
                        }
                    }
                }
            }
        } header: {
            WBSectionTitle("이 프로젝트의 작업 기억", symbol: "clock.arrow.circlepath")
        }.disabled(recalling || sending)
        .task {await recall("status")}
        .onChange(of: !draft.isEmpty || sending, initial: true) { _, active in protectingDraft = active }
        .onChange(of: mobileTarget, initial: true) { _, requested in
            guard !requested.isEmpty else { return }
            mobileTarget = ""
            guard draft.isEmpty, !sending else { return }
            agent = requested
        }
        .confirmationDialog("기억을 끄고 이 프로젝트의 기록을 지울까요?",isPresented:$deleting,titleVisibility:.visible) {
            Button("끄고 기록 삭제",role:.destructive){Task {await recall("disable")}}
        }
    }
    private var chat:some View {
        Section {
            Picker("에이전트",selection:$agent) {
                if selected == nil { Text(agent.isEmpty ? "에이전트 선택" : "기존 세션 연결 안 됨").tag(agent) }
                ForEach(project.agents){a in Text(a.name+" · "+a.status).tag(a.id)}
            }.disabled(sending)
            .onChange(of:project.agents.map(\.id),initial:true){_,ids in
                if agent.isEmpty { agent = project.agents.first(where: \.ready)?.id ?? ids.first ?? "" }
            }
            .onChange(of:agent){_,_ in previous=""; reply=""; suggestions=[]; issue="" }
            if sending {
                WBInlineProgress("답변 대기 중… 승인 요청은 Mac의 Herdr에서 확인하세요.")
            } else if selected == nil && !agent.isEmpty {
                WBNotice("선택한 세션에 연결할 수 없습니다. 전송 전에 에이전트와 요청 내용을 다시 확인하세요.", symbol: "exclamationmark.triangle", tint: .orange)
            } else if let selected, !selected.ready {
                WBNotice(selected.state == "working" ? "작업이 끝나면 다음 요청을 보낼 수 있습니다." : "Mac의 Herdr에서 세션 상태와 승인 요청을 확인하세요.",
                         symbol: selected.state == "working" ? "clock" : "exclamationmark.circle",
                         tint: selected.state == "working" ? .secondary : .orange)
            }
            if !reply.isEmpty { ScrollView { Text(verbatim:reply).textSelection(.enabled).frame(maxWidth:.infinity,alignment:.leading) }.frame(maxHeight:200) }
            if !issue.isEmpty { WBNotice(issue, symbol: "exclamationmark.triangle", tint: .orange) }
            let length = draft.count
            if length > 4000 {
                WBNotice("요청은 4,000자 이내로 입력하세요. 현재 \(length.formatted())자", tint: .orange)
            }
            HStack(alignment: .bottom) {
                TextField("요청 입력 · @파일 또는 /작업",text:$draft,axis:.vertical).lineLimit(1...6).focused($focused)
                    .onKeyPress(.tab){ guard let first=suggestions.first else {return .ignored}; accept(first); return .handled }
                Button(sending ? "대기 중…":"보내기", systemImage: "paperplane.fill"){send()}.keyboardShortcut(.return,modifiers:.command)
                    .buttonStyle(.borderedProminent).fixedSize()
                    .disabled(!ready || sending || length > 4000 || draft.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty)
            }.disabled(sending)
            .task(id:[project.id,draft,reply,agent,String(ready),String(sending),String(project.predictions)]) { await complete() }
            if !suggestions.isEmpty {
                ForEach(suggestions,id:\.self){item in Button { accept(item) } label:{Label(item,systemImage:"arrow.turn.down.right").lineLimit(2)}.buttonStyle(.plain).foregroundStyle(.secondary)}
            }
        } header: {
            WBSectionTitle("Herdr 채팅 · \(project.name)", symbol: "bubble.left.and.bubble.right")
        } footer: {
            Text("Tab으로 추천 수락 · ⌘↩ 전송 · 승인과 질문은 Mac의 Herdr에서 확인하세요.")
        }
    }
    private func accept(_ item:String){draft=item; suggestions=[]; focused=true}
    private func complete() async {
        guard !Task.isCancelled else { return }
        if let waitingPrediction {
            EnergyBudget.shared.cancel(waitingPrediction)
            self.waitingPrediction = nil
        }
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
            let work: EnergyBudget.Work? = file ? nil : .suggestion(UUID())
            if let work {
                waitingPrediction = work
                let admitted = await EnergyBudget.shared.admit(work)
                if waitingPrediction == work { waitingPrediction = nil }
                guard admitted else { return }
            }
            defer { if let work { EnergyBudget.shared.finish(work) } }
            try Task.checkCancellation()
            guard !sending, ready, draft == text, agent == target, project.id == id,
                  file || (project.predictions && !previous.isEmpty && !reply.isEmpty) else { return }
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
        EnergyBudget.shared.beginInteraction()
        Task {
            defer {sending=false; HerdrModel.shared.update(); EnergyBudget.shared.endInteraction()}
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
