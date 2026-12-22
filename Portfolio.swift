import SwiftUI
import AppKit

struct Inventory: Decodable {
    struct Worktree: Identifiable,Decodable {
        let path, branch, commit: String
        let primary, locked, prunable: Bool
        var id: String { path }
        var directory: URL { URL(fileURLWithPath:path,isDirectory:true) }
        var summary: String {
            [primary ? "기본" : "",commit,locked ? "잠김" : "",prunable ? "경로 확인 필요" : ""]
                .filter { !$0.isEmpty }.joined(separator:" · ")
        }
    }
    struct Project: Identifiable,Decodable {
        let worktrees: [Worktree]
        let worktreeError: Bool
        var linkedCount: Int { worktrees.lazy.filter { !$0.primary }.count }
        func matches(_ text: String) -> Bool {
            text.isEmpty || name.localizedStandardContains(text) || branch.localizedStandardContains(text)
                || path.localizedStandardContains(text) || stack.contains { $0.localizedStandardContains(text) }
                || worktrees.contains { tree in
                    tree.branch.localizedStandardContains(text) || tree.commit.localizedStandardContains(text)
                        || tree.path.localizedStandardContains(text)
                }
        }
        let id, group, name, path, branch: String
        let stack, notes: [String]
        let attention: Bool
        var url: URL { URL(fileURLWithPath:path,isDirectory:true) }
        var scope: String { ["personal":"개인","si":"SI","public":"공공기관"][group] ?? group }
    }
    let projects:[Project]
    let active:[String:String]
}

@MainActor final class Portfolio: ObservableObject {
    @Published var snapshot: Inventory?
    @Published var recent = UserDefaults.standard.stringArray(forKey:"recentProjects") ?? []
    static func updated(_ previous:[String],_ path:String)->[String] {
        Array(([path] + previous.filter{$0 != path}).prefix(3))
    }
    func record(_ path:String) {
        recent = Self.updated(recent,path)
        UserDefaults.standard.set(recent,forKey:"recentProjects")
    }
    @Published var search = ""
    @Published var scope = "all"
    @Published var landing = UserDefaults.standard.dictionary(forKey:"projectLanding") as? [String:Int] ?? [:]
    func startPage(_ project:Inventory.Project) -> Int {
        guard let page=landing[project.path], ProjectSection.contains(page) else { return 0 }
        return page
    }
    func setStart(_ project:Inventory.Project,_ route:Int) {
        landing[project.path] = route == 0 ? nil : route
        UserDefaults.standard.set(landing,forKey:"projectLanding")
    }
    private var refreshPending = false
    @Published var favorites = Set(UserDefaults.standard.stringArray(forKey:"favoriteProjects") ?? [])
    @Published var busy = false
    @Published var error = ""
    var matches:[Inventory.Project] {
        let query = search.trimmingCharacters(in:.whitespacesAndNewlines)
        let rows = (snapshot?.projects ?? []).filter { item in
            let filter = scope == "all" || scope == item.group ||
                (scope == "star" && favorites.contains(item.id)) || (scope == "check" && item.attention)
            return filter && item.matches(query)
        }
        return rows.sorted { a,b in
            if favorites.contains(a.id) != favorites.contains(b.id) { return favorites.contains(a.id) }
            let left = recent.firstIndex(of:a.path) ?? Int.max
            let right = recent.firstIndex(of:b.path) ?? Int.max
            if left != right {return left < right}
            return a.id.localizedStandardCompare(b.id) == .orderedAscending
        }
    }
    func star(_ id:String) {
        if !favorites.insert(id).inserted { favorites.remove(id) }
        UserDefaults.standard.set(Array(favorites).sorted(),forKey:"favoriteProjects")
    }
    func refresh() {
        guard !busy else { refreshPending = true; return }
        busy = true
        error = ""
        Task {
            defer {
                busy = false
                if refreshPending { refreshPending = false; refresh() }
            }
            do {
                snapshot = try await Task.detached {
                    try JSONDecoder().decode(Inventory.self,from:Data(query("studio",["inventory"]).utf8))
                }.value
            } catch { self.error = error.localizedDescription; snapshot = nil }
        }
    }
}

struct ProjectSearchField: View {
    let prompt: String
    @Binding var text: String
    @FocusState private var focused: Bool

