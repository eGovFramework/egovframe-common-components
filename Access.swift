import SwiftUI
import AppKit

struct SSHResult:Decodable {
    struct Key:Decodable {let name,fp:String; let pair,loaded:Bool}
    struct Peer:Decodable {
        let ip,host,node:String
        let online:Bool
        let port:Int?
        var wireless:Bool {node.hasPrefix("wifi:")}
        var label:String {host+" · "+ip+(online ? "" : " · 오프라인")}
    }
    let local:[Key]?
    let peers:[Peer]?
    let tunnel,login:Bool?
    let events,keys:[String]?
    let message,token,account,version:String?
}

@MainActor final class AccessModel:ObservableObject {
    @Published var keys:[SSHResult.Key] = []
    @Published var peers:[SSHResult.Peer] = []
    @Published var remote:[String] = []
    @Published var events:[String] = []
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
    var key:SSHResult.Key? { keys.first{$0.name==name} }
    var peer:SSHResult.Peer? { peers.first{$0.node==node} }
    var alternative:SSHResult.Key? { keys.first{$0.name==next} }
    func resetRemote() {
        version = ""; remote = []; target = ""; next = ""; account = ""
    }
    func run(_ action:String) {
        guard !busy else {return}
        var command = "plan"
        if ["github","discover","list","apply"].contains(action) {command = action}
        if ["connect","password"].contains(action) {command = "open"}
        if ["server-list","gh-test","copy"].contains(action) {command = "read"}
        let req = ["action":action,"name":name,"fp":key?.fp ?? "","account":account,"ip":peer?.ip ?? "",
                   "node":node,"user":user,"port":port,"version":version,"new":next,
                   "target":action=="server-add" ? (alternative?.fp ?? "") : target]
        guard let data = try? JSONEncoder().encode(req) else {return}
        let body = command=="apply" ? pending : String(decoding:data,as:UTF8.self)
        let operation = command
        busy = true
        message = ""
        Task {
            defer {busy = false}
            do {
                let result = try await Task.detached {
                    let text = try query("ssh",[operation],input:["read","apply","plan","open"].contains(operation) ? body : nil)
                    return try JSONDecoder().decode(SSHResult.self,from:Data(text.utf8))
                }.value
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
                    message = "공개키를 복사했습니다. 최초 등록은 승인된 서버 관리자에게 요청하세요."
                    return
                }
                if let rows = result.local {
                    keys = rows
                    events = result.events ?? []
                    tunnel = result.tunnel ?? false; login = result.login ?? false
                    if key==nil {name = rows.first(where:{$0.pair})?.name ?? ""}
                    resetRemote()
                }
                if let rows = result.peers {
                    peers = rows
                    if peer == nil {node = ""}
                    resetRemote()
                }
                if let rows = result.keys {
                    remote = rows; account = result.account ?? ""; version = result.version ?? ""; target = ""
                    message = "인증 키 \(rows.count)개 확인"
                }
                if action=="apply" {
                    resetRemote()
                    let state = try await Task.detached {
                        try JSONDecoder().decode(SSHResult.self,from:Data(query("ssh",["list"]).utf8))
                    }.value
                    keys = state.local ?? []; events = state.events ?? []; tunnel = state.tunnel ?? false; login = state.login ?? false
                    if key==nil {name = ""}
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
        Section {
            if scope=="access" {
                localKeys
            } else {
                DisclosureGroup(scope=="github" ? "GitHub SSH 인증 키" : "기기 연결 · Tailscale 및 Wi-Fi") {
                    HStack {
                        Button("키 생성·등록 도우미…") {
                            if let url = Bundle.main.url(forResource:"ssh-tools",withExtension:"command") {
                                NSWorkspace.shared.open(url)
                            }
                        }
                        Button("새로고침",systemImage:"arrow.clockwise"){m.run("list")}
                        if m.busy {ProgressView().controlSize(.small)}
                    }
                    keyPicker
                    if let key=m.key {
                        Text(key.fp).font(.caption.monospaced()).textSelection(.enabled)
                    }
                    if scope=="github" { github } else { devices }
                    if !m.message.isEmpty {Text(m.message).textSelection(.enabled)}
                }
            }
        }
        .disabled(m.busy)
        .onAppear {m.run("list")}
        .onChange(of:refresh) {_,_ in m.run("list")}
        .confirmationDialog("SSH 변경 확인",isPresented:$m.confirm,titleVisibility:.visible) {
            Button("변경 적용",role:m.preview.contains("회수") ? .destructive : nil){m.run("apply")}
            Button("취소",role:.cancel){}
        } message: {Text(m.preview)}
    }
    private var keyPicker:some View {
        Picker(scope=="access" ? "공개키 선택" : "인증에 사용할 키",selection:$m.name) {
            Text("키 선택").tag("")
            ForEach(m.keys,id:\.name) {row in
                Text(row.name+(row.pair ? row.loaded ? " · 에이전트 연결됨" : " · 파일 있음" : " · 파일·권한 확인")).tag(row.name)
            }
        }.onChange(of:m.name){_,_ in m.resetRemote()}
    }
    @ViewBuilder private var localKeys:some View {
        HStack {
            Label("이 Mac의 SSH 키",systemImage:"key").font(.headline)
            Spacer()
            if m.busy {ProgressView().controlSize(.small)}
            Button("키 새로고침",systemImage:"arrow.clockwise"){m.run("list")}
        }
        if !m.message.isEmpty {Text(m.message).textSelection(.enabled)}
        if !m.keys.isEmpty {
            Text("공개키 \(m.keys.count)개 · 에이전트에서 확인된 키 \(m.keys.lazy.filter(\.loaded).count)개")
                .foregroundStyle(.secondary)
            keyPicker
            if let key=m.key {
                VStack(alignment:.leading,spacing:6) {
                    Text("공개키 지문").font(.caption).foregroundStyle(.secondary)
                    Text(key.fp).font(.body.monospaced()).textSelection(.enabled)
                        .fixedSize(horizontal:false,vertical:true)
                    Label(key.loaded ? "에이전트에 등록됨" : "에이전트에서 확인되지 않음",
                          systemImage:key.loaded ? "checkmark.circle" : "minus.circle")
                    if !key.pair {
                        Label("같은 이름의 개인키 파일과 접근 권한을 확인하세요.",systemImage:"exclamationmark.triangle")
                            .foregroundStyle(.orange)
                    }
                }
                if key.pair {
                    HStack {
                        Button("공개키 복사",systemImage:"doc.on.doc"){m.run("copy")}
                        if key.loaded {
                            Button("에이전트에서 해제…"){m.run("unload")}
                        } else {
                            Button("키 분리 보관…"){m.run("retire")}
                        }
                    }
                    Text(key.loaded ? "해제해도 키 파일과 원격 등록은 유지됩니다." : "분리 보관 전에 다른 키로 로그인할 수 있는지 확인하세요.")
                        .font(.caption).foregroundStyle(.secondary)
                }
            }
        } else if !m.busy && m.message.isEmpty {
            Text("확인할 수 있는 공개키가 없습니다. ~/.ssh에 .pub 파일이 있는지 확인하세요.")
                .foregroundStyle(.secondary)
        }
        Text("키 생성과 원격 등록·회수는 관리 → Git → 계정 및 인증 또는 기기 및 로컬 AI에서 진행하세요.")
            .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        if !m.events.isEmpty {
            DisclosureGroup("최근 작업 기록") {
                ForEach(m.events.indices,id:\.self){Text(m.events[$0]).font(.caption.monospaced()).textSelection(.enabled)}
            }
        }
    }
    @ViewBuilder private var github:some View {
        Button("GitHub 계정과 등록 키 대조"){m.run("github")}
        if !m.account.isEmpty {
            let matches = m.remote.contains(m.key?.fp ?? "")
            Text(m.account+(matches ? " · 선택한 키 등록됨" : " · 선택한 키 미등록"))
            if matches {
                HStack {
                    Button("SSH 인증 시험"){m.run("gh-test")}
                    Button("기본 키 지정…"){m.run("gh-bind")}
                    Button("지정 해제…"){m.run("gh-unbind")}
                }
                revoke
            } else {
                Button("GitHub에 공개키 등록…"){m.run("gh-add")}.disabled(m.key?.pair != true)
            }
        }
    }
    @ViewBuilder private var devices:some View {
        HStack {
            Button("기기 찾기",systemImage:"wifi"){m.run("discover")}
            if m.tunnel {Button("Brain 터널 종료…"){m.run("stop")}}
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
                if !m.tunnel {Button("Brain 터널 연결…"){m.run("start")}}
            }.disabled(m.key?.pair != true)
            if m.tunnel {Text("모델 주소 127.0.0.1:18765").textSelection(.enabled)}
            if !m.version.isEmpty {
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
                ForEach(Array(Set(m.remote)).sorted().filter{$0 != m.key?.fp},id:\.self){Text($0).tag($0)}
            }
            if !m.target.isEmpty {Text(m.target).font(.caption.monospaced()).textSelection(.enabled)}
            Button("기존 키 회수…",role:.destructive){m.run(scope=="github" ? "gh-revoke" : "server-revoke")}.disabled(m.target.isEmpty)
        } else {
            Text("교체하려면 새 키를 추가한 뒤 인증 키로 선택하고 다시 조회하세요.").font(.caption)
        }
    }
}
