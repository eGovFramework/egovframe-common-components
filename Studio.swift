import SwiftUI
import AppKit
import Security

struct StudioPage {
    let key, title, icon, hint: String
    var folder = false
    var input = false
    var placeholder = "새 프로젝트 이름"
    static let items: [StudioPage] = [
        StudioPage(key:"java",title:"eGovFrame · Spring",icon:"cup.and.saucer",hint:"프로젝트의 선언과 Wrapper를 읽습니다. 빌드 스크립트는 실행하지 않습니다.",folder:true),
        StudioPage(key:"database",title:"데이터베이스",icon:"cylinder.split.1x2",hint:"기본 포트와 사용자 서비스를 확인합니다. 설치와 실행은 별도이며 데이터는 삭제하지 않습니다."),
        StudioPage(key:"containers",title:"컨테이너",icon:"shippingbox.fill",hint:"OrbStack과 Docker Desktop의 로컬 소켓만 사용합니다. 원격 컨텍스트와 Compose 파일은 실행하지 않습니다.",folder:true),
        StudioPage(key:"projects",title:"프로젝트",icon:"folder.badge.plus",hint:"새 프로젝트 이름을 입력하고 업무 영역과 언어를 선택하세요. 선택한 기존 폴더는 조회만 합니다.",folder:true,input:true),
        StudioPage(key:"terminal",title:"터미널과 테마",icon:"terminal",hint:"Ghostty에서 선택한 폴더를 엽니다. 색상 변경 전 기존 설정을 자동 백업합니다.",folder:true),
        StudioPage(key:"access",title:"SSH 및 연결 도구",icon:"key",hint:"공개키 지문을 대조하고 대체 키 인증 후 기존 키를 회수합니다. VPN·DNS·방화벽 권한과 규칙은 각 앱에서 관리합니다."),
        StudioPage(key:"fleet",title:"기기 및 로컬 AI",icon:"desktopcomputer",hint:"등록 장치와 Splash를 확인합니다. 질문은 승인 후 로컬 중계기로만 보냅니다.",folder:true,input:true,placeholder:"Brain에 보낼 질문"),
        StudioPage(key:"agents",title:"에이전트 실행",icon:"person.2",hint:"신뢰하는 Git 프로젝트를 선택하세요. 작업별 워크트리를 만들고 단계마다 결과와 변경 사항을 검토합니다.",folder:true,input:true,placeholder:"작업 목표 또는 지시 사항"),
        StudioPage(key:"delivery",title:"파일 반입",icon:"building.columns",hint:"반입할 파일은 전용 폴더에서만 선택하세요.",folder:true,input:true,placeholder:"승인된 SHA-256"),
        StudioPage(key:"security",title:"공급망 및 보고서",icon:"shield.checkered",hint:"승인한 작업 폴더를 로컬에서 검사합니다. 보안 도구 설치와 검사 실행을 분리하며 원문은 외부로 전송하지 않습니다.",folder:true,input:false,placeholder:""),
        StudioPage(key:"knowledge",title:"지식 및 산출물",icon:"books.vertical",hint:"README와 docs의 Markdown을 로컬에서 검색합니다. 산출물과 인수인계 자료는 별도 폴더에 저장합니다.",folder:true,input:true,placeholder:"검색어 또는 새 ADR 제목"),
        StudioPage(key:"control",title:"조직 정책 및 감사",icon:"person.badge.shield.checkmark",hint:"등록된 계정으로만 자체 호스팅 서버를 조회합니다. 정책은 다른 승인자가 검토한 뒤 배포합니다.",folder:false,input:true,placeholder:"정책 번호 또는 personal · si · public"),
    ]
    static func at(_ index:Int) -> StudioPage? {
        guard (12...17).contains(index) || (20...25).contains(index) else { return nil }
        let offset = index >= 20 ? index-14 : index-12
        return items.indices.contains(offset) ? items[offset] : nil
    }
}

private struct StudioResult: Decodable {
    struct Row: Decodable {
        struct Action: Decodable, Identifiable { let id, label: String }
        let title, detail: String
        let buttons: [Action]
    }
    var rows: [Row]?
    var token, message: String?
}

