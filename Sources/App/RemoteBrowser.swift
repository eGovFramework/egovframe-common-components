import SwiftUI
import AppKit

private struct RemoteRow: Decodable, Identifiable {
    let id: String
    let detail, visibility, language, branch, date, sha, kind, author: String?
    let category: String?
    let fork, archived: Bool?
    let parents: [String]?
    var namespace: String { id.split(separator: "/").dropLast().joined(separator: "/") }
    var changed: String { String((date ?? "").prefix(10)) }
    var access: String {
        switch visibility {
        case "public": return "공개"
        case "internal": return "내부"
        default: return "비공개"
        }
    }
}

private struct RemoteResult: Decodable {
    var hosts: [String]?
    var rows: [RemoteRow]?
    var selection: RemoteRow?
    var folders: [RemoteRow]?
    var more: Bool?
    var error, notice, text, local, language: String?
    var category: String?

    static func fetch(_ action: String, _ fields: [String:String]) async -> Self {
        do {
            let data = try JSONEncoder().encode(fields)
            let response = try await remoteRead(action,input:String(decoding:data,as:UTF8.self))
            let result = try JSONDecoder().decode(RemoteResult.self, from:response)
            if ["repos","sync-groups","category"].contains(action) {
                WorkbenchCache.shared.invalidateInventory()
            }
            return result
        } catch is CancellationError {
            return RemoteResult()
        } catch {
            return RemoteResult(error:"원격 조회에 실패했습니다. Git 연결을 확인하세요.")
        }
    }
}

func lookupProjectCategory(_ url: String) async throws -> String {
    let result = await RemoteResult.fetch("category",["url":url])
    guard let category = result.category else {
        throw NSError(domain:"MARU",code:1,userInfo:[NSLocalizedDescriptionKey:
            (result.error ?? "분류 확인 실패") + " 주소와 로그인을 확인하거나 분류를 직접 선택하세요."])
    }
    return category
}

private struct RemotePages {
    var rows = [RemoteRow]()
    var page = 1
    var more = false
    var busy = false
    var error = ""
    var notice = ""
    var revision = 0

    mutating func begin(_ revision: Int) -> Bool {
        guard !busy else { return false }
        if self.revision != revision {
            self.revision = revision
            page = 1
            notice = ""
        }
        busy = true
        return true
    }

    mutating func accept(_ response: RemoteResult) {
        busy = false
        error = response.error ?? ""
        guard error.isEmpty else { return }
        notice = response.notice ?? ""
        if page == 1 { rows.removeAll(keepingCapacity: true) }
        var known = Set(rows.lazy.map(\.id))
        for row in response.rows ?? [] where known.insert(row.id).inserted { rows.append(row) }
        more = response.more == true
        page += 1
    }

    @ViewBuilder func footer(_ load: @escaping () -> Void) -> some View {
        if busy { ProgressView("불러오는 중…").controlSize(.small) }
        if !notice.isEmpty { Text(notice).foregroundStyle(.secondary) }
        if !error.isEmpty {
            HStack { Text(error).foregroundStyle(.orange); Button("다시 시도",action:load) }.disabled(busy)
        } else if more {
            Button("더 불러오기",action:load).disabled(busy)
        } else if rows.isEmpty && !busy { Text("표시할 항목이 없습니다.").foregroundStyle(.secondary) }
    }
}

private struct CloneRequest: Identifiable {
    let url: String
    var ref: RemoteRow?
    var category: String?
    var id: String { url }
}

private func copyRemote(_ address: String) {
    NSPasteboard.general.clearContents()
    NSPasteboard.general.setString(address, forType:.string)
}

