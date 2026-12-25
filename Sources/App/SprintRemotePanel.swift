import SwiftUI

@MainActor struct SprintRemotePanel: View {
    @ObservedObject var store: SprintStore
    let projects: [Inventory.Project]
    @ViewState private var services: [String:[String]] = [:]
    @ViewState private var selected: UUID?
    @ViewState private var service = "GitLab"
    @ViewState private var project = ""
    @ViewState private var workspace = ""
    @ViewState private var target = ""
    @ViewState private var secret = ""
    @ViewState private var preview: SprintRemotePreview?
    @ViewState private var excerpt = ""
    @ViewState private var noteID: UUID?
    @ViewState private var activity = ""
    @ViewState private var notice = ""
    @ViewState private var disconnect = false
    @ViewState private var sending: SprintNote?
    private var connections: [SprintConnection] { store.data.connections.filter { services[$0.service] != nil } }
    private var connection: SprintConnection? { connections.first { $0.id == selected } }
    private var spec: [String] { services[connection?.service ?? service] ?? [] }

    var body: some View {
        connectionSection
            .disabled(!activity.isEmpty)
            .onChange(of:selected) { _,_ in reset(); target = ""; secret = ""; notice = "" }
            .onChange(of:service) { _,_ in reset(); target = ""; workspace = ""; secret = "" }
            .onChange(of:[target,workspace,project,secret]) { _,_ in reset() }
            .task { await loadServices() }
        if !activity.isEmpty { WBInlineProgress(activity) }
        if !notice.isEmpty { WBNotice(notice,symbol:"info.circle") }
        if let preview { details(preview).disabled(!activity.isEmpty) }
        if let scope = connection { publicationHistory(scope) }
    }

    private func loadServices() async {
        do {
            services = try await Task.detached {
                let data = try queryData("sprint-remote", ["services"])
                return try JSONDecoder().decode([String:[String]].self, from:data)
            }.value
        } catch { notice = error.localizedDescription }
    }

    private var connectionSection: some View {
        Section("선택한 원본만 연결") {
            Picker("연결",selection:$selected) {
                Text("새 연결").tag(UUID?.none)
                ForEach(connections) { row in
                    Text(verbatim:"\(row.service) · \(row.workspace) · \(row.account.suffix(6))").tag(Optional(row.id))
                }
            }
            if let scope = connection { manage(scope) }
            else { setup }
            if spec.count == 3 { sourceFields(host:spec[0], order:spec[1]) }
        }
    }

    @ViewBuilder private func sourceFields(host: String, order: String) -> some View {
        Text("입력 순서: "+order).font(.caption).foregroundStyle(.secondary)
        TextField("대상 ID",text:$target).textFieldStyle(.roundedBorder)
        if let scope = connection {
            Button("원본 새로고침",systemImage:"arrow.clockwise") { fetch(scope) }
                .disabled(!scope.active || target.isEmpty || (scope.retryAfter ?? .distantPast) > Date())
        } else {
            SecureField("서비스에서 발급한 OAuth 액세스 토큰",text:$secret).textFieldStyle(.roundedBorder)
            Text("\(host) · 계정 확인과 선택한 원본 1건을 조회합니다. Google은 사용자 확인 및 문서 API에도 연결합니다. 저장을 승인하기 전에는 키체인에 기록하지 않습니다.").font(.caption).foregroundStyle(.secondary)
            Button("계정과 원본 미리보기") {
                fetch(SprintConnection(service:service,host:host,account:"",workspace:workspace,project:project))
            }.disabled(secret.isEmpty || project.isEmpty || workspace.isEmpty || target.isEmpty)
        }
    }

