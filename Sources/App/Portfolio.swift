import SwiftUI
import AppKit
import CoreServices

enum ProjectCategory {
    static let guide = "본인 소유는 개인, 조직·그룹과 공동 작업은 업무, 모든 Fork는 기여입니다. 원격 저장소에서 분류를 갱신할 수 있습니다."
    static func title(_ key: String) -> String {
        switch key {
        case "personal": "개인"
        case "si": "업무"
        case "public": "기여"
        default: key
        }
    }
}

struct Inventory: Decodable,Equatable {
    struct Worktree: Identifiable,Decodable,Equatable {
        let path, branch, commit: String
        let primary, locked, prunable: Bool
        var id: String { path }
        var directory: URL { URL(fileURLWithPath:path,isDirectory:true) }
        var summary: String {
            [primary ? "기본" : "",commit,locked ? "잠김" : "",prunable ? "경로 확인 필요" : ""]
                .filter { !$0.isEmpty }.joined(separator:" · ")
        }
    }
    struct Project: Identifiable,Decodable,Equatable {
        let worktrees: [Worktree]
        let worktreeError: Bool
        var linkedCount: Int { worktrees.lazy.filter { !$0.primary }.count }
        func matches(_ text: String) -> Bool {
            text.isEmpty || name.localizedStandardContains(text) || scope.localizedStandardContains(text) || branch.localizedStandardContains(text)
                || path.localizedStandardContains(text) || stack.contains { $0.localizedStandardContains(text) }
                || worktrees.contains { tree in
                    tree.branch.localizedStandardContains(text) || tree.commit.localizedStandardContains(text)
                        || tree.path.localizedStandardContains(text)
                }
        }
        let id, group, name, path, branch: String
        let stack, notes: [String]
        let stackKey: String?
        let attention: Bool
        var url: URL { URL(fileURLWithPath:path,isDirectory:true) }
        var storageGroup: String?
        var personalAllowed: Bool { group == "personal" && (storageGroup ?? group) == "personal" }
        var scope: String { ProjectCategory.title(group) }
    }
    let projects:[Project]
    let active:[String:String]
    let watch: InventoryWatch?
}

// Python is short-lived. Return only derived values through stdin; the next
// scan must rediscover permitted paths and validate each key before reuse.
final class PortfolioStackCache: @unchecked Sendable {
    static let shared = PortfolioStackCache()
    private struct Display: Encodable { let stack, notes: [String] }
    private let lock = NSLock()
    private var generation = 0
    private var payload = "{}"
    var input: String? { lock.withLock { payload } }

    func clear() {
        lock.withLock {
            generation += 1
            payload = "{}"
        }
    }

    func load() throws -> Inventory {
        let version = lock.withLock { generation }
        let data = try queryData("studio",["inventory"])
        let result = try JSONDecoder().decode(Inventory.self,from:data)
        var entries = [String:Display]()
        for item in result.projects {
            if let key = item.stackKey { entries[key] = Display(stack:item.stack,notes:item.notes) }
        }
        let encoded = try JSONEncoder().encode(entries)
        let next = encoded.count <= 2*1024*1024 ? String(decoding:encoded,as:UTF8.self) : "{}"
        lock.withLock { if generation == version { payload = next } }
        return result
    }
}

struct InventoryWatch: Decodable, Equatable, Sendable {
    let groups, external, markers, extensions: Set<String>
    let home: String
    private var config: String { home+"/.config/maru" }
    private var essential: String { home+"/Library/Application Support/MARU WorkBench" }
    var paths: [String] { Array(groups.union(external)) + [config,essential] }

