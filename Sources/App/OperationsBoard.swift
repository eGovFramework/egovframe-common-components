import SwiftUI
import UniformTypeIdentifiers
import CoreImage.CIFilterBuiltins

struct OperationsBoard: View {
    let page: WorkPage
    @ObservedObject var sprint: SprintStore
    @ViewState private var role = "local"
    @ViewState private var result: OperationResult?
    @ViewState private var selected: OperationItem?
    @ViewState private var search = ""
    @ViewState private var kind = "syslog"
    @ViewState private var interval = 300
    @ViewState private var busy = false
    @ViewState private var error = ""
    @ViewState private var status = ""
    @ViewState private var source = "KISA"
    @ViewState private var filter = ""
    @ViewState private var scope = ""
    @ViewState private var title = ""
    @ViewState private var link = ""
    @ViewState private var stamp = ""
    @ViewState private var assets = false
    @ViewState private var warningOnly = false
    @ViewState private var recovery = false
    @ViewState private var nodes = false
    @ViewState private var limit = 40
    private var published: OperationResult.Publisher? { result?.sources?.first { $0.id == source } }

    var body: some View {
        Form {
            switch page {
            case .serviceHealth: services
            case .protection: publications
            case .incidentLog: monitoring
            case .accessPolicy: AccessPreview()
            default: EmptyView()
            }
            if busy { ProgressView("확인 중…").controlSize(.small) }
            if !error.isEmpty { Text(error).foregroundStyle(.red).textSelection(.enabled) }
            if !status.isEmpty { Text(status).foregroundStyle(.secondary) }
            if page != .accessPolicy { records }
        }.formStyle(.grouped)
            .onAppear { reload() }
            .onWorkbenchRefresh { reload() }
            .sheet(isPresented: $nodes, onDismiss: { reload() }) {
                NodePanel(role: page == .incidentLog ? "local" : role, receipts: page == .incidentLog)
            }
            .sheet(item: $selected) { item in
                NoticeEditor(item: item, sprint: sprint) { fields in
                    _ = try await OperationsEvent.request("review", fields)
                    reload()
                }
            }
    }

    private func reload() {
        switch page {
        case .serviceHealth: run("host")
        case .protection: run("notices")
        case .incidentLog: run("events")
        default: break
        }
    }

    private func run(_ action: String, _ fields: [String:Any] = [:]) {
        guard !busy else { return }
        busy = true; error = ""; status = ""
        let fields = fields.merging(["role":role,"source":source,"term":search,"filter":filter,"scope":scope]) { old,_ in old }
        Task {
            defer { busy = false }
            do {
                let data = try await OperationsEvent.request(action, fields)
                result = data; status = data.message; limit = 40
                if action == "add" { title = ""; link = ""; stamp = "" }
            } catch { self.error = error.localizedDescription }
        }
    }

    private var services: some View {
        Section("등록된 기기 · 읽기 전용") {
            Picker("기기",selection:$role) {
                Text("이 Mac").tag("local"); Text("원격 서비스").tag("home"); Text("원격 추론").tag("brain")
            }.pickerStyle(.segmented).onChange(of:role) { _,_ in result=nil; reload() }
            HStack {
                Picker("목록",selection:$assets) {
                    Text("서비스").tag(false); Text("보호 설정·앱 판본").tag(true)
                }.pickerStyle(.segmented).labelsHidden().frame(maxWidth:300)
                Spacer()
                Button("상태 확인", systemImage:"arrow.clockwise") { run("probe") }.buttonStyle(.borderedProminent)
            }
            Text("마지막 관측값입니다. 직전 종료 결과와 현재 실행 여부는 별개이며, 실행 중이라고 정상 응답을 보장하지 않습니다.").font(.callout).foregroundStyle(.secondary)
            HStack {
                Button("서버 전환 대장…", systemImage: "server.rack") { nodes = true }
                Text("등록 대조 · 역할과 점검 권한 · 격리 복원").font(.callout).foregroundStyle(.secondary)
            }
        }.disabled(busy)
    }

