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

    @ViewBuilder private var recoveryActions:some View {
        Button("다시 확인",action:portfolio.retryInventory)
            .buttonStyle(.borderedProminent).keyboardShortcut(.defaultAction)
        SettingsLink { Text("프로젝트 폴더 설정…") }
        Button("목록으로 돌아가기"){m.navigate(18)}.keyboardShortcut(.cancelAction)
    }

    @ViewBuilder var projectContent:some View {
        if let path=m.projectPath, ProjectSection.contains(selected) {
            if let project=portfolio.snapshot?.projects.first(where:{$0.path==path}) {
                ProjectMemoryHost(path: path) {
                    ProjectDetail(project:project,route:selected,portfolio:portfolio,agents:agents,
                                  installing:packages.busy,navigate:openProject)
                }.id(path)
            } else if portfolio.busy {
                WBLoading("프로젝트 확인 중…")
            } else {
                VStack(spacing:12) {
                    WBIcon("folder.badge.questionmark",tint:.orange,size:44)
                    Text(portfolio.error.isEmpty ? "프로젝트를 찾을 수 없습니다" : "프로젝트 목록을 읽지 못했습니다")
                        .font(.title3.bold())
                    Text(verbatim:path).font(.callout.monospaced()).lineLimit(1).truncationMode(.middle)
                        .textSelection(.enabled).help(path)
                    Text(portfolio.error.isEmpty ? "폴더의 위치와 접근 권한을 확인하세요. 이동한 프로젝트는 목록에서 다시 선택하세요." : portfolio.error)
                        .foregroundStyle(.secondary).textSelection(.enabled)
                    ViewThatFits(in:.horizontal) {
                        HStack(spacing:10) { recoveryActions }.fixedSize()
                        VStack(spacing:8) { recoveryActions }
                    }.padding(.top,6)
                }.multilineTextAlignment(.center).frame(maxWidth:420).padding(24)
                    .frame(maxWidth:.infinity,maxHeight:.infinity)
                    .background(Color(nsColor:.windowBackgroundColor))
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
    @ViewState private var documents = false
    let project:Inventory.Project
    let route:Int
    let favorite:Bool
    let toggleFavorite:()->Void
    let navigate:(Int,String?)->Void

    private func open(_ destination:Int) { navigate(destination,project.path) }
    private static let sectionLabels = ProjectSection.routes.map { id in
        id == 0 ? "개요" : id == ProjectSection.settings ? "설정" : pages[id]
    }

    @ViewBuilder private var workspaceActions:some View {
        Button("문서 작성",systemImage:"doc.badge.plus"){ documents = true }
        Button("전문가 진단",systemImage:"checkmark.seal"){open(WorkPage.expert.rawValue)}.help("이 프로젝트 진단")
        Button("Herdr 공간",systemImage:"rectangle.3.group"){open(WorkPage.spaces.rawValue)}
            .help("이 프로젝트의 Herdr 공간과 에이전트 열기")
        Button("에이전트 실행",systemImage:"terminal"){open(7)}.help("에이전트 실행")
    }

    private var startButton:some View {
        Button("개발 시작…",systemImage:"play.fill"){open(16)}
            .buttonStyle(.borderedProminent).controlSize(.large).help("개발 시작…")
    }

    private func moveSection(_ direction:MoveCommandDirection) {
        guard let index=ProjectSection.routes.firstIndex(of:route) else { return }
        switch direction {
        case .left where index > 0: open(ProjectSection.routes[index-1])
        case .right where index+1 < ProjectSection.routes.count: open(ProjectSection.routes[index+1])
        default: break
        }
    }

    var body:some View {
        VStack(alignment:.leading,spacing:8) {
            HStack(spacing:10) {
                Button("프로젝트 목록",systemImage:"chevron.left"){ navigate(18,nil) }
                    .sheet(isPresented: $documents) { AgencyDocuments(project: project) }
                    .labelStyle(.iconOnly).help("프로젝트 목록으로 돌아가기 (⌘O)")
                VStack(alignment:.leading,spacing:4) {
                    Text(verbatim:project.name).font(.title3.bold()).lineLimit(2).truncationMode(.middle)
                        .help(project.path).accessibilityAddTraits(.isHeader)
                    HStack(spacing:8) {
                        Text(project.scope).fixedSize()
                        if !project.branch.isEmpty {
                            Label(project.branch,systemImage:"arrow.triangle.branch")
                                .lineLimit(1).truncationMode(.middle).help(project.branch).textSelection(.enabled)
                        } else {
                            Text(verbatim:(project.path as NSString).abbreviatingWithTildeInPath)
                                .lineLimit(1).truncationMode(.middle).help(project.path)
                        }
                    }.font(.callout).foregroundStyle(.secondary)
                }.frame(minWidth:128,maxWidth:.infinity,alignment:.leading)
                Button(favorite ? "즐겨찾기 해제":"즐겨찾기 추가",systemImage:favorite ? "star.fill":"star",action:toggleFavorite)
                    .labelStyle(.iconOnly).foregroundStyle(favorite ? Color.orange : Color.secondary)
                    .keyboardShortcut("d").help(favorite ? "즐겨찾기 해제 (⌘D)":"즐겨찾기 추가 (⌘D)")
                ViewThatFits(in:.horizontal) {
                    HStack { workspaceActions; startButton }.fixedSize()
                    HStack { workspaceActions.labelStyle(.iconOnly); startButton }.fixedSize()
                    HStack {
                        Menu("작업 공간",systemImage:"ellipsis.circle") { workspaceActions }
                            .labelStyle(.iconOnly).help("Herdr 공간 및 에이전트 실행")
                        startButton.labelStyle(.iconOnly)
                    }.fixedSize()
                }
            }
            WorkbenchPicker(title:"프로젝트 상세",routes:ProjectSection.routes,
                            labels:Self.sectionLabels,selection:Binding(get:{route},set:open))
                .focusable().onMoveCommand(perform:moveSection)
                .accessibilityHint("왼쪽과 오른쪽 화살표로 상세 화면을 전환합니다.")
                .frame(maxWidth:.infinity,alignment:.leading)
        }.padding(.horizontal,16).padding(.vertical,10)
            .background(Color(nsColor:.windowBackgroundColor))
    }
}

private struct ProjectMemoryHost<Content: View>: View {
    @StateObject private var memory: ProjectMemory
    let content: Content

    init(path: String, @ViewBuilder content: () -> Content) {
        _memory = StateObject(wrappedValue: ProjectMemory(path))
        self.content = content()
    }

    var body: some View { content.environmentObject(memory) }
}

private struct ProjectDetail:View {
    let project:Inventory.Project
    let route:Int
    @ObservedObject var portfolio:Portfolio
    @ObservedObject var agents:Workspace
    let installing:Bool
    let navigate:(Int,String?)->Void
    @ViewState private var connected=false
    @EnvironmentObject private var memory: ProjectMemory
    private func open(_ destination:Int) { navigate(destination,project.path) }
    var body:some View {
        ProjectHeader(project:project,route:route,favorite:portfolio.favorites.contains(project.path),
                      toggleFavorite:{ portfolio.star(project) },navigate:navigate)
        Divider()
        Form {
            if route != ProjectSection.settings { ProjectHistory(memory: memory, open: open) }
            detail
        }.formStyle(.grouped).centeredLoading().id(route)
            .onChange(of: route, initial: true) { _, page in memory.record(page) }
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
                LabeledContent("프로젝트 분류",value:project.scope)
                if let storage = project.storageGroup, storage != project.group {
                    WBNotice("원격 저장소 기준 분류입니다. 기존 \(ProjectCategory.title(storage)) 폴더에 그대로 보관하며 개인 전용 권한을 추가하지 않습니다.",symbol:"folder")
                }
                LabeledContent("프로젝트 경로"){Text(verbatim:project.path).textSelection(.enabled)}
                Toggle("이 프로젝트의 마지막 화면 복원", isOn: Binding(get: { memory.enabled }, set: memory.setEnabled))
                if memory.enabled {
                    WBNotice("화면·필터와 문서 참조만 이 Mac에 저장합니다. 권한은 복원되지 않습니다. 끄면 기록도 지웁니다.", symbol: "lock")
                    Button("이 프로젝트의 복원 기록 지우기", action: memory.clear)
                }
                Picker("기본 시작 화면",selection:Binding(get:{portfolio.configuredPage(project)},set:{portfolio.setStart(project,$0)})) {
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
    @ViewState private var loading = true
    var body:some View {
        Section {
            if refreshing || loading {
                ProgressView(summary == nil ? "환경과 작업 확인 중…" : "개요 업데이트 중…")
                    .controlSize(.small)
            } else if !error.isEmpty {
                WBRecovery(title:summary == nil ? "개요를 불러오지 못했습니다" : "업데이트 실패 · 이전 개요를 표시합니다",
                           detail:error) { retry += 1 }
            }
            if let summary {
                ProjectPulse(summary:summary,open:open)
                ForEach(summary.warnings.indices,id:\.self) { i in
                    WBNotice(summary.warnings[i],symbol:"exclamationmark.triangle",tint:.orange)
                }
                if !loading && !refreshing && error.isEmpty && (summary.ready == nil || summary.tasks == nil) {
                    Button("개요 다시 확인",systemImage:"arrow.clockwise"){retry += 1}
                }
            }
        } footer:{
            if summary != nil {
                Text("이 Mac의 로컬 상태입니다. 명령 수는 실행 결과가 아닙니다. GitHub 이슈·PR은 작업 및 TODO에서 조회하세요.")
            }
        }.task(id:refreshing ? nil : retry){
            loading=true
            error=""
            guard !refreshing else{return}
            defer { if !Task.isCancelled { loading=false } }
            let path=project.path
            do {
                let result=try await Task.detached {
                    try JSONDecoder().decode(ProjectSummary.self,from:queryData("project-overview",["summary",path]))
                }.value
                if !Task.isCancelled {summary=result}
            } catch { if !Task.isCancelled {self.error=error.localizedDescription} }
        }
        ProjectWorkspaceSummary(project:project) { open(WorkPage.spaces.rawValue) }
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
