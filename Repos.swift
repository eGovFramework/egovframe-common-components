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
    let roles = ["chezmoi-dotfiles","agents-workbench"]
    @Published var state = ["",""]
    @Published var message = ["",""]
    @Published var working = [false,false]
    func run(_ i:Int,_ action:String="show",_ path:String="") {
        guard !working[i] else{return}
        working[i]=true
        let role=roles[i]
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