    @ViewBuilder private var publications: some View {
        Section("공개 보안공지") {
            HStack {
                Picker("출처",selection:$source) {
                    ForEach(result?.sources?.map(\.id) ?? [source],id:\.self) { Text($0) }
                }
                if published?.automatic == true {
                    Button("지금 수집") { run("sync") }
                    Toggle("주기적 확인",isOn:Binding(get:{ published?.watch == true },set:{ run("watch",["enabled":$0]) }))
                }
            }
            Text(published?.automatic == true ? "마지막 수집: \(published?.result ?? "—") · 앱 실행 중 최신 공개 피드 범위만 수집합니다." : "직접 등록 전용 · 로그인 정보와 세션 주소는 제외하세요.").foregroundStyle(.secondary)
            if source == "NVD" { Text("This product uses data from the NVD API but is not endorsed or certified by the NVD.").font(.caption) }
            DisclosureGroup("원문 직접 등록") {
                TextField("제목과 CVE 번호",text:$title)
                TextField("공식 HTTPS 원문 주소",text:$link)
                TextField("발행·수정일",text:$stamp)
                Button("등록") { filter=""; search=""; run("add",["title":title,"url":link,"stamp":stamp]) }.disabled(title.isEmpty || link.isEmpty)
            }
            Picker("검색 범위",selection:$filter) {
                Text("모든 출처").tag("")
                ForEach(result?.sources ?? []) { Text($0.id).tag($0.id) }
            }.onChange(of:filter) { _,_ in reload() }
            Picker("패치함",selection:$scope) {
                Text("전체").tag("")
                ForEach(["내 기기 관련","긴급 검토","패치 대기","정정됨","검증 완료"],id:\.self) { Text($0) }
            }.onChange(of:scope) { _,_ in reload() }
            Text("긴급 검토는 수집한 KEV의 CVE 번호와 일치하고 현 판본에서 직접 영향을 확인한 미검증 항목입니다.").font(.caption)
        }.disabled(busy)
        SBOMPanel()
    }

    @ViewBuilder private var monitoring: some View {
        Section("로그 원천 · 로컬 파일") {
            Picker("입력 형식",selection:$kind) {
                Text("syslog 텍스트").tag("syslog"); Text("SA 감사 JSONL").tag("audit")
                Text("SA 활동 · sar 텍스트").tag("activity"); Text("macOS 로그 JSONL").tag("unified")
            }
            Stepper("예상 간격 \(interval)초",value:$interval,in:60...86400,step:60)
            Button("로그 파일 등록…") {
                let panel = NSOpenPanel(); panel.allowsMultipleSelection = false
                if panel.runModal() == .OK, let path = panel.url?.path {
                    run("register",["path":path,"kind":kind,"interval":interval])
                }
            }
            Text("선택한 파일의 형식과 수신 건수만 기록합니다. 원본 로그는 저장하거나 전송하지 않습니다.").font(.callout).foregroundStyle(.secondary)
            ForEach(result?.assets ?? []) { row in
                HStack { itemLabel(row); Spacer(); Button("등록 해제") { run("remove",["id":row.id]) } }
            }
        }.disabled(busy)
        IncidentMonitorSettings(heartbeat: result?.heartbeat, deferred: result?.deferred ?? 0) {
            recovery = true
        }.disabled(busy)
        Button("노드 점검 영수증·결과 대조…", systemImage:"list.clipboard") { nodes = true }
        Toggle("원인 대조 및 복구 영수증 표시", isOn: $recovery)
        if recovery { IncidentRecoveryPanel { reload() } }
        ChannelSettings()
    }

