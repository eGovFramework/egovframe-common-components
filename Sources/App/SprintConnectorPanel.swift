import SwiftUI
import AppKit

struct SprintConnectionsPanel: View {
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]
    @ViewState private var adding = false
    @ViewState private var exporting = false

    var body: some View {
        Section("파일과 GitHub") {
            HStack {
                Button("Markdown 내보내기…") { exporting = true }
                Button("GitHub 연결 추가…") { adding = true }
            }
            Text("개발환경의 개인 프로젝트만 gh 로그인으로 연결합니다. 이슈·PR은 직접 새로고침하며, 로컬 작업을 완료해도 원본은 바뀌지 않습니다.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .sheet(isPresented: $adding) { SprintAddGitHub(store: store, projects: projects.filter(\.personalAllowed)) }
        .sheet(isPresented: $exporting) { SprintMarkdownExport(store: store, projects: projects) }
        ForEach(store.data.connections.filter { $0.service == "GitHub" }) { scope in
            SprintGitHubSection(store: store, scope: scope,
                                registered: projects.contains { $0.personalAllowed && $0.path == scope.project })
        }
    }
}

private struct SprintAddGitHub: View {
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]
    @Environment(\.dismiss) var dismiss
    @ViewState private var project = ""
    @ViewState private var busy = false
    @ViewState private var model = false
    @ViewState private var write = false
    @ViewState private var read = false
    @ViewState private var sample: SprintGitHubService.Response?

    var body: some View {
        Form {
            Section("GitHub · github.com") {
                Picker("개인 프로젝트", selection: $project) {
                    Text("선택").tag("")
                    ForEach(projects) { Text($0.name).tag($0.path) }
                }.onChange(of: project) { sample = nil; read = false; model = false; write = false }
                Text("선택한 프로젝트의 origin과 현재 gh 계정을 확인합니다. 조직이 허용한 저장소만 선택하세요.")
                Toggle("계정·저장소 정보 및 이슈·PR 읽기 허용", isOn: $read)
                Toggle("발췌를 모델 입력에 사용 허용 (요청마다 검토)", isOn: $model)
                Toggle("이슈 생성·댓글 허용 (건별 승인)", isOn: $write)
                Button(busy ? "확인 중…" : "계정과 이슈 1건 미리보기") {
                    busy = true
                    Task { @MainActor in
                        sample = await SprintGitHubService.run("inspect", .init(project: project))
                        busy = false
                    }
                }.disabled(!read || project.isEmpty || (sample?.retry ?? 0) > Date().timeIntervalSince1970)
                if let message = sample?.message { Text(message).foregroundStyle(.red) }
                if let retry = sample?.retry {
                    let next = Date(timeIntervalSince1970: retry)
                    Text("재개 가능 시각: \(next.formatted())")
                    Button("제한 시간 다시 확인") { if next <= Date() { sample = nil } }
                }
            }
            if let identity = sample?.identity, read {
                Section("대상 확인") {
                    Text(verbatim: identity.label)
                    Text(verbatim: sample?.rows?.first?.label ?? "미리볼 이슈 없음")
                    Button("이 계정과 저장소 연결") {
                        let scope = SprintConnection(host: "github.com", account: identity.account, workspace: identity.workspace,
                            project: project, allowModel: model, allowWrite: write, lastSuccess: Date(), github: identity)
                        if store.update({ data in
                            guard !data.connections.contains(where: {
                                $0.github?.accountID == identity.accountID && $0.github?.repositoryID == identity.repositoryID
                            }) else { throw SprintIssue("이미 연결된 계정과 저장소입니다.") }
                            data.connections.append(scope)
                        }) { dismiss() }
                    }.buttonStyle(.borderedProminent)
                }
            }
            if !store.error.isEmpty { Text(store.error).foregroundStyle(.red) }
            Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
        }.disabled(busy).formStyle(.grouped).frame(width: 540, height: 510)
    }
}

private struct SprintGitHubSection: View {
    @ObservedObject var store: SprintStore
    let scope: SprintConnection
    let registered: Bool
    @ViewState private var busy = false
    @ViewState private var picked: SprintGitHubItem?
    @ViewState private var task: UUID?
    @ViewState private var number = ""
    @ViewState private var composing = false
    @ViewState private var removing = false
    @ViewState private var purging = false
    @ViewState private var notice = ""

    private var queue: [SprintPublication] { store.data.publications.filter { $0.connectionID == scope.id } }
    private var blocked: Bool { !registered || !scope.allowRead || scope.paused || (scope.retryAfter ?? .distantPast) > Date() }

