import SwiftUI
import AppKit
import Security
import UniformTypeIdentifiers

struct StudioPage {
    let key, title, icon, hint: String
    var folder = false
    var input = false
    var placeholder = "새 프로젝트 이름"
    static let items: [StudioPage] = [
        StudioPage(key:"java",title:"eGovFrame · Spring",icon:"cup.and.saucer",hint:"프로젝트의 선언과 Wrapper를 읽습니다. 빌드 스크립트는 실행하지 않습니다.",folder:true),
        StudioPage(key:"database",title:"데이터베이스",icon:"cylinder.split.1x2",hint:"기본 포트와 사용자 서비스를 확인합니다. 설치와 실행은 별도이며 데이터는 삭제하지 않습니다."),
        StudioPage(key:"containers",title:"컨테이너",icon:"shippingbox.fill",hint:"로컬 엔진만 사용합니다. 실행 중인 컨테이너는 중지한 뒤 삭제하세요. Compose와 Dockerfile은 신뢰하는 프로젝트에서만 실행하세요.",folder:true),
        StudioPage(key:"projects",title:"프로젝트",icon:"folder.badge.plus",hint:"새 프로젝트 이름을 입력하고 프로젝트 분류과 언어를 선택하세요. 선택한 기존 폴더는 조회만 합니다.",folder:true,input:true),
        StudioPage(key:"terminal",title:"터미널",icon:"terminal",hint:"Ghostty에서 Herdr와 OMP를 실행합니다. Git 프로젝트를 선택하면 CodeGraph 인덱스를 만들거나 갱신할 수 있습니다.",folder:true),
        StudioPage(key:"access",title:"SSH 설정",icon:"key",hint:"~/.ssh/config에서 확인이 필요한 설정을 찾습니다. 추가 설정 파일은 읽지 않으며 서버에 연결하지 않습니다."),
        StudioPage(key:"fleet",title:"모델 관리",icon:"desktopcomputer",hint:"연결 후 모델을 고르세요. 승인한 질문만 선택한 서버에 보냅니다.",folder:true,input:true,placeholder:"선택한 모델에 보낼 질문"),
        StudioPage(key:"agents",title:"워크트리",icon:"person.2",hint:"신뢰하는 Git 프로젝트에서 작업별 워크트리를 만들고 단계마다 결과와 변경 사항을 검토합니다.",folder:true,input:true,placeholder:"작업 목표 또는 지시 사항"),
        StudioPage(key:"delivery",title:"파일 무결성",icon:"building.columns",hint:"반입할 파일은 전용 폴더에서만 선택하세요.",folder:true,input:true,placeholder:"승인된 SHA-256"),
        StudioPage(key:"security",title:"공급망",icon:"shield.checkered",hint:"홈이나 디스크 전체가 아닌 승인된 프로젝트 폴더를 선택하세요. 검사 중에는 외부에 연결하지 않습니다. 도구 설치와 Trivy DB 다운로드는 검사와 별도로 승인합니다.",folder:true),
        StudioPage(key:"knowledge",title:"문서 및 산출물",icon:"books.vertical",hint:"README와 docs의 Markdown을 로컬에서 검색합니다. 산출물과 인수인계 자료는 별도 폴더에 저장합니다.",folder:true,input:true,placeholder:"검색어 또는 새 ADR 제목"),
        StudioPage(key:"control",title:"조직 정책 및 감사",icon:"person.badge.shield.checkmark",hint:"등록된 계정으로만 자체 호스팅 서버를 조회합니다. 정책은 다른 승인자가 검토한 뒤 배포합니다.",folder:false,input:true,placeholder:"정책 번호 또는 personal · si · public"),
        StudioPage(key:"tokens",title:"토큰 최적화",icon:"text.magnifyingglass",hint:"도구를 설치한 뒤 에이전트별로 연결하세요. 문서 검색은 프로젝트를 선택하고 인덱스를 만든 뒤 사용합니다.",folder:true,input:true,placeholder:"문서 검색어"),
    ]
    static func at(_ index:Int) -> StudioPage? {
        guard (12...17).contains(index) || (20...26).contains(index) else { return nil }
        let offset = index >= 20 ? index-14 : index-12
        return items.indices.contains(offset) ? items[offset] : nil
    }
}

private struct StudioResult: Decodable {
    struct Row: Decodable {
        struct Action: Decodable, Identifiable { let id, label: String }
        let title, detail: String
        let buttons: [Action]
        let kind, role: String?
        let alias, status: String?
        let checked: Double?
        let ready, warning, findings: Bool?
        var environment: String? = nil
    }
    struct Model: Decodable, Identifiable {
        let id, label: String
        var environment: String? = nil
    }
    struct Agent: Decodable {
        let agent: String
        let states: [String:String]
    }
    var matrix: [Agent]?
    var models: [Model]?
    var rows: [Row]?
    var token, message: String?

    // Keep the caller's cancellation state when moving off the main actor.
    nonisolated static func fetch(_ args:[String],input:String? = nil) async throws -> Self {
        try Task.checkCancellation()
        let data = try queryData("studio",args,input:input)
        try Task.checkCancellation()
        return try JSONDecoder().decode(Self.self,from:data)
    }
}

private struct RepairDraft {
    var problem = ""
    var tests = ""
    static let sample = RepairDraft(
        problem:"정수 배열을 받아 모든 원소의 합을 반환하세요. 빈 배열의 합은 0입니다.",
        tests:"""
        [
          {"input":[1,2,3],"expected":6},
          {"input":[-5,3],"expected":-2},
          {"input":[],"expected":0}
        ]
        """)

    func validated() -> (text:String,notice:String) {
        guard !problem.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty else {
            return ("","문제를 입력하세요.")
        }
        let limit = "문제와 테스트를 합친 전송 JSON은 UTF-8 기준 8192바이트 이하여야 합니다."
        guard problem.utf8.count <= 8192, tests.utf8.count <= 8192 else { return ("",limit) }
        guard let cases = try? JSONSerialization.jsonObject(with:Data(tests.utf8)) as? [[String:Any]],
              (1...32).contains(cases.count),
              cases.allSatisfy({ $0.count == 2 && $0["input"] != nil && $0["expected"] != nil }) else {
            return ("","input과 expected가 있는 객체 1~32개를 JSON 배열로 입력하세요.")
        }
        guard let data = try? JSONSerialization.data(withJSONObject:["problem":problem,"tests":cases],options:[.withoutEscapingSlashes]),
              data.count <= 8192 else { return ("",limit) }
        return (String(decoding:data,as:UTF8.self),"테스트 \(cases.count)개 · 전송 JSON \(data.count) / 8192 B")
    }
}

@MainActor final class ManagementRemoteStatus: ObservableObject {
    struct Row: Identifiable {
        let id, alias, status: String
        let checked: Date?
        let needsAttention, verified: Bool
    }

    static let shared = ManagementRemoteStatus()
    @Published private(set) var rows: [Row] = []
    fileprivate let model = StudioModel()

    // Reads local registration and cached evidence only, never an SSH probe.
    func reload() {
        guard !model.busy, !model.confirming else { return }
        if model.tokenTab == "servers" { model.refresh() }
        else { model.select("tokens", mode:"servers") }
    }

    fileprivate func display(_ results: [StudioResult.Row]) {
        rows = results.compactMap { row in
            guard let role = row.role, let alias = row.alias, let status = row.status else { return nil }
            return Row(id:role,alias:alias,status:status,checked:row.checked.map { Date(timeIntervalSince1970:$0) },
                       needsAttention:row.warning ?? true,verified:row.ready == true)
        }
    }

    fileprivate func updating(_ action: String) {
        rows = rows.map { row in
            guard action.hasPrefix(row.id + "-") else { return row }
            let progress = action.hasSuffix("-update") ? "업데이트 중" : action.hasSuffix("-setup") ? "복구 중" : "확인 중"
            return Row(id:row.id,alias:row.alias,status:progress,
                       checked:row.checked,needsAttention:false,verified:false)
        }
    }
}

