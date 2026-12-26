import SwiftUI

struct ForgeRemote: Decodable, Identifiable {
    let id, name, host, alias: String
}

struct ForgeInfo: Decodable {
    struct Repository: Decodable {
        let id, level: Int
        let name, branch, visibility: String
        let readOnly: Bool
        var permission: String {
            if readOnly { return "읽기 전용" }
            switch level {
            case 30...: return "코드 쓰기 역할"
            case 10...: return "읽기 역할"
            default: return "역할 미확인"
            }
        }
    }
    struct Tree: Decodable { let key, branch, sha, path: String }
    let host, account, base, revision, url: String
    let protected: Bool?
    let user: Int
    let source, target: Repository
    let tree: Tree
    var github: Bool { host == "github.com" }
}

struct ForgeDirection: View {
    let info: ForgeInfo
    var body: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(verbatim: "\(info.host) · \(info.account) (\(info.user)) · \(info.target.visibility)").fontWeight(.medium)
            Text(verbatim: "게시 위치 · \(info.source.name) (\(info.source.id)) : \(info.tree.branch) · \(info.source.permission)")
            Text(verbatim: "→ 검토 대상 · \(info.target.name) (\(info.target.id)) : \(info.target.branch) · \(info.target.permission)")
            Text(verbatim: "HEAD \(info.tree.sha)\n기준 \(info.base) · 보호 \(info.protected.map { $0 ? "적용" : "없음" } ?? "미확인")").font(.caption.monospaced())
        }.textSelection(.enabled)
    }
}

struct ForgeItem: Decodable, Identifiable, Equatable {
    let id, title, detail, state, url, version: String
    let number: Int
    let sha: String?
    var assets: [ForgeAsset]?
}

struct ForgePage: Decodable {
    let info: ForgeInfo
    let rows: [ForgeItem]
    let more: Bool
    let web, note: String
}

struct ForgeRequest: Encodable {
    var remote = "", path = "", section = "issues", object = "", version = "", revision = ""
    var page = 1, number = 0
    var operation = "", title = "", body = "", ticket = "", slug = ""
    var reviewed = false, close = false
    var treeSHA = "", treeKey = ""

    mutating func select(_ item: ForgeItem) {
        object = item.id; version = item.version; number = item.number
    }

    func call<T: Decodable>(_ action: String, project: String) async throws -> T {
        try await Task.detached {
            let input = String(decoding: try JSONEncoder().encode(self), as: UTF8.self)
            let args = ["forge-" + action, project] + (action == "publish" ? ["--approve"] : [])
            return try JSONDecoder().decode(T.self, from: queryData("project-tasks", args, input: input))
        }.value
    }
}

private struct ForgeLocal: Decodable { let remotes: [ForgeRemote] }

struct ForgePanel: View {
    let project: Inventory.Project
    let navigate: (Int, String?) -> Void
    @EnvironmentObject private var store: SprintStore
    @AppStorage("workspaceSourcesEnabled") private var sources = true
    @ViewState private var remotes: [ForgeRemote] = []
    @ViewState private var request = ForgeRequest()
    @ViewState private var result: ForgePage?
    @ViewState private var busy = false
    @ViewState private var message = ""
    @ViewState private var search = ""
    @ViewState private var selected: ForgeItem?
    @ViewState private var writing: ForgeSubmission?
    @ViewState private var connecting: ForgeItem?
    @ViewState private var expanded = false
    @ViewState private var intent = "이슈 해결"

    private let sections = ["issues":"이슈", "requests":"변경 요청", "rules":"기여 규칙·양식", "pipelines":"자동화", "boards":"보드", "wiki":"위키", "releases":"릴리즈", "reviews":"코드 리뷰", "checks":"검사"]

    var body: some View {
        Section {
            DisclosureGroup("GitHub · GitLab 기여", isExpanded: $expanded) {
                controls
                if let result {
                    ForgeDirection(info: result.info)
                    actions(result)
                    listing(result)
                }
                if !message.isEmpty { WBNotice(message).textSelection(.enabled) }
                if busy { ProgressView("대상과 판본 확인 중…") }
            }.disabled(busy)
        }
        .onChange(of: expanded) { if expanded && remotes.isEmpty { loadLocal() } }
        .sheet(item: $writing) { submission in
            ForgeComposer(submission: submission) { message = $0; result = nil; selected = nil }
        }
        .sheet(item: $connecting) { item in
            if let info = result?.info {
                ForgeSprintReview(store: store, baseline: store.data, project: project.path, info: info,
                                  remote: request.remote, item: item, section: request.section, navigate: navigate)
            }
        }
    }