    private var records: some View {
        let list = (assets ? result?.assets : result?.rows) ?? []
        let filtered = list.filter { (!warningOnly || $0.warning) && (page == .protection || search.isEmpty || ($0.id + " " + $0.title + $0.detail + $0.status).localizedCaseInsensitiveContains(search)) }
        return Section {
            HStack {
                TextField(page == .protection ? "제목·CVE 검색" : "이름·상태 찾기",text:$search).onSubmit { if page == .protection { reload() } }
                if page == .protection { Button("검색") { reload() }.disabled(busy) }
                Toggle("주의만", isOn:$warningOnly).toggleStyle(.checkbox)
                Text("\(filtered.count)건").monospacedDigit().foregroundStyle(.secondary)
            }
            if filtered.isEmpty && !busy { Text("현재 조건에 표시할 기록이 없습니다.").foregroundStyle(.secondary) }
            ForEach(filtered.prefix(limit)) { row in
                HStack {
                    itemLabel(row)
                    Spacer()
                    if page == .protection { Button("근거 검토") { selected=row } }
                    if page == .incidentLog, let task = sprint.data.tasks.first(where: { $0.externalID == OperationTask.reference(row, group: role) }) {
                        Text("스프린트 · " + task.status).font(.caption)
                    }
                    if page == .incidentLog && row.status != "확인함" {
                        Button("확인") { run("ack",["id":row.id,"count":row.count ?? 0]) }
                    }
                    if row.warning && page != .protection {
                        Button("작업 등록") {
                            do { try OperationTask.add(row, store:sprint, group:role); status="스프린트 수신함에서 확인하세요." }
                            catch { self.error = error.localizedDescription }
                        }
                    }
                }.disabled(busy)
            }
            if filtered.count>limit { Button("더 보기") { limit+=40 } }
        } header: { Text(page == .incidentLog ? "사건함" : page == .protection ? "최근 검색 결과 · 최대 100건" : "관측 기록") }
    }

    private func itemLabel(_ row: OperationItem) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(verbatim:row.title).fontWeight(.medium).textSelection(.enabled)
            if page == .incidentLog { Text(verbatim: row.id).font(.caption.monospaced()).textSelection(.enabled) }
            Text(verbatim:row.status).foregroundStyle(row.warning ? Color.orange : Color.secondary)
            Text(verbatim:row.detail).font(.caption).foregroundStyle(.secondary).lineLimit(3).textSelection(.enabled)
        }
    }
}

enum OperationTask {
    static func reference(_ item: OperationItem, group: String) -> String {
        "maru://observation/" + group + "/" + item.id.addingPercentEncoding(withAllowedCharacters:.alphanumerics)!
    }
    @MainActor static func add(_ item: OperationItem, store: SprintStore, group: String) throws {
        let ref = reference(item, group: group)
        let title = String((item.revision == nil ? "운영 상태 재확인" : "보안공지 확인 · "+item.title).prefix(100))
        guard store.update({ data in
            if data.tasks.contains(where:{$0.externalID == ref}) || data.trash.contains(where:{$0.tasks.contains(where:{$0.externalID == ref})}) {
                throw SprintIssue("기존 작업 또는 휴지통을 확인하세요.")
            }
            let citation = [item.url,item.revision].compactMap { $0 }.joined(separator:"\n")
            let note = SprintNote(project:"",revisions:[SprintRevision(title:title,body:ref+"\n"+citation)])
            data.notes.append(note)
            let task = SprintTask(project:"",title:title,criteria:"현재 판본과 적용 대상을 대조하고 검증 결과를 기록하세요.",next:"연결된 자료에서 원문과 정정 여부를 확인하세요.",sourceIDs:[note.id], externalID:ref)
            try SprintSchedule.saveTask(task,replacing:nil,in:&data)
        }) else { throw SprintIssue(store.error) }
    }
}

struct NoticeEditor: View {
    let item: OperationItem
    @ObservedObject var sprint: SprintStore
    let save: ([String:Any]) async throws -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var patch: OperationItem.Patch
    @ViewState private var saving = false