@MainActor private final class StudioModel: ObservableObject {
    @Published var rows:[StudioResult.Row] = []
    @Published var folder:String?
    @Published var name = ""
    @Published var busy = false
    @Published var message = ""
    @Published private(set) var loadFailed = false
    @Published var preview = ""
    @Published var confirming = false
    @Published var reviewingQuestion = false
    @Published private(set) var models:[StudioResult.Model] = []
    @Published private(set) var modelA = ""
    @Published private(set) var modelB = ""
    @Published private(set) var fallbackID = ""
    @Published var repair = RepairDraft() {
        didSet {
            repairInput = repair.validated()
            if !pending.isEmpty { clearApproval() }
        }
    }
    private(set) var repairInput = RepairDraft().validated()
    func offersRepair(_ id:String) -> Bool {
        tokenTab == "repair" && rows.contains { $0.buttons.contains { $0.id == id } }
    }
    var reviewModel:String {
        guard tokenTab == "repair" else { return modelA }
        return pending.dropFirst(2).first == "repair-delegate" ? fallbackID : "원격 LLM · 자동 선택"
    }
    @Published var section = "docker"
    @Published var tokenTab = "tools"
    @Published var matrix:[StudioResult.Agent] = []
    @Published var catalogRevision = 0
    @Published private(set) var unlinkRevision = 0
    private var inputs:[String:(name:String,folder:String?,a:String,b:String)] = [:]
    private var initialFolder:String?
    private var mode = ""

    func switchTab(_ tab:String) {
        guard !busy || reading, tab != tokenTab else { return }
        inputs[tokenTab] = (name,folder,modelA,modelB)
        tokenTab = tab
        let saved = inputs[tab]
        name = saved?.name ?? ""
        folder = saved == nil ? initialFolder : saved?.folder
        modelA = saved?.a ?? ""
        modelB = saved?.b ?? ""
        models = []
        load()
    }

    func exportReport() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.plainText]
        panel.nameFieldStringValue = "MARU-측정-보고서.txt"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let report = rows.map { $0.title + "\n" + $0.detail }.joined(separator:"\n\n")
        do {
            try ("MARU 측정 보고서\n\n"+report+"\n").write(to:url,atomically:true,encoding:.utf8)
            message = "보고서 저장 완료 · "+url.lastPathComponent
        } catch { message = error.localizedDescription }
    }
    @Published var service = ""
    @Published var tag = ""
    @Published var namespace = "default"
    @Published var search = ""
    @Published var editing: String?
    var removalTitle: String? {
        pending.count > 2 ? removalTitle(for:pending[2]) : nil
    }
    func removalTitle(for id:String) -> String? {
        if page == "security" && id.hasPrefix("remove-") { return "도구 제거" }
        if Self.removesContainer(id) { return "컨테이너 삭제" }
        if id == "qmd-remove" { return "인덱스 삭제" }
        if id == "repair-clear" { return "결과 삭제" }
        if id.hasPrefix("unlink-") { return "연결 제거" }
        return nil
    }
    static func removesContainer(_ id:String) -> Bool {
        id.hasPrefix("OrbStack-rm-") || id.hasPrefix("Docker-rm-")
    }
    private var draft = ""
    private var pending:[String] = []
    var reviewingDatabase:Bool { page == "security" && pending.count > 2 && pending[2] == "update-trivy-db" }
    private var page = ""
    private var generation = 0
    private var statusTask:Task<Void,Never>?
    var reading:Bool { statusTask != nil }

    func cancelStatus() {
        guard let statusTask else { return }
        statusTask.cancel()
        self.statusTask = nil
        busy = false
    }
    func clearApproval() {
        pending = []
        preview = ""
        confirming = false
        reviewingQuestion = false
    }
    func updateModels(_ available:[StudioResult.Model]) {
        clearApproval()
        models = available
        if tokenTab == "repair" {
            if !offersRepair("repair-delegate") || !models.contains(where:{$0.id == fallbackID}) { fallbackID = "" }
            return
        }
        let brain = models.first { $0.id.hasSuffix("/brain-uncensored") }?.id
        let apple = models.first { $0.id == "apple/on-device" }?.id
        if !models.contains(where:{$0.id == modelB}) { modelB = "" }
        if !models.contains(where:{$0.id == modelA}) {
            modelA = [brain,apple].compactMap{$0}.first{$0 != modelB} ?? ""
        }
        if modelB.isEmpty {
            modelB = [apple,brain].compactMap{$0}.first{$0 != modelA} ?? ""
        }
    }
    func chooseModel(_ id:String,second:Bool) {
        guard !busy, models.contains(where:{$0.id == id}) else { return }
        clearApproval()
        if tokenTab == "repair" {
            if offersRepair("repair-delegate") { fallbackID = id }
        } else if second {
            modelB = id == modelA ? "" : id
        } else {
            modelA = id
            if modelA == modelB { modelB = "" }
        }
    }
    func canPlan(_ id:String) -> Bool {
        switch id {
        case "lab-compare":
            return tokenTab == "lab" && !modelA.isEmpty && !modelB.isEmpty && modelA != modelB
        case "solve-ask":
            return tokenTab == "solve" && !modelA.isEmpty && hasInput
        case "qmd-search", "ask":
            return hasInput
        case "repair-run","repair-delegate":
            return offersRepair(id) && !repairInput.text.isEmpty && (id == "repair-run" || !fallbackID.isEmpty)
        case "repair-clear":
            return offersRepair(id)
        default: return true
        }
    }
    var hasInput: Bool {
        name.utf8.count <= 8192 && !name.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty
    }
    private func options(status:Bool = false) -> [String] {
        if page == "tokens" {
            var flags = ["--tab",tokenTab]
            if !status && (tokenTab == "lab" || tokenTab == "solve") && !modelA.isEmpty { flags += ["--model-a",modelA] }
            if !status && tokenTab == "lab" && !modelB.isEmpty { flags += ["--model-b",modelB] }
            if let folder, ["agents","index","solve"].contains(tokenTab) { flags += ["--folder",folder] }
            if !status && ["index","solve"].contains(tokenTab) && !name.isEmpty { flags.append("--stdin") }
            return flags
        }
        if page == "containers" {
            var flags = ["--section",section]
            if let folder { flags += ["--folder",folder] }
            if section == "files" { flags += ["--service="+service,"--tag="+tag] }
            if section == "kube" { flags += ["--namespace="+namespace] }
            return flags
        }
        return (page == "access" ? ["--compact"] : []) + (folder.map{["--folder",$0]} ?? []) + (name.isEmpty ? [] : ["--stdin"])
    }
    func select(_ key:String,_ initial:String? = nil,mode:String = "") {
        if key != page || initialFolder != initial || self.mode != mode {
            page = key
            self.mode = mode
            initialFolder = initial
            inputs.removeAll()
            // Entering token tools from a project means its CodeGraph and document index.
            tokenTab = mode == "bench" ? "solve" : mode == "servers" ? "servers" : key == "tokens" && initial != nil ? "index" : "tools"
            models = []; matrix = []; modelA = ""; modelB = ""; fallbackID = ""
            repair = RepairDraft()
            section = key == "containers" && initial != nil ? "files" : "docker"
            service = ""; tag = ""; search = ""; namespace = "default"; editing = nil
            folder = initial
            name = ""
            draft = ""
            rows = []
            message = ""
        }
        load()
    }
    func pick() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK {
            folder = panel.url?.resolvingSymlinksInPath().path
            service = ""; tag = ""; search = ""
            if page == "containers" && section == "docker" { section = "files" }
            load()
        }
    }
    func load() {
        clearApproval()
        cancelStatus()
        if busy { generation += 1; return }
        if !rows.isEmpty { rows = [] }
        if !matrix.isEmpty { matrix = [] }
        run([page,"status"] + options(status:true))
    }
    func refresh() {
        cancelStatus()
        guard !busy else { return }
        clearApproval()
        // Keep the current form mounted while refreshing the same selection.
        run([page,"status"] + options(status:true))
    }
    func actionOptions(_ id:String) -> [String] {
        switch id {
        case "repair-run": return options() + ["--stdin"]
        case "repair-delegate": return options() + ["--model-b",fallbackID,"--stdin"]
        default: return options()
        }
    }
    private func actionInput(_ id:String) -> String {
        switch id {
        case "repair-run","repair-delegate": return repairInput.text
        case "repair-clear": return ""
        default: return name
        }
    }
    func plan(_ id:String) {
        guard !busy, canPlan(id) else {return}
        clearApproval()
        draft = actionInput(id)
        run([page,"plan",id] + actionOptions(id))
    }
    var canApply:Bool {
        !busy && pending.count >= 4 && pending.first == page && actionInput(pending[2]) == draft &&
            canPlan(pending[2]) && pending.dropFirst(4).elementsEqual(actionOptions(pending[2]))
    }
    func apply() {
        guard canApply else { return }
        let accepted = pending
        clearApproval()
        run(accepted)
    }
    private func display(_ result:StudioResult) {
        rows = result.rows ?? []
        if tokenTab == "servers" { ManagementRemoteStatus.shared.display(rows) }
        matrix = result.matrix ?? []
        if page == "tokens" && ["lab","solve","repair"].contains(tokenTab) {
            updateModels(result.models ?? [])
        }
    }
    func fetch(_ args:[String]) async throws -> StudioResult {
        let input = args.contains("--stdin") ? (args[1]=="status" ? "" : draft) : nil
        guard (input?.utf8.count ?? 0) <= 8192 else { throw NSError(domain:"MARU",code:1,userInfo:[NSLocalizedDescriptionKey:"입력은 8 KiB 이하로 제한됩니다."]) }
        return try await StudioResult.fetch(args,input:input)
    }
    private func run(_ args:[String]) {
        guard !busy else { return }
        busy = true
        message = ""
        loadFailed = false
        let ticket = generation
        let status = args[1] == "status"
        if tokenTab == "servers", args[1] == "apply" {
            ManagementRemoteStatus.shared.updating(args[2])
        }
        let task = Task {
            defer {
                if !Task.isCancelled {
                    statusTask = nil
                    busy = false
                    if generation != ticket { load() }
                }
            }
            do {
                // Coalesce rapid tab changes before starting a CLI process.
                if status { try await Task.sleep(for:.milliseconds(100)) }
                guard ticket == generation else { return }
                let reply = try await fetch(args)
                guard !Task.isCancelled, generation == ticket else { return }
                if let token = reply.token {
                    preview = reply.message ?? ""
                    pending = [page,"apply",args[2],token] + Array(args.dropFirst(3))
                    if ["solve-ask","repair-run","repair-delegate"].contains(args[2]) { reviewingQuestion = true }
                    else { confirming = true }
                } else if reply.rows != nil {
                    display(reply)
                } else {
                    message = reply.message ?? "완료"
                    if page == "fleet" && args[1] == "apply" && args[2].hasPrefix("unlink-") {
                        unlinkRevision += 1
                        catalogRevision += 1
                    }
                    let result = try await fetch([page,"status"]+options(status:true))
                    if generation == ticket { display(result) }
                }
            } catch {
                if !Task.isCancelled, generation == ticket {
                    if tokenTab == "servers" {
                        if args[1] == "apply",
                           let latest = try? await fetch([page,"status"]+options(status:true)) {
                            display(latest)
                        } else if status || args[1] == "apply" {
                            loadFailed = true
                            ManagementRemoteStatus.shared.display([])
                        }
                    } else if page == "security", args[1] == "apply" {
                        if let latest = try? await fetch([page,"status"]+options(status:true)) {
                            guard generation == ticket else { return }
                            display(latest)
                        } else {
                            rows = []; loadFailed = true
                        }
                    } else if status {
                        rows = []; matrix = []; loadFailed = true
                    }
                    message = error.localizedDescription
                }
            }
        }
        if status || (tokenTab == "servers" && args[1] == "plan") { statusTask = task }
    }
}