    @ViewBuilder private var controls: some View {
        HStack {
            Picker("시작", selection: $intent) {
                ForEach(["이슈 해결", "기능 제안", "문서 수정", "리뷰 반영", "CI 복구"], id: \.self) { Text($0) }
            }
            Button("로컬 원격 다시 확인", action: loadLocal)
        }
        if remotes.isEmpty {
            Text("연결 가능한 원격이 없습니다. Git 계정에 등록한 호스트와 자격 정보 없는 원격 주소를 확인하세요.")
        } else {
            Picker("게시할 원격", selection: $request.remote) {
                ForEach(remotes) { r in Text(verbatim: "\(r.alias) · \(r.host)/\(r.name)").tag(r.id) }
            }.onChange(of: request.remote) { reset() }
            Picker("작업 워크트리", selection: $request.path) {
                ForEach(project.worktrees) { tree in Text(verbatim: "\(tree.branch) · \(tree.path)").tag(tree.path) }
            }.onChange(of: request.path) { reset() }
            Text("선택한 호스트의 로그인 계정으로 저장소와 Fork 원본을 조회합니다. 작업 브랜치는 변경 요청 게시 검토 시에만 전송합니다.").font(.callout).foregroundStyle(.secondary)
            if let remote = remotes.first(where: { $0.id == request.remote }),
               let official = URL(string: "https://" + remote.host + "/" + remote.name) {
                Link("공식 저장소에서 열기", destination: official)
            }
            HStack {
                Button("규칙·양식 조회") { load("rules") }
                Button("이슈 조회") { load("issues") }
                Button("PR·MR 조회") { load("requests") }
                Menu("운영 조회") {
                    ForEach(["pipelines", "boards", "wiki", "releases"], id: \.self) { key in
                        Button(sections[key] ?? key) { load(key) }
                    }
                }
            }.disabled(request.path.isEmpty)
        }
    }

    @ViewBuilder private func actions(_ page: ForgePage) -> some View {
        let info = page.info
        HStack {
            Text(sections[request.section] ?? "").font(.headline)
            if let web = URL(string: page.web) { Link("공식 화면", destination: web) }
            Spacer()
            if !info.target.readOnly {
                switch request.section {
                case "issues": Button("이슈 작성…") { compose("issue", page) }
                case "requests": Button(info.github ? "Draft PR 작성…" : "Draft MR 작성…") { compose("draft", page) }
                case "releases" where info.github: Button("릴리즈 초안…") { compose("release", page) }
                default: EmptyView()
                }
            }
        }
        if !page.note.isEmpty { Text(verbatim: page.note).font(.caption).foregroundStyle(.secondary) }
        DisclosureGroup("서비스별 지원 범위") {
            Text(info.github ? "GitHub REST · Projects v2 조회, 기존 태그의 릴리즈 초안, 제공된 SHA-256 검증. 보드 필드 변경·Wiki 편집은 웹 전용." : "GitLab API v4 · 프로젝트 보드 라벨 이동, Markdown Wiki 원문 비교·게시. 그룹 보드와 릴리즈 게시는 웹 전용.")
            Text("승인·병합·배포·브랜치 게시는 공식 화면에서 별도로 진행하세요. 조직 정책과 토큰 범위에 따라 작업이 제한될 수 있습니다.")
            if let url = URL(string: info.url) { Link("공식 검토 대상 열기", destination: url) }
        }
        if let selected, ["reviews", "checks"].contains(request.section) {
            Text(verbatim: selected.title)
            sprintActions(reviewSnapshot(selected, page), page)
        }
    }