    func relevant(_ path:String, flags:FSEventStreamEventFlags) -> Bool {
        if flags & UInt32(kFSEventStreamEventFlagMustScanSubDirs | kFSEventStreamEventFlagRootChanged) != 0 { return true }
        let structural = flags & UInt32(kFSEventStreamEventFlagItemCreated | kFSEventStreamEventFlagItemRemoved | kFSEventStreamEventFlagItemRenamed) != 0
        let directoryChanged = structural || flags & UInt32(kFSEventStreamEventFlagItemChangeOwner | kFSEventStreamEventFlagItemInodeMetaMod) != 0
        if groups.contains(path) || external.contains(path) { return directoryChanged }
        for group in groups where path.hasPrefix(group+"/") {
            let tail = path.dropFirst(group.count+1)
            guard !tail.hasPrefix(".") else { break }
            guard let separator = tail.firstIndex(of:"/") else {
                return directoryChanged && flags & UInt32(kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagItemIsSymlink) != 0
            }
            if affectsProject(tail[tail.index(after:separator)...],structural) { return true }
            break
        }
        if !external.isEmpty {
            var prefix = path[...]
            while let slash = prefix.lastIndex(of:"/") {
                prefix = prefix[..<slash]
                if external.contains(String(prefix)) { return affectsProject(path[path.index(after:slash)...],structural) }
            }
        }
        if path.hasPrefix(config+"/") {
            return path == config+"/projects.json" || path.hasPrefix(config+"/repository-groups/") || path == config+"/clones" ||
                (path.hasPrefix(config+"/clones/") && path.hasSuffix(".json"))
        }
        return path.hasPrefix(essential+"/") && path.hasSuffix(".path") && !path.dropFirst(essential.count+1).contains("/")
    }

    private func affectsProject(_ file:Substring,_ structural:Bool) -> Bool {
        if file.hasPrefix(".git/") {
            let relative = file.dropFirst(5)
            if relative.hasSuffix(".lock") { return false }
            switch relative {
            case "HEAD","config","packed-refs","refs","worktrees","reftable": return true
            default: break
            }
            if relative.hasPrefix("worktrees/") {
                return !relative.dropFirst(10).contains("/") || relative.hasSuffix("/HEAD") ||
                    relative.hasSuffix("/locked") || relative.hasSuffix("/gitdir")
            }
            return relative.hasPrefix("refs/heads/") || relative.hasPrefix("refs/remotes/") || relative.hasPrefix("reftable/")
        }
        if file == ".git" { return true }
        if file == "Sources" { return structural }
        if file.hasPrefix("Sources/") {
            // Matches portfolio.source_files: Sources and its direct child folders.
            let parts = file.dropFirst(8).split(separator:"/",omittingEmptySubsequences:false)
            guard structural, let name = parts.last, !parts[0].hasPrefix(".") else { return false }
            if parts.count == 1 { return true }
            guard parts.count == 2, let dot = name.lastIndex(of:".") else { return false }
            return extensions.contains(String(name[dot...]))
        }
        if file.contains("/") {
            guard file.hasPrefix("gradle/") || file.hasPrefix(".mvn/") else { return false }
        }
        if markers.contains(file.lowercased()) { return true }
        if !structural { return false }
        if file == "gradle" || file == "gradle/wrapper" || file == ".mvn" || file == ".mvn/wrapper" { return true }
        guard !file.contains("/"), let dot = file.lastIndex(of:".") else { return false }
        return extensions.contains(String(file[dot...]))
    }
}

private final class InventoryObserver {
    // Let the stream retain the callback context until queued events have finished.
    private final class Sink {
        let watch: InventoryWatch
        let change: @Sendable () -> Void
        init(_ watch:InventoryWatch,_ change:@escaping @Sendable () -> Void) {
            self.watch = watch
            self.change = change
        }
    }
    let watch: InventoryWatch
    private let stream: FSEventStreamRef