struct StudioPanel: View {
    let page: StudioPage
    let refresh: Int
    let initialFolder: String?
    var openReports: (() -> Void)? = nil
    var mode:String = ""
    @StateObject private var model = StudioModel()
    var body: some View {
        StudioContent(page:page,refresh:refresh,initialFolder:mode == "servers" ? nil : initialFolder,
                      openReports:openReports,mode:mode,model:mode == "servers" ? ManagementRemoteStatus.shared.model : model)
    }
}

private struct RemoteRegistrationKey: EnvironmentKey {
    static let defaultValue = false
}

extension EnvironmentValues {
    var remoteModelRegistration: Bool {
        get { self[RemoteRegistrationKey.self] }
        set { self[RemoteRegistrationKey.self] = newValue }
    }
}

private struct StudioContent: View {
    @Environment(\.remoteModelRegistration) private var remote
    let page: StudioPage
    let refresh: Int
    let initialFolder: String?
    let openReports: (() -> Void)?
    let mode: String
    @ObservedObject var model: StudioModel

    var body: some View {
        if page.key == "access" {
            AccessSection(scope:page.key,refresh:refresh)
        }
        if page.key == "fleet" {
            LocalAISection(studio:model,hint:page.hint).disabled(model.busy)
            OMPCatalog(refresh:refresh,revision:model.catalogRevision)
            AccessSection(scope:page.key)
        }
        Section {
            if page.key == "access" {
                WBSectionTitle("SSH 설정 점검",symbol:"key")
                Text(page.hint).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                ForEach(model.rows.indices,id:\.self) { index in
                    let row = model.rows[index]
                    LabeledContent(row.title) {
                        Text(row.detail).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                    }
                }
            } else if page.key == "security" {
                WBSectionTitle("검사 대상",symbol:"folder")
                Text(page.hint).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            } else if page.key == "tokens" && mode == "servers" {
                WBSectionTitle("원격 도구",symbol:"server.rack",tint:.orange)
                Text("연결 점검을 승인하면 이 Mac과 원격의 버전을 비교합니다. 15분 안에 관리 도구 업데이트와 누락 항목 복구를 각각 검토하세요. 외부 설치는 변경하지 않습니다.")
                    .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
            } else if page.key == "tokens" {
                StudioTabs(model:model,bench:mode == "bench")
            } else if page.key != "fleet" {
                DisclosureGroup("사용 안내") {Text(page.hint).foregroundStyle(.secondary)}
            }
            if page.key == "containers" {
                Picker("관리 대상",selection:Binding(get:{model.section},set:{ section in
                    model.section = section; model.search = ""; model.load()
                })) {
                    Text("Docker").tag("docker")
                    Text("프로젝트 파일").tag("files")
                    Text("Kubernetes").tag("kube")
                }.pickerStyle(.segmented)
            }
            if page.key == "agents", let initialFolder {
                LabeledContent("프로젝트",value:initialFolder).textSelection(.enabled)
            } else if page.folder && (page.key != "containers" || model.section != "docker") &&
                (page.key != "tokens" || ["agents","index","solve"].contains(model.tokenTab)) {
                HStack {
                    if page.key == "security" {
                        Button(model.folder == nil ? "검사 폴더 선택…" : "폴더 변경…") { model.pick() }
                            .buttonStyle(.borderedProminent)
                        if model.folder == nil { Text("선택 후 설치된 도구로 검사할 수 있습니다.").foregroundStyle(.secondary) }
                    } else {
                        Button(page.key=="fleet" ? "기록 또는 프로젝트 선택…" : "프로젝트 선택…") { model.pick() }
                    }
                    if let path = model.folder {
                        Text(path).lineLimit(1).truncationMode(.middle).help(path)
                        Button("해제") { model.folder = nil; model.service = ""; model.tag = ""; model.load() }
                            .accessibilityLabel("폴더 선택 해제")
                    }
                }
            }
            if page.key == "containers" { ContainerOptions(model:model).disabled(model.busy) }
            if page.key == "agents" {
                TextField(page.placeholder,text:$model.name,axis:.vertical)
                    .lineLimit(3...10).textFieldStyle(.roundedBorder)
                Text("새 작업 목표는 500자 이내로 입력하세요.").font(.caption).foregroundStyle(.secondary)
            } else if page.key == "tokens" && model.tokenTab == "index" {
                HStack {
                    TextField(page.placeholder, text: $model.name).textFieldStyle(.roundedBorder)
                    Button("문서 검색", systemImage: "magnifyingglass") { model.plan("qmd-search") }
                        .disabled(model.busy || !model.canPlan("qmd-search") ||
                                  !model.rows.contains { $0.buttons.contains { $0.id == "qmd-search" } })
                }
            } else if page.input && page.key != "fleet" && page.key != "tokens" {
                TextField(page.placeholder,text:$model.name).textFieldStyle(.roundedBorder)
            }
            if page.key == "tokens" && (model.tokenTab == "solve" || model.tokenTab == "lab") {
                if model.models.isEmpty {
                    if !model.busy { Text("사용 가능한 OMP 모델이 없습니다. OMP 연결과 인증을 확인한 뒤 새로고침하세요.").foregroundStyle(.secondary) }
                } else {
                    OMPModelPicker(model:model,second:false)
                    if model.tokenTab == "lab" {
                        OMPModelPicker(model:model,second:true)
                        if !model.canPlan("lab-compare") {
                            Text("비교하려면 서로 다른 OMP 모델 두 개를 선택하세요.").foregroundStyle(.secondary)
                        }
                    }
                }
            }
            if page.key == "tokens" && model.tokenTab == "solve" {
                TextField("질문",text:$model.name,prompt:Text("첫 줄에 질문이나 심볼 이름, 다음 줄부터 비민감 로그 입력"),axis:.vertical)
                    .lineLimit(3...8).textFieldStyle(.roundedBorder)
            }
            if page.key == "tokens" && ["solve","index"].contains(model.tokenTab) && model.name.utf8.count > 8192 {
                Text("입력을 8 KiB 이하로 줄이세요.").foregroundStyle(.orange)
            }
            if page.key == "tokens" && model.tokenTab == "repair" { RepairForm(model:model) }
            let statusTitle = mode == "bench" ? "벤치마크" : page.title
            if model.busy && model.reading {
                if mode == "servers" && model.rows.isEmpty {
                    WBLoading("마지막 원격 점검 결과 확인 중…")
                } else if model.rows.isEmpty && model.matrix.isEmpty && !["tokens","containers","fleet"].contains(page.key) {
                    WBLoading("\(statusTitle) 상태 확인 중…")
                } else {
                    WBInlineProgress(mode == "servers" ? "저장된 결과 갱신 중…" : "\(statusTitle) 갱신 중…")
                }
            } else if model.busy {
                HStack {
                    ProgressView().controlSize(.small)
                    if mode == "servers" { Text("원격 도구 작업 처리 중…") }
                    else if page.key == "security" { Text("공급망 작업을 처리하고 있습니다…") }
                    else if model.tokenTab == "lab" { Text("문제와 근거를 비교하고 있습니다…") }
                    else if model.tokenTab == "repair" { Text("처리 중입니다. 코드 생성과 테스트에는 몇 분이 걸릴 수 있습니다.") }
                    else { Text("\(statusTitle) 작업 처리 중…") }
                }
            }
            if model.loadFailed && !model.busy {
                WBRecovery(title:statusTitle + " 조회 실패",detail:model.message) { model.load() }
            } else if !model.message.isEmpty {
                WBNotice(model.message)
            }
        }.disabled(model.busy && !(model.reading && (page.key == "tokens" || page.key == "containers")))
        .onChange(of:[page.key,initialFolder,mode],initial:true) { _,_ in
            if mode == "servers" {
                ManagementRemoteStatus.shared.reload()
            } else {
                model.select(page.key,initialFolder,mode:mode)
            }
        }
        .onDisappear {
            if mode == "servers" { model.clearApproval() }
            model.cancelStatus()
        }
        .onChange(of:refresh) { _,_ in model.refresh() }
        .confirmationDialog(model.reviewingDatabase ? "Trivy DB 외부 다운로드 확인" : mode == "servers" ? "원격 대상 및 영향 확인" : "작업 확인",isPresented:$model.confirming,titleVisibility:.visible) {
            if let title = model.removalTitle {
                Button(title,role:.destructive) { model.apply() }
            } else {
                Button(model.reviewingDatabase ? "DB 다운로드 및 교체 승인" : mode == "servers" ? "승인 및 실행" : "계속") { model.apply() }
                    .disabled(!model.canApply)
            }
            Button("취소",role:.cancel) { model.clearApproval() }
        } message: { Text(model.preview) }
        .sheet(isPresented:Binding(get:{model.reviewingQuestion},set:{ if !$0 { model.clearApproval() } })) {
            VStack(alignment:.leading,spacing:12) {
                HStack(spacing:12) {
                    WBIcon("arrow.up.right.square",tint:.orange,size:40)
                    VStack(alignment:.leading,spacing:4) {
                        Text(model.tokenTab == "repair" ? "코딩 작업과 전송 내용 확인" : "질문과 전송할 근거 확인").font(.title2.bold())
                        Text(verbatim:model.reviewModel).foregroundStyle(.secondary).textSelection(.enabled)
                    }
                }
                WBNotice("아래 내용이 선택한 모델로 전송됩니다. 비밀 키와 개인 정보가 포함되어 있으면 취소하세요.",symbol:"lock.shield",tint:.orange)
                Divider()
                ScrollView {
                    Text(verbatim:model.preview).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                        .frame(maxWidth:.infinity,alignment:.leading)
                }
                Divider()
                HStack {
                    Spacer()
                    Button("취소") { model.clearApproval() }.keyboardShortcut(.cancelAction)
                    Button("전송") { model.apply() }.buttonStyle(.borderedProminent)
                        .disabled(!model.canApply || model.preview.isEmpty)
                }
            }.padding(20).frame(minWidth:600,idealWidth:720,minHeight:460,idealHeight:600)
        }
        if page.key == "security" {
            SupplyRows(model:model,openReports:openReports)
        } else if page.key != "access" {
            standardRows
        }
    }