    @ViewBuilder private func publicationHistory(_ scope: SprintConnection) -> some View {
        let records = store.data.publications.filter { $0.connectionID == scope.id }
        if !records.isEmpty {
            Section("발행 이력") {
                ForEach(records) { item in
                    HStack {
                        Text(item.operation+" · "+item.target).lineLimit(2)
                        Spacer()
                        Text(item.state).foregroundStyle(.secondary)
                        if item.resultID == nil {
                            Menu("원본 확인 후 처리") {
                                Button("게시됨을 확인") { reconcile(item,posted:true) }
                                Button("미게시 확인 · 승인 폐기") { reconcile(item,posted:false) }
                            }.fixedSize()
                        }
                    }
                }
            }.disabled(!activity.isEmpty)
        }
    }
    @ViewBuilder private var setup: some View {
        Picker("서비스",selection:$service) { ForEach(services.keys.sorted(),id:\.self) { Text($0) } }
        Picker("개인 프로젝트",selection:$project) {
            Text("선택하세요").tag("")
            ForEach(projects.filter(\.personalAllowed)) { Text($0.name).tag($0.path) }
        }
        TextField("원본 범위 ID",text:$workspace).textFieldStyle(.roundedBorder)
    }
    @ViewBuilder private func manage(_ scope: SprintConnection) -> some View {
        LabeledContent("계정",value:scope.account).textSelection(.enabled)
        LabeledContent("연결 위치",value:scope.host+" · "+URL(fileURLWithPath:scope.project).lastPathComponent)
        if let date = scope.lastSuccess { LabeledContent("최근 확인",value:date.formatted()) }
        if let message = scope.lastError { Text(message).foregroundStyle(.orange) }
        if let retry = scope.retryAfter, retry > Date() { Text("다음 확인 · "+retry.formatted()) }
        if !scope.revoked {
            Toggle("동기화 일시 정지",isOn:permission(scope,\.paused))
            Toggle("선택 자료 읽기",isOn:permission(scope,\.allowRead))
            Toggle("모델 처리 허용 · 실제 전송은 별도 승인",isOn:permission(scope,\.allowModel)).disabled(!scope.active)
            if spec.count == 3 && !spec[2].isEmpty { Toggle(spec[2]+" 발행 허용",isOn:permission(scope,\.allowWrite)).disabled(!scope.active) }
        }
        Button("연결 해제…",role:.destructive) { disconnect = true }
            .confirmationDialog("키체인의 연결과 가져온 발췌·관련 제안도 삭제합니다. 외부 원본과 게시물은 유지합니다.",isPresented:$disconnect) {
                Button("해제 및 삭제",role:.destructive) { remove(scope) }
            }
    }
    private func permission(_ scope: SprintConnection, _ key: WritableKeyPath<SprintConnection,Bool>) -> Binding<Bool> {
        Binding(get:{scope[keyPath:key]},set:{ value in
            reset()
            store.update { data in
                guard let i = data.connections.firstIndex(of:scope) else { throw SprintIssue("연결을 다시 확인하세요.") }
                data.connections[i][keyPath:key] = value
                for n in data.notes.indices where scope.owns(data.notes[n]) {
                    if !data.connections[i].active { data.notes[n].accessible = false }
                    if !data.connections[i].allowModel { data.notes[n].localOnly = true }
                }
            }
        })
    }
    private func remove(_ scope: SprintConnection) {
        do {
            try SprintRemoteAPI.forget(scope.id)
            if store.update({ data in
                for id in data.notes.filter(scope.owns).map(\.id) { data.removeNote(id) }
                data.publications.removeAll { $0.connectionID == scope.id }
                data.connections.removeAll { $0.id == scope.id }
            }) { selected = nil; reset() }
        } catch { notice = error.localizedDescription }
    }
    private func reset() { preview = nil; excerpt = ""; sending = nil; noteID = nil }
    private func fetch(_ scope: SprintConnection) {
        reset(); notice = ""; activity = "계정과 원본 확인 중…"
        let credential = scope.account.isEmpty ? secret : nil
        let object = target
        Task {
            defer { activity = "" }
            do {
                let result = try await SprintRemoteAPI.request(scope:scope,target:object,secret:credential)
                if let reason = result.problem { failure(scope,reason,result.retry); return }
                var checked = scope
                if credential == nil {
                    checked.lastSuccess = Date(); checked.lastError = nil; checked.retryAfter = nil
                    guard store.update({ data in
                        guard let i = data.connections.firstIndex(of:scope) else { throw SprintIssue("연결 정보가 변경되었습니다.") }
                        data.connections[i] = checked
                    }) else { return }
                }
                let view = try SprintRemotePreview(result,scope:checked,target:object)
                preview = view; excerpt = view.body
            } catch { notice = error.localizedDescription }
        }
    }
    private func failure(_ scope: SprintConnection, _ reason: String, _ retry: Int?) {
        notice = reason == "access" ? "접근할 수 없습니다. 대상과 계정 권한을 확인하고 다시 연결하세요." : reason == "limit" ? "서비스 사용량 제한" : "서비스에 연결할 수 없습니다."
        guard !scope.account.isEmpty else { return }
        store.update { data in
            guard let i = data.connections.firstIndex(of:scope) else { return }
            data.connections[i].lastError = notice
            if let seconds = retry, seconds > 0 { data.connections[i].retryAfter = Date().addingTimeInterval(Double(seconds)) }
            if reason == "access" {
                data.connections[i].revoked = true
                for n in data.notes.indices where scope.owns(data.notes[n]) { data.notes[n].accessible = false }
            }
        }
    }
    @ViewBuilder private func details(_ view: SprintRemotePreview) -> some View {
        Section("원본 미리보기") {
            Text(verbatim:view.scope.account+" · "+view.title).font(.headline).textSelection(.enabled)
            if let url = view.link { Link("원본 열기",destination:url) }
            if view.truncated { Text("긴 자료의 앞부분만 표시합니다.") }
            if selected == nil {
                Text(verbatim:String(view.body.prefix(700))).lineLimit(8)
                Button("이 계정과 범위 연결 · 키체인에 저장") { connect(view) }
            } else {
                TextEditor(text:$excerpt).frame(minHeight:100)
                Button("선택한 원문 구간을 자료함에 저장") {
                    var id: UUID?
                    if store.update({ data in id = try view.save(excerpt,in:&data) }) {
                        store.selectedNote = id; notice = "스프린트 자료함에 저장했습니다."
                    }
                }
            }
        }
        if view.scope.allowWrite && spec.count == 3 && !spec[2].isEmpty {
            Section("외부 반영 · "+spec[2]) {
                let notes = store.data.notes.filter { $0.project == view.scope.project && $0.accessible && !$0.localOnly && $0.externalID == nil }
                Picker("발행할 직접 작성 자료",selection:$noteID) {
                    Text("선택하세요").tag(UUID?.none)
                    ForEach(notes) { Text(verbatim:$0.latest.title).tag(Optional($0.id)) }
                }
                if let note = notes.first(where:{ $0.id == noteID }) {
                    Text(verbatim:note.latest.body).textSelection(.enabled)
                    Button("게시 승인 검토…") { sending = note }
                        .confirmationDialog("\(view.scope.service) · \(view.scope.workspace) / \(view.target) · \(spec[2])",isPresented:Binding(get:{sending != nil},set:{if !$0 {sending = nil}}),presenting:sending) { approved in
                            Button("표시한 본문 그대로 게시") { post(view,approved,operation:spec[2]) }
                        } message: { _ in Text("원본에 댓글 또는 답글을 추가합니다. 참여자에게 알림이 전송될 수 있으며 로컬 복원으로 취소되지 않습니다.") }
                }
            }
        }
    }
    private func connect(_ view: SprintRemotePreview) {
        let scope = view.scope
        guard !connections.contains(where: { $0.service == scope.service && $0.account == scope.account && $0.workspace == scope.workspace && $0.project == scope.project }) else { notice = "같은 연결이 있습니다."; return }
        do {
            try ModelKey.store(KeyTarget(service:SprintRemoteAPI.key(scope.id),base:scope.service),Data(secret.utf8))
            guard store.update({ $0.connections.append(scope) }) else { try SprintRemoteAPI.forget(scope.id); return }
            selected = scope.id; secret = ""; reset()
        } catch { notice = error.localizedDescription }
    }
    private func post(_ view: SprintRemotePreview, _ note: SprintNote, operation: String) {
        var record: SprintPublication?
        guard store.update({ data in record = try view.approve(note:note,operation:operation,in:&data) }), let record else { return }
        activity = "버전 확인 및 게시 중…"; reset()
        Task {
            defer { activity = "" }
            do {
                let result = try await SprintRemoteAPI.request(scope:view.scope,target:view.target,item:record,text:note.latest.body)
                if let reason = result.problem { failure(view.scope,reason,result.retry); return }
                guard let id = result.result else { throw SprintIssue("게시 결과를 원본에서 확인하세요.") }
                reconcile(record,posted:true,result:id)
            } catch { notice = error.localizedDescription }
        }
    }
    private func reconcile(_ item: SprintPublication, posted: Bool, result: String = "사용자 확인") {
        store.update { data in
            guard let i = data.publications.firstIndex(of:item) else { throw SprintIssue("발행 기록이 변경되었습니다.") }
            if posted { data.publications[i].state = "게시됨"; data.publications[i].resultID = result }
            else { data.publications.remove(at:i) }
        }
    }
}