@MainActor private final class StudioModel: ObservableObject {
    @Published var rows:[StudioResult.Row] = []
    @Published var folder:String?
    @Published var name = ""
    @Published var busy = false
    @Published var message = ""
    @Published var preview = ""
    @Published var confirming = false
    private var draft = ""
    private var pending:[String] = []
    private var page = ""
    private var generation = 0
    var options:[String] {
        (page == "access" ? ["--compact"] : []) + (folder.map{["--folder",$0]} ?? []) + (name.isEmpty ? [] : ["--stdin"])
    }
    func select(_ key:String,_ initial:String? = nil) {
        if key != page || folder != initial {
            generation += 1
            preview = ""
            page = key
            folder = initial
            name = ""
            draft = ""
            pending = []
            rows = []
            message = ""
            confirming = false
        }
        load()
    }
    func pick() {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        if panel.runModal() == .OK {
            folder = panel.url?.path
            load()
        }
    }
    func load() {
        pending = []
        confirming = false
        run([page,"status"] + options)
    }
    func plan(_ id:String) {
        guard !busy else {return}
        draft = name
        run([page,"plan",id] + options)
    }
    func apply() {
        guard !busy, pending.count >= 4, pending.first == page, name == draft,
              Array(pending.dropFirst(4)) == options else { return }
        let accepted = pending
        pending = []
        run(accepted)
    }
    func fetch(_ args:[String]) async throws -> StudioResult {
        let input = args.contains("--stdin") ? (args[1]=="status" ? "" : draft) : nil
        guard (input?.utf8.count ?? 0) <= 8192 else { throw NSError(domain:"MARU",code:1,userInfo:[NSLocalizedDescriptionKey:"입력은 8 KiB 이하로 제한됩니다."]) }
        return try await Task.detached {
            try JSONDecoder().decode(StudioResult.self,from:Data(query("studio",args,input:input).utf8))
        }.value
    }
    private func run(_ args:[String]) {
        guard !busy else { return }
        busy = true
        message = ""
        if args[1]=="status" { rows = [] }
        let ticket = generation
        Task {
            defer {
                busy = false
                if generation != ticket { load() }
            }
            do {
                guard ticket == generation else { return }
                let reply = try await fetch(args)
                guard generation == ticket else { return }
                if let token = reply.token {
                    preview = reply.message ?? ""
                    pending = [page,"apply",args[2],token] + Array(args.dropFirst(3))
                    confirming = true
                } else if let result = reply.rows {
                    rows = result
                } else {
                    message = reply.message ?? "완료"
                    let result = try await fetch([page,"status"]+options)
                    if generation == ticket { rows = result.rows ?? [] }
                }
            } catch {
                if generation == ticket { message = error.localizedDescription }
            }
        }
    }
}

struct StudioPanel: View {
    let page: StudioPage
    let refresh: Int
    let initialFolder: String?
    @StateObject private var model = StudioModel()
    var body: some View {
        if page.key == "access" || page.key == "fleet" { AccessSection(scope:page.key).id(page.key) }
        if page.key == "fleet" { LocalAISection(studio:model).disabled(model.busy) }
        Section {
            DisclosureGroup("사용 안내") {Text(page.hint).foregroundStyle(.secondary)}
            if page.folder {
                HStack {
                    Button(page.key=="fleet" ? "기록 또는 프로젝트 선택…" : "프로젝트 선택…") { model.pick() }
                    if let path = model.folder {
                        Text(path).lineLimit(1).truncationMode(.middle).help(path)
                        Button("해제") { model.folder = nil; model.load() }
                    }
                }
            }
            if page.input {
                TextField(page.placeholder,text:$model.name).textFieldStyle(.roundedBorder)
            }
            if model.busy { ProgressView().controlSize(.small) }
            if !model.message.isEmpty { Text(model.message).textSelection(.enabled) }
        }.disabled(model.busy)
        .onAppear { model.select(page.key,initialFolder) }
        .onChange(of:page.key) { _,key in model.select(key) }
        .onChange(of:refresh) { _,_ in model.load() }
        .confirmationDialog("작업 확인",isPresented:$model.confirming,titleVisibility:.visible) {
            Button("계속") { model.apply() }
            Button("취소",role:.cancel) {}
        } message: { Text(model.preview) }
        Section {
            ForEach(model.rows.indices,id:\.self) { index in
                let row = model.rows[index]
                if page.key != "delivery" || !row.buttons.contains(where:{$0.id.hasSuffix("-egov") || $0.id.hasSuffix("-spring")}) {
                VStack(alignment:.leading,spacing:6) {
                    Text(row.title).font(.headline)
                    Text(row.detail).foregroundStyle(.secondary).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                    if !row.buttons.isEmpty {
                        LazyVGrid(columns:[GridItem(.adaptive(minimum:140),alignment:.leading)],alignment:.leading) {
                            ForEach(row.buttons) { button in
                                Button(button.label) { model.plan(button.id) }
                            }
                        }.buttonStyle(.bordered)
                    }
                }.padding(.vertical,3)
                }
            }
        }.disabled(model.busy)
    }
}

struct AIEndpoint: Decodable {
    let base,device:String
    let models:[String]
    let auth:Bool
}

