import SwiftUI

func repositoryQuery(_ args:[String]) -> String {
    let p = Process(), pipe = Pipe()
    p.executableURL = Bundle.main.resourceURL!.appendingPathComponent("maru")
    p.arguments = ["repos"]+args
    p.standardOutput = pipe
    p.standardError = FileHandle.nullDevice
    p.standardInput = FileHandle.nullDevice
    do {try p.run()} catch {return "CLI 실행 실패"}
    let data = pipe.fileHandleForReading.readDataToEndOfFile()
    p.waitUntilExit()
    let result = String(decoding:data,as:UTF8.self).trimmingCharacters(in:.newlines)
    return result.isEmpty ? "저장소 조회 실패" : result
}
@MainActor final class Repos:ObservableObject {
    let roles = ["chezmoi-dotfiles","agent-workbench"]
    @Published var state = ["",""]
    @Published var message = ["",""]
    @Published var working = [false,false]
    func run(_ i:Int,_ action:String="show",_ path:String="") {
        guard !working[i] else{return}
        working[i]=true
        let role=i==1 ? "agents-workbench" : roles[i]
        Task {
            let (result,info)=await Task.detached {
                let result=repositoryQuery([action,role,path])
                let info=action=="show" || result.hasPrefix("연결됨") ? result : repositoryQuery(["show",role])
                return (result,info)
            }.value
            message[i]=result==info ? "" : result
            state[i]=info
            working[i]=false
        }
    }
    func reload(){run(0);run(1)}
    func pick(_ i:Int){
        let panel=NSOpenPanel()
        panel.canChooseDirectories=true
        panel.canChooseFiles=false
        panel.prompt="연결"
        panel.message=roles[i]+" 저장소의 최상위 폴더를 선택하세요."
        if panel.runModal() == .OK,let url=panel.url {run(i,"connect",url.path)}
    }
}
private struct GitStatus:View {
    let text:String
    let color:Color
    var body:some View {
        HStack(spacing:5) {
            Circle().fill(color).frame(width:7,height:7)
            Text(text).font(.callout.weight(.medium))
        }.padding(.horizontal,9).padding(.vertical,4).background(color.opacity(0.12),in:Capsule())
    }
}

struct RepositoryConnections:View {
    @ObservedObject var repos:Repos
    var body:some View {
        Section {
            HStack {
                Label("연결된 저장소",systemImage:"externaldrive.connected.to.line.below").font(.headline)
                Spacer()
                if repos.working.contains(true) { ProgressView().controlSize(.small) }
                else { Text("\(repos.state.filter{$0.hasPrefix("연결됨\n")}.count) / \(repos.roles.count)").monospacedDigit().bold() }
            }
            Text("기존 폴더를 먼저 선택하세요. GitHub 원격 주소를 확인하며 복제 후 스크립트는 실행하지 않습니다.").foregroundStyle(.secondary)
        }
        ForEach(repos.roles.indices,id:\.self) { i in RepoPanel(r:repos,i:i) }
        Text("⌘R은 로컬 상태만 갱신합니다. 원격 변경은 가져오지 않습니다.").font(.callout).foregroundStyle(.secondary)
    }
}

private struct RepoPanel:View {
    @ObservedObject var r:Repos
    let i:Int
    var body:some View {
        let lines=r.state[i].components(separatedBy:"\n")
        let connected=lines.first=="연결됨" && lines.count>=3
        let pending=lines.first=="연결 대기"
        Section(i==0 ? "시스템 환경" : "AI 업무 환경") {
            HStack {
                Label(r.roles[i],systemImage:"folder.badge.gearshape").font(.headline)
                Spacer()
                if r.working[i] { ProgressView().controlSize(.small) }
                else if !r.state[i].isEmpty {
                    GitStatus(text:connected ? "연결됨":pending ? "연결 대기":"확인 필요",color:connected ? .teal:.orange)
                }
            }
            if connected {
                HStack {
                    Label(String(lines[2].dropFirst(3)),systemImage:"arrow.triangle.branch")
                        .font(.callout.monospaced()).textSelection(.enabled)
                    Spacer()
                    if lines.count==3 { Text("변경 없음").foregroundStyle(.secondary) }
                }
                if lines.count>3 {
                    DisclosureGroup("로컬 변경 \(lines.count-3)개") {
                        ScrollView {
                            Text(lines.dropFirst(3).joined(separator:"\n")).font(.callout.monospaced())
                                .frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled)
                        }.frame(maxHeight:180)
                    }
                }
            } else if !pending && !r.state[i].isEmpty {
                Label(r.state[i],systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
            }
            if (connected || pending) && lines.count>1 {
                LabeledContent(connected ? "로컬 폴더":"기본 경로") {
                    Text(lines[1]).font(.callout.monospaced()).textSelection(.enabled)
                }
            }
            HStack {
                if connected {
                    Button("Finder에서 열기",systemImage:"folder") { NSWorkspace.shared.open(URL(fileURLWithPath:lines[1])) }
                }
                Button(connected ? "폴더 변경…":"폴더 선택…") { r.pick(i) }
                if pending { Button("GitHub에서 복제") { r.run(i,"clone") } }
                Spacer()
                Button("새로고침",systemImage:"arrow.clockwise") { r.run(i) }.help(r.roles[i]+" 상태 갱신")
            }.disabled(r.working[i])
            if !r.message[i].isEmpty { Text(r.message[i]).foregroundStyle(.orange) }
        }
    }
}