    init?(_ watch:InventoryWatch, change:@escaping @Sendable () -> Void) {
        self.watch = watch
        let sink = Sink(watch,change)
        var context = FSEventStreamContext(version:0,info:Unmanaged.passUnretained(sink).toOpaque(),
            retain:{ UnsafeRawPointer(Unmanaged<Sink>.fromOpaque($0!).retain().toOpaque()) },
            release:{ Unmanaged<Sink>.fromOpaque($0!).release() },copyDescription:nil)
        let options = FSEventStreamCreateFlags(kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot)
        let callback: FSEventStreamCallback = { _,info,count,paths,flags,_ in
            guard let info else { return }
            let sink = Unmanaged<Sink>.fromOpaque(info).takeUnretainedValue()
            let list = paths.assumingMemoryBound(to:UnsafePointer<CChar>.self)
            for index in 0..<count where sink.watch.relevant(String(cString:list[index]),flags:flags[index]) {
                sink.change()
                break
            }
        }
        guard let stream = withExtendedLifetime(sink, {
            FSEventStreamCreate(nil,callback,&context,watch.paths as CFArray,FSEventStreamEventId(kFSEventStreamEventIdSinceNow),0.4,options)
        }) else { return nil }
        self.stream = stream
        FSEventStreamSetDispatchQueue(stream,DispatchQueue(label:"maru.inventory.events",qos:.utility))
        guard FSEventStreamStart(stream) else { return nil }
    }

    deinit {
        FSEventStreamStop(stream)
        FSEventStreamInvalidate(stream)
        FSEventStreamRelease(stream)
    }
}

@MainActor final class Portfolio: ObservableObject {
    @Published var snapshot: Inventory? { didSet {
        invalidateOrder()
        if let watch = snapshot?.watch, observer?.watch != watch {
            observer = InventoryObserver(watch) { [weak self] in
                Task { @MainActor in self?.inventoryChanged() }
            }
        }
    } }
    @Published var recent = UserDefaults.standard.stringArray(forKey:"recentProjects") ?? [] {
        didSet { invalidateOrder() }
    }
    static let recentLimit = 5
    static func updated(_ previous:[String],_ path:String)->[String] {
        Array(([path] + previous.filter{$0 != path}).prefix(recentLimit))
    }
    func record(_ path:String) {
        guard recent.first != path else { return }
        recent = Self.updated(recent,path)
        UserDefaults.standard.set(recent,forKey:"recentProjects")
    }
    @Published var search = "" { didSet { filteredRows = nil } }
    @Published var scope = "all" { didSet { filteredRows = nil } }
    @Published var landing = UserDefaults.standard.dictionary(forKey:"projectLanding") as? [String:Int] ?? [:]
    func startPage(_ project:Inventory.Project) -> Int {
        let memory = ProjectMemory(project.path)
        if let route = memory.saved?.route { return ProjectSection.contains(route) ? route : 0 }
        return configuredPage(project)
    }
    func configuredPage(_ project:Inventory.Project) -> Int {
        guard let page=landing[project.path], ProjectSection.contains(page) else { return 0 }
        return page
    }
    func setStart(_ project:Inventory.Project,_ route:Int) {
        landing[project.path] = route == 0 ? nil : route
        UserDefaults.standard.set(landing,forKey:"projectLanding")
    }
    private var refreshPending = false
    private let reads = WBLatestGuard()
    @Published private(set) var lastChecked: Date?
    @Published private(set) var readIssue: WBReadState?

