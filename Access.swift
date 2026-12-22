import SwiftUI
import AppKit

struct SSHResult:Decodable {
    struct Key:Decodable {let name,fp:String; let pair,loaded:Bool}
    struct Peer:Decodable {let ip,host,node:String; let online:Bool}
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
        if ["github","peers","list","apply"].contains(action) {command = action}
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
                    let text = try query("ssh",[operation],input:["read","apply","plan"].contains(operation) ? body : nil)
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
                if let rows = result.peers {peers = rows; resetRemote()}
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
    @StateObject private var m = AccessModel()
    var body:some View {
        Section {
            DisclosureGroup(scope=="github" ? "GitHub SSH 인증 키" : scope=="fleet" ? "기기 SSH 및 Brain 터널" : "SSH 키 관리") {
                HStack {
                    Button("키 생성·등록 도우미…") {
                        if let url = Bundle.main.url(forResource:"ssh-tools",withExtension:"command") {
                            NSWorkspace.shared.open(url)
                        }
                    }
                    Button("새로고침",systemImage:"arrow.clockwise"){m.run("list")}
                    if m.busy {ProgressView().controlSize(.small)}
                }
                Picker("인증에 사용할 키",selection:$m.name) {
                    Text("키 선택").tag("")
                    ForEach(m.keys,id:\.name) {row in
                        Text(row.name+(row.pair ? row.loaded ? " · 에이전트 연결됨" : " · 파일 있음" : " · 권한 확인")).tag(row.name)
                    }
                }.onChange(of:m.name){_,_ in m.resetRemote()}
                if let key=m.key {
                    Text(key.fp).font(.caption.monospaced()).textSelection(.enabled)
                    if scope=="access" {
                        HStack {
                            Button("공개키 복사"){m.run("copy")}
                            Button("에이전트 해제…"){m.run("unload")}.disabled(!key.loaded)
                            Button("키 분리 보관…"){m.run("retire")}.disabled(key.loaded || !key.pair)
                        }
                        Text("원격 공개키 회수는 GitHub 및 Git 또는 기기 및 로컬 AI에서 진행합니다.").font(.caption)
                    }
                }
                if scope=="access" {
                    DisclosureGroup("최근 작업 기록") {
                        ForEach(m.events,id:\.self){Text($0).font(.caption.monospaced()).textSelection(.enabled)}
                        if m.events.isEmpty {Text("기록 없음")}
                    }
                } else if scope=="github" {
                    github
                } else {
                    devices
                }
                if !m.message.isEmpty {Text(m.message).textSelection(.enabled)}
            }
        }
        .disabled(m.busy)
        .onAppear {m.run("list")}
        .confirmationDialog("SSH 변경 확인",isPresented:$m.confirm,titleVisibility:.visible) {
            Button("변경 적용",role:m.preview.contains("회수") ? .destructive : nil){m.run("apply")}
            Button("취소",role:.cancel){}
        } message: {Text(m.preview)}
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
            Button("Tailscale 기기 조회"){m.run("peers")}
            if m.tunnel {Button("Brain 터널 종료…"){m.run("stop")}}
        }
        if m.login || m.tunnel {
            Button(m.login ? "로그인 자동 연결 해제…" : "로그인 시 터널 연결…"){m.run(m.login ? "login-off" : "login-on")}
        }
        if !m.peers.isEmpty {
            Picker("기기",selection:$m.node) {
                Text("기기 선택").tag("")
                ForEach(m.peers,id:\.node){p in Text(p.host+" · "+p.ip+(p.online ? "" : " · 오프라인")).tag(p.node)}
            }.onChange(of:m.node){_,_ in m.resetRemote()}
        }
        if m.peer?.online == true {
            TextField("원격 사용자",text:$m.user).onChange(of:m.user){_,_ in m.resetRemote()}
            TextField("SSH 포트",text:$m.port).onChange(of:m.port){_,_ in m.resetRemote()}
            Text("처음에는 도우미에서 서버 지문을 대조하고 승인된 계정에 공개키를 등록하세요.").font(.caption)
            HStack {
                Button("SSH 인증 및 키 조회"){m.run("server-list")}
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