    init(item: OperationItem, sprint: SprintStore, save: @escaping ([String:Any]) async throws -> Void) {
        self.item = item
        self.sprint = sprint
        self.save = save
        _patch = ViewState(initialValue: item.patch ?? OperationItem.Patch())
    }
    @ViewState private var buildChecked = false
    @ViewState private var restartChecked = false
    @ViewState private var serviceChecked = false
    @ViewState private var regressionChecked = false
    private var complete: Bool {
        let product = !patch.product.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let version = !patch.version.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard product == version, !patch.note.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              product || (patch.response == "미정" && !["영향 확인","영향 없음"].contains(patch.verdict)) else { return false }
        return patch.response != "검증 완료" || (["영향 확인","영향 없음"].contains(patch.verdict) &&
            buildChecked && restartChecked && serviceChecked && regressionChecked &&
            !patch.proof.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
    }
    @ViewState private var history:[OperationItem] = []
    @ViewState private var message = ""
    var body: some View {
        Form {
            Section("원문 근거") {
                Text(verbatim:item.title).font(.headline)
                Text(verbatim:item.detail).textSelection(.enabled)
                if let link=item.url.flatMap(URL.init(string:)) { Link("공식 원문 열기",destination:link) }
                Button("지식 저장소에 공개 근거 연결 · 정정 추적") {
                    Task {
                        do {
                            let directory=try await OperationsEvent.request("evidence",["id":item.id]).message
                            let folder=try await KnowledgeVolume.register(URL(fileURLWithPath:directory))
                            let library=KnowledgeStore.shared
                            if let source=library.sources.first(where:{ KnowledgeVolume.overlaps($0.folder,folder) }) {
                                library.focus=source.id
                            } else {
                                let source=KnowledgeSource(name:"공개 보안공지",folder:folder)
                                try await library.register(source)
                            }
                            message="자료를 저장했습니다. 지식관리에서 색인 후 전문가 근거로 선택하세요."
                        } catch { message=error.localizedDescription }
                    }
                }
                DisclosureGroup("판본 이력 \(history.count)건") { ForEach(history.indices,id:\.self) { i in
                    Text(verbatim:history[i].title+" · "+history[i].status+" · "+history[i].detail).font(.callout)
                }}
            }
            Section("사용자 판정 · 기사만으로 확정하지 마세요") {
                TextField("로컬 제품·기기 별칭",text:$patch.product)
                TextField("관측한 판본·빌드",text:$patch.version)
                Picker("영향",selection:$patch.verdict) { ForEach(["검토 후보","근거 부족","영향 확인","영향 없음","판정 충돌"],id:\.self) { Text($0) } }
                TextField("공급사 근거·적용 조건",text:$patch.note,axis:.vertical).lineLimit(2...5)
                Picker("대응",selection:$patch.response) {
                    ForEach(["미정","패치 미제공","완화 가능","패치 가능","적용 대기","재검증 필요","검증 완료"],id:\.self) { Text($0) }
                }
                if patch.response == "검증 완료" {
                    Toggle("설치 빌드 재조회",isOn:$buildChecked)
                    Toggle("재시작 필요 여부 확인",isOn:$restartChecked)
                    Toggle("서비스 상태 확인",isOn:$serviceChecked)
                    Toggle("기능 회귀 확인",isOn:$regressionChecked)
                    TextField("직접 확인한 결과와 근거",text:$patch.proof,axis:.vertical).lineLimit(2...5)
                }
                Text("영향·대응은 직접 기록합니다. 패치 설치나 외부 전송은 하지 않습니다.").font(.caption)
                Button("스프린트 수신함에 등록") {
                    do { try OperationTask.add(item,store:sprint,group:"notice"); message="등록했습니다." }
                    catch { message=error.localizedDescription }
                }
                Text(message)
            }
            HStack { Button("닫기") { dismiss() }; Spacer(); Button("판정 저장") {
                saving = true
                Task {
                    defer { saving = false }
                    do {
                        try await save(["id":item.id,"revision":item.revision ?? "","note":patch.note,"verdict":patch.verdict,
                              "product":patch.product,"version":patch.version,"response":patch.response,"proof":patch.proof,
                              "buildChecked":buildChecked,"restartChecked":restartChecked,"serviceChecked":serviceChecked,
                              "regressionChecked":regressionChecked])
                        dismiss()
                    } catch { message = error.localizedDescription }
                }
            }.disabled(!complete).keyboardShortcut(.defaultAction) }
        }.formStyle(.grouped).disabled(saving).interactiveDismissDisabled(saving)
        .frame(minWidth:540,idealWidth:610,minHeight:460,idealHeight:640)
        .onChange(of: [patch.product,patch.version]) {
            buildChecked=false; restartChecked=false; serviceChecked=false; regressionChecked=false
            if patch.response == "검증 완료" { patch.response="재검증 필요"; patch.proof="" }
        }.task {
            do { history=try await OperationsEvent.request("history",["id":item.id]).rows }
            catch { message=error.localizedDescription }
        }
    }
}

private struct ChannelSettings: View {
    @ObservedObject private var channel = NotificationChannel.shared
    @ViewState private var address=""
    @ViewState private var token=""
    @ViewState private var reader=""
    @ViewState private var mode="꺼짐"
    @ViewState private var restricted=false
    @ViewState private var local=false
    @ViewState private var qr:NSImage?
    var body: some View {
        Section("알림 전달") {
            Toggle("macOS 알림",isOn:$local)
            Picker("ntfy",selection:$mode) { ForEach(["꺼짐","발행","구독","양방향"],id:\.self) { Text($0) } }
            TextField("https://서버/토픽",text:$address).onChange(of:address) { _,_ in qr=nil; restricted=false; token=""; reader="" }
            if mode != "꺼짐" {
                if mode != "구독" { SecureField("발행 토큰 · 쓰기 권한",text:$token) }
                if mode != "발행" { SecureField("구독 토큰 · 읽기 권한",text:$reader) }
                Text("토큰은 키체인에 저장합니다. 토픽별 최소 권한을 사용하세요.").font(.caption)
                Toggle("읽기·쓰기 권한이 제한된 토픽임을 확인했습니다.",isOn:$restricted)
            }
            HStack {
                Button("설정 저장") { Task {
                    do { try await channel.configure(address:address,mode:mode,token:token,reader:reader,local:local,restricted:restricted); token=""; reader="" }
                    catch { channel.status=error.localizedDescription }
                }}
                Button("시험 발송") { Task {
                    do { try await channel.test(address,tokenRequired:channel.address == address && !address.isEmpty) }
                    catch { channel.status="전송 실패 · 주소와 인증을 확인하세요." }
                }}.disabled(address.isEmpty || (channel.address==address && channel.mode=="구독"))
                Button("주소 복사") {
                    guard (try? NotificationChannel.endpoint(address)) != nil else { channel.status="토픽 주소를 확인하세요.";return }
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(address,forType:.string)
                }
                Button("구독 QR") {
                    guard (try? NotificationChannel.endpoint(address)) != nil else { channel.status="토픽 주소를 확인하세요.";return }
                    let filter = CIFilter.qrCodeGenerator(); filter.message=Data(address.utf8)
                    if let image=filter.outputImage?.transformed(by:.init(scaleX:5,y:5)) {
                        let rep=NSCIImageRep(ciImage:image); let ns=NSImage(size:rep.size); ns.addRepresentation(rep); qr=ns
                    }
                }
            }
            if let qr { Image(nsImage:qr).interpolation(.none); Button("QR 가리기") { self.qr=nil } }
            if !channel.subscriptionStatus.isEmpty { Text(channel.subscriptionStatus).font(.callout) }
            if !channel.status.isEmpty { Text(channel.status).font(.callout) }
        }.onAppear { address=channel.address; mode=channel.mode;local=channel.local }
    }
}