    func resetRoot() {
        reads.cancelAll()
        WorkbenchCache.shared.invalidate(command: "studio")
        snapshot = nil
        observer = nil
        lastChecked = nil
        readIssue = nil
        error = ""
    }
    // Older external projects already used absolute paths. A legacy group/name
    // has no record of its original root, so never attach it to a new inventory.
    static func favoritePaths(_ stored:[String]) -> Set<String> {
        Set(stored.lazy.filter { $0.hasPrefix("/") })
    }
    @Published var favorites = Portfolio.favoritePaths(UserDefaults.standard.stringArray(forKey:"favoriteProjects") ?? []) {
        didSet { invalidateOrder() }
    }
    enum Ordering: String, CaseIterable {
        case recent = "즐겨찾기 · 최근 사용 순"
        case name = "이름순"
        case attention = "버전 확인 우선"
    }
    @Published var ordering = Ordering.recent {
        didSet { orderedRows = nil; filteredRows = nil }
    }
    private var shortcuts: (stars: [Inventory.Project], recent: [Inventory.Project])?
    private func sidebarProjects() -> (stars: [Inventory.Project], recent: [Inventory.Project]) {
        if let shortcuts { return shortcuts }
        guard let snapshot, !favorites.isEmpty || !recent.isEmpty else { return ([], []) }
        let stars = favorites.isEmpty ? [] : snapshot.projects.filter { favorites.contains($0.path) }
        let latest = recent.prefix(Self.recentLimit).compactMap { path in
            snapshot.projects.first { $0.path == path && !favorites.contains($0.path) }
        }
        shortcuts = (stars,latest)
        return (stars,latest)
    }
    var starredProjects: [Inventory.Project] { sidebarProjects().stars }
    var recentProjects: [Inventory.Project] { sidebarProjects().recent }
    private var orderedRows: [Inventory.Project]?
    private var filteredRows: [Inventory.Project]?
    private func invalidateOrder() {
        shortcuts = nil
        orderedRows = nil
        filteredRows = nil
    }
    @Published var busy = false
    @Published var error = ""
    private func ordered() -> [Inventory.Project] {
        if let orderedRows { return orderedRows }
        let rows = (snapshot?.projects ?? []).sorted { a,b in
            switch ordering {
            case .recent:
                let star = favorites.contains(a.path)
                if star != favorites.contains(b.path) { return star }
                let left = recent.firstIndex(of:a.path) ?? Int.max
                let right = recent.firstIndex(of:b.path) ?? Int.max
                if left != right { return left < right }
            case .attention:
                if a.attention != b.attention { return a.attention }
            case .name: break
            }
            if ordering != .recent {
                let byName = a.name.localizedStandardCompare(b.name)
                if byName != .orderedSame { return byName == .orderedAscending }
            }
            return a.id.localizedStandardCompare(b.id) == .orderedAscending
        }
        orderedRows = rows
        return rows
    }
    var matches:[Inventory.Project] {
        if let filteredRows { return filteredRows }
        let query = search.trimmingCharacters(in:.whitespacesAndNewlines)
        if scope == "all" && query.isEmpty { return ordered() }
        let rows = ordered().filter { item in
            let filter = scope == "all" || scope == item.group ||
                (scope == "star" && favorites.contains(item.path)) || (scope == "check" && item.attention)
            return filter && item.matches(query)
        }
        filteredRows = rows
        return rows
    }
    func star(_ project:Inventory.Project) {
        if favorites.contains(project.path) { favorites.remove(project.path) }
        else { favorites.insert(project.path) }
        UserDefaults.standard.set(Array(favorites).sorted(),forKey:"favoriteProjects")
    }
    func retryInventory() {
        WorkbenchCache.shared.invalidateInventory()
        refresh()
    }
    private var observer: InventoryObserver?
    private var eventTask: Task<Void,Never>?
    private var dirty = false
    private var visible = false

    private func inventoryChanged() {
        WorkbenchCache.shared.invalidateInventory()
        dirty = true
        guard visible else { return }
        eventTask?.cancel()
        eventTask = Task { [weak self] in
            let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
            do { try await Task.sleep(for:.milliseconds(lowPower ? 1800 : 350)) }
            catch { return }
            guard let self, self.visible, self.dirty else { return }
            self.refresh()
        }
    }

    func listingVisible(_ value:Bool) {
        visible = value
        if value {
            if dirty { refresh() }
        } else {
            eventTask?.cancel()
        }
    }