private struct RemoteLinks: View {
    let address: String
    var body: some View {
        if let url = URL(string:address), url.scheme == "https" {
            Link(destination: url) { Label("웹에서 보기", systemImage: "arrow.up.right.square") }
                .labelStyle(.iconOnly).help("웹에서 보기 · \(address)")
                .accessibilityLabel("웹에서 보기 · \(address)")
            Button("URL 복사", systemImage: "doc.on.doc") { copyRemote(address) }
                .labelStyle(.iconOnly).help("URL 복사 · \(address)")
                .accessibilityLabel("URL 복사 · \(address)")
        }
    }
}

struct RemoteBrowser: View {
    let initialHost: String
    let accounts: () -> Void
    let openProject: (String) -> Void
    @ViewState private var hosts = [String]()
    @ViewState private var host = "github.com"
    @ViewState private var hostError = ""
    @ViewState private var clone: CloneRequest?
    @ViewState private var refresh = 0
    @ViewState private var loading = false
    @ViewState private var revision = 0

    var body: some View {
        Section {
            HStack {
                if !hosts.isEmpty {
                    Picker("호스트",selection:$host) {
                        ForEach(hosts,id:\.self) { Text($0).tag($0) }
                    }.frame(maxWidth:290)
                }
                Spacer()
                Button("Git 계정",systemImage:"person.crop.circle",action:accounts).help("Git 계정 및 로그인")
                Button("URL로 복제…",systemImage:"square.and.arrow.down") { clone = CloneRequest(url:"") }
                    .buttonStyle(.borderedProminent).fixedSize()
            }
            if loading { WBLoading("호스트 불러오는 중…") }
            if !hostError.isEmpty {
                WBRecovery(title:"원격 호스트 확인 필요",detail:hostError) { refresh += 1 }.disabled(loading)
            }
        }
        .onWorkbenchRefresh {
            if !loading && clone == nil { refresh += 1 }
        }
        .task(id:refresh) {
            loading = true
            defer { loading = false }
            let result = await RemoteResult.fetch("hosts",[:])
            guard !Task.isCancelled else { return }
            if let error = result.error, !error.isEmpty { hostError = error; return }
            let options = result.hosts ?? []
            let requested = hosts.isEmpty ? initialHost : host
            host = options.contains(requested) ? requested : (options.contains("github.com") ? "github.com" : options.first ?? "github.com")
            hosts = options
            hostError = options.isEmpty ? "Git 계정에서 호스트를 연결하세요." : ""
            revision = refresh
        }
        .sheet(item:$clone) { request in
            ClonePanel(url:request.url,branch:request.ref?.id ?? "",kind:request.ref?.kind,sha:request.ref?.sha,category:request.category,
                       refresh:{ refresh += 1 },openProject:openProject)
        }
        if hosts.contains(host) {
            RemoteCatalog(host:host,revision:revision,clone:$clone,openProject:openProject).id(host)
        }
    }
}

private struct RemoteCatalog: View {
    let host: String
    let revision: Int
    @Binding var clone: CloneRequest?
    let openProject: (String) -> Void
    @ViewState private var pages = RemotePages()
    @ViewState private var search = ""
    @ViewState private var namespace = ""
    @ViewState private var filter = "전체"
    @ViewState private var byName = false
    @ViewState private var selected: RemoteRow?
    @ViewState private var languages = [String:String]()
    @ViewState private var syncing = false
    @ViewState private var syncResult = ""

    private var filtering: Bool { !search.isEmpty || !namespace.isEmpty || filter != "전체" }

    private var owners: [String] {
        var names = Set(pages.rows.lazy.map(\.namespace))
        if !namespace.isEmpty { names.insert(namespace) }
        return names.sorted()
    }

    private var matches: [RemoteRow] {
        let found = !filtering ? pages.rows : pages.rows.filter { row in
            guard namespace.isEmpty || row.namespace == namespace else { return false }
            let language = languages[row.id] ?? row.language ?? ""
            guard search.isEmpty || row.id.localizedCaseInsensitiveContains(search)
                    || row.detail?.localizedCaseInsensitiveContains(search) == true
                    || language.localizedCaseInsensitiveContains(search) else { return false }
            switch filter {
            case "개인","업무","기여": return row.category.map(ProjectCategory.title) == filter
            case "보관": return row.archived == true
            case "전체": return true
            default: return row.access == filter
            }
        }
        return byName ? found.sorted { $0.id.localizedStandardCompare($1.id) == .orderedAscending } : found
    }

