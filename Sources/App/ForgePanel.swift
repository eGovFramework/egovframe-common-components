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

struct ForgeOption: Decodable, Identifiable, Equatable {
    let id, name: String
}

struct ForgeItem: Decodable, Identifiable, Equatable {
    let id, title, detail, state, url, version: String
    let number: Int
    let sha: String?
    var assets: [ForgeAsset]?
    var content, subject, author: String?
    var reply, resolve, editable: Bool?
    var options: [ForgeOption]?
}

struct ForgePage: Decodable {
    let info: ForgeInfo
    let rows: [ForgeItem]
    let more: Bool
    let web, note: String
    var parent: ForgeItem?
    var cursor: String?
}

struct ForgeRequest: Encodable {
    var remote = "", path = "", section = "issues", object = "", version = "", revision = ""
    var page = 1, number = 0
    var operation = "", title = "", body = "", ticket = "", slug = ""
    var reviewed = false, close = false
    var treeSHA = "", treeKey = ""
    var thread = "", threadVersion = "", cursor = ""
    var field = "", fieldVersion = ""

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
    var resume: ForgeResume?
    @EnvironmentObject private var store: SprintStore
    @AppStorage("workspaceSourcesEnabled") private var sources = true
    @ViewState private var remotes: [ForgeRemote] = []
    @ViewState private var request = ForgeRequest()
    @ViewState private var result: ForgePage?
    @ViewState private var busy = false
    @ViewState private var message = ""
    @ViewState private var search = ""
    @ViewState private var selected: ForgeItem?
    @ViewState private var cursors: [String] = []
    @ViewState private var writing: ForgeSubmission?
    @ViewState private var connecting: ForgeItem?
    @ViewState private var expanded = false
    @ViewState private var intent = "이슈 해결"