    func refresh() {
        dirty = false
        eventTask?.cancel()
        let ticket = reads.begin(target: "inventory")
        guard !busy else { refreshPending = true; return }
        busy = true
        error = ""
        readIssue = nil
        Task {
            defer {
                busy = false
                if refreshPending { refreshPending = false; refresh() }
            }
            do {
                let result = try await Task.detached { try PortfolioStackCache.shared.load() }.value
                guard reads.accepts(ticket) else { return }
                lastChecked = Date()
                if snapshot != result { snapshot = result }
            } catch {
                guard reads.accepts(ticket) else { return }
                self.error = error.localizedDescription
                readIssue = .classify(error, fallback: self.error)
                snapshot = nil
            }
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
            } else if !focused {
                Text("⌘F").font(.caption).foregroundStyle(.secondary).accessibilityHidden(true)
            }
        }
        .buttonStyle(.plain).labelStyle(.iconOnly)
        .padding(.horizontal,8).padding(.vertical,6)
        .background(Color(nsColor:.textBackgroundColor),in:RoundedRectangle(cornerRadius:8))
        .overlay {
            RoundedRectangle(cornerRadius:8)
                .stroke(focused ? Color.accentColor : Color(nsColor:.separatorColor),lineWidth:focused ? 2 : 1)
                .allowsHitTesting(false)
        }
    }
}

private struct PortfolioSearch:View {
    @ObservedObject var model:Portfolio
    let select:(Inventory.Project)->Void
    let focusResults:(Inventory.Project)->Void
    @ViewState private var draft:String?

    private func apply() {
        if let draft, model.search != draft { model.search = draft }
        draft = nil
    }

    var body:some View {
        ProjectSearchField(prompt:"이름, 경로, 브랜치, 기술 검색",
                           text:Binding(get:{draft ?? model.search},set:{draft = $0}))
            .help("이름, 경로, 브랜치, 커밋 또는 기술로 검색 · ↓ 결과 선택 · Return 열기")
            .accessibilityHint("아래쪽 화살표로 결과를 선택하거나 Return 키로 첫 결과를 엽니다.")
            .onKeyPress(.downArrow) {
                apply()
                guard let first = model.matches.first else { return .ignored }
                focusResults(first)
                return .handled
            }
            .task(id:draft) {
                guard let draft else { return }
                if !draft.isEmpty {
                    do { try await Task.sleep(for:.milliseconds(65)) }
                    catch { return }
                }
                apply()
            }
            .onChange(of:model.search) { _,_ in draft = nil }
            .onSubmit {
                apply()
                if let item = model.matches.first { select(item) }
            }
            .onDisappear { apply() }
    }
}

struct PortfolioPanel:View {
    @ObservedObject var model:Portfolio
    @ObservedObject var locations:Locations
    let selectionRoute:Int
    let navigate:(Int,String?)->Void
    let create:()->Void
    @Environment(\.scenePhase) private var phase

    var body:some View {
        PortfolioBrowser(model:model,root:locations.current?.root,selectionRoute:selectionRoute,
                         navigate:navigate,create:create)
            .onChange(of:phase,initial:true) { _,value in model.listingVisible(value == .active) }
            .onDisappear { model.listingVisible(false) }
            .task(id:phase) { if phase == .active { await HerdrModel.shared.observe(list:true) } }
    }
}

struct PortfolioBrowser:View {
    @ObservedObject var model:Portfolio
    let root:String?
    let selectionRoute:Int
    let navigate:(Int,String?)->Void
    let create:()->Void
    @Environment(\.openSettings) private var openSettings
    @ViewState private var selectedPath:String?
    @FocusState private var resultsFocused:Bool

    private func select(_ item:Inventory.Project) {
        navigate(selectionRoute == 18 ? model.startPage(item) : selectionRoute, item.path)
    }

    private func reset() {
        model.search = ""
        model.scope = "all"
    }