    var body: some View {
        if let selected {
            RemoteRepository(host:host,repo:selected,refresh:revision,clone:$clone,openProject:openProject,
                             back:{ self.selected = nil },language:{ languages[selected.id] = $0 })
        } else {
            let rows = matches
            Section {
                HStack {
                    TextField("저장소 검색", text:$search, prompt:Text("이름, 설명 또는 언어"))
                        .textFieldStyle(.roundedBorder)
                    if filtering {
                        Text("\(rows.count)개 일치").foregroundStyle(.secondary).fixedSize()
                        Button("필터 해제") { search = ""; namespace = ""; filter = "전체" }
                            .help("검색어와 소유자, 필터 초기화")
                    }
                }
                HStack {
                    Picker("소유자",selection:$namespace) {
                        Text("전체").tag("")
                        ForEach(owners,id:\.self) { Text($0).tag($0) }
                    }
                    Picker("필터",selection:$filter) {
                        ForEach(["전체","개인","업무","기여","공개","비공개","내부","보관"],id:\.self) { Text($0).tag($0) }
                    }
                    Picker("정렬",selection:$byName) { Text("최근 변경").tag(false); Text("이름").tag(true) }
                }
            } header: {
                HStack {
                    WBSectionTitle("저장소 \(pages.rows.count)개 불러옴",symbol:"cloud")
                    Spacer()
                    if syncing { ProgressView().controlSize(.small) }
                    Button("전체 분류 갱신",systemImage:"arrow.clockwise") {
                        syncing = true
                        syncResult = ""
                        Task {
                            defer { syncing = false }
                            let response = await RemoteResult.fetch("sync-groups",["host":host])
                            syncResult = response.error ?? response.notice ?? ""
                            if response.error == nil {
                                pages = RemotePages()
                                await load()
                            }
                        }
                    }.disabled(syncing || pages.busy).fixedSize()
                        .help("이 호스트의 전체 저장소 목록을 읽어 로컬 프로젝트 분류를 갱신합니다.")
                }
            } footer: {
                Text("모든 Fork는 기여, 본인 소유는 개인, 조직·그룹 및 공동 작업은 업무입니다. 전체 분류 갱신은 이 호스트의 모든 페이지를 조회합니다.")
                if !syncResult.isEmpty { Text(verbatim:syncResult).textSelection(.enabled) }
                if host != "github.com" { Text("GitLab 주요 언어는 저장소를 열 때 조회합니다.") }
            }
            Section {
                if rows.isEmpty && !pages.rows.isEmpty { WBNotice("불러온 목록과 일치하는 저장소가 없습니다. 검색 조건을 바꿔 보세요.",symbol:"magnifyingglass") }
                ForEach(rows) { row in
                    repositoryButton(row)
                }
                if pages.rows.isEmpty && pages.page > 1 && pages.error.isEmpty && !pages.busy && !pages.more {
                    if !pages.notice.isEmpty { WBNotice(pages.notice) }
                    WBNotice("접근 가능한 저장소가 없습니다. Git 계정의 호스트와 권한을 확인하세요.",symbol:"lock")
                } else {
                    pages.footer { Task { await load() } }
                }
            }.task(id:revision) {
                if pages.revision != revision || (pages.page == 1 && pages.error.isEmpty) { await load() }
            }
        }
    }