@MainActor private struct LocalAISection:View {
    @ObservedObject var studio:StudioModel
    @StateObject private var ai = AIRegistration()
    var body:some View {
        Section("omp에 로컬 모델 추가") {
            HStack {
                TextField("Tailscale IP 또는 127.0.0.1:포트",text:$ai.address)
                    .textFieldStyle(.roundedBorder)
                    .onChange(of:ai.address) { _,_ in
                        ai.endpoint = nil; ai.model = ""; ai.message = ""; ai.key = ""; ai.showKey = false
                    }
                Button("연결 확인") { ai.run("check",studio) }.disabled(ai.address.isEmpty)
                if ai.busy {ProgressView().controlSize(.small)}
            }
            Text("기본 포트 8080 · 개인 프로필에서 /v1/models만 조회합니다.").font(.caption).foregroundStyle(.secondary)
            DisclosureGroup("API 키",isExpanded:$ai.showKey) {
                SecureField("이 주소의 API 키",text:$ai.key)
                HStack {
                    Button("등록 여부 확인") {ai.run("key-status",studio)}.disabled(ai.address.isEmpty)
                    Button("키체인에서 삭제…",role:.destructive) {ai.forget = true}.disabled(ai.address.isEmpty)
                        .confirmationDialog("이 Mac의 API 키만 삭제합니다. 서버에서 발급한 키는 계속 유효합니다.",isPresented:$ai.forget,titleVisibility:.visible) {
                            Button("로컬 키 삭제",role:.destructive) {ai.run("forget",studio)}
                        } message: {Text(ai.address)}
                }
                Button("인증 확인 후 키체인에 저장…") {ai.confirmKey = true}.disabled(ai.key.isEmpty || ai.address.isEmpty)
                    .confirmationDialog("이 주소의 기존 키가 있으면 교체합니다.",isPresented:$ai.confirmKey,titleVisibility:.visible) {
                        Button("저장") {ai.run("key",studio)}
                        Button("취소",role:.cancel) {}
                    } message: {Text(ai.address)}
            }
            if let endpoint = ai.endpoint {
                Label(endpoint.device+" · "+endpoint.base,systemImage:"checkmark.circle.fill").foregroundStyle(.green)
                Picker("모델",selection:$ai.model) {
                    ForEach(endpoint.models,id:\.self) {Text($0).tag($0)}
                }
                Text("omp 기본 프로필에 추가합니다. 현재 기본 모델은 유지됩니다.").font(.caption).foregroundStyle(.secondary)
                Button("omp에 추가") {ai.run("add",studio)}.buttonStyle(.borderedProminent).disabled(ai.model.isEmpty)
            }
            if !ai.message.isEmpty {Text(ai.message).textSelection(.enabled)}
        }.disabled(ai.busy).onDisappear {ai.key = ""}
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
    @Published var confirmKey = false
    @Published var forget = false
    private struct KeyStatus:Decodable {let present:Bool}
    private struct KeyTarget:Decodable {let service,base:String}
    private struct Added:Decodable {let selector:String}

    func run(_ action:String,_ studio:StudioModel) {
        guard !busy else {return}
        let candidate = action=="key" ? key : ""
        let payload:[String:Any] = ["candidate":candidate,"address":address,"model":model,"auth":endpoint?.auth ?? false]
        guard let data = try? JSONSerialization.data(withJSONObject:payload) else {return}
        let input = String(decoding:data,as:UTF8.self)
        busy = true
        message = ""
        endpoint = nil
        Task {
            defer {busy = false}
            do {
                let text = try await Task.detached {try query("ai",[action],input:input)}.value
                let out = Data(text.utf8)
                switch action {
                case "check":
                    let checked = try JSONDecoder().decode(AIEndpoint.self,from:out)
                    endpoint = checked
                    model = checked.models.first ?? ""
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
                    try await Task.detached {try Self.store(target,secret)}.value
                    message = "키체인에 저장했습니다. 연결을 다시 확인하세요."
                    showKey = false
                default:
                    let result = try JSONDecoder().decode(Added.self,from:out)
                    message = "등록 완료 · omp --model "+result.selector
                    studio.load()
                }
            } catch {
                message = error.localizedDescription
                if message.contains("API 키") || message.contains("401") || message.contains("403") {showKey = true}
            }
        }
    }

    private nonisolated static func erase(_ target:KeyTarget) throws {
        let item:[String:Any] = [kSecClass as String:kSecClassGenericPassword,
                                 kSecAttrAccount as String:NSUserName(),kSecAttrService as String:target.service]
        let result = SecItemDelete(item as CFDictionary)
        guard result == errSecSuccess else {throw NSError(domain:NSOSStatusErrorDomain,code:Int(result))}
    }

    private nonisolated static func store(_ target:KeyTarget,_ data:Data) throws {
        guard !data.isEmpty, data.count<=4096, data.allSatisfy({$0>=33 && $0<=126}) else {
            throw NSError(domain:"MARU",code:1,userInfo:[NSLocalizedDescriptionKey:"API 키 형식을 확인하세요."])
        }
        let match:[String:Any] = [kSecClass as String:kSecClassGenericPassword,
                                  kSecAttrAccount as String:NSUserName(),kSecAttrService as String:target.service]
        let value:[String:Any] = [kSecValueData as String:data,kSecAttrLabel as String:"MARU · "+target.base]
        var status = SecItemAdd(match.merging(value){_,v in v} as CFDictionary,nil)
        if status == errSecDuplicateItem {status = SecItemUpdate(match as CFDictionary,value as CFDictionary)}
        guard status == errSecSuccess else {throw NSError(domain:NSOSStatusErrorDomain,code:Int(status))}
    }
}
