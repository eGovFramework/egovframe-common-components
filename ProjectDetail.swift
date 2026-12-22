import SwiftUI
import AppKit

// The Studio IDs remain addressable by keyboard, but resolve within a project.
enum ProjectSection {
    static let tasks = EnvironmentTab.start + EnvironmentTab.items.count
    static let tests = tasks + 1
    static let settings = tasks + 2
    static let routes = [0,21,tasks,12,tests,22,24,settings]
    static func contains(_ route:Int) -> Bool { routes.contains(route) }
}

extension Board {
    func openProject(_ route:Int,_ path:String?) {
        if let path { portfolio.record(path) }
        m.navigate(route,path:path)
    }

    @ViewBuilder var projectContent:some View {
        if let path=m.projectPath, ProjectSection.contains(selected) {
            if let project=portfolio.snapshot?.projects.first(where:{$0.path==path}) {
                ProjectDetail(project:project,route:selected,portfolio:portfolio,agents:agents,
                              installing:packages.busy,navigate:openProject).id(path)
            } else if portfolio.busy {
                ProgressView("프로젝트 확인 중").frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                ContentUnavailableView {
                    Label("프로젝트를 찾을 수 없습니다",systemImage:"folder.badge.questionmark")
                } description:{ Text(portfolio.error.isEmpty ? "프로젝트 폴더가 이동했거나 접근할 수 없습니다.":portfolio.error) }
                  actions:{ Button("목록으로 돌아가기"){m.navigate(18)} }
            }
        } else {
            if selected != 18 {
                HStack {
                    Label(pages[selected]+" · 프로젝트를 선택하세요",systemImage:icons[selected]).font(.headline)
                    Spacer()
                    Button("취소"){m.navigate(18)}
                }.padding(.horizontal,20).padding(.top,12)
            }
            PortfolioPanel(model:portfolio,locations:locations,navigate:{ route,path in
                openProject(selected != 18 && ProjectSection.contains(route) ? selected:route,path)
            },create:{m.creating=true})
        }
    }
}

private struct ProjectDetail:View {
    let project:Inventory.Project
    let route:Int
    @ObservedObject var portfolio:Portfolio
    @ObservedObject var agents:Workspace
    let installing:Bool
    let navigate:(Int,String?)->Void
    @ViewState private var connected=false
    private func open(_ destination:Int) { navigate(destination,project.path) }
    private var favorite:Bool { portfolio.favorites.contains(project.id) }
    private var selector:some View {
        HStack(spacing:2) {
            ForEach(ProjectSection.routes,id:\.self) { id in
                Button {open(id)} label:{
                    Text(id == 0 ? "개요":id == ProjectSection.settings ? "설정":pages[id])
                        .font(.callout.weight(id == route ? .semibold:.regular))
                        .lineLimit(1).padding(.horizontal,8).padding(.vertical,5)
                        .background(id == route ? Color.accentColor.opacity(0.18):.clear,in:RoundedRectangle(cornerRadius:6))
                        .contentShape(Rectangle())
                }.buttonStyle(.plain).accessibilityAddTraits(id == route ? .isSelected:[])
            }
        }
    }
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:10) {
                Button("목록",systemImage:"chevron.left"){ navigate(18,nil) }
                Text(verbatim:project.name).font(.title3.bold()).lineLimit(1).truncationMode(.middle).help(project.path)
                Text(project.scope).foregroundStyle(.secondary).font(.callout)
                Spacer()
                Button(favorite ? "즐겨찾기 해제":"즐겨찾기",systemImage:favorite ? "star.fill":"star"){portfolio.star(project.id)}
                    .labelStyle(.iconOnly).help(favorite ? "즐겨찾기 해제":"즐겨찾기 추가")
                Button("에이전트 실행",systemImage:"terminal"){open(7)}
                Button("개발 시작…",systemImage:"play.fill"){open(16)}.buttonStyle(.borderedProminent)
            }.padding(.bottom,12)
            ViewThatFits(in:.horizontal) {
                selector.fixedSize(horizontal:true,vertical:false)
                HStack {
                    Label(pages[route],systemImage:icons[route]).font(.headline)
                    Spacer()
                    Picker("프로젝트 상세",selection:Binding(get:{route},set:open)) {
                        ForEach(ProjectSection.routes,id:\.self) { id in Text(pages[id]).tag(id) }
                    }.labelsHidden().pickerStyle(.menu)
                }
            }.frame(maxWidth:.infinity,alignment:.leading)
        }.padding(.horizontal,20).padding(.vertical,12)
        Divider()
        Form { detail }.formStyle(.grouped).id(route)
    }
    @ViewBuilder private var detail:some View {
        switch route {
        case 0: ProjectOverview(project:project,refreshing:portfolio.busy,open:open)
        case 21: ProjectTrees(project:project,navigate:navigate)
        case ProjectSection.tasks:
            ProjectTasks(project:project,navigate:navigate)
                .task(id:project.path) {
                    let path=project.path
                    connected = (try? await Task.detached {try query("project-overview",["linked",path])}.value) == "true"
                }
            if connected { TaskPanel(w:agents).disabled(installing) }
        case 12: ProjectChecks(project:project,navigate:navigate)
        case ProjectSection.tests: ProjectTests(project:project,navigate:navigate)
        case 22: ProjectIntegrity(project:project,navigate:navigate)
        case 24: ProjectDocs(project:project,navigate:navigate)
        default:
            Section("이 Mac의 프로젝트 설정") {
                LabeledContent("업무 영역",value:project.scope)
                LabeledContent("프로젝트 경로"){Text(verbatim:project.path).textSelection(.enabled)}
                Picker("프로젝트를 열 때",selection:Binding(get:{portfolio.startPage(project)},set:{portfolio.setStart(project,$0)})) {
                    ForEach(ProjectSection.routes.filter{$0 != ProjectSection.settings},id:\.self) {Text(pages[$0]).tag($0)}
                }
                Toggle("목록 상단에 고정",isOn:Binding(get:{favorite},set:{if $0 != favorite {portfolio.star(project.id)}}))
                Text("시작 화면과 즐겨찾기는 이 Mac에만 저장됩니다. 프로젝트 파일을 변경하지 않습니다.").foregroundStyle(.secondary)
            }
            Section("환경과 문서") {
                Button("런타임 버전 및 설정 복원…"){ open(11) }
                Button("CodeGraph 및 문서 인덱스…"){ open(26) }
                Button("산출물 기준 및 문서 관리…"){ open(24) }
                Button("Finder에서 열기"){ NSWorkspace.shared.open(project.url) }
                if !project.worktrees.isEmpty {
                    Button("Sourcetree에서 열기"){openSourcetree(project.path)}
                }
            }
        }
    }
}