    private func repositoryButton(_ row: RemoteRow) -> some View {
        Button { selected = row } label: {
            HStack {
                VStack(alignment:.leading,spacing:4) {
                    HStack {
                        Text(verbatim:row.id).font(.headline).lineLimit(2).truncationMode(.middle)
                        if let category = row.category {
                            WBBadge(ProjectCategory.title(category),tint:category == "public" ? .blue : .secondary)
                        }
                        WBBadge(row.access,symbol:row.access == "공개" ? "globe" : "lock")
                    }
                    if let detail = row.detail, !detail.isEmpty { Text(verbatim:detail).lineLimit(2) }
                    Text([row.fork == true ? "Fork" : "",row.archived == true ? "보관" : "",
                          languages[row.id] ?? row.language ?? "",row.branch ?? "",row.changed]
                        .filter { !$0.isEmpty }.joined(separator:" · "))
                        .font(.callout).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName:"chevron.right").foregroundStyle(.tertiary).accessibilityHidden(true)
            }.contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityHint("저장소 탐색")
    }

    private func load() async {
        guard pages.begin(revision) else { return }
        let result = await RemoteResult.fetch("repos",["host":host,"page":String(pages.page)])
        pages.accept(result)
    }
}

private struct RemoteRepository: View {
    let host: String
    let repo: RemoteRow
    let refresh: Int
    @Binding var clone: CloneRequest?
    let openProject: (String) -> Void
    let back: () -> Void
    let language: (String) -> Void
    @ViewState private var info = RemoteResult()
    @ViewState private var tab = "tree"
    @ViewState private var ref: RemoteRow?
    @ViewState private var path = [RemoteRow]()
    @ViewState private var revision = 0
    @ViewState private var retry = 0
    @ViewState private var resolved = [Int]()
    @ViewState private var refError = ""
    @ViewState private var pathNotice = ""
    private var generation: [Int] { [refresh,retry] }
    private var resolving: Bool { resolved != generation }
    private var isTag: Bool { ref?.kind == "tag" }
    private var address: String { "https://\(host)/\(repo.id)" }
    private var branch: String { ref?.id ?? repo.branch ?? "" }
    private var gitlab: Bool { host != "github.com" }
    private var fields: [String:String] {
        ["host":host,"repo":repo.id,"ref":ref?.sha ?? branch,"path":path.map(\.id).joined(separator:"/"),
         "sha":tab == "tree" && !gitlab ? path.last?.sha ?? ref?.sha ?? "" : ""]
    }