    var body: some View {
        Section {
            Text(verbatim: scope.github?.label ?? scope.workspace)
            Text(verbatim: "github.com · " + URL(fileURLWithPath: scope.project).lastPathComponent)
            if let date = scope.lastSuccess { LabeledContent("마지막 동기화", value: date.formatted()) }
            if let error = scope.lastError { Text(error).foregroundStyle(.red) }
            if !registered { Text("등록된 개인 프로젝트가 아닙니다. 프로젝트 분류와 경로를 확인하세요.") }
            if let retry = scope.retryAfter {
                Text("수동 재개 가능 시각: \(retry.formatted())")
                Button("제한 시간 다시 확인") {
                    if retry <= Date() { change { $0.retryAfter = nil; $0.lastError = nil } }
                    else { notice = "아직 요청 제한 시간입니다." }
                }
            }
            DisclosureGroup("범위와 권한") {
                Toggle("이슈·PR 읽기", isOn: setting(\.allowRead))
                Toggle("모델 입력 허용 · 요청마다 검토", isOn: setting(\.allowModel)).disabled(!scope.active)
                Toggle("이슈 생성·댓글 허용 · 건별 승인", isOn: setting(\.allowWrite)).disabled(!scope.active)
                Text("읽기 철회 시 발췌를 숨깁니다. 다시 허용하거나 모델 입력을 켜면 원하는 원본을 개별적으로 다시 읽어 저장하세요. 일시 정지와 쓰기 철회는 발행 대기를 취소합니다.").font(.caption)
                Button("로컬 발췌 삭제…", role: .destructive) { purging = true }
                    .disabled(!store.data.notes.contains(where: scope.owns))
                Button("연결 해제…", role: .destructive) { removing = true }
            }
            HStack {
                Button(scope.paused ? "재개" : "일시 정지") { change { $0.paused.toggle() } }
                Button(scope.revoked ? "재인증 확인" : "이슈 새로고침") { list(false) }.disabled(blocked)
                Button("PR 새로고침") { list(true) }.disabled(blocked)
            }
            if scope.active && registered {
                if let page = scope.page { metadata(page).disabled(blocked) }
                HStack {
                    TextField("이슈·PR 번호", text: $number)
                    Button("선택한 본문 읽기") { if let n = Int(number) { read(n) } }.disabled((Int(number) ?? 0) <= 0)
                    if scope.allowWrite { Button("발행 검토…") { composing = true } }
                }.disabled(blocked)
                if let picked { excerpt(picked) }
            }
            if !queue.isEmpty { publications }
            if busy { ProgressView().controlSize(.small) }
            if !notice.isEmpty { Text(notice).font(.caption) }
        } header: { Text("GitHub · \(scope.workspace)") }
        .disabled(busy)
        .onChange(of: scope.active) { picked = nil; task = nil; composing = false }
        .sheet(isPresented: $composing) { SprintGitHubReview(store: store, scope: scope, number: number) }
        .confirmationDialog("발췌·버전·연결을 삭제합니다. 원격 게시물은 남습니다.", isPresented: $purging) {
            Button("발췌 삭제", role: .destructive) { remove(disconnect: false) }
        }
        .confirmationDialog("대기 발행을 취소합니다. gh 로그인과 이미 게시된 내용은 남습니다.", isPresented: $removing) {
            Button("연결 해제 및 로컬 발췌 삭제", role: .destructive) { remove(disconnect: true) }
        }
    }

    private func remove(disconnect: Bool) {
        if store.update({ data in
            for id in data.notes.filter(scope.owns).map(\.id) { data.removeNote(id) }
            if disconnect { data.applyGitHubScope(scope, disconnect: true) }
        }) { picked = nil; notice = "로컬 발췌 삭제 완료" }
    }

    private func change(_ body: (inout SprintConnection) -> Void) {
        store.update { data in
            guard data.connections.contains(scope) else { throw SprintIssue("다른 창에서 연결을 변경했습니다.") }
            var copy = scope
            body(&copy)
            if !copy.allowRead { copy.allowWrite = false; copy.allowModel = false }
            data.applyGitHubScope(copy)
        }
    }

    private func setting(_ key: WritableKeyPath<SprintConnection, Bool>) -> Binding<Bool> {
        Binding(get: { scope[keyPath: key] }, set: { value in change { $0[keyPath: key] = value } })
    }

    private func metadata(_ page: SprintGitHubPage) -> some View {
        DisclosureGroup("\(page.pull ? "PR" : "이슈") · 현재 페이지 \(page.rows.count)건 (최대 50건)") {
            ForEach(page.rows) { row in
                HStack {
                    Text(verbatim: row.label).lineLimit(2)
                    Spacer()
                    if row.state != "OPEN", store.data.tasks.contains(where: { $0.externalID == scope.externalID(row.id) && $0.status != "완료" }) {
                        Text("작업 검토").foregroundStyle(.orange)
                    }
                    if let url = row.original(scope) { Link("원본", destination: url) }
                    Button("본문") { read(row.number) }
                }
            }
            if let cursor = page.cursor { Button("다음 페이지") { list(page.pull, cursor: cursor) } }
        }
    }