struct GitIdentity:Identifiable {
    let id:String
    let fields:[String:String]
    var name:String { id=="agents-workbench" ? "agent-workbench":id }
    var conflicts:Int? { fields["미해결 충돌 파일"].flatMap(Int.init) }
    var initial:Bool { fields["Push 대상"]=="미설정 또는 불일치" }
    init?(_ block:String) {
        let lines=block.split(separator:"\n")
        guard let role=lines.first, ["maru-workbench","chezmoi-dotfiles","agents-workbench"].contains(String(role)) else {return nil}
        id=String(role)
        var values=[String:String]()
        for line in lines.dropFirst() {
            let pair=line.split(separator:"\t",maxSplits:1,omittingEmptySubsequences:false)
            if pair.count==2 { values[String(pair[0])]=String(pair[1]) }
        }
        fields=values
    }
}

@MainActor final class GitHubModel:ObservableObject {
    @Published var account=""
    @Published var repositories:[GitIdentity]=[]
    @Published var notice=""
    @Published var busy=false
    @Published var confirm=false
    @Published var logout=false
    func update(_ output:String) {
        let blocks=output.components(separatedBy:"\n@")
        let candidate=blocks[0].components(separatedBy:"\t").last ?? ""
        account=candidate.range(of:"^[A-Za-z0-9-]+$",options:.regularExpression) != nil ? candidate : ""
        repositories=blocks.dropFirst().compactMap(GitIdentity.init)
    }
    func login(){
        let file=Bundle.main.resourceURL!.appendingPathComponent("github-login.command")
        let terminal=URL(fileURLWithPath:"/System/Applications/Utilities/Terminal.app")
        NSWorkspace.shared.open([file],withApplicationAt:terminal,configuration:NSWorkspace.OpenConfiguration()){_,error in
            Task{@MainActor in self.notice=error == nil ? "터미널에서 인증을 마치고 ⌘R로 갱신하세요." : "인증 창을 열지 못했습니다."}
        }
    }
    func load(_ args:[String]=[]){
        guard !busy else{return}
        busy=true
        notice=""
        Task{
            let result=await Task.detached {
                let note = args.isEmpty ? "" : (try? query("github",args)) ?? "작업 실패 · 입력값과 저장소 상태를 확인하세요."
                return (note,(try? query("github")) ?? "GitHub 상태 조회 실패")
            }.value
            notice=result.0;update(result.1);busy=false
        }
    }
}
@MainActor final class EmailDraft:ObservableObject {
    @Published var text=""
}
struct IdentityEditor:View {
    @ObservedObject var model:GitHubModel
    @StateObject var draft=EmailDraft()
    let role:String
    var body:some View {
        HStack {
            TextField("이 저장소의 커밋 이메일",text:$draft.text).textFieldStyle(.roundedBorder)
            Button("저장"){model.load(["email",role,draft.text])}.disabled(draft.text.isEmpty)
            Button("전역값 사용"){model.load(["inherit",role]);draft.text=""}
        }.disabled(model.busy)
    }
}
struct GitHubPanel:View {
    @ObservedObject var model:GitHubModel
    var body:some View {
        Section {
            HStack(spacing:12) {
                Image(systemName:"person.crop.circle").font(.largeTitle).foregroundStyle(.tint)
                VStack(alignment:.leading,spacing:3) {
                    Text("GitHub CLI").font(.caption).foregroundStyle(.secondary)
                    Text(model.account.isEmpty ? (model.busy ? "계정 확인 중":"인증 또는 연결 확인 필요") : "@"+model.account)
                        .font(.title3.bold()).textSelection(.enabled)
                }
                Spacer()
                if model.busy { ProgressView().controlSize(.small) }
                else if !model.account.isEmpty { GitStatus(text:"인증됨",color:.teal) }
            }.padding(.vertical,4)
            HStack {
                Button(model.account.isEmpty ? "GitHub 로그인…":"다른 계정 로그인…") { model.login() }
                Button("새로고침",systemImage:"arrow.clockwise") { model.load() }
                Spacer()
                if !model.account.isEmpty {
                    Button("로그아웃…") { model.logout=true }
                        .confirmationDialog("이 Mac에서 "+model.account+" 계정을 로그아웃할까요?",isPresented:$model.logout,titleVisibility:.visible) {
                            Button("로컬 로그아웃",role:.destructive){model.load(["logout",model.account])}
                            Button("취소",role:.cancel){}
                        } message:{Text("저장된 HTTPS 인증에도 영향을 줄 수 있습니다. 서버 토큰은 취소하지 않습니다.")}
                }
            }.disabled(model.busy)
            if !model.notice.isEmpty { Text(model.notice).textSelection(.enabled) }
        }
        AccessSection(scope:"github")
        Section {
            Text("GitHub 로그인, SSH 인증과 커밋 작성자는 별개입니다. 브랜치 비교는 마지막으로 가져온 Git 기록 기준입니다.")
                .font(.callout).foregroundStyle(.secondary)
            if !model.busy && model.repositories.isEmpty {
                Text("조회된 저장소가 없습니다. 저장소 연결 탭에서 경로를 확인하세요.")
            }
        } header: { Text("저장소별 Git 상태") }
        ForEach(model.repositories) { repo in
            GitIdentityPanel(model:model,repo:repo)
        }
    }
}