    var body: some View {
        Section {
            HStack {
                Button("목록",systemImage:"chevron.left",action:back)
                    .keyboardShortcut("[", modifiers: .command)
                    .help("저장소 목록으로 돌아가기")
                Text(verbatim:repo.id).font(.headline).lineLimit(2).truncationMode(.middle).textSelection(.enabled)
                Spacer()
                if let url = URL(string:address) { Link("웹에서 보기",destination:url) }
                Menu("URL 복사") {
                    Button("HTTPS") { copyRemote(address + ".git") }
                    Button("SSH") { copyRemote("git@\(host):\(repo.id).git") }
                }
            }
            Text([repo.access,info.language ?? repo.language ?? "","기본 브랜치: " + (repo.branch ?? ""),repo.changed].filter { !$0.isEmpty }.joined(separator:" · "))
            if let notice = info.notice ?? info.error { Text(notice).foregroundStyle(.orange) }
            HStack {
                Label(branch.isEmpty ? "HEAD" : branch,systemImage:isTag ? "tag" : "arrow.triangle.branch")
                    .lineLimit(1).truncationMode(.middle).help((isTag ? "태그 " : "브랜치 ") + branch)
                if !resolving, refError.isEmpty, let sha = ref?.sha {
                    Text(String(sha.prefix(8))).font(.caption.monospaced()).help(sha).textSelection(.enabled)
                }
                Spacer()
                if isTag || branch != repo.branch {
                    Button("기본으로") {
                        ref = nil; path = []; tab = "tree"; retry += 1
                    }.disabled(resolving)
                }
                Button("복제하기…") { clone = CloneRequest(url:address + ".git",ref:ref,category:repo.category) }
                    .disabled(resolving || !refError.isEmpty || ref?.sha == nil)
                    .buttonStyle(.borderedProminent)
            }
            if let local = info.local, !local.isEmpty {
                HStack {
                    Text(verbatim:local).lineLimit(1).truncationMode(.middle).help(local)
                    Spacer()
                    Button("프로젝트 열기") { openProject(local) }
                    Button("Sourcetree") { openSourcetree(local) }
                }
            }
            if resolving {
                WBLoading("최신 커밋 확인 중…")
            } else if !refError.isEmpty {
                WBRecovery(title:"브랜치 또는 태그 확인 필요",detail:refError) { retry += 1 }
                Button("다른 브랜치 선택") { tab = "branches" }
            }
            Picker("내용",selection:$tab) {
                Text("파일").tag("tree"); Text("브랜치").tag("branches"); Text("태그").tag("tags")
                Text("커밋").tag("commits"); Text("이슈").tag("issues"); Text(gitlab ? "MR" : "PR").tag("pulls")
            }.pickerStyle(.segmented).labelsHidden()
            if tab == "tree" && !resolving && !pathNotice.isEmpty { WBNotice(pathNotice) }
            if tab == "tree" && !resolving && !path.isEmpty {
                HStack {
                    if path.count > 1 { Button("루트") { path = []; pathNotice = "" } }
                    Button("상위 폴더", systemImage:"arrow.up") { path.removeLast(); pathNotice = "" }
                        .keyboardShortcut(.upArrow, modifiers: .command)
                    Text(verbatim:path.map(\.id).joined(separator:"/"))
                        .lineLimit(1).truncationMode(.middle).textSelection(.enabled)
                }
            }
        }
        .task(id:generation) {
            guard resolving else { return }
            let previous = ref?.sha
            let response = await RemoteResult.fetch("resolve",["host":host,"repo":repo.id,"ref":branch,
                "kind":isTag ? "tag" : "branch","previous":previous ?? "","path":path.map(\.id).joined(separator:"/")])
            guard !Task.isCancelled else { return }
            resolved = generation
            pathNotice = ""
            guard let selection = response.selection else {
                refError = response.error ?? "원격 목록에서 브랜치나 태그를 다시 선택하세요."
                return
            }
            refError = ""
            if !gitlab && selection.sha != previous {
                path = response.folders ?? []
                pathNotice = response.notice ?? ""
            }
            ref = selection
        }
        .task(id:[refresh,revision]) {
            let result = await RemoteResult.fetch("info",["host":host,"repo":repo.id])
            guard !Task.isCancelled else { return }
            info = result
            if let name = info.language { language(name) }
        }
        .onChange(of:clone?.id) { _, next in if next == nil { revision += 1 } }
        if !resolving && (refError.isEmpty || (tab != "tree" && tab != "commits")) {
            RemoteContent(tab:tab,fields:fields,address:address,gitlab:gitlab,revision:refresh) { item in
                pathNotice = ""
                if tab == "tree" { path.append(item) }
                else { ref = item; refError = ""; path = []; tab = "tree" }
            }.id([tab,branch,ref?.kind ?? "",ref?.sha ?? "",String(refresh),String(retry)] + path.map(\.id))
        }
    }
}

private struct RemoteContent: View {
    let tab: String
    let fields: [String:String]
    let address: String
    let gitlab: Bool
    let revision: Int
    let select: (RemoteRow) -> Void
    @ViewState private var pages = RemotePages()
    @ViewState private var preview: RemoteRow?
    @ViewState private var graph = [CommitLane]()
    private var base: String { address + (gitlab ? "/-/" : "/") }

