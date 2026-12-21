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
struct RepoPanel:View {
    @ObservedObject var r:Repos
    let i:Int
    var body:some View {
        let lines=r.state[i].components(separatedBy:"\n")
        let connected=lines.first=="연결됨"
        Section(i==0 ? "시스템 환경" : "AI 업무 환경"){
            HStack{
                Label(r.roles[i],systemImage:"folder.badge.gearshape").font(.headline)
                Spacer()
                if r.working[i] {ProgressView().controlSize(.small)}
                else {Text(lines.first ?? "").foregroundStyle(connected ? Color.green : Color.secondary)}
            }
            if lines.count>1 {
                LabeledContent(connected ? "로컬 폴더":"기본 경로"){Text(lines[1]).textSelection(.enabled)}
            }
            if connected && lines.count>=3 {
                LabeledContent("브랜치",value:String(lines[2].dropFirst(3)))
                if lines.count>3 {
                    DisclosureGroup("변경 항목 \(lines.count-3)개"){
                        Text(lines.dropFirst(3).joined(separator:"\n")).font(.body.monospaced()).textSelection(.enabled)
                    }
                } else {Text("로컬 변경 없음").foregroundStyle(.secondary)}
            }
            HStack{
                Button("폴더 선택…"){r.pick(i)}
                if connected {
                    Button("Finder에서 열기"){NSWorkspace.shared.open(URL(fileURLWithPath:lines[1]))}
                } else if lines.first=="연결 대기" {
                    Button("GitHub에서 복제"){r.run(i,"clone")}.buttonStyle(.borderedProminent)
                }
                Spacer()
                Button("새로고침"){r.run(i)}
            }.disabled(r.working[i])
            if !r.message[i].isEmpty {Text(r.message[i]).foregroundStyle(.orange)}
        }
    }
}

@MainActor final class GitHubModel:ObservableObject {
    @Published var output=""
    @Published var notice=""
    @Published var busy=false
    @Published var confirm=false
    @Published var logout=false
    var account:String {
        let candidate=output.components(separatedBy:"\n").first?.components(separatedBy:"\t").last ?? ""
        return candidate.range(of:"^[A-Za-z0-9-]+$",options:.regularExpression) != nil ? candidate : ""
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
            notice=result.0;output=result.1;busy=false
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
        Section("GitHub 계정"){
            if model.busy {ProgressView().controlSize(.small)}
            Text(model.output.components(separatedBy:"\n").first ?? "")
            HStack {
                Button("GitHub 로그인…"){model.login()}
                Button("로그아웃…"){model.logout=true}.disabled(model.account.isEmpty)
                    .confirmationDialog("이 Mac에서 "+model.account+" 계정을 로그아웃할까요?",isPresented:$model.logout,titleVisibility:.visible){
                        Button("로컬 로그아웃",role:.destructive){model.load(["logout",model.account])}
                        Button("취소",role:.cancel){}
                    }message:{Text("저장된 HTTPS 인증에도 영향을 줄 수 있습니다. 서버 토큰은 취소하지 않습니다.")}
                Button("새로고침"){model.load()}
            }.disabled(model.busy)
            Text("GitHub 로그인과 커밋 작성자는 별개입니다. 브랜치 차이는 마지막으로 가져온 Git 기록 기준입니다.").foregroundStyle(.secondary)
            if !model.notice.isEmpty {Text(model.notice)}
        }
        ForEach(Array(model.output.components(separatedBy:"\n@").dropFirst()),id:\.self){group in
            let lines=group.components(separatedBy:"\n")
            Section(lines[0]=="agents-workbench" ? "agent-workbench" : lines[0]){
                ForEach(Array(lines.dropFirst()),id:\.self){line in
                    let fields=line.components(separatedBy:"\t")
                    LabeledContent(fields[0]){Text(fields.last ?? "").textSelection(.enabled)}
                }
                IdentityEditor(model:model,role:lines[0])
                Button("저장소별 기본값 적용"){model.load(["protect",lines[0]])}.disabled(model.busy)
                Text("로컬에 없는 값만 설정합니다. pull.ff=only · push.default=simple · user.useConfigOnly=true").font(.caption).foregroundStyle(.secondary)
                if lines[0]=="maru-workbench" {
                    let initial=group.contains("미설정 또는 불일치")
                    Button(initial ? "GitHub 비공개 저장소로 최초 게시…" : "비공개 main에 푸시…"){model.confirm=true}.disabled(model.busy)
                    .confirmationDialog("leejongyoung/maru-workbench의 비공개 상태를 확인한 뒤 로컬 main을 게시할까요?",isPresented:$model.confirm,titleVisibility:.visible){
                        Button(initial ? "비공개로 생성 및 게시" : "main 푸시"){model.load([initial ? "publish-private":"push-private"])}
                        Button("취소",role:.cancel){}
                    }
                }
            }
        }
    }
}