    @ViewBuilder private var standardRows: some View {
        if model.tokenTab == "agents", !model.matrix.isEmpty {
            let rows = model.rows
            let grouped = Dictionary(grouping:rows.indices) { index in
                let title = rows[index].title
                return model.matrix.first { title == $0.agent || title.hasPrefix($0.agent + " · ") }?.agent
            }
            Section("에이전트별 연동") {
                ForEach(model.matrix,id:\.agent) { agent in
                    DisclosureGroup {
                        ForEach(grouped[agent.agent] ?? [],id:\.self) { index in
                            resultRow(rows[index])
                        }
                    } label: {
                        VStack(alignment:.leading,spacing:4) {
                            Text(agent.agent).font(.headline)
                            Text("RTK: \(agent.states["rtk"] ?? "미확인") · Context Mode: \(agent.states["context-mode"] ?? "미확인") · QMD: \(agent.states["qmd"] ?? "미확인")")
                                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        }
                    }
                }
            }.disabled(model.busy)
            Section {
                ForEach(grouped[nil] ?? [],id:\.self) { index in resultRow(rows[index]) }
            }.disabled(model.busy)
        } else {
            Section {
                ForEach(model.rows.indices,id:\.self) { index in
                    let row = model.rows[index]
                    if (page.key != "fleet" || row.environment == nil || row.environment == (remote ? "remote" : "local")) &&
                        (page.key != "containers" || model.search.isEmpty || (row.title+" "+row.detail).localizedCaseInsensitiveContains(model.search)) &&
                        (page.key != "delivery" || !row.buttons.contains(where:{$0.id.hasSuffix("-egov") || $0.id.hasSuffix("-spring")})) {
                        resultRow(row)
                    }
                }
            }.disabled(model.busy)
        }
    }

    private func resultRow(_ row: StudioResult.Row) -> some View {
        VStack(alignment:.leading,spacing:6) {
            let isDocumentSearch = row.buttons.contains { $0.id == "qmd-search" }
            if isDocumentSearch {
                DisclosureGroup("터미널에서 문서 검색") {
                    Text(row.detail).font(.callout).foregroundStyle(.secondary)
                        .textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                }
                .disclosureGroupStyle(WBDisclosureStyle())
            } else if model.tokenTab == "repair" && row.title == "제출 코드" {
                DisclosureGroup(row.title) {
                    Button("코드 복사",systemImage:"doc.on.doc") {
                        NSPasteboard.general.clearContents()
                        NSPasteboard.general.setString(row.detail,forType:.string)
                    }
                    Text(verbatim:row.detail).font(.body.monospaced()).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                }
            } else {
                Text(row.title).font(.headline)
                Text(row.detail).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
            }
            if !row.buttons.isEmpty && !isDocumentSearch {
                LazyVGrid(columns:[GridItem(.adaptive(minimum:140),alignment:.leading)],alignment:.leading) {
                    ForEach(row.buttons) { button in
                        if page.key != "fleet" || button.id != "ask" {
                            Button(button.label,role:model.removalTitle(for:button.id) == nil ? nil : .destructive) { model.plan(button.id) }
                                .accessibilityLabel("\(row.title) · \(button.label)")
                                .disabled(!model.canPlan(button.id))
                        }
                    }
                }.buttonStyle(.bordered)
            }
        }.padding(.vertical,3)
    }
}