    var body: some View {
        HStack(spacing:6) {
            Button("검색",systemImage:"magnifyingglass") { focused = true }
                .keyboardShortcut("f").help("검색 (⌘F)")
            TextField(prompt,text:$text).textFieldStyle(.plain).focused($focused)
                .onExitCommand {
                    if text.isEmpty { focused = false } else { text = "" }
                }
            if !text.isEmpty {
                Button("검색어 지우기",systemImage:"xmark.circle.fill") {
                    text = ""
                    focused = true
                }.help("검색어 지우기")
            }
        }
        .buttonStyle(.plain).labelStyle(.iconOnly)
        .padding(.horizontal,8).padding(.vertical,6)
        .background(.quaternary,in:RoundedRectangle(cornerRadius:7))
        .overlay {
            if focused { RoundedRectangle(cornerRadius:7).stroke(Color.accentColor,lineWidth:2) }
        }
    }
}

struct PortfolioPanel:View {
    @ObservedObject var model:Portfolio
    @ObservedObject var locations:Locations
    let navigate:(Int,String?)->Void
    let create:()->Void
    @Environment(\.openSettings) private var openSettings

    var body:some View {
        let items=model.matches
        let filtered = model.scope != "all" || !model.search.isEmpty
        VStack(spacing:0) {
            HStack(spacing:12) {
                ProjectSearchField(prompt:"프로젝트, 경로, 브랜치 또는 기술 검색",text:$model.search)
                    .onSubmit {
                        if let item=items.first { navigate(model.startPage(item),item.path) }
                    }
                Picker("필터",selection:$model.scope) {
                    Text("전체").tag("all")
                    Text("즐겨찾기").tag("star")
                    Divider()
                    Text("개인").tag("personal")
                    Text("SI").tag("si")
                    Text("공공기관").tag("public")
                    Text("버전 확인").tag("check")
                }.labelsHidden().fixedSize().help("프로젝트 필터")
                Button("새 프로젝트…",systemImage:"plus",action:create).buttonStyle(.borderedProminent)
            }.padding(.horizontal,20).padding(.vertical,12)
            Divider()
            if model.busy && items.isEmpty {
                ProgressView("프로젝트 불러오는 중").frame(maxWidth:.infinity,maxHeight:.infinity)
            } else if items.isEmpty {
                ContentUnavailableView {
                    if !model.error.isEmpty {
                        Label("프로젝트를 불러올 수 없습니다",systemImage:"folder.badge.questionmark")
                    } else if filtered {
                        Label("검색 결과 없음",systemImage:"magnifyingglass")
                    } else {
                        Label("프로젝트 없음",systemImage:"folder")
                    }
                } description:{
                    Text(!model.error.isEmpty ? model.error : filtered ? "검색어나 필터를 변경해 보세요." : "프로젝트를 만들거나 기존 프로젝트가 있는 상위 폴더를 지정하세요.")
                } actions:{
                    if model.error.isEmpty && filtered {
                        Button("검색 및 필터 초기화"){model.search="";model.scope="all"}
                    }
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                List(items) { item in
                    ProjectRow(item:item,model:model,navigate:navigate)
                }.listStyle(.inset).environment(\.defaultMinListRowHeight,56)
            }
            Divider()
            HStack {
                Button {openSettings()} label:{
                    Label(((locations.current?.root ?? "기본 폴더 설정") as NSString).abbreviatingWithTildeInPath,systemImage:"folder")
                         .lineLimit(1).truncationMode(.middle)
                }.buttonStyle(.plain).help("기본 프로젝트 폴더 변경")
                Spacer()
                if model.busy && !items.isEmpty {ProgressView("프로젝트 업데이트 중").controlSize(.small)}
                if let snapshot=model.snapshot {
                    Text(filtered ? "전체 \(snapshot.projects.count)개 중 \(items.count)개" : "프로젝트 \(items.count)개").monospacedDigit().fixedSize()
                }
            }.font(.callout).foregroundStyle(.secondary).padding(.horizontal,20).padding(.vertical,10)
        }
    }
}

private struct ProjectRow:View {
    let item:Inventory.Project
    @ObservedObject var model:Portfolio
    let navigate:(Int,String?)->Void
    var favorite:Bool {model.favorites.contains(item.id)}
    @ViewBuilder var actions:some View {
        Menu("프로젝트 상세",systemImage:"folder") {
            ForEach(ProjectSection.routes,id:\.self) { route in
                Button(pages[route],systemImage:icons[route]) {navigate(route,item.path)}
            }
        }
        Divider()
        Button("개발 시작…"){navigate(16,item.path)}
        Button("Finder에서 열기"){NSWorkspace.shared.open(item.url)}
        if !item.worktrees.isEmpty { Button("Sourcetree에서 열기"){openSourcetree(item.path)} }
        Button(favorite ? "즐겨찾기 해제":"즐겨찾기에 추가"){model.star(item.id)}
        Divider()
        Button("런타임"){navigate(11,item.path)}
        if !Set(item.stack).isDisjoint(with:["Docker","Compose","Kubernetes"]) {Button("컨테이너"){navigate(14,item.path)}}
        if item.group=="personal" { Button("로컬 AI"){navigate(20,item.path)} }
        Button("에이전트 실행"){navigate(7,item.path)}
        Button("공급망 점검"){navigate(23,item.path)}
    }
    var body:some View {
        let linkedCount = item.linkedCount
        HStack(spacing:12) {
            Button {navigate(model.startPage(item),item.path)} label:{
                HStack(spacing:12) {
                    Image(systemName:"folder")
                        .font(.title2).foregroundStyle(Color.accentColor).frame(width:28)
                        .accessibilityHidden(true)
                    VStack(alignment:.leading,spacing:4) {
                        HStack(spacing:6) {
                            Text(item.name).font(.headline).lineLimit(1).truncationMode(.middle)
                            if favorite {Image(systemName:"star.fill").foregroundStyle(.orange).font(.caption).accessibilityLabel("즐겨찾기")}
                            if item.attention {Image(systemName:"exclamationmark.triangle").foregroundStyle(.orange).accessibilityLabel("버전 확인 필요")}
                        }
                        HStack(spacing:8) {
                            Text(([item.scope]+item.stack.prefix(3)).joined(separator:" · ")).lineLimit(1)
                            if linkedCount > 0 {
                                Label("워크트리 +\(linkedCount)",systemImage:"square.stack.3d.up")
                                    .fixedSize().help("기본 폴더 외에 연결된 워크트리")
                            }
                        }.foregroundStyle(.secondary).font(.callout)
                    }
                    Spacer()
                    if !item.branch.isEmpty {
                        Label(item.branch,systemImage:"arrow.triangle.branch").font(.callout).foregroundStyle(.secondary)
                            .lineLimit(1).truncationMode(.middle).frame(maxWidth:170,alignment:.trailing).help(item.branch)
                    }
                    Image(systemName:"chevron.right")
                        .font(.caption).foregroundStyle(.tertiary).accessibilityHidden(true)
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(item.path)
            Menu {actions} label:{Label("프로젝트 작업",systemImage:"ellipsis.circle")}
                .labelStyle(.iconOnly).menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                .help("프로젝트 작업").accessibilityLabel(item.name+" 작업")
        }.padding(.vertical,8).contextMenu {actions}
    }
}

private final class WorktreeFeedback: ObservableObject {
    @Published var failed = false
}

struct WorktreeRow: View {
    let tree: Inventory.Worktree
    @StateObject private var feedback = WorktreeFeedback()

    private func openFolder() {
        let folder = tree.directory
        guard let info = try? folder.resourceValues(forKeys:[.isDirectoryKey,.isPackageKey,.isSymbolicLinkKey]),
              info.isDirectory == true, info.isPackage != true, info.isSymbolicLink != true,
              FileManager.default.fileExists(atPath:folder.appendingPathComponent(".git").path)
        else { feedback.failed = true; return }
        feedback.failed = !NSWorkspace.shared.open(folder)
    }

    var body: some View {
        HStack(spacing:10) {
            Image(systemName:tree.primary ? "folder.fill":"arrow.triangle.branch")
                .foregroundStyle(tree.primary ? Color.accentColor : Color.secondary)
            VStack(alignment:.leading,spacing:3) {
                HStack {
                    Text(tree.branch).lineLimit(1).truncationMode(.middle).help(tree.branch)
                    Text(tree.summary).font(.caption.monospacedDigit())
                        .foregroundStyle(tree.prunable ? Color.orange : Color.secondary)
                }
                Text((tree.path as NSString).abbreviatingWithTildeInPath)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    .truncationMode(.middle).help(tree.path).textSelection(.enabled)
                if feedback.failed {
                    Text("폴더를 열 수 없습니다. 경로와 접근 권한을 확인하세요.").foregroundStyle(.orange).font(.caption)
                }
            }
            Spacer(minLength:2)
            Button("경로 복사",systemImage:"doc.on.doc") {
                NSPasteboard.general.clearContents()
                NSPasteboard.general.setString(tree.path,forType:.string)
            }.help("경로 복사").accessibilityLabel(tree.branch+" 경로 복사")
            Button("Finder에서 열기",systemImage:"folder",action:openFolder)
                .disabled(tree.prunable).help("Finder에서 열기").accessibilityLabel(tree.branch+" 폴더 열기")
        }.buttonStyle(.borderless).labelStyle(.iconOnly).padding(.vertical,3)
    }
}