    // Inventory refreshes can reorder rows while AppKit is querying the selected
    // cell. Keep the selection by project path, outside NSTableView callbacks.
    private func results(_ items:[Inventory.Project], wide:Bool) -> some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(spacing:0) {
                    ForEach(items,id:\.path) { item in
                        let selected = item.path == selectedPath
                        ProjectRow(item:item,model:model,select:select,navigate:navigate,
                                   favorite:model.favorites.contains(item.path),wide:wide)
                            .frame(minHeight:60)
                            .padding(.horizontal,8)
                            .background(selected ? Color.accentColor.opacity(resultsFocused ? 0.2 : 0.1) : .clear,
                                        in: RoundedRectangle(cornerRadius:6))
                            .accessibilityAddTraits(selected ? .isSelected : [])
                            .overlay(alignment:.bottom) { Divider().padding(.leading,40) }
                    }
                }.padding(.horizontal,8)
            }
            .focusable().focused($resultsFocused)
            .onChange(of:selectedPath) { _,path in if let path { proxy.scrollTo(path) } }
            .onKeyPress(keys:[.upArrow,.downArrow]) { key in
                guard !items.isEmpty else { return .ignored }
                let index = items.firstIndex { $0.path == selectedPath }
                let next = index.map { $0 + (key.key == .upArrow ? -1 : 1) } ?? 0
                selectedPath = items[max(0,min(next,items.count-1))].path
                return .handled
            }
            .onKeyPress(.return) {
                guard let item = items.first(where:{$0.path == selectedPath}) else { return .ignored }
                select(item)
                return .handled
            }
        }
    }

    private var scopes:some View {
        Picker("프로젝트 필터",selection:$model.scope) {
            Text("전체").tag("all")
            Text("즐겨찾기").tag("star")
            Text("개인").tag("personal")
            Text("업무").tag("si")
            Text("기여").tag("public")
            Text("버전 확인").tag("check")
        }.labelsHidden().help(ProjectCategory.guide)
    }

    var body:some View {
        let items = model.matches
        let filtered = model.scope != "all" || !model.search.isEmpty
        VStack(spacing:0) {
            VStack(spacing:12) {
                HStack(spacing:12) {
                    PortfolioSearch(model:model,select:select) { first in
                        selectedPath = first.path
                        resultsFocused = true
                    }
                    Button("새 프로젝트…",systemImage:"plus",action:create)
                        .buttonStyle(.borderedProminent).controlSize(.large).fixedSize()
                        .help("새 프로젝트 만들기 (⌘N)")
                }
                HStack(spacing:8) {
                    ViewThatFits(in:.horizontal) {
                        scopes.pickerStyle(.segmented).fixedSize()
                        scopes.pickerStyle(.menu).fixedSize()
                    }
                    Spacer(minLength:0)
                    if let snapshot = model.snapshot {
                        if let checked = model.lastChecked {
                            ViewThatFits(in: .horizontal) {
                                WBContextLine(["이 Mac"], checked: checked).fixedSize()
                                EmptyView()
                            }
                        }
                        Text(filtered ? "\(items.count) / \(snapshot.projects.count)개" : "전체 \(items.count)개")
                            .font(.callout.monospacedDigit()).foregroundStyle(.secondary).fixedSize()
                            .accessibilityLabel("전체 \(snapshot.projects.count)개 중 \(items.count)개 표시")
                    }
                    if filtered {
                        Button("초기화",systemImage:"arrow.uturn.backward",action:reset)
                            .buttonStyle(.borderless).fixedSize().help("검색 및 필터 초기화")
                    }
                }
            }.padding(.horizontal,20).padding(.vertical,16)
            Divider()
            if model.busy && items.isEmpty {
                WBStateNotice(.loading("프로젝트 불러오는 중…")).padding(20)
            } else if let issue = model.readIssue {
                VStack(alignment: .leading, spacing: 12) {
                    WBStateNotice(issue, reload: model.retryInventory)
                    Button("폴더 설정…") { openSettings() }
                }.padding(20).frame(maxWidth: .infinity, maxHeight: .infinity)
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
                    if !model.error.isEmpty {
                        Button("다시 불러오기",action:model.retryInventory).buttonStyle(.borderedProminent)
                            .keyboardShortcut(.defaultAction)
                        Button("폴더 설정…") { openSettings() }
                    } else if filtered {
                        Button("검색 및 필터 초기화",action:reset)
                    } else {
                        Button("프로젝트 폴더 선택…") { openSettings() }
                    }
                }.frame(maxWidth:.infinity,maxHeight:.infinity)
            } else {
                GeometryReader { bounds in
                    let wide = bounds.size.width >= 720
                    VStack(spacing:0) {
                        if wide {
                            HStack(spacing:12) {
                                Text("프로젝트").frame(maxWidth:.infinity,alignment:.leading)
                                Text("브랜치").frame(width:172,alignment:.leading)
                                Text("환경").frame(width:92)
                                Text("작업").frame(width:56)
                            }.font(.caption.weight(.medium)).foregroundStyle(.secondary)
                                .padding(.leading,52).padding(.trailing,16).padding(.vertical,7)
                                .background(.bar)
                        }
                        results(items,wide:wide)
                    }
                }
            }
            Divider()
            HStack {
                Button {openSettings()} label:{
                    Label(((root ?? "기본 폴더 설정") as NSString).abbreviatingWithTildeInPath,systemImage:"folder")
                         .lineLimit(1).truncationMode(.middle)
                }.buttonStyle(.plain).help("기본 프로젝트 폴더 변경")
                Spacer()
                Button("분류 관리",systemImage:"arrow.triangle.branch") {
                    navigate(WorkPage.remote.rawValue,nil)
                }.fixedSize().buttonStyle(.borderless).help(ProjectCategory.guide)
                if model.busy && !items.isEmpty {
                    ProgressView("프로젝트 업데이트 중").controlSize(.small)
                } else if model.snapshot != nil {
                    Menu {
                        Picker("정렬",selection:$model.ordering) {
                            ForEach(Portfolio.Ordering.allCases,id:\.self) { order in Text(order.rawValue).tag(order) }
                        }.pickerStyle(.inline)
                    } label: {
                        Label(model.ordering.rawValue,systemImage:"arrow.up.arrow.down")
                    }.menuStyle(.borderlessButton).fixedSize().help("프로젝트 정렬 변경")
                }
            }.font(.callout).foregroundStyle(.secondary).padding(.horizontal,20).padding(.vertical,10)
        }.background(Color(nsColor:.controlBackgroundColor))
    }
}