    var body: some View {
        Section {
            if tab == "tree" {
                if let readme = pages.rows.first(where:{ $0.kind == "blob" && ["readme.md","readme.markdown","readme"].contains($0.id.lowercased()) }) {
                    Button("README 미리보기",systemImage:"book") { preview = readme }
                }
                ForEach(pages.rows) { row in
                    if row.kind == "commit" {
                        Label(row.id + " · 하위 모듈",systemImage:"shippingbox")
                    } else {
                        Button(row.id,systemImage:row.kind == "tree" ? "folder" : "doc.text") {
                            if row.kind == "tree" { select(row) } else { preview = row }
                        }.buttonStyle(.link)
                    }
                }
            } else if tab == "commits" {
                VStack(alignment:.leading,spacing:0) {
                    ForEach(graph) { lane in
                        HStack {
                            lane.drawing
                            VStack(alignment:.leading) {
                                Text(verbatim:lane.row.detail ?? "").lineLimit(1)
                                Text([String(lane.id.prefix(8)),lane.row.author ?? "",lane.row.changed].joined(separator:" · "))
                                    .font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("변경 내용") { preview = lane.row }
                            RemoteLinks(address:base + "commit/" + lane.id)
                        }.frame(height:52)
                    }
                }
            } else if tab == "branches" || tab == "tags" {
                ForEach(pages.rows) { row in
                    HStack {
                        Button(row.id) { select(row) }.buttonStyle(.link)
                        Spacer()
                        Text(String((row.sha ?? "").prefix(8))).font(.callout.monospaced())
                    }
                }
            } else {
                ForEach(pages.rows) { row in
                    let route = tab == "issues" ? "issues/" : (gitlab ? "merge_requests/" : "pull/")
                    HStack {
                        VStack(alignment:.leading) {
                            Text(verbatim:"#\(row.id)  \(row.detail ?? "")")
                            Text((row.kind ?? "") + " · " + row.changed).foregroundStyle(.secondary)
                        }
                        Spacer()
                        RemoteLinks(address:base + route + row.id)
                    }
                }
            }
            pages.footer { Task { await load() } }
        }
        .task(id:revision) {
            if pages.revision != revision || (pages.page == 1 && pages.error.isEmpty) { await load() }
        }
        .sheet(item:$preview) { row in
            RemotePreview(row:row,fields:fields,diff:tab == "commits")
        }
    }

    private func load() async {
        guard pages.begin(revision) else { return }
        var request = fields
        request["page"] = String(pages.page)
        let result = await RemoteResult.fetch(tab,request)
        pages.accept(result)
        if tab == "commits" { graph = CommitLane.layout(pages.rows) }
    }
}

// Each column tracks a pending parent. Continue unrelated lines across merges.
private struct CommitLane: Identifiable {
    let row: RemoteRow
    let column, width: Int
    let connections: [(Int,Int)]
    let parents: [Int]
    let incoming: Bool
    var id: String { row.id }

    static func layout(_ rows: [RemoteRow]) -> [Self] {
        var pending = [String]()
        return rows.map { row in
            let before = pending
            let index = pending.firstIndex(of:row.id)
            let column = index ?? pending.count
            if let index { pending.remove(at:index) }
            let parents = row.parents ?? []
            for parent in parents.reversed() where !pending.contains(parent) {
                pending.insert(parent,at:column)
            }
            let positions = Dictionary(uniqueKeysWithValues:pending.enumerated().map { ($1,$0) })
            let lines = before.enumerated().compactMap { i, sha in positions[sha].map { (i,$0) } }
            return Self(row:row,column:column,width:max(before.count,pending.count,column+1),
                        connections:lines,parents:parents.compactMap { positions[$0] },incoming:index != nil)
        }
    }