private struct StudioTabs: View {
    @ObservedObject var model:StudioModel
    let bench:Bool

    private var guide: String {
        switch model.tokenTab {
        case "agents": "에이전트를 펼쳐 도구 연결 상태와 적용할 변경을 확인하세요."
        case "index": "프로젝트를 선택한 뒤 문서 인덱스를 만들거나 검색하세요."
        case "stats": "기록된 사용량과 절감량을 비교하세요. 측정값과 추정치는 다를 수 있습니다."
        case "solve": "모델을 고르고 질문을 입력하세요. 전송 전 내용을 검토할 수 있습니다."
        case "lab": "서로 다른 두 모델의 풀이와 근거를 같은 조건에서 비교합니다."
        case "repair": "코드 생성과 테스트 결과를 확인한 뒤 다음 시도를 결정하세요."
        case "history": "이 Mac에 저장된 측정 결과를 확인하거나 보고서로 내보내세요."
        default: "사용할 도구를 확인한 뒤 에이전트별로 연결하세요."
        }
    }

    var body:some View {
        Picker(bench ? "벤치마크" : "토큰 최적화",selection:Binding(get:{
            let tabs = bench ? ["solve","lab","repair","history"] : ["tools","agents","index","stats"]
            return tabs.contains(model.tokenTab) ? model.tokenTab : tabs[0]
        },set:model.switchTab)) {
            if bench {
                Text("내 문제").tag("solve")
                Text("풀이 비교").tag("lab")
                Text("코딩 테스트").tag("repair")
                Text("측정 이력").tag("history")
            } else {
                Text("도구").tag("tools")
                Text("에이전트").tag("agents")
                Text("문서 인덱스").tag("index")
                Text("절감 통계").tag("stats")
            }
        }.pickerStyle(.segmented).labelsHidden()
        Text(guide).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        if model.tokenTab == "history" {
            Button("보고서 내보내기…",systemImage:"square.and.arrow.up",action:model.exportReport)
                .disabled(model.rows.isEmpty)
        }
    }
}

private struct SupplyRows: View {
    @ObservedObject var model: StudioModel
    let openReports: (() -> Void)?

    var body: some View {
        if !model.rows.isEmpty {
            Section("검사 도구") {
                if !model.rows.contains(where: { $0.kind == "tool" }) {
                    Text("정책에서 허용한 검사 도구가 없습니다.").foregroundStyle(.secondary)
                }
                rows("tool")
            }.disabled(model.busy)
            Section("최근 검사 5회 · 모든 프로젝트") {
                if !model.rows.contains(where: { $0.kind == "history" }) {
                    Text("아직 검사 기록이 없습니다.").foregroundStyle(.secondary)
                } else {
                    Text("경고는 검사 당시의 제한, 탐지는 검토할 항목입니다. DB 갱신만으로 해결되지 않습니다. 이전 기록은 기간별 보고서에서 확인하세요.")
                        .foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                }
                rows("history")
            }
        }
        Section("보고서") {
            if let openReports {
                HStack {
                    Text("기간 지정 및 Markdown 보기").foregroundStyle(.secondary)
                    Spacer()
                    Button("보고서 열기",systemImage:"doc.text") { openReports() }
                }
            }
            rows("report")
        }.disabled(model.busy)
    }

    private func rows(_ kind: String) -> some View {
        ForEach(model.rows.indices,id:\.self) { index in
            let row = model.rows[index]
            if row.kind == kind {
                VStack(alignment:.leading,spacing:6) {
                    HStack {
                        Text(row.title).font(.headline)
                        Spacer()
                        if let ready = row.ready {
                            Label(ready ? "실행 파일 확인" : "준비 필요",
                                  systemImage:ready ? "checkmark.circle.fill" : "circle.dashed")
                                .foregroundStyle(ready ? Color.green : Color.secondary).font(.caption)
                        }
                    }
                    HStack {
                        if let status = row.status {
                            Label(status,systemImage:row.warning == true ? "exclamationmark.triangle.fill" : "checkmark.circle")
                                .foregroundStyle(row.warning == true ? Color.orange : Color.teal)
                        } else if row.warning == true {
                            Label("검사 경고",systemImage:"exclamationmark.triangle.fill").foregroundStyle(.orange)
                        }
                        if row.findings == true {
                            Label("탐지 · 검토 필요",systemImage:"exclamationmark.shield").foregroundStyle(.red)
                        }
                    }
                    if let role = row.role {
                        Text(role).foregroundStyle(.primary)
                            .fixedSize(horizontal:false,vertical:true)
                    }
                    Text(verbatim:row.detail).foregroundStyle(.secondary).textSelection(.enabled)
                        .fixedSize(horizontal:false,vertical:true)
                    if !row.buttons.isEmpty {
                        LazyVGrid(columns:[GridItem(.adaptive(minimum:120),alignment:.leading)],alignment:.leading) {
                            ForEach(row.buttons) { button in
                                Button(button.label,role:model.removalTitle(for:button.id) == nil ? nil : .destructive) {
                                    model.plan(button.id)
                                }.buttonStyle(.bordered)
                                    .accessibilityLabel("\(row.title) · \(button.label)")
                            }
                        }
                    }
                }.padding(.vertical,3)
            }
        }
    }
}

private struct RepairForm:View {
    @ObservedObject var model:StudioModel
    @ViewState private var replacing = false
    var body:some View {
        Text("JavaScript solve(input) 문제와 테스트를 입력하세요. 다른 모델에 위임할 때는 별도 승인이 필요합니다.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        HStack {
            Text("문제").font(.headline)
            Spacer()
            Button("예제로 채우기") {
                if model.repair.problem.isEmpty && model.repair.tests.isEmpty { model.repair = .sample }
                else { replacing = true }
            }.confirmationDialog("입력한 문제와 테스트를 예제로 바꿀까요?",isPresented:$replacing,titleVisibility:.visible) {
                Button("예제로 바꾸기",role:.destructive) { model.repair = .sample }
                Button("취소",role:.cancel) {}
            }
        }
        TextEditor(text:$model.repair.problem).autocorrectionDisabled()
            .frame(height:80).border(.quaternary).accessibilityLabel("문제")
        Text("테스트 · JSON 배열").font(.headline)
        TextEditor(text:$model.repair.tests).font(.body.monospaced()).autocorrectionDisabled()
            .frame(height:116).border(.quaternary).accessibilityLabel("테스트 JSON 배열")
        Text(model.repairInput.notice).font(.caption).foregroundStyle(.secondary)
        if model.offersRepair("repair-delegate") {
            if model.models.isEmpty {
                Text("위임 가능한 OMP 모델이 없습니다. 연결과 인증을 확인한 뒤 새로고침하세요.").foregroundStyle(.secondary)
            } else {
                OMPModelPicker(model:model,second:true)
            }
        }
    }
}