private struct GitIdentityPanel:View {
    @ObservedObject var model:GitHubModel
    let repo:GitIdentity
    var body:some View {
        Section {
            HStack {
                Label(repo.name,systemImage:"folder").font(.headline)
                Spacer()
                if let count=repo.conflicts, count>0 { GitStatus(text:"충돌 \(count)개",color:.red) }
                if repo.initial { GitStatus(text:"원격 확인 필요",color:.orange) }
                else if let visibility=repo.fields["GitHub 공개 범위"] {
                    GitStatus(text:["PRIVATE":"비공개","PUBLIC":"공개","INTERNAL":"내부"][visibility] ?? visibility,
                              color:visibility=="PRIVATE" ? .teal:.secondary)
                }
            }
            HStack {
                Label(repo.fields["브랜치"] ?? "미확인",systemImage:"arrow.triangle.branch")
                    .font(.callout.monospaced()).textSelection(.enabled)
                Spacer()
                Text(repo.fields["로컬 기준"] ?? "추적 브랜치 미설정").foregroundStyle(.secondary)
            }
            DisclosureGroup("원격 및 브랜치") {
                fields(["추적 브랜치","Push 대상","미해결 충돌 파일"])
            }
            DisclosureGroup("작성자 및 Git 설정") {
                fields(["Git 작성자","커밋 이메일"])
                IdentityEditor(model:model,role:repo.id)
                fields(["pull.ff","push.default","user.useConfigOnly"])
                Button("저장소별 기본값 적용") { model.load(["protect",repo.id]) }
                Text("비어 있는 값만 설정합니다. pull.ff=only · push.default=simple · user.useConfigOnly=true").font(.caption).foregroundStyle(.secondary)
            }
            if repo.id=="maru-workbench" {
                Button(repo.initial ? "GitHub 비공개 저장소로 최초 게시…" : "비공개 main에 푸시…") { model.confirm=true }
                    .disabled(model.account.isEmpty)
                    .confirmationDialog("leejongyoung/maru-workbench의 비공개 상태를 확인한 뒤 로컬 main을 게시할까요?",isPresented:$model.confirm,titleVisibility:.visible) {
                        Button(repo.initial ? "비공개로 생성 및 게시" : "main 푸시"){model.load([repo.initial ? "publish-private":"push-private"])}
                        Button("취소",role:.cancel){}
                    }
            }
        }.disabled(model.busy)
    }
    private func fields(_ names:[String]) -> some View {
        ForEach(names,id:\.self) { name in
            LabeledContent(name) { Text(repo.fields[name] ?? "미확인").textSelection(.enabled) }
        }
    }
}
