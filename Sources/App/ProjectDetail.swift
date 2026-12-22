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
                    WBNotice(pages[selected]+" · 프로젝트를 선택하세요",symbol:icons[selected],tint:.indigo)
                    Spacer()
                    Button("취소"){m.navigate(18)}.keyboardShortcut(.cancelAction)
                }.padding(.horizontal,20).padding(.top,12)
            }
            PortfolioPanel(model:portfolio,locations:locations,selectionRoute:selected,
                           navigate:openProject,create:{m.creating=true})
        }
    }
}

struct ProjectHeader:View {
    let project:Inventory.Project
    let route:Int
    let favorite:Bool
    let toggleFavorite:()->Void
    let navigate:(Int,String?)->Void

    private func open(_ destination:Int) { navigate(destination,project.path) }
    private static let sectionLabels = ProjectSection.routes.map { id in
        id == 0 ? "개요" : id == ProjectSection.settings ? "설정" : pages[id]
    }

    private var agentButton:some View {
        Button("에이전트 실행",systemImage:"terminal"){open(7)}.help("에이전트 실행")
    }

    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            HStack(spacing:8) {
                Button("프로젝트 목록",systemImage:"chevron.left"){ navigate(18,nil) }
                    .buttonStyle(.link).help("프로젝트 목록으로 돌아가기 (⌘O)")
                Image(systemName:"chevron.right").font(.caption2).accessibilityHidden(true)
                Text(project.scope)
                Spacer()
                Button(favorite ? "즐겨찾기 해제":"즐겨찾기",systemImage:favorite ? "star.fill":"star",action:toggleFavorite)
                    .foregroundStyle(favorite ? Color.orange : Color.secondary)
                    .buttonStyle(.plain).help(favorite ? "즐겨찾기 해제":"즐겨찾기 추가")
            }.font(.callout).foregroundStyle(.secondary)
            HStack(spacing:12) {
                WBIcon("folder.fill",size:38)
                VStack(alignment:.leading,spacing:4) {
                    Text(verbatim:project.name).font(.title3.bold()).lineLimit(1).truncationMode(.middle)
                        .help(project.path).accessibilityAddTraits(.isHeader)
                    if !project.branch.isEmpty {
                        Label(project.branch,systemImage:"arrow.triangle.branch")
                            .lineLimit(1).truncationMode(.middle).help(project.branch).textSelection(.enabled)
                            .font(.callout).foregroundStyle(.secondary)
                    } else {
                        Text((project.path as NSString).abbreviatingWithTildeInPath)
                            .font(.callout).foregroundStyle(.secondary).lineLimit(1).truncationMode(.middle)
                    }
                }.frame(minWidth:140,maxWidth:.infinity,alignment:.leading)
                Button("Herdr 공간",systemImage:"rectangle.3.group"){open(WorkPage.spaces.rawValue)}
                    .labelStyle(.iconOnly).help("이 프로젝트의 Herdr 공간과 에이전트 열기")
                ViewThatFits(in:.horizontal) {
                    agentButton.fixedSize()
                    agentButton.labelStyle(.iconOnly).fixedSize()
                }
                Button("개발 시작…",systemImage:"play.fill"){open(16)}
                    .buttonStyle(.borderedProminent).controlSize(.large).fixedSize()
            }
            WorkbenchPicker(title:"프로젝트 상세",routes:ProjectSection.routes,
                            labels:Self.sectionLabels,selection:Binding(get:{route},set:open))
                .frame(maxWidth:.infinity,alignment:.leading)
        }.padding(.horizontal,20).padding(.vertical,12)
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
    var body:some View {
        ProjectHeader(project:project,route:route,favorite:portfolio.favorites.contains(project.id),
                      toggleFavorite:{ portfolio.star(project.id) },navigate:navigate)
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
                WBNotice("즐겨찾기는 목록 위에 표시됩니다. 시작 화면과 즐겨찾기는 이 Mac에만 저장되며 프로젝트 파일은 변경하지 않습니다.",symbol:"lock")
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
            if let summary {
                ProjectPulse(summary:summary,open:open)
                ForEach(summary.warnings.indices,id:\.self) { i in
                    WBNotice(summary.warnings[i],symbol:"exclamationmark.triangle",tint:.orange)
                }
            } else if !error.isEmpty {
                WBNotice(error,symbol:"exclamationmark.triangle",tint:.orange).textSelection(.enabled)
                Button("개요 다시 확인",systemImage:"arrow.clockwise"){retry += 1}
            } else {
                ProgressView(refreshing ? "프로젝트 업데이트 중" : "환경과 작업 확인 중").controlSize(.small)
            }
        } footer:{
            if summary != nil {
                Text("이 Mac의 로컬 상태입니다. 명령 수는 실행 결과가 아닙니다. GitHub 이슈·PR은 작업 및 TODO에서 조회하세요.")
            }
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
        if let pending=summary?.pending,!pending.isEmpty {
            Section {
                ForEach(pending.indices,id:\.self){i in
                    Label { Text(verbatim:pending[i]).lineLimit(2) } icon: {
                        Image(systemName:"circle").foregroundStyle(.secondary).font(.caption)
                    }
                }
            } header:{
                HStack {
                    WBSectionTitle("열린 항목",symbol:"checkmark.square")
                    Spacer()
                    Button("작업 목록 열기"){open(ProjectSection.tasks)}.buttonStyle(.link)
                }
            }
        }
        Section {
            HStack(spacing:12) {
                Text((project.path as NSString).abbreviatingWithTildeInPath)
                    .lineLimit(1).truncationMode(.middle).help(project.path).textSelection(.enabled)
                Spacer()
                Button("Finder에서 열기",systemImage:"folder"){NSWorkspace.shared.open(project.url)}.fixedSize()
            }
            if !project.stack.isEmpty {
                LabeledContent("기술 스택",value:project.stack.joined(separator:" · "))
            }
            if project.worktreeError {
                WBNotice("워크트리를 읽지 못했습니다. 저장소 권한을 확인하세요.",symbol:"exclamationmark.triangle",tint:.orange)
            }
            ForEach(project.worktrees.prefix(3)){ WorktreeRow(tree:$0) }
        } header:{
            HStack {
                WBSectionTitle("로컬 저장소",symbol:"externaldrive")
                Spacer()
                if project.worktreeError || !project.worktrees.isEmpty {
                    Button("워크트리 관리"){open(21)}.buttonStyle(.link)
                }
            }
        }
        if !project.notes.isEmpty {
            Section("런타임 선언") {
                ForEach(project.notes.indices,id:\.self){ i in Text(verbatim:project.notes[i]).font(.callout.monospaced()) }
            }
        }
        Section("검증 및 인수인계") {
            LazyVGrid(columns:[GridItem(.adaptive(minimum:144),spacing:12)],alignment:.leading,spacing:12) {
                shortcut("빌드 및 테스트",ProjectSection.tests)
                shortcut("공급망 점검",23)
                shortcut("파일 무결성",22)
                shortcut("문서 및 산출물",24)
            }.padding(.vertical,4)
        }
        ProjectGuide(open:open)
    }

    private func shortcut(_ title:String,_ route:Int) -> some View {
        Button(title,systemImage:icons[route]) { open(route) }.buttonStyle(.borderless)
    }
}