private struct OMPModelPicker:View {
    @ObservedObject var model:StudioModel
    let second:Bool
    private final class Filter:ObservableObject {
        @Published var showing = false
        @Published var search = ""
    }
    @StateObject private var filter = Filter()
    var body:some View {
        let fallback = model.tokenTab == "repair"
        let selected = fallback ? model.fallbackID : (second ? model.modelB : model.modelA)
        let title = fallback ? "위임할 OMP 모델" : model.tokenTab == "solve" ? "OMP 모델" : (second ? "모델 B" : "모델 A")
        let selection = model.models.first{$0.id == selected}?.label ?? "모델 선택"
        LabeledContent(title) {
            Button {
                filter.search = ""
                filter.showing = true
            } label: {
                HStack {
                    Text(selection).lineLimit(1).truncationMode(.middle)
                    Image(systemName:"chevron.up.chevron.down").accessibilityHidden(true)
                }
            }.accessibilityLabel(title).accessibilityValue(selection)
                .help(selected.isEmpty ? "모델 검색 및 선택" : selected).popover(isPresented:$filter.showing) {
                VStack(alignment:.leading) {
                    TextField("모델 이름 또는 제공자 검색",text:$filter.search).textFieldStyle(.roundedBorder)
                    let search = filter.search
                    let matches = search.isEmpty ? model.models : model.models.filter {
                        $0.label.localizedCaseInsensitiveContains(search) || $0.id.localizedCaseInsensitiveContains(search)
                    }
                    if matches.isEmpty { Text("검색 결과가 없습니다.").foregroundStyle(.secondary) }
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:2) {
                            ForEach(matches) { item in
                                Button {
                                    model.chooseModel(item.id,second:second)
                                    filter.showing = false
                                } label: {
                                    HStack {
                                        Text(verbatim:item.label).multilineTextAlignment(.leading)
                                        Spacer()
                                        if item.id == selected { Image(systemName:"checkmark").accessibilityHidden(true) }
                                    }.padding(5).contentShape(Rectangle())
                                }.buttonStyle(.plain).help(item.id)
                                    .accessibilityAddTraits(item.id == selected ? .isSelected : [])
                                    .disabled(!fallback && second && item.id == model.modelA)
                            }
                        }
                    }
                }.padding().frame(width:420,height:360)
            }
        }
    }
}

private struct OMPCatalog:View {
    @Environment(\.remoteModelRegistration) private var remote
    let refresh:Int
    let revision:Int
    @ViewState private var models:[StudioResult.Model] = []
    @ViewState private var includeUnknown = false
    @ViewState private var message = ""
    @ViewState private var search = ""
    @ViewState private var busy = false

    var body:some View {
        Section {
            if busy { ProgressView("OMP 모델 확인 중…").controlSize(.small) }
            if !message.isEmpty { Text(message).textSelection(.enabled) }
            let unknown = models.filter { $0.environment != "local" && $0.environment != "remote" }
            let visible = models.filter { $0.environment == (remote ? "remote" : "local") }
            if !unknown.isEmpty {
                Toggle("환경 미확인 모델 \(unknown.count)개도 보기",isOn:$includeUnknown)
            }
            let catalog = includeUnknown ? visible + unknown : visible
            if !catalog.isEmpty {
                DisclosureGroup("OMP 대화 모델 \(catalog.count)개") {
                    Text("제공자 인증과 추론은 별도로 확인하세요.").font(.caption).foregroundStyle(.secondary)
                    TextField("모델 이름, ID 또는 제공자",text:$search).textFieldStyle(.roundedBorder)
                    let matches = search.isEmpty ? catalog : catalog.filter {
                        $0.label.localizedCaseInsensitiveContains(search) || $0.id.localizedCaseInsensitiveContains(search)
                    }
                    if matches.isEmpty { Text("검색 결과가 없습니다.").foregroundStyle(.secondary) }
                    ScrollView {
                        LazyVStack(alignment:.leading,spacing:8) {
                            ForEach(matches) { item in
                                VStack(alignment:.leading) {
                                    Text(verbatim:item.label)
                                    if item.environment != "local" && item.environment != "remote" {
                                        Text("환경 미확인").font(.caption).foregroundStyle(.secondary)
                                    }
                                    Text(verbatim:item.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                                }.textSelection(.enabled)
                            }
                        }.frame(maxWidth:.infinity,alignment:.leading)
                    }.frame(maxHeight:240)
                }
            }
            if !busy && catalog.isEmpty && message.isEmpty { Text("이 환경에 등록된 OMP 대화 모델이 없습니다.").foregroundStyle(.secondary) }
        }.task(id:[refresh,revision]) {
            busy = true
            message = ""
            do {
                try await Task.sleep(for:.milliseconds(100))
                let result = try await StudioResult.fetch(["fleet","status","--catalog"])
                guard !Task.isCancelled else { return }
                models = result.models ?? []
                message = result.message ?? ""
            } catch {
                guard !Task.isCancelled else { return }
                models = []
                message = error.localizedDescription
            }
            busy = false
        }
    }
}

struct AIEndpoint: Decodable {
    let base,device:String
    let models:[String]
    let auth:Bool
    let source:String?
    let registered:[String]?
}

enum RegistrationScope {
    static func isRemote(_ address: String) -> Bool {
        let raw = address.trimmingCharacters(in: .whitespacesAndNewlines)
        let url = URLComponents(string: raw.contains("://") ? raw : "http://" + raw)
        return !["localhost", "127.0.0.1"].contains(url?.host ?? "") || url?.port == 18765
    }
}

@MainActor private struct LocalAISection:View {
    @Environment(\.remoteModelRegistration) private var remote
    @ObservedObject var studio:StudioModel
    let hint:String
    @StateObject private var ai = AIRegistration()
    var body:some View {
        let mismatch = !ai.address.isEmpty && RegistrationScope.isRemote(ai.address) != remote
        Section(remote ? "원격 모델 연결" : "이 Mac의 모델 연결") {
            if remote {
                Text("Tailscale IPv4 주소 또는 등록된 SSH 터널을 입력하세요.").foregroundStyle(.secondary)
                Button("SSH 터널 주소 입력") { ai.address = "127.0.0.1:18765" }
            } else {
                HStack {
                    ForEach(LocalLLMRuntime.allCases) { runtime in
                        Button(runtime.title) { ai.address = "127.0.0.1:\(runtime.port)" }
                            .help("기본 주소 입력 · 127.0.0.1:\(runtime.port)")
                            .accessibilityLabel("\(runtime.title) 주소 입력")
                    }
                }.buttonStyle(.bordered).controlSize(.small)
            }
            HStack {
                TextField("주소",text:$ai.address,prompt:Text(remote ? "Tailscale IPv4:포트" : "127.0.0.1:포트"))
                    .textFieldStyle(.roundedBorder)
                    .onChange(of:ai.address) { _,_ in
                        ai.answer = ""; ai.prompt = ""; ai.endpoint = nil; ai.model = ""; ai.message = ""; ai.key = ""; ai.showKey = false
                        ai.connectionMS = nil; ai.inferenceMS = nil
                    }
                Button("연결 확인") { ai.run("check",studio) }
                    .buttonStyle(.borderedProminent)
                    .disabled(mismatch || ai.address.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                if ai.busy {ProgressView().controlSize(.small)}
            }
            if mismatch {
                WBNotice(remote ? "이 Mac의 엔진은 로컬 LLM에서 연결하세요." : "로컬 주소를 입력하세요. 터널과 Tailscale은 원격 LLM에서 연결하세요.")
            }
            if remote {
                Toggle("원격 SSH 자동 인증",isOn:$ai.automatic)
                Text("기본 포트 8080 · 등록된 원격 추론 서버에서만 키체인 인증 실패 시 SSH로 Splash 키를 확인합니다. 인증된 키는 이 Mac의 키체인에 저장됩니다.").font(.caption).foregroundStyle(.secondary)
            }
            DisclosureGroup("API 키 관리",isExpanded:$ai.showKey) {
                SecureField("이 주소의 API 키",text:$ai.key)
                HStack {
                    Button("등록 여부 확인") {ai.run("key-status",studio)}.disabled(ai.address.isEmpty)
                    Button("키체인에서 삭제…",role:.destructive) {ai.forget = true}.disabled(ai.address.isEmpty)
                        .confirmationDialog("이 Mac의 API 키만 삭제합니다. 서버에서 발급한 키는 계속 유효합니다.",isPresented:$ai.forget,titleVisibility:.visible) {
                            Button("로컬 키 삭제",role:.destructive) {ai.run("forget",studio)}
                        } message: {Text(ai.address)}
                }
                Button("인증 후 저장…") {ai.confirmKey = true}.disabled(ai.key.isEmpty || ai.address.isEmpty)
                    .confirmationDialog("이 주소의 기존 키가 있으면 교체합니다.",isPresented:$ai.confirmKey,titleVisibility:.visible) {
                        Button("저장") {ai.run("key",studio)}
                        Button("취소",role:.cancel) {}
                    } message: {Text(ai.address)}
            }.disabled(mismatch)
            if let endpoint = ai.endpoint {
                Label(endpoint.device+" · "+endpoint.base,systemImage:"checkmark.circle.fill").foregroundStyle(.green)
                LabeledContent("인증",value:endpoint.auth ? (endpoint.source == "ssh" ? "SSH 확인 · 키체인" : "API 키 · 키체인") : "키 불필요")
                LabeledContent("연결 시간",value:ai.connectionMS.map { "\($0) ms" } ?? "미확인")
            }
            if !ai.message.isEmpty {Text(ai.message).textSelection(.enabled)}
        }.disabled(ai.busy).onDisappear {ai.key = ""}
        .onChange(of:studio.unlinkRevision) { _,_ in
            ai.registered.removeAll()
            ai.endpoint = nil
            ai.message = "OMP 등록이 변경되었습니다. 서버 연결을 다시 확인하세요."
        }
        Section("모델 테스트") {
            if let endpoint = ai.endpoint {
                Picker("서버 모델 \(endpoint.models.count)개",selection:$ai.model) {
                    ForEach(endpoint.models,id:\.self) {Text($0).tag($0)}
                }
                .onChange(of:ai.model) { _,_ in ai.answer = ""; ai.inferenceMS = nil }
                TextField("질문",text:$ai.prompt,prompt:Text("선택한 모델에 보낼 질문"),axis:.vertical)
                    .lineLimit(2...8).textFieldStyle(.roundedBorder)
                HStack {
                    Button("질문 전송…",systemImage:"paperplane") {ai.confirmAsk = true}
                        .buttonStyle(.borderedProminent)
                        .disabled(ai.model.isEmpty || ai.prompt.trimmingCharacters(in:.whitespacesAndNewlines).isEmpty || ai.prompt.utf8.count > 8192)
                        .confirmationDialog("선택한 모델에 질문을 보내시겠습니까?",isPresented:$ai.confirmAsk,titleVisibility:.visible) {
                            Button("전송") {ai.run("ask",studio)}
                            Button("취소",role:.cancel){}
                        } message: { Text(endpoint.base+" · "+ai.model+"\n입력한 질문만 전송합니다.") }
                    Text("\(ai.prompt.utf8.count) / 8192 B").font(.caption.monospacedDigit())
                        .foregroundStyle(ai.prompt.utf8.count > 8192 ? Color.orange : Color.secondary)
                }
                if !ai.answer.isEmpty {
                    Text(ai.model+" 응답").font(.headline)
                    LabeledContent("요청부터 응답 완료까지",value:ai.inferenceMS.map { "\($0) ms" } ?? "미확인")
                    Text(verbatim:ai.answer).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                }
                if ai.registered.contains(ai.model) {
                    LabeledContent {
                        Button("OMP 열기",systemImage:"terminal"){ai.run("open",studio)}
                    } label: { Label("OMP 등록됨",systemImage:"checkmark.circle") }
                } else {
                    Button("OMP에 추가") {ai.run("add",studio)}.disabled(ai.model.isEmpty)
                }
            } else if studio.rows.contains(where:{$0.buttons.contains(where:{$0.id=="ask"})}) {
                TextField("기존 중계기 모델에 보낼 질문",text:$studio.name).textFieldStyle(.roundedBorder)
                if studio.name.utf8.count > 8192 { Text("입력을 8 KiB 이하로 줄이세요.").foregroundStyle(.orange) }
                Button("중계기로 전송…"){studio.plan("ask")}.disabled(!studio.canPlan("ask"))
            } else {
                Text(hint).foregroundStyle(.secondary)
            }
        }.disabled(ai.busy)
    }

}

@MainActor private final class AIRegistration:ObservableObject {
    @Published var address = ""
    @Published var endpoint:AIEndpoint?
    @Published var model = ""
    @Published var key = ""
    @Published var busy = false
    @Published var message = ""
    @Published var showKey = false
    @Published var prompt = ""
    @Published var answer = ""
    @Published var connectionMS:Int?
    @Published var inferenceMS:Int?
    @Published var confirmAsk = false
    private struct Reply:Decodable {let model,answer:String}
    @Published var registered = Set<String>()
    @Published var automatic = false
    @Published var confirmKey = false
    @Published var forget = false
    private struct KeyStatus:Decodable {let present:Bool}
    private struct Added:Decodable {let selector:String}