private struct ProjectSummary:Decodable {
    let tasks,todos,ready,required:Int?
    let pending:[String]?
    let warnings:[String]
    var progress:String {
        guard let ready, let required else {return "미확인"}
        return required > 0 ? "\(ready) / \(required)":"해당 없음"
    }
}

private struct ProjectOverview:View {
    let project:Inventory.Project
    let refreshing:Bool
    let open:(Int)->Void
    @ViewState private var summary:ProjectSummary?
    @ViewState private var error=""
    private func tile(_ title:String,_ id:Int,_ value:String?) -> some View {
        Button {open(id)} label:{
            VStack(alignment:.leading,spacing:8) {
                Label(title,systemImage:icons[id]).foregroundStyle(.secondary).font(.callout)
                Text(value ?? (summary == nil && error.isEmpty ? "…":"미확인")).font(.title2.bold()).monospacedDigit()
            }.frame(maxWidth:.infinity,alignment:.leading).padding(12)
             .background(Color.accentColor.opacity(0.07),in:RoundedRectangle(cornerRadius:10))
        }.buttonStyle(.plain)
    }
    var body:some View {
        Section {
            HStack {
                Label(project.branch,systemImage:"arrow.triangle.branch").textSelection(.enabled)
                Spacer()
                if refreshing {ProgressView().controlSize(.small)}
                Button("Finder에서 열기"){NSWorkspace.shared.open(project.url)}
            }
            if !project.stack.isEmpty {Text(project.stack.joined(separator:" · ")).foregroundStyle(.secondary)}
            LazyVGrid(columns:[GridItem(.adaptive(minimum:125),spacing:10)],spacing:10) {
                tile("워크트리",21,project.worktreeError ? "미확인":"\(project.worktrees.count)개")
                tile("열린 작업",ProjectSection.tasks,summary?.tasks.map{"\($0)개"})
                tile("남은 TODO",ProjectSection.tasks,summary?.todos.map{"\($0)개"})
                tile("필수 환경",12,summary?.progress)
            }
            Text("이 Mac에서 확인한 항목입니다. 원격 이슈와 PR은 작업 및 TODO에서 별도로 조회합니다.").font(.caption).foregroundStyle(.secondary)
            if !error.isEmpty {Label(error,systemImage:"exclamationmark.triangle").foregroundStyle(.orange)}
            ForEach(summary?.warnings ?? [],id:\.self){Text($0).foregroundStyle(.orange)}
        }.task(id:refreshing){
            guard !refreshing else{return}
            error=""
            let path=project.path
            do {
                let result=try await Task.detached {
                    try JSONDecoder().decode(ProjectSummary.self,from:Data(query("project-overview",["summary",path]).utf8))
                }.value
                if !Task.isCancelled {summary=result}
            } catch { if !Task.isCancelled {summary=nil;self.error=error.localizedDescription} }
        }
        if let pending=summary?.pending,!pending.isEmpty {
            Section("열린 항목") {
                ForEach(pending.indices,id:\.self){i in Text(verbatim:pending[i]).lineLimit(2)}
                Button("작업 및 TODO 모두 보기"){open(ProjectSection.tasks)}
            }
        }
        Section("검증 및 인수인계") {
            HStack {
                Button("빌드 및 테스트"){open(ProjectSection.tests)}
                Button("공급망 점검"){open(23)}
                Button("파일 무결성"){open(22)}
                Button("문서 및 산출물"){open(24)}
            }
        }
        if project.worktreeError || !project.worktrees.isEmpty {
            Section("Git 워크트리") {
                if project.worktreeError {Label("워크트리를 읽지 못했습니다. 저장소 권한을 확인하세요.",systemImage:"exclamationmark.triangle").foregroundStyle(.orange)}
                ForEach(project.worktrees.prefix(3)){ WorktreeRow(tree:$0) }
                Button("워크트리 관리"){open(21)}
            }
        }
        if !project.notes.isEmpty {
            Section("런타임 선언") {
                ForEach(project.notes.indices,id:\.self){ i in Text(verbatim:project.notes[i]).font(.callout.monospaced()) }
                Button("환경 점검"){open(12)}
            }
        }
    }
}