    @ViewBuilder private func excerpt(_ item: SprintGitHubItem) -> some View {
        Text(verbatim: item.label).font(.headline)
        Text(verbatim: item.updatedAt).font(.caption)
        ScrollView { Text(verbatim: item.body ?? "").textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }.frame(maxHeight: 180)
        Picker("연결할 작업", selection: $task) {
            Text("발췌만 저장").tag(UUID?.none)
            ForEach(store.data.tasks.filter { $0.project == scope.project && ($0.externalID == nil || $0.externalID == scope.externalID(item.id)) }) {
                Text(verbatim: $0.title).tag(Optional($0.id))
            }
        }
        HStack {
            Button("발췌와 출처 저장") {
                if store.update({ try $0.importGitHub(item, from: scope, taskID: task) }) {
                    picked = nil; notice = "발췌 저장 완료"
                }
            }
            Button("닫기") { picked = nil }
        }
    }

    private func list(_ pull: Bool, cursor: String? = nil) {
        request("list", .init(project: scope.project, identity: scope.github, pull: pull, cursor: cursor)) { response, updated in
            updated.page = SprintGitHubPage(pull: pull, rows: response.rows ?? [], cursor: response.cursor)
        }
    }

    private func read(_ n: Int) {
        picked = nil; task = nil; number = String(n)
        request("read", .init(project: scope.project, identity: scope.github, number: n)) { response, _ in
            guard let item = response.item, let body = item.body, !SprintProposalPreview.restricted(body),
                  !SprintProposalPreview.restricted(item.title) else { notice = "민감한 내용이 있거나 본문을 읽을 수 없습니다."; return }
            picked = item
        }
    }

    private func request(_ action: String, _ input: SprintGitHubService.Request,
                         success: @escaping (SprintGitHubService.Response, inout SprintConnection) -> Void) {
        guard !busy, !blocked, scope.github != nil else { return }
        busy = true; notice = ""
        Task { @MainActor in
            defer { busy = false }
            let response = await SprintGitHubService.run(action, input)
            if !store.update({ data in
                guard data.connections.contains(scope) else { throw SprintIssue("연결이 변경되었습니다. 다시 조회하세요.") }
                var updated = response.applying(to: scope)
                if response.error == nil { success(response, &updated) }
                data.applyGitHubScope(updated)
            }) { picked = nil }
        }
    }

    @ViewBuilder private var publications: some View {
        DisclosureGroup("발행 기록 · 미완료 \(queue.filter { $0.resultID == nil }.count)건") {
            ForEach(queue) { item in
                Text(verbatim: "\(item.operation) · \(item.target) · \(item.state)")
                Text(verbatim: "승인 \(item.approvalID) · 기준 \(item.base)\n발행 \(item.id)").font(.caption).textSelection(.enabled)
                if let id = item.resultID { Text(verbatim: "원격 ID \(id)").font(.caption) }
                if item.state == "대기" {
                    Text("만료: \(item.expires.formatted())")
                    if let revision = try? item.source(in: store.data) {
                        DisclosureGroup("승인 내용 보기") {
                            if item.number == nil { Text(verbatim: revision.title) }
                            Text(verbatim: revision.body)
                        }
                    }
                    HStack {
                        Button("승인한 내용 발행") { send(item, reconcile: false) }.disabled(blocked || !scope.allowWrite || scope.revoked || item.expires <= Date())
                        Button("승인 취소", role: .destructive) { store.update { $0.publications.removeAll { $0 == item } } }
                    }
                } else if item.state == "충돌" {
                    Text("대상이 수정되었습니다. 발행 검토에서 같은 노트와 대상의 새 기준을 비교하고 재승인하세요.")
                    Button("취소", role: .destructive) { store.update { $0.publications.removeAll { $0 == item } } }
                } else if item.resultID == nil {
                    Text("최근 40건에서 발행 ID를 대조합니다. 확인 전에는 다시 보내지 않습니다.").font(.caption)
                    Button("원격 결과 확인") { send(item, reconcile: true) }.disabled(blocked || scope.revoked)
                }
            }
        }
    }

    private func send(_ item: SprintPublication, reconcile: Bool) {
        guard !busy, scope.active, !blocked, item.github == scope.github else { return }
        var input = SprintGitHubService.Request(project: scope.project, identity: scope.github, number: item.number, publicationID: item.id)
        if !reconcile && !store.update({ input = try $0.beginGitHubPost(item) }) { return }
        busy = true; notice = ""
        Task { @MainActor in
            defer { busy = false }
            let response = await SprintGitHubService.run(reconcile ? "reconcile" : "post", input)
            if store.update({ data in
                data.finishGitHubPost(item, response: response, reconcile: reconcile)
                if data.connections.contains(scope) { data.applyGitHubScope(response.applying(to: scope)) }
            }) {
                notice = response.resultID != nil ? "발행 확인 완료" : response.message ?? "확인되지 않았습니다. 원본에서 발행 ID를 확인하세요."
            }
        }
    }
}