    func run(_ action:String,_ studio:StudioModel) {
        guard !busy else {return}
        let candidate = action=="key" ? key : ""
        var payload:[String:Any] = ["automatic":automatic,"candidate":candidate,"address":address,"model":model,"auth":endpoint?.auth ?? false]
        if action=="ask" {
            guard let endpoint, endpoint.models.contains(model), prompt.utf8.count<=8192 else {return}
            payload["prompt"] = prompt
            payload["confirmed"] = endpoint.base
            payload["folder"] = studio.folder ?? ""
        }
        guard let data = try? JSONSerialization.data(withJSONObject:payload) else {return}
        let input = String(decoding:data,as:UTF8.self)
        busy = true
        message = ""
        if !["add","ask","open"].contains(action) {endpoint = nil}
        if !["add","open"].contains(action) {answer = ""}
        let localRequest = action == "ask" && endpoint.map { !RegistrationScope.isRemote($0.base) } == true
        if localRequest { EnergyBudget.shared.beginInteraction() }
        Task {
            defer {
                busy = false
                if localRequest { EnergyBudget.shared.endInteraction() }
            }
            do {
                let start = ProcessInfo.processInfo.systemUptime
                let out = try await Task.detached {try queryData("ai",[action],input:input)}.value
                let ms = Int(((ProcessInfo.processInfo.systemUptime-start)*1000).rounded())
                switch action {
                case "ask":
                    let result = try JSONDecoder().decode(Reply.self,from:out)
                    if result.model == model {answer = result.answer; inferenceMS = ms}
                case "check":
                    let checked = try JSONDecoder().decode(AIEndpoint.self,from:out)
                    endpoint = checked
                    connectionMS = ms
                    registered = Set(checked.registered ?? [])
                    if checked.source=="ssh" {message = "SSH 인증 완료 · 검증한 Splash 키를 키체인에 저장했습니다."}
                    else if checked.auth {message = "키체인으로 인증했습니다."}
                    if !checked.models.contains(model) { model = checked.models.first ?? "" }
                    showKey = false
                    key = ""
                case "key-status":
                    let result = try JSONDecoder().decode(KeyStatus.self,from:out)
                    message = result.present ? "키체인 항목 있음 · 유효성은 연결 확인으로 검사하세요." : "키체인 항목을 찾지 못했습니다."
                case "forget":
                    let target = try JSONDecoder().decode(KeyTarget.self,from:out)
                    try await Task.detached {
                        try Self.erase(target)
                        _ = try query("ai",["forgotten"],input:input)
                    }.value
                    key = ""
                    message = "로컬 키 삭제 완료 · 서버의 키 폐기는 서비스 관리자에서 진행하세요."
                case "key":
                    let target = try JSONDecoder().decode(KeyTarget.self,from:out)
                    let secret = Data(candidate.utf8)
                    key = ""
                    try await Task.detached {try ModelKey.store(target,secret)}.value
                    let verified = try JSONDecoder().decode(AIEndpoint.self,from:out)
                    endpoint = verified
                    connectionMS = ms
                    registered = Set(verified.registered ?? [])
                    if !verified.models.contains(model) { model = verified.models.first ?? "" }
                    message = "직접 입력한 키로 인증하고 저장했습니다."
                    showKey = false
                default:
                    let result = try JSONDecoder().decode(Added.self,from:out)
                    if action=="open" {
                        message = "Ghostty에 실행 요청 · "+result.selector
                        return
                    }
                    registered.insert(model)
                    message = "등록 완료 · omp --model "+result.selector
                    studio.catalogRevision += 1
                    studio.load()
                }
            } catch {
                message = error.localizedDescription
                if message.contains("API 키") || message.contains("401") || message.contains("403") { showKey = true }
            }
        }
    }

