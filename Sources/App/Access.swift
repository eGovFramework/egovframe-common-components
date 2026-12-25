import SwiftUI
import AppKit

struct SSHResult:Decodable {
    struct Key:Decodable {let name,fp,algorithm:String; let pair,loaded:Bool}
    struct Registration:Decodable,Identifiable {
        let id:Int
        let title,fp,expires:String
        let auth,signing:Bool
    }
    struct Peer:Decodable {
        let ip,host,node:String
        let online:Bool
        let port:Int?
        var wireless:Bool {node.hasPrefix("wifi:")}
        var label:String {host+" · "+ip+(online ? "" : " · 오프라인")}
    }
    let local:[Key]?
    let peers:[Peer]?
    let tunnel,login,verified:Bool?
    let events,keys,hosts:[String]?
    let entries:[Registration]?
    let message,token,account,version,bound:String?
}

@MainActor final class AccessModel:ObservableObject {
    @Published var keys:[SSHResult.Key] = []
    @Published var peers:[SSHResult.Peer] = []
    @Published var remote:[String] = []
    @Published var events:[String] = []
    @Published var tab = "내 SSH 키"
    @Published var hosts = ["gitlab.com"]
    @Published var gitlab = "gitlab.com"
    @Published var entries:[SSHResult.Registration] = []
    @Published var bound = ""
    @Published var verified = false
    @Published var purpose = "github"
    @Published var proposed = ""
    private var creating = ""
    private var creationDraft = ""
    var host:String {tab=="GitHub" ? "github.com" : gitlab}
    var isGit:Bool {tab=="GitHub" || tab=="GitLab"}
    var suggestion:String {
        let base = "maru_"+purpose
        var candidate = base
        var index = 2
        while keys.contains(where:{$0.name==candidate}) {
            candidate = base+"_"+String(index)
            index += 1
        }
        return candidate
    }
    @Published var name = ""
    @Published var node = ""
    @Published var user = NSUserName()
    @Published var port = "22"
    @Published var target = ""
    @Published var next = ""
    @Published var account = ""
    @Published var version = ""
    @Published var tunnel = false
    @Published var login = false
    @Published var busy = false
    @Published var message = ""
    @Published var preview = ""
    @Published var confirm = false
    private var pending = ""
    private var needsList = false
    var key:SSHResult.Key? { keys.first{$0.name==name} }
    var peer:SSHResult.Peer? { peers.first{$0.node==node} }
    var alternative:SSHResult.Key? { keys.first{$0.name==next} }
    func resetRemote() {
        version = ""; remote = []; target = ""; next = ""; account = ""
        entries = []; bound = ""; verified = false
    }
    func reloadKeys() {
        guard !confirm else { return }
        if busy { needsList = true }
        else { run("list") }
    }
    nonisolated private static func request(_ operation:String,body:String? = nil) async throws -> SSHResult {
        let data = try queryData("ssh",[operation],input:body)
        return try JSONDecoder().decode(SSHResult.self,from:data)
    }
    func run(_ action:String) {
        guard !busy else {return}
        var command = "plan"
        if ["discover","list","apply"].contains(action) {command = action}
        if ["connect","password","create","load","git-trust"].contains(action) {command = "open"}
        if ["server-list","git-list","git-test","copy"].contains(action) {command = "read"}
        let selected = action=="create" ? (proposed.isEmpty ? suggestion : proposed) : name
        let draft = proposed
        let req: [String:String]
        let body: String?
        switch command {
        case "list","discover":
            req = [:]
            body = nil
        case "apply":
            guard !pending.isEmpty else { return }
            req = [:]
            body = pending
            pending = ""
        default:
            req = ["action":action,"name":selected,"fp":key?.fp ?? "","account":account,"host":host,"ip":peer?.ip ?? "",
                   "node":node,"user":user,"port":port,"version":version,"new":next,
                   "target":action=="server-add" ? (alternative?.fp ?? "") : target]
            guard let data = try? JSONEncoder().encode(req) else {return}
            body = String(decoding:data,as:UTF8.self)
        }
        let operation = command
        busy = true
        message = ""
        Task {
            defer {
                busy = false
                if needsList {
                    needsList = false
                    let outcome = message
                    run("list")
                    if operation != "list" { message = outcome }
                }
            }
            do {
                let result = try await Self.request(operation,body:body)
                if needsList && (operation == "list" || operation == "plan") { return }
                if let token = result.token {
                    var confirmed = req
                    confirmed["token"] = token
                    pending = String(decoding:try JSONEncoder().encode(confirmed),as:UTF8.self)
                    preview = result.message ?? ""
                    confirm = true
                    return
                }
                if action=="copy",let text = result.message {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text,forType:.string)
                    message = "공개키를 복사했습니다."
                    return
                }
                if action=="create" {creating = selected; creationDraft = draft}
                if action=="git-test" {verified = true}
                if action=="apply" || result.local != nil {
                    let previousKey = key
                    let previousAlternative = next.isEmpty ? nil : alternative?.fp
                    let previousHost = host
                    let state:SSHResult
                    if action=="apply" {
                        needsList = false
                        state = try await Self.request("list")
                        if needsList {
                            resetRemote()
                            message = result.message ?? ""
                            return
                        }
                    } else {state = result}
                    keys = state.local ?? []; events = state.events ?? []
                    tunnel = state.tunnel ?? false; login = state.login ?? false
                    hosts = (state.hosts ?? []).filter{$0 != "github.com"}
                    if !hosts.contains(gitlab) {gitlab = "gitlab.com"}
                    if keys.contains(where:{$0.name==creating}) {
                        name = creating
                        if proposed == creationDraft {proposed = ""}
                        creating = ""; creationDraft = ""
                    }
                    if key==nil {name = keys.first(where:{$0.pair})?.name ?? keys.first?.name ?? ""}
                    if action != "list" || host != previousHost || key?.fp != previousKey?.fp || key?.pair != previousKey?.pair {
                        resetRemote()
                    } else {
                        if key?.loaded != previousKey?.loaded {verified = false; target = ""}
                        if !next.isEmpty, alternative?.pair != true || alternative?.fp != previousAlternative {next = ""}
                    }
                }
                if let rows = result.peers {
                    peers = rows
                    if peer == nil {node = ""}
                    resetRemote()
                }
                if let rows = result.keys {
                    resetRemote()
                    remote = rows; account = result.account ?? ""; version = result.version ?? ""
                    entries = result.entries ?? []; bound = result.bound ?? ""
                    verified = result.verified ?? false
                    message = "인증 키 \(rows.count)개 확인"
                }
                if let output = result.message {message = output}
            } catch {
                resetRemote()
                message = error.localizedDescription
            }
        }
    }
}