    private let sections = ["issues":"이슈", "requests":"변경 요청", "rules":"기여 규칙·양식", "pipelines":"자동화",
                            "boards":"보드", "wiki":"위키", "releases":"릴리즈", "reviews":"코드 리뷰", "checks":"검사",
                            "threads":"리뷰 스레드", "issueDetail":"이슈와 댓글", "requestDetail":"변경 요청과 댓글",
                            "statuses":"커밋 상태", "jobs":"실행 작업·단계", "projectFields":"이슈의 프로젝트 필드"]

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
        .onAppear { if resume != nil { expanded = true } }
        .onChange(of: expanded) { if expanded && remotes.isEmpty { loadLocal() } }
        .sheet(item: $writing) { submission in
            ForgeComposer(submission: submission, store: store) { message = $0; result = nil; selected = nil }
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
                if let resume {
                    Button("연결한 작업 다시 조회") { load(resume.section, resuming: resume) }
                        .buttonStyle(.borderedProminent)
                }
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
            Text(info.github ? "GitHub REST·GraphQL · Projects v2의 기존 단일 선택 필드 비교·변경, 기존 태그의 릴리즈 초안, 제공된 SHA-256 검증. Wiki 편집은 웹 전용." : "GitLab API v4 · 프로젝트 보드 라벨 이동, Markdown Wiki 원문 비교·게시. 그룹 보드와 릴리즈 게시는 웹 전용.")
            Text("승인·병합·배포·브랜치 게시는 공식 화면에서 별도로 진행하세요. 조직 정책과 토큰 범위에 따라 작업이 제한될 수 있습니다.")
            if let url = URL(string: info.url) { Link("공식 검토 대상 열기", destination: url) }
        }
        if let parent = page.parent {
            Text(verbatim: parent.title + " · " + (parent.author ?? "작성자 미확인")).font(.headline)
            Text(verbatim: parent.detail).font(.caption).textSelection(.enabled)
            prose(parent.content)
            HStack {
                sprintActions(parent, page)
                if !info.target.readOnly { Button("댓글…") { compose("comment", page, parent) } }
            }
            if !info.target.readOnly {
                HStack {
                    if parent.editable == true {
                        Button("내 글 수정…") { compose("edit", page, parent) }
                        if request.section == "requestDetail", parent.state.hasSuffix(" · 초안") {
                            Button("검토 준비 전환…") { compose("ready", page, parent) }
                        }
                    }
                    if request.section == "issueDetail" {
                        if info.target.level >= 30 && parent.state != "closed" {
                            Button("담당자 추가…") { compose("assign", page, parent) }
                        }
                        if parent.editable == true || info.target.level >= 30 {
                            let closed = parent.state == "closed"
                            Button(closed ? "재열기…" : "닫기…") { compose(closed ? "reopenIssue" : "closeIssue", page, parent) }
                        }
                    } else if parent.state == "open" || parent.state == "opened", info.target.level >= 30 {
                        Button("검토 요청…") { compose("reviewer", page, parent) }
                        if info.github { Button("재요청…") { compose("rerequest", page, parent) } }
                    }
                }
            }
            if request.section == "requestDetail" { reviewActions(parent, page) }
        } else if let selected, ["reviews", "threads", "checks", "statuses"].contains(request.section) {
            Text(verbatim: selected.title)
            sprintActions(reviewSnapshot(selected, page), page)
            reviewActions(selected, page)
        }
    }

    @ViewBuilder private func reviewActions(_ item: ForgeItem, _ page: ForgePage) -> some View {
        HStack {
            Button("리뷰 조회") { load("reviews", item: item) }
            if page.info.github {
                Button("스레드 조회") { load("threads", item: item) }
                Button("커밋 상태 조회") { load("statuses", item: item) }
            }
            Button("CI 조회") { load("checks", item: item) }
            Button("본문·댓글 조회") { load("requestDetail", item: item) }
        }.controlSize(.small)
    }

    @ViewBuilder private func prose(_ value: String?) -> some View {
        if let value, !value.isEmpty {
            DisclosureGroup("본문 보기") {
                Text(verbatim: value).textSelection(.enabled)
            }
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
                prose(item.content)
                if let assets = item.assets {
                    ForEach(assets, id: \.name) { ForgeRelease(asset: $0) }
                }
                HStack {
                    if ["issues", "requests"].contains(request.section) {
                        sprintActions(item, page)
                        if !page.info.target.readOnly { Button("댓글…") { compose("comment", page, item) } }
                        if request.section == "issues" {
                            Button("본문·댓글 조회") { load("issueDetail", item: item) }
                            if page.info.github { Button("보드 필드 비교") { load("projectFields", item: item) } }
                            else if !page.info.target.readOnly { Button("보드 이동…") { compose("label", page, item) } }
                        }
                    } else if request.section == "projectFields" {
                        if item.options?.isEmpty == false && !page.info.target.readOnly {
                            Button("필드 변경…") { compose("field", page, item) }
                        } else { Text("읽기 전용 · 권한·선택지 확인 필요") }
                    } else if request.section == "wiki", !page.info.github {
                        Button("원문 조회·사본 편집…") { compose("wiki", page, item) }
                    } else if request.section == "pipelines" {
                        Button("작업·실패 단계 조회") { load("jobs", item: item) }
                        if ["failure", "failed"].contains(item.state), page.info.source.id == page.info.target.id, !page.info.target.readOnly {
                            Button("실패 작업 재실행 검토…") { compose("retry", page, item) }
                        }
                    } else if !page.info.target.readOnly {
                        if item.reply == true { Button("스레드 답변…") { compose("reply", page, item) } }
                        if item.resolve == true, page.info.github || page.info.target.level >= 30 {
                            Button("해결로 표시…") { compose("resolve", page, item) }
                        }
                    }
                }.controlSize(.small)
                if request.section == "requests" { reviewActions(item, page) }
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
        let attention = page.rows.filter { row in
            row.state.hasPrefix("미해결") || ["CHANGES_REQUESTED", "failure", "failed", "error", "timed_out"].contains(row.state)
        }
        let headline = page.rows.isEmpty ? "이 페이지 결과 없음" : "확인할 항목 \(attention.count)건 · \(page.rows.count)건 중"
        let summary = page.rows.map { "\($0.title) · \($0.state) · \($0.detail)" }.joined(separator: "\n")
        let detail = item.detail + "\n" + (sections[request.section] ?? "") + " · \(request.page)쪽 · " + headline + "\n" + summary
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
                remotes = local.remotes.filter { remote in resume.map { $0.host == remote.host } ?? true }
                request.remote = remotes.first?.id ?? ""
                request.path = project.worktrees.first(where: \.primary)?.path ?? ""
            } catch { message = error.localizedDescription }
        }
    }

    private func load(_ section: String, page: Int = 1, item: ForgeItem? = nil, resuming: ForgeResume? = nil) {
        var query = ForgeRequest(remote: request.remote, path: request.path, section: section, page: page)
        if let item { query.select(item) }
        if let resuming { query.object = resuming.object; query.number = resuming.number }
        if page > 1, section == "threads" {
            query.cursor = page > request.page ? result?.cursor ?? "" : cursors[page - 1]
        }
        busy = true; message = ""
        Task { @MainActor in
            defer { busy = false }
            do {
                let response: ForgePage = try await query.call("read", project: project.path)
                if let old = result?.info, old.revision != response.info.revision, item != nil || page > 1 {
                    reset(); message = "판본이 바뀌었습니다. 첫 페이지부터 다시 조회하세요."; return
                }
                query.revision = response.info.revision
                if section == "threads" {
                    if page == 1 { cursors = [""] }
                    else if page > request.page { cursors.append(query.cursor) }
                    else { cursors.removeLast() }
                }
                request = query; selected = item; result = response; search = ""
            } catch { reset(); message = error.localizedDescription }
        }
    }

    private func compose(_ operation: String, _ page: ForgePage, _ item: ForgeItem? = nil) {
        var query = request
        query.operation = operation
        if item == nil {
            query.object = ""; query.version = ""; query.number = 0
        }
        if let item {
            if operation == "field" {
                query.field = item.id
                query.fieldVersion = item.version
            } else if operation == "reply" || operation == "resolve" {
                query.thread = item.id
                query.threadVersion = item.version
            } else {
                query.select(item)
                if request.section == "issueDetail" { query.section = "issues" }
                if request.section == "requestDetail" { query.section = "requests" }
            }
        }
        if operation == "wiki" { query.slug = item?.detail ?? "" }
        writing = ForgeSubmission(request: query, info: page.info, project: project.path, item: item, intent: intent)
    }
}