    private nonisolated static func erase(_ target:KeyTarget) throws {
        let item:[String:Any] = [kSecClass as String:kSecClassGenericPassword,
                                 kSecAttrAccount as String:NSUserName(),kSecAttrService as String:target.service]
        let result = SecItemDelete(item as CFDictionary)
        guard result == errSecSuccess else {throw NSError(domain:NSOSStatusErrorDomain,code:Int(result))}
    }
}

private struct ContainerOptions: View {
    @ObservedObject var model: StudioModel
    var body: some View {
        if model.section == "docker" {
            TextField("이름, 이미지, 상태 또는 포트 검색",text:$model.search)
                .textFieldStyle(.roundedBorder)
            if !model.search.isEmpty && !model.rows.contains(where:{($0.title+" "+$0.detail).localizedCaseInsensitiveContains(model.search)}) {
                Text("검색 결과가 없습니다.").foregroundStyle(.secondary)
            }
        } else {
            if model.section == "kube" {
                HStack {
                    TextField("네임스페이스",text:$model.namespace).textFieldStyle(.roundedBorder)
                        .onSubmit { model.load() }
                    Button("조회") { model.load() }
                }.onChange(of:model.namespace) { _,_ in model.rows = [] }
                Text("로컬 OrbStack과 Docker Desktop의 루프백 클러스터를 지원합니다. kube- 영역은 읽기 전용입니다.")
                    .font(.callout).foregroundStyle(.secondary)
            }
            if let folder = model.folder {
                ContainerFileMenu(folder:folder,model:model)
                if model.section == "files" {
                    HStack {
                        TextField("Compose 서비스 (비우면 전체)",text:$model.service)
                        TextField("빌드 태그 (예시 maru/web:dev)",text:$model.tag)
                        Button("옵션 반영") { model.load() }
                    }.textFieldStyle(.roundedBorder).onSubmit { model.load() }
                        .onChange(of:[model.service,model.tag]) { _,_ in model.rows = [] }
                    Text("자동 .env 불러오기는 끕니다. 시작·적용은 로컬 이미지를 사용합니다.")
                        .foregroundStyle(.secondary).font(.callout)
                }
            }
        }
    }
}

private struct ContainerFileMenu: View {
    let folder:String
    @ObservedObject var model:StudioModel
    var body:some View {
        let files = model.section == "kube" ? ["deployment.yaml","deployment.yml","k8s.yaml","k8s.yml","kubernetes.yaml","kubernetes.yml"] :
            ["Dockerfile","compose.yaml","compose.yml","docker-compose.yaml","docker-compose.yml"]
        HStack {
            Text("프로젝트 설정")
            Spacer()
            Menu("파일 편집 또는 생성…") {
                ForEach(files,id:\.self) { file in
                    let exists = FileManager.default.fileExists(atPath:URL(fileURLWithPath:folder).appendingPathComponent(file).path)
                    Button((exists ? "편집  " : "새로 만들기  ")+file) { model.editing = file }
                }
            }.fixedSize()
        }.sheet(isPresented:Binding(get:{ model.editing != nil },set:{ if !$0 { model.editing = nil } })) {
            if let file = model.editing {
                ContainerEditor(folder:folder,file:file) { message in
                    model.editing = nil
                    if let message { model.load(); model.message = message }
                }.id(file)
            }
        }
    }
}

private struct ConfigReply:Decodable {
    var text, revision, message, diff, token:String?
    var exists:Bool?
}

@MainActor private final class FileDraft:ObservableObject {
    @Published var text = ""
    @Published var app = "web"
    @Published var image = "nginx:alpine"
    @Published var port = "80"
    @Published var host = "8080"
    @Published var replicas = "1"
    @Published var busy = false
    @Published var ready = false
    @Published var notice = ""
    @Published var comparison:String?
    @Published var discard = false
    @Published var replace = false
    private var revision = ""
    private var token = ""
    private var original = ""
    var changed:Bool { ready && original != text }

    func run(_ verb:String,_ folder:String,_ file:String,done:@escaping (String)->Void = {_ in}) {
        guard !busy else { return }
        let data = ["folder":folder,"file":file,"revision":revision,"token":token,"text":text,
                    "app":app,"image":image,"port":port,"host":host,"replicas":replicas]
        guard let bytes = try? JSONEncoder().encode(data),bytes.count <= 1024*1024 else { notice="입력 크기를 확인하세요."; return }
        let payload = String(decoding:bytes,as:UTF8.self)
        busy = true
        notice = ""
        Task {
            defer { busy = false }
            do {
                let result = try await Task.detached {
                    let output = try queryData("studio",["container-file",verb],input:payload)
                    return try JSONDecoder().decode(ConfigReply.self,from:output)
                }.value
                switch verb {
                case "read":
                    text = result.text ?? ""
                    original = result.exists == true ? text : ""
                    revision = result.revision ?? ""
                    ready = true
                case "template": text = result.text ?? ""
                case "check":
                    comparison = result.diff
                    token = result.token ?? ""
                    notice = result.message ?? ""
                case "save": done(result.message ?? "저장 완료")
                default: break
                }
            } catch { notice = error.localizedDescription }
        }
    }
}

private struct ContainerEditor:View {
    let folder,file:String
    let close:(String?)->Void
    @StateObject private var draft = FileDraft()
    private func run(_ verb:String) { draft.run(verb,folder,file) { close($0) } }
    var body:some View {
        VStack(alignment:.leading,spacing:12) {
            Text(file).font(.title2.bold())
            Text(folder).font(.callout).lineLimit(1).truncationMode(.middle).foregroundStyle(.secondary)
            if let difference = draft.comparison {
                Text("변경 내용 · 기존 파일은 백업 후 저장합니다. 저장만으로 실행하거나 배포하지 않습니다.")
                ScrollView([.horizontal,.vertical]) {
                    Text(verbatim:difference).font(.body.monospaced()).textSelection(.enabled)
                }.frame(maxWidth:.infinity,maxHeight:.infinity,alignment:.topLeading)
            } else {
                DisclosureGroup("기본 템플릿으로 작성") {
                    Grid(alignment:.leading) {
                        if file != "Dockerfile" { GridRow { Text("이름"); TextField("web",text:$draft.app) } }
                        GridRow { Text("이미지"); TextField("nginx:alpine",text:$draft.image) }
                        GridRow { Text("컨테이너 포트"); TextField("80",text:$draft.port) }
                        if file.contains("compose") {
                            GridRow { Text("로컬 포트"); TextField("8080",text:$draft.host) }
                        } else if file != "Dockerfile" {
                            GridRow { Text("복제본"); TextField("1",text:$draft.replicas) }
                        }
                    }.textFieldStyle(.roundedBorder)
                    Button("편집 내용 교체…") { draft.replace = true }.disabled(!draft.ready)
                        .confirmationDialog("현재 편집 내용을 템플릿으로 교체할까요?",isPresented:$draft.replace,titleVisibility:.visible) {
                            Button("교체",role:.destructive) { run("template") }
                            Button("취소",role:.cancel) {}
                        }
                }
                TextEditor(text:$draft.text).font(.body.monospaced()).autocorrectionDisabled()
                    .disabled(!draft.ready).border(.quaternary)
                Text("UTF-8 · 최대 128 KiB · 비밀번호와 키는 파일에 직접 넣지 마세요.").font(.caption).foregroundStyle(.secondary)
            }
            if !draft.notice.isEmpty { Text(draft.notice).textSelection(.enabled) }
            Divider()
            HStack {
                if draft.busy { ProgressView().controlSize(.small) }
                Spacer()
                Button("닫기") { if draft.changed { draft.discard = true } else { close(nil) } }
                    .keyboardShortcut(.cancelAction)
                    .confirmationDialog("저장하지 않은 내용을 버릴까요?",isPresented:$draft.discard,titleVisibility:.visible) {
                        Button("버리기",role:.destructive) { close(nil) }
                        Button("계속 편집",role:.cancel) {}
                    }
                if draft.comparison != nil {
                    Button("편집으로 돌아가기") { draft.comparison = nil; draft.notice = "" }
                    Button("저장") { run("save") }.buttonStyle(.borderedProminent)
                } else {
                    Button("검사 및 변경 비교") { run("check") }.buttonStyle(.borderedProminent).disabled(!draft.changed)
                }
            }
        }.padding(20).frame(minWidth:610,idealWidth:720,minHeight:520,idealHeight:630)
            .disabled(draft.busy).interactiveDismissDisabled(draft.changed || draft.busy)
            .onAppear { if !draft.ready { run("read") } }
    }
}