private struct ProjectRow:View {
    let item:Inventory.Project
    let model:Portfolio
    let select:(Inventory.Project)->Void
    let navigate:(Int,String?)->Void
    let favorite:Bool
    let wide:Bool
    @ViewState private var folderFailed = false

    @ViewBuilder var actions:some View {
        Menu("프로젝트 상세",systemImage:"folder") {
            ForEach(ProjectSection.routes,id:\.self) { route in
                Button(pages[route],systemImage:icons[route]) {navigate(route,item.path)}
            }
        }
        Divider()
        Button("개발 시작…",systemImage:"play"){navigate(16,item.path)}
        Button("Finder에서 열기",systemImage:"folder"){folderFailed = !NSWorkspace.shared.open(item.url)}
        Button("경로 복사",systemImage:"doc.on.doc"){
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(item.path,forType:.string)
        }
        if !item.worktrees.isEmpty { Button("Sourcetree에서 열기"){openSourcetree(item.path)} }
        Button(favorite ? "즐겨찾기 해제":"즐겨찾기에 추가"){model.star(item)}
        Divider()
        Button("런타임"){navigate(11,item.path)}
        if item.stack.contains(where:{ $0=="Docker" || $0=="Compose" || $0=="Kubernetes" }) {Button("컨테이너"){navigate(14,item.path)}}
        if item.personalAllowed { Button("모델 관리"){navigate(20,item.path)} }
        Button("에이전트 실행"){navigate(7,item.path)}
        Button("Herdr 공간"){navigate(WorkPage.spaces.rawValue,item.path)}
        Button("전문가 진단",systemImage:"checkmark.seal"){navigate(WorkPage.expert.rawValue,item.path)}
        Button("공급망 점검"){navigate(23,item.path)}
    }
    private var repository:some View {
        let linked = item.linkedCount
        return HStack(spacing:8) {
            if !item.branch.isEmpty {
                Label(item.branch,systemImage:"arrow.triangle.branch")
                    .lineLimit(1).truncationMode(.middle).help(item.branch)
            }
            if linked > 0 {
                Label("+\(linked)",systemImage:"square.stack.3d.up")
                    .fixedSize().help("연결된 워크트리 \(linked)개")
                    .accessibilityLabel("연결된 워크트리 \(linked)개")
            }
            if item.worktreeError {
                Image(systemName:"exclamationmark.triangle").foregroundStyle(.orange)
                    .help("워크트리 읽기 실패").accessibilityLabel("워크트리 읽기 실패")
            }
        }.font(.callout).foregroundStyle(.secondary)
    }

