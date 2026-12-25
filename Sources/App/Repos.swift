import SwiftUI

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
    func update(_ output:String) {
        let blocks=output.components(separatedBy:"\n@")
        let candidate=blocks[0].components(separatedBy:"\t").last ?? ""
        account=candidate.range(of:"^[A-Za-z0-9-]+$",options:.regularExpression) != nil ? candidate : ""
        repositories=blocks.dropFirst().compactMap(GitIdentity.init)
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
            HStack {
                Button("작성자·보호 설정 조회"){model.load()}.disabled(model.busy)
                if model.busy { ProgressView().controlSize(.small) }
                if !model.account.isEmpty { Text("GitHub · @"+model.account) }
            }
            Text("GitHub에 연결해 공개 범위와 계정을 확인합니다. 로컬 브랜치 비교는 마지막으로 가져온 기록 기준입니다.").foregroundStyle(.secondary)
            if !model.notice.isEmpty { Text(model.notice).textSelection(.enabled) }
        } header: { Text("구성 저장소 · Git 작성자 및 보호 설정") }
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
            if repo.id=="maru-workbench" && repo.initial {
                Button("GitHub 비공개 저장소로 최초 게시…") { model.confirm=true }
                    .disabled(model.account.isEmpty)
                    .confirmationDialog("leejongyoung/maru-workbench의 비공개 상태를 확인한 뒤 로컬 main을 게시할까요?",isPresented:$model.confirm,titleVisibility:.visible) {
                        Button("비공개로 생성 및 게시"){model.load(["publish-private"])}
                        Button("취소",role:.cancel){}
                    }
            } else {
                Text("푸시는 관리 → 구성 저장소에서 게시할 커밋과 남는 로컬 변경을 확인한 뒤 실행합니다.").font(.caption).foregroundStyle(.secondary)
            }
        }.disabled(model.busy)
    }
    private func fields(_ names:[String]) -> some View {
        ForEach(names,id:\.self) { name in
            LabeledContent(name) { Text(repo.fields[name] ?? "미확인").textSelection(.enabled) }
        }
    }
}