    var drawing: some View {
        Canvas { context, size in
            func point(_ lane: Int, _ fraction: CGFloat) -> CGPoint {
                CGPoint(x:CGFloat(lane)*12+6,y:size.height*fraction)
            }
            var path = Path()
            for (from,to) in connections {
                path.move(to:point(from,0))
                path.addLine(to:point(to,1))
            }
            let node = point(column,0.5)
            if incoming { path.move(to:point(column,0)); path.addLine(to:node) }
            for parent in parents { path.move(to:node); path.addLine(to:point(parent,1)) }
            context.stroke(path,with:.color(.secondary),lineWidth:1.5)
            context.fill(Path(ellipseIn:CGRect(x:node.x-4,y:node.y-4,width:8,height:8)),
                         with:.color(parents.count > 1 ? .orange : .accentColor))
        }.frame(width:CGFloat(width)*12)
            .help("부모: " + (row.parents ?? []).map { String($0.prefix(8)) }.joined(separator:", "))
    }
}

private struct RemotePreview: View {
    let row: RemoteRow
    let fields: [String:String]
    let diff: Bool
    @Environment(\.dismiss) private var dismiss
    @ViewState private var page = 1
    @ViewState private var result: RemoteResult?
    @ViewState private var markdown: AttributedString?
    @ViewState private var source = false

    var body: some View {
        VStack(alignment:.leading) {
            HStack {
                Text(verbatim:row.id).font(.headline).lineLimit(1)
                Spacer()
                if markdown != nil { Toggle("원문",isOn:$source) }
                if page > 1 || result?.more == true {
                    Button("이전") { page -= 1 }.keyboardShortcut(.leftArrow, modifiers: .command)
                        .disabled(page == 1)
                    Text("\(page)페이지").monospacedDigit()
                    Button("다음") { page += 1 }.keyboardShortcut(.rightArrow, modifiers: .command)
                        .disabled(result?.more != true)
                }
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if let result {
                if let error = result.error { Text(error).foregroundStyle(.orange) }
                if let notice = result.notice, !notice.isEmpty { Text(notice).foregroundStyle(.secondary) }
                if let markdown, !source {
                    ScrollView { Text(markdown).frame(maxWidth:.infinity,alignment:.leading).textSelection(.enabled) }
                        .environment(\.openURL,OpenURLAction { _ in .discarded })
                } else if let text = result.text {
                    ScrollView([.horizontal,.vertical]) {
                        Text(verbatim:text.isEmpty ? "표시할 내용이 없습니다." : text)
                            .font(.callout.monospaced()).textSelection(.enabled).fixedSize()
                    }
                }
            } else { ProgressView() }
            Spacer(minLength:0)
        }.padding().frame(minWidth:650,idealWidth:820,minHeight:460,idealHeight:600)
        .task(id:page) {
            result = nil
            markdown = nil
            var request = fields
            request["sha"] = diff ? row.id : row.sha
            request["page"] = String(page)
            let response = await RemoteResult.fetch(diff ? "diff" : "blob",request)
            guard !Task.isCancelled else { return }
            if !diff, let text = response.text, ["md","markdown"].contains((row.id as NSString).pathExtension.lowercased()) {
                let rendered = await Task.detached { Self.render(text) }.value
                guard !Task.isCancelled else { return }
                markdown = rendered
            }
            result = response
        }
    }

    nonisolated private static func render(_ text: String) -> AttributedString? {
        guard let value = try? AttributedString(markdown:text) else { return nil }
        // Text renders inline attributes, but block boundaries need explicit spacing.
        var rendered = AttributedString()
        for (intent,range) in value.runs[\.presentationIntent] {
            var block = AttributedString(value[range])
            for item in intent?.components ?? [] {
                switch item.kind {
                case .header(let level): block.font = level == 1 ? .title : .headline
                case .codeBlock: block.font = .body.monospaced()
                case .listItem(let number):
                    let ordered = intent?.components.contains { $0.kind == .orderedList } == true
                    rendered.append(AttributedString(ordered ? "\(number). " : "• "))
                default: break
                }
            }
            rendered.append(block)
            rendered.append(AttributedString("\n\n"))
        }
        return rendered
    }
}