struct AccessSection:View {
    let scope:String
    var refresh:Int = 0
    @StateObject private var m = AccessModel()
    var body:some View {
        Group {
            controls
            if scope=="access" {
                if m.isGit {
                    Section("계정 및 SSH 인증") {git}
                    if !m.account.isEmpty {registrations}
                } else if m.tab=="서버 연결" {
                    Section("접속 키") {keyPicker}
                    Section("Tailscale 및 Wi-Fi") {server}
                } else if m.tab=="설정 및 기록" {
                    settings
                } else {
                    localKeys
                }
            }
        }
        .disabled(m.busy)
    }
    private var controls:some View {
        Section {
            if scope=="access" {
                Picker("SSH 설정",selection:$m.tab) {
                    ForEach(["내 SSH 키","GitHub","GitLab","서버 연결","설정 및 기록"],id:\.self){Text($0)}
                }.pickerStyle(.segmented).labelsHidden()
                    .onChange(of:m.tab){_,_ in m.resetRemote(); m.message = ""}
                status
            } else {
                DisclosureGroup("기기 연결 · Tailscale 및 Wi-Fi") {
                    status
                    keyPicker
                    server
                }
            }
        }
        .onChange(of:refresh,initial:true) {_,_ in m.reloadKeys()}
        .onWorkbenchRefresh {
            // Studio already forwards the toolbar refresh on the dedicated SSH page.
            if scope=="fleet" {m.reloadKeys()}
        }
        .confirmationDialog("SSH 변경 확인",isPresented:$m.confirm,titleVisibility:.visible) {
            Button("변경 적용",role:m.preview.contains("회수") ? .destructive : nil){m.run("apply")}
            Button("취소",role:.cancel){}
        } message: {Text(m.preview)}
    }
    @ViewBuilder private var status:some View {
        HStack {
            Label("이 Mac의 키 \(m.keys.count)개 · 에이전트 \(m.keys.lazy.filter(\.loaded).count)개",systemImage:"key")
                .foregroundStyle(.secondary).monospacedDigit()
            Spacer()
            if m.busy {ProgressView().controlSize(.small).accessibilityLabel("SSH 작업 중")}
        }
        if !m.message.isEmpty {Text(m.message).textSelection(.enabled)}
    }
    @ViewBuilder private var keyPicker:some View {
        Picker("이 Mac의 키",selection:$m.name) {
            Text("키 선택").tag("")
            ForEach(m.keys,id:\.name) {row in
                Text(row.name+" · "+row.algorithm+(row.pair ? row.loaded ? " · 에이전트 연결됨" : " · 파일 있음" : " · 파일·권한 확인")).tag(row.name)
            }
        }.onChange(of:m.name){_,_ in
            if m.isGit {m.verified = false; m.target = ""; m.message = ""}
            else {m.resetRemote()}
        }
        if let key=m.key {
            LabeledContent("지문") {
                Text(key.fp).font(.caption.monospaced()).textSelection(.enabled)
                    .fixedSize(horizontal:false,vertical:true)
            }
            HStack {
                Button("공개키 복사",systemImage:"doc.on.doc"){m.run("copy")}
                if key.pair {
                    if !key.loaded || m.tab=="내 SSH 키" {
                        Button("키체인·에이전트에 추가…"){m.run("load")}
                    }
                } else {
                    Label("개인키 파일과 권한을 확인하세요.",systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
                }
            }
        }
    }
    @ViewBuilder private var localKeys:some View {
        if !m.keys.isEmpty {
            Section {
                keyPicker
                if let key=m.key,key.pair {
                    if key.loaded {
                        Button("에이전트에서 해제…"){m.run("unload")}
                    } else {
                        Button("키 분리 보관…"){m.run("retire")}
                    }
                }
            } header: {Text("키 관리")} footer: {
                if m.key?.pair == true {Text("해제하거나 분리 보관해도 원격 등록과 키체인 암호는 유지됩니다.")}
            }
        }
        Section {
            Picker("사용 목적",selection:$m.purpose) {
                Text("GitHub").tag("github")
                Text("GitLab").tag("gitlab")
                Text("서버").tag("server")
            }.pickerStyle(.segmented)
            TextField("키 이름",text:$m.proposed,prompt:Text(m.suggestion))
            Button("터미널에서 키 생성…",systemImage:"terminal"){m.run("create")}
                .buttonStyle(.borderedProminent)
        } header: {Text("새 SSH 키 생성 · Ed25519")} footer: {
            Text("maru_로 시작하는 새 이름을 사용하세요. 키 암호는 터미널에서만 입력하며 빈 암호로는 저장할 수 없습니다. 키체인과 에이전트에 추가한 후 새로고침하고 대상 탭에서 등록하세요.")
                .fixedSize(horizontal:false,vertical:true)
        }
    }
    @ViewBuilder private var settings:some View {
        Section("SSH 설정 관리") {
            Text("MARU 기본 키와 서버 별칭은 ~/.ssh/maru.d/에 저장합니다. 기존 ~/.ssh/config는 덮어쓰지 않습니다. 직접 설정할 때는 파일 상단에 다음 줄을 추가하세요.")
            Text("Include ~/.ssh/maru.d/*.conf").font(.body.monospaced()).textSelection(.enabled)
            Button("호스트 지문 및 보관 키 관리…",systemImage:"terminal") {
                if let url = Bundle.main.url(forResource:"ssh-tools",withExtension:"command") {
                    if NSWorkspace.shared.open(url) { WorkbenchCache.shared.invalidate() }
                }
            }.help("터미널 도우미 열기")
        }
        Section("최근 작업 기록") {
            if m.events.isEmpty {Text("기록된 작업이 없습니다.").foregroundStyle(.secondary)}
            ForEach(m.events.indices,id:\.self){Text(m.events[$0]).font(.caption.monospaced()).textSelection(.enabled)}
        }
    }
    @ViewBuilder private var git:some View {
        if m.tab=="GitLab" {
            Picker("GitLab 호스트",selection:$m.gitlab) {
                ForEach(m.hosts,id:\.self){Text($0)}
            }.onChange(of:m.gitlab){_,_ in m.resetRemote(); m.message = ""}
        }
        HStack {
            Button("등록 키 조회",systemImage:"key"){m.run("git-list")}
                .help("\(m.host)에서 등록된 SSH 키 조회")
                .buttonStyle(.borderedProminent)
            Button("호스트 지문 확인…"){m.run("git-trust")}
        }
        Text(m.tab=="GitHub"
             ? "프로젝트의 Git 계정에서 GitHub 로그인과 SSH 관리 권한 승인을 진행하세요. CLI 로그인, SSH 인증과 커밋 작성자는 별개입니다."
             : "프로젝트의 Git 계정에서 GitLab 로그인과 자체 호스팅 호스트 추가를 진행하세요. CLI 로그인, SSH 인증과 커밋 작성자는 별개입니다.")
            .font(.caption).foregroundStyle(.secondary)
        if !m.account.isEmpty {
            LabeledContent("로그인 계정",value:"\(m.host) · @\(m.account)")
            HStack {
                LabeledContent("MARU 기본 키",value:m.bound.isEmpty ? "미지정" : m.bound)
                if !m.bound.isEmpty {Button("지정 해제…"){m.run("git-unbind")}}
            }
            keyPicker
            if let key=m.key,key.pair {
                if m.remote.contains(key.fp) {
                    HStack {
                        Label(m.verified ? "인증 성공" : "등록됨",systemImage:"checkmark.circle")
                        Button("SSH 인증 시험"){m.run("git-test")}
                        if key.name != m.bound {Button("인증 후 기본 키 지정…"){m.run("git-bind")}}
                    }.disabled(!key.loaded)
                    if key.name==m.bound && m.verified {revoke}
                    else {Text("교체할 새 키를 기본 키로 지정한 후 인증을 시험하면 기존 키를 회수할 수 있습니다.").font(.caption)}
                } else if m.entries.contains(where:{$0.fp==key.fp}) {
                    Text("서명용 키는 인증에 사용할 수 없습니다.")
                } else {
                    Button("\(m.host)에 공개키 등록…"){m.run("git-add")}
                }
            }
        }
    }
    private var registrations:some View {
        Section("원격 등록 키 \(m.entries.count)개") {
            if m.entries.isEmpty {Text("등록된 키가 없습니다.").foregroundStyle(.secondary)}
            ForEach(m.entries){row in
                let match = m.keys.first{$0.fp==row.fp}
                VStack(alignment:.leading,spacing:4) {
                    HStack {
                        Text(verbatim:row.title).bold()
                        Text(row.auth ? row.signing ? "인증·서명" : "인증" : "서명")
                        Spacer()
                        if let match {Button(match.name){m.name = match.name}}
                        else {Text("로컬 키 없음").foregroundStyle(.secondary)}
                    }
                    Text(row.fp).font(.caption.monospaced()).textSelection(.enabled)
                    if !row.expires.isEmpty {Text("만료: "+row.expires).font(.caption)}
                }
            }
        }
    }
    @ViewBuilder private var server:some View {
        HStack {
            Button("기기 찾기",systemImage:"wifi"){m.run("discover")}
            if m.tunnel {Button("원격 추론 터널 종료…"){m.run("stop")}}
        }
        if m.login || m.tunnel {
            Button(m.login ? "로그인 자동 연결 해제…" : "로그인 시 터널 연결…"){m.run(m.login ? "login-off" : "login-on")}
        }
        Text("Tailscale 기기와 같은 Wi-Fi에서 Bonjour로 SSH를 공개한 기기를 찾습니다.").font(.caption).foregroundStyle(.secondary)
        if !m.peers.isEmpty {
            Picker("접속 경로",selection:$m.node) {
                Text("기기 선택").tag("")
                ForEach([false,true],id:\.self) { wifi in
                    let rows = m.peers.filter{$0.wireless == wifi}
                    if !rows.isEmpty {
                        Section(wifi ? "Wi-Fi · Bonjour" : "Tailscale") {
                            ForEach(rows,id:\.node){p in Text(p.label).tag(p.node).disabled(!p.online)}
                        }
                    }
                }
            }.onChange(of:m.node){_,_ in
                m.port = String(m.peer?.port ?? 22)
                m.resetRemote()
            }
        }
        if let peer=m.peer, peer.online {
            HStack {
                TextField("원격 사용자",text:$m.user).onChange(of:m.user){_,_ in m.resetRemote()}
                TextField("SSH 포트",text:$m.port).frame(maxWidth:160).disabled(peer.wireless)
                    .onChange(of:m.port){_,_ in m.resetRemote()}
            }
            HStack {
                Button("터미널 접속",systemImage:"terminal"){m.run(m.key?.pair == true ? "connect" : "password")}
                    .buttonStyle(.borderedProminent)
                if m.key?.pair == true {
                    Button("비밀번호로 접속"){m.run("password")}
                }
            }.disabled(m.user.isEmpty || !(1...65535).contains(Int(m.port) ?? 0))
            Text(m.key?.pair == true ? "선택한 키를 먼저 사용합니다. 서버가 허용하면 터미널에서 원격 계정 비밀번호를 입력할 수 있습니다." : "터미널에서 원격 계정의 비밀번호를 입력하세요. 서버가 비밀번호 인증을 허용해야 합니다.")
                .font(.caption).foregroundStyle(.secondary)
            Text("처음 연결할 때는 호스트 지문을 대조하세요. 키 관리와 터널에는 등록된 SSH 키가 필요합니다.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("키 인증 및 등록 목록"){m.run("server-list")}
                if !m.tunnel {Button("원격 추론 터널 연결…"){m.run("start")}}
            }.disabled(m.key?.pair != true)
            if m.tunnel {Text("모델 주소 127.0.0.1:18765").textSelection(.enabled)}
            if !m.version.isEmpty {
                DisclosureGroup("서버 등록 키 \(m.remote.count)개") {
                    ForEach(m.remote.indices,id:\.self){index in
                        let fp = m.remote[index]
                        VStack(alignment:.leading) {
                            Text(m.keys.first{$0.fp==fp}?.name ?? "로컬 키 없음")
                            Text(fp).font(.caption.monospaced()).textSelection(.enabled)
                        }
                    }
                }
                HStack {
                    Button("SSH 별칭 저장…"){m.run("bind")}
                    Button("별칭 해제…"){m.run("unbind")}
                }
                Picker("추가할 공개키",selection:$m.next) {
                    Text("새 키 선택").tag("")
                    ForEach(m.keys.filter{$0.pair && !m.remote.contains($0.fp)},id:\.name){Text($0.name).tag($0.name)}
                }
                Button("추가 후 새 키 인증…"){m.run("server-add")}.disabled(m.next.isEmpty)
                revoke
            }
        }
    }
    @ViewBuilder private var revoke:some View {
        if m.remote.contains(m.key?.fp ?? "") && m.remote.count>1 {
            Picker("회수할 기존 키",selection:$m.target) {
                Text("지문 선택").tag("")
                ForEach(Array(Set(m.remote)).sorted().filter{$0 != m.key?.fp},id:\.self){fp in
                    let title = m.entries.first{$0.fp==fp}?.title ?? m.keys.first{$0.fp==fp}?.name
                    Text((title.map{$0+" · "} ?? "")+fp).tag(fp)
                }
            }
            if !m.target.isEmpty {Text(m.target).font(.caption.monospaced()).textSelection(.enabled)}
            Button("기존 키 회수…",role:.destructive){m.run(m.isGit ? "git-revoke" : "server-revoke")}.disabled(m.target.isEmpty)
        } else {
            Text("교체하려면 새 키를 추가한 뒤 인증 키로 선택하고 다시 조회하세요.").font(.caption)
        }
    }
}