    var body:some View {
        HStack(spacing:12) {
            Button { model.star(item) } label:{
                Image(systemName:favorite ? "star.fill" : "star")
                    .foregroundStyle(favorite ? Color.orange : Color.secondary)
                    .frame(width:20,height:28).contentShape(Rectangle())
            }.buttonStyle(.plain).help(favorite ? "즐겨찾기 해제" : "즐겨찾기 추가")
                .accessibilityLabel(item.name + (favorite ? " 즐겨찾기 해제" : " 즐겨찾기 추가"))
            Button {select(item)} label:{
                HStack(spacing:12) {
                    WBIcon(item.group == "personal" ? "folder" : item.group == "si" ? "briefcase" : "arrow.triangle.branch",
                           tint:item.group == "personal" ? .indigo : item.group == "si" ? .teal : .blue,size:34)
                    VStack(alignment:.leading,spacing:4) {
                        Text(verbatim:item.name).font(.headline).lineLimit(1).truncationMode(.middle)
                        HStack(spacing:8) {
                            Text(item.scope).fixedSize()
                            if !item.stack.isEmpty {
                                Text(item.stack.prefix(3).joined(separator:" · ")).lineLimit(1)
                                    .help(item.stack.joined(separator:" · "))
                            }
                        }.font(.callout).foregroundStyle(.secondary)
                        if !wide { repository }
                        HerdrBadge(path:item.path)
                    }.frame(maxWidth:.infinity,alignment:.leading)
                    if wide { repository.frame(width:172,alignment:.leading) }
                }.contentShape(Rectangle())
            }.buttonStyle(.plain).help(item.path).accessibilityHint("프로젝트 열기")
            Group {
                if item.attention {
                    Button { navigate(12,item.path) } label:{
                        WBBadge("버전 확인",symbol:"exclamationmark.triangle",tint:.orange)
                    }.buttonStyle(.plain).fixedSize().help("환경 점검에서 요구 버전 확인")
                        .accessibilityLabel(item.name+" 버전 확인")
                } else if wide {
                    Text("—").foregroundStyle(.tertiary).accessibilityLabel("버전 경고 없음")
                }
            }.frame(width:wide ? 92 : nil)
            HStack(spacing:4) {
                Button { navigate(16,item.path) } label: {
                    Image(systemName:"play").frame(width:26,height:28).contentShape(Rectangle())
                }.buttonStyle(.borderless).help("개발 시작…").accessibilityLabel(item.name+" 개발 시작")
                Menu {actions} label:{
                    Label("프로젝트 작업",systemImage:"ellipsis.circle").labelStyle(.iconOnly).frame(width:26,height:28)
                }.menuStyle(.borderlessButton).menuIndicator(.hidden).fixedSize()
                    .help("프로젝트 작업").accessibilityLabel(item.name+" 작업")
            }.frame(width:56)
        }.padding(.vertical,8).contextMenu {actions}
            .alert("폴더를 열 수 없습니다",isPresented:$folderFailed) {
                Button("확인",role:.cancel) {}
            } message:{ Text("경로와 접근 권한을 확인하세요.\n\(item.path)") }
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
            WBIcon(tree.primary ? "folder.fill":"arrow.triangle.branch",tint:tree.primary ? .indigo : .secondary,size:28)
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
                    WBNotice("폴더를 열 수 없습니다. 경로와 접근 권한을 확인하세요.",symbol:"exclamationmark.triangle",tint:.orange)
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
