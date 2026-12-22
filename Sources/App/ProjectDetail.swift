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
                  actions:{
                    Button("다시 확인"){portfolio.refresh()}.buttonStyle(.borderedProminent)
                    SettingsLink { Text("프로젝트 폴더 설정…") }
                    Button("목록으로 돌아가기"){m.navigate(18)}
                  }
            }
        } else {
            if selected != 18 {
                HStack {
                    Label(pages[selected]+" · 프로젝트를 선택하세요",systemImage:icons[selected]).font(.headline)
                    Spacer()
                    Button("취소"){m.navigate(18)}.keyboardShortcut(.cancelAction)
                }.padding(.horizontal,20).padding(.top,12)
            }
            PortfolioPanel(model:portfolio,locations:locations,selectionRoute:selected,
                           navigate:openProject,create:{m.creating=true})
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
    private static let sectionLabels = ProjectSection.routes.map { id in
        id == 0 ? "개요" : id == ProjectSection.settings ? "설정" : pages[id]
    }
    var body:some View {
        VStack(spacing:0) {
            HStack(spacing:10) {
                Button("목록",systemImage:"chevron.left"){ navigate(18,nil) }
                    .help("프로젝트 목록으로 돌아가기 (⌘O)")
                Text(verbatim:project.name).font(.title3.bold()).lineLimit(1).truncationMode(.middle).help(project.path)
                Text(project.scope).foregroundStyle(.secondary).font(.callout)
                Spacer()
                Button(favorite ? "즐겨찾기 해제":"즐겨찾기",systemImage:favorite ? "star.fill":"star"){portfolio.star(project.id)}
                    .labelStyle(.iconOnly).help(favorite ? "즐겨찾기 해제":"즐겨찾기 추가")
                Button("Herdr 공간",systemImage:"rectangle.3.group"){open(WorkPage.spaces.rawValue)}
                    .labelStyle(.iconOnly).help("이 프로젝트의 Herdr 공간과 에이전트 열기")
                Button("에이전트 실행",systemImage:"terminal"){open(7)}.fixedSize()
                Button("개발 시작…",systemImage:"play.fill"){open(16)}.buttonStyle(.borderedProminent)
            }.padding(.bottom,12)
            WorkbenchPicker(title:"프로젝트 상세",routes:ProjectSection.routes,
                            labels:Self.sectionLabels,selection:Binding(get:{route},set:open))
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
                Text("상단의 별표로 즐겨찾기에 추가하면 목록 위에 표시됩니다. 시작 화면과 즐겨찾기는 이 Mac에만 저장되며 프로젝트 파일은 변경하지 않습니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("환경과 문서") {
                Button("런타임 버전 및 설정 복원…"){ open(11) }
                Button("CodeGraph 및 문서 인덱스…"){ open(26) }
                Button("Finder에서 열기"){ NSWorkspace.shared.open(project.url) }
                if !project.worktrees.isEmpty {
                    Button("Sourcetree에서 열기"){openSourcetree(project.path)}
                }
            }
        }
    }
}

// Collapsible so returning users keep the overview uncluttered; the choice persists on this Mac.
private struct ProjectGuide:View {
    let open:(Int)->Void
    @AppStorage("projectGuideExpanded") private var expanded=false
    private func step(_ title:String,_ detail:String,_ route:Int) -> some View {
        LabeledContent {
            Button(pages[route],systemImage:icons[route]){open(route)}.fixedSize()
        } label:{
            Text(title)
            Text(detail)
        }
    }
    var body:some View {
        Section {
            DisclosureGroup("처음이라면 · 시작 순서",isExpanded:$expanded) {
                step("1. 환경 확인","부족한 항목은 옆의 관리 버튼에서 해결합니다.",12)
                step("2. 개발 시작","브랜치와 런타임을 확인하고 승인하면 Herdr를 엽니다.",16)
                step("3. 빌드 및 테스트","명령을 검토하고 승인한 것만 실행합니다.",ProjectSection.tests)
                Text("다른 화면에서는 상단의 ‘프로젝트로 돌아가기’ 또는 ⌘[로 돌아옵니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
    }
}

private struct ProjectOverview:View {
    let project:Inventory.Project
    let refreshing:Bool
    let open:(Int)->Void
    @ViewState private var summary:ProjectSummary?
    @ViewState private var error=""
    @ViewState private var retry = 0
    var body:some View {
        Section {
            HStack {
                if !project.branch.isEmpty {
                    Label(project.branch,systemImage:"arrow.triangle.branch").lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled).help(project.branch)
                }
                Spacer()
                if refreshing {ProgressView().controlSize(.small)}
                Button("Finder에서 열기"){NSWorkspace.shared.open(project.url)}
            }
            if !project.stack.isEmpty {Text(project.stack.joined(separator:" · ")).foregroundStyle(.secondary)}
            if let summary {
                ProjectPulse(summary:summary,open:open)
                Text("이 Mac의 로컬 상태입니다. 명령 수는 실행 결과가 아닙니다. GitHub 이슈·PR은 작업 및 TODO에서 조회하세요.")
                    .font(.caption).foregroundStyle(.secondary)
            } else if !error.isEmpty {
                Label(error,systemImage:"exclamationmark.triangle").foregroundStyle(.orange)
                Button("개요 다시 확인",systemImage:"arrow.clockwise"){retry += 1}
            } else if !refreshing {
                ProgressView("환경과 작업 확인 중").controlSize(.small)
            }
            ForEach(summary?.warnings ?? [],id:\.self){Text($0).foregroundStyle(.orange)}
        }.task(id:refreshing ? nil : retry){
            summary=nil
            error=""
            guard !refreshing else{return}
            let path=project.path
            do {
                let result=try await Task.detached {
                    try JSONDecoder().decode(ProjectSummary.self,from:queryData("project-overview",["summary",path]))
                }.value
                if !Task.isCancelled {summary=result}
            } catch { if !Task.isCancelled {summary=nil;self.error=error.localizedDescription} }
        }
        ProjectGuide(open:open)
        if let pending=summary?.pending,!pending.isEmpty {
            Section("열린 항목") {
                ForEach(pending.indices,id:\.self){i in
                    Label { Text(verbatim:pending[i]).lineLimit(2) } icon: {
                        Image(systemName:"circle").foregroundStyle(.secondary).font(.caption)
                    }
                }
                Button("작업 목록 열기"){open(ProjectSection.tasks)}.buttonStyle(.link)
            }
        }
        Section {
            LabeledContent("검증 및 인수인계") {
                Menu("도구 열기") {
                    Button("빌드 및 테스트"){open(ProjectSection.tests)}
                    Button("공급망 점검"){open(23)}
                    Button("파일 무결성"){open(22)}
                    Button("문서 및 산출물"){open(24)}
                }.fixedSize()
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
            }
        }
    }
}