    @ViewBuilder private func listing(_ page: ForgePage) -> some View {
        if !page.rows.isEmpty { TextField("현재 페이지 제목·라벨·담당·상태 검색", text: $search) }
        let rows = page.rows.filter { search.isEmpty || ($0.title + " " + $0.detail + " " + $0.state).localizedStandardContains(search) }
        ForEach(rows) { item in
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    if let url = URL(string: item.url) { Link(destination: url) { Text(verbatim: item.title) } }
                    Spacer()
                    Text(verbatim: item.state).font(.callout)
                }
                Text(verbatim: item.detail).font(.caption).textSelection(.enabled)
                if let assets = item.assets {
                    ForEach(assets, id: \.name) { ForgeRelease(asset: $0) }
                }
                HStack {
                    if ["issues", "requests"].contains(request.section) {
                        sprintActions(item, page)
                        Button("댓글…") { compose("comment", page, item) }
                        if request.section == "requests" {
                            Button("리뷰 조회") { load("reviews", item: item) }
                            Button("CI 조회") { load("checks", item: item) }
                        } else if !page.info.github { Button("보드 이동…") { compose("label", page, item) } }
                    } else if request.section == "wiki", !page.info.github {
                        Button("원문 조회·사본 편집…") { compose("wiki", page, item) }
                    } else if request.section == "pipelines", ["failure", "failed"].contains(item.state), page.info.source.id == page.info.target.id {
                        Button("실패 작업 재실행 검토…") { compose("retry", page, item) }
                    }
                }.controlSize(.small)
            }
        }
        if request.page > 1 || page.more {
            HStack {
                Button("이전 조회") { load(request.section, page: request.page - 1, item: selected) }.disabled(request.page == 1)
                Text("\(request.page)쪽")
                Button("다음 조회") { load(request.section, page: request.page + 1, item: selected) }.disabled(!page.more)
            }
        }
    }

    private func reviewSnapshot(_ item: ForgeItem, _ page: ForgePage) -> ForgeItem {
        let summary = page.rows.map { "\($0.title) · \($0.state) · \($0.detail)" }.joined(separator: "\n")
        let detail = item.detail + "\n" + (sections[request.section] ?? "") + " · \(request.page)쪽\n" + summary
        return ForgeItem(id: item.id, title: item.title, detail: detail, state: item.state, url: item.url,
                         version: item.version, number: item.number, sha: item.sha)
    }

    @ViewBuilder private func sprintActions(_ item: ForgeItem, _ page: ForgePage) -> some View {
        if sources {
            let link = ForgeMatch.source(item, project: project.path, info: page.info, section: request.section)
            let owners = link.owners(in: store.data)
            Button(owners.isEmpty ? "스프린트 연결…" : "작업·창 확인…") { connecting = item }
            if owners.count == 1, let task = owners.first {
                Button("\(task.status) · 계속하기") {
                    store.selectedSprint = task.sprintID; store.selectedTask = task.id; store.section = .schedule
                    navigate(WorkPage.sprint.rawValue, project.path)
                }
            }
        }
    }

    private func reset() { result = nil; selected = nil; message = ""; search = "" }

    private func loadLocal() {
        reset(); busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let local: ForgeLocal = try await request.call("local", project: project.path)
                remotes = local.remotes
                request.remote = remotes.first?.id ?? ""
                request.path = project.worktrees.first(where: \.primary)?.path ?? ""
            } catch { message = error.localizedDescription }
        }
    }

    private func load(_ section: String, page: Int = 1, item: ForgeItem? = nil) {
        var query = ForgeRequest(remote: request.remote, path: request.path, section: section, page: page)
        if let item { query.select(item) }
        busy = true; message = ""
        Task { @MainActor in
            defer { busy = false }
            do {
                let response: ForgePage = try await query.call("read", project: project.path)
                if let old = result?.info, old.revision != response.info.revision, item != nil || page > 1 {
                    reset(); message = "판본이 바뀌었습니다. 첫 페이지부터 다시 조회하세요."; return
                }
                query.revision = response.info.revision
                request = query; selected = item; result = response; search = ""
            } catch { reset(); message = error.localizedDescription }
        }
    }

    private func compose(_ operation: String, _ page: ForgePage, _ item: ForgeItem? = nil) {
        var query = request
        query.operation = operation
        if let item { query.select(item) }
        if operation == "wiki" { query.slug = item?.detail ?? "" }
        writing = ForgeSubmission(request: query, info: page.info, project: project.path, item: item, intent: intent)
    }
}
