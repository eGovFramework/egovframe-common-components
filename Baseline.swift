import SwiftUI
import AppKit

struct EnvironmentCheck: Decodable {
    struct Item: Decodable, Identifiable {
        let id, category, state, detail: String
        let label: String?
        let required: Bool
        let conditional: Bool?
        var section: String { conditional == true ? "조건부 필수" : (required ? "필수 항목" : "선택 항목") }
        var status: String {
            if conditional == true && !required { return "해당 없음" }
            return ["ready":"확인","missing":"누락","different":"기준 차이","unknown":"미확인","unconfigured":"미구성"][state] ?? "미확인"
        }
    }
    let rows: [Item]
    let settings: [ScopeSetting]?
    let source, profile, revision, token: String
    let saved, previous: String?
    let notice: String?
    let probed: Bool?
    let changes: [String]
    // Keep each check in saved reports; the dashboard counts actionable groups.
    var dashboard: [Item] {
        guard profile == "llm" else { return rows }
        return rows.compactMap { row in
            switch row.id {
            case "splash": return group(row,"Splash · 추론 엔진")
            case "qwen4": return group(row,"LLM 모델")
            case "health","mmproj","brain-workbench","trend": return nil
            default: return row
            }
        }
    }
    private func group(_ root:Item,_ title:String) -> Item {
        let checks = components(root.id)
        let state = ["missing","different","unknown","unconfigured"].first { code in
            checks.contains { $0.state == code }
        } ?? "ready"
        let failed = checks.filter { $0.state != "ready" }
        let summary = failed.isEmpty ? (root.id == "splash" ? "엔진 실행 · API 응답 확인" : "Qwen4 35B A3B · GGUF · 이미지 입력 · 최적화 작업대")
            : "점검 필요 · " + failed.map { $0.label ?? $0.id }.joined(separator:", ")
        return Item(id:root.id,category:root.category,state:state,detail:summary,label:title,required:checks.contains(where:\.required),conditional:nil)
    }
    func components(_ id:String) -> [Item] {
        let ids = id == "splash" ? ["splash","health"] : ["qwen4","mmproj","brain-workbench"]
        return rows.filter { ids.contains($0.id) }
    }
}

@MainActor final class Standards: ObservableObject {
    @Published var profile = "personal"
    @Published var report: EnvironmentCheck?
    @Published var error = ""
    @Published var busy = false
    @Published var confirm = false
    @Published var issuesOnly = false
    @Published var configuring: EnvironmentCheck.Item?
    @Published var scope = false
    @Published var inference: EnvironmentCheck.Item?
    @Published var saved: URL?
    func load(_ key:String? = nil,export:Bool = false) {
        guard !busy else { return }
        if let key { profile = key; saved = nil; issuesOnly = false }
        var args = [profile]
        if profile == "llm" { args.append("probe") }
        if export,let report { args += ["export",report.token] }
        let request = args
        busy = true
        error = ""
        Task {
            defer { busy = false }
            do {
                let result = try await Self.read(request)
                if let path = result.saved { saved = URL(fileURLWithPath:path) }
                report = result
            } catch { self.error = error.localizedDescription; report = nil }
        }
    }
    nonisolated static func read(_ args:[String]) async throws -> EnvironmentCheck {
        try JSONDecoder().decode(EnvironmentCheck.self,from:Data(query("baseline",args).utf8))
    }
}

struct InferenceDetails: View {
    let rows: [EnvironmentCheck.Item]
    var body: some View {
        Section("실행 구성") {
            ForEach(rows) { row in
                CheckLine(row:row)
            }
        }
    }
}

private struct CheckLine: View {
    let row: EnvironmentCheck.Item
    var body: some View {
        HStack {
            if row.state=="unconfigured" && !row.required {
                Image(systemName:"circle.dashed").foregroundStyle(.secondary)
            } else {
                Image(systemName:row.state=="ready" ? "checkmark.circle.fill":"exclamationmark.circle")
                    .foregroundStyle(row.state=="ready" ? Color.teal:Color.orange)
            }
            VStack(alignment:.leading) {
                Text(row.label ?? row.id).font(.headline)
                Text(row.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
            }
            Spacer()
            Text(row.status)
        }
    }
}

private struct InferenceSheet: View {
    let id: String
    let data: EnvironmentCheck
    @Environment(\.dismiss) private var dismiss
    var body: some View {
        if id == "splash" {
            VStack {
                Form {
                    InferenceDetails(rows:data.components(id))
                    Text("추론 엔진과 /health 응답이 모두 확인되어야 정상입니다. 모델 생성 요청은 보내지 않습니다.").foregroundStyle(.secondary)
                }.formStyle(.grouped)
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction).padding(.bottom)
            }.frame(width:540,height:320)
        } else {
            ModelLibrarySheet(checks:data.components(id))
        }
    }
}

private struct CheckList: View {
    @ObservedObject var model: Standards
    let data: EnvironmentCheck
    let rows: [EnvironmentCheck.Item]
    let navigate: (Int,String)->Void
    var body: some View {
        ForEach(["필수 항목","조건부 필수","선택 항목"],id:\.self) { section in
            let items = rows.filter { $0.section == section }
            if !items.isEmpty {
                Section(section) {
                    ForEach(items) { row in
                        HStack {
                            CheckLine(row:row)
                            if data.profile == "llm" && ["splash","qwen4"].contains(row.id) {
                                Button("구성…") { model.inference = row }
                                    .accessibilityLabel((row.label ?? row.id)+" 구성")
                            } else if row.category == "environment" && ["monitor","notify"].contains(row.id) {
                                Button("구성…") { model.configuring = row }
                                    .accessibilityLabel((row.label ?? row.id)+" 구성")
                            } else if row.category == "environment" && ["muse","dots","duet"].contains(row.id) {
                                Button("연동") { navigate(7,row.id) }
                            } else if row.state != "ready" && row.category != "environment" {
                                Button("관리") { navigate(row.category=="runtime" ? 11:10,data.profile) }
                            }
                        }
                    }
                }
            }
        }
        .disabled(model.busy)
        .sheet(item:$model.inference) { row in InferenceSheet(id:row.id,data:data) }
        .sheet(item:$model.configuring) { row in OperationsSheet(category:row.id) { model.load() } }
    }
}

struct EnvironmentTab {
    enum Kind { case services, packages, runtime, jars, database, containers, engine, models, extras }
    let profile: String
    let kind: Kind
    let label, icon, keywords: String
    init(_ profile:String,_ kind:Kind,_ label:String,_ icon:String,_ keywords:String = "") {
        self.profile=profile; self.kind=kind; self.label=label; self.icon=icon; self.keywords=keywords
    }
    static let start = 29
    static let items: [EnvironmentTab] = [
        .init("si",.services,"서비스","play.rectangle","WAS 웹 서버 Spring"),
        .init("si",.packages,"패키지","shippingbox"),
        .init("si",.runtime,"런타임","cup.and.saucer","Java JDK Maven Gradle"),
        .init("si",.jars,"eGovFrame JAR","doc.zipper","RTE Spring MyBatis JDBC JPA"),
        .init("si",.database,"데이터베이스","cylinder.split.1x2","DB SQL"),
        .init("si",.containers,"컨테이너","shippingbox.fill","Docker"),
        .init("public",.services,"서비스","server.rack","백업 보안 모니터링 운영 소통 로그"),
        .init("public",.packages,"패키지","shippingbox"),
        .init("public",.runtime,"런타임","terminal","launchctl curl log"),
        .init("public",.database,"데이터베이스","cylinder.split.1x2","DB SQL"),
        .init("public",.containers,"컨테이너","shippingbox.fill","Docker"),
        .init("llm",.engine,"추론 엔진","cpu","Splash API 런타임 Apple Silicon"),
        .init("llm",.models,"LLM 모델","square.stack.3d.up","Qwen4 GGUF LoRA mmproj 이미지 입력 작업대 보관함"),
        .init("llm",.extras,"선택 서비스","network","MARU Trend 헤드라인 요약 Tailscale")
    ]
    static func at(_ route:Int) -> EnvironmentTab? {
        items.indices.contains(route-start) ? items[route-start] : nil
    }
    var needsChecks: Bool {
        kind != .jars && !(profile == "public" && (kind == .database || kind == .containers))
    }
    func includes(_ row:EnvironmentCheck.Item) -> Bool {
        switch kind {
        case .packages: return row.category == "package"
        case .runtime: return row.category == "runtime" || ["jdk17","gradle","curl","log","launchctl"].contains(row.id)
        case .services:
            return row.category == "environment" && (profile == "si" ?
                ["was","web-server","rte","spring-mvc","mybatis","jpa"].contains(row.id) :
                !["curl","log","launchctl"].contains(row.id))
        case .database: return ["database","jdbc"].contains(row.id)
        case .containers: return row.id == "container"
        case .engine: return ["apple-silicon","splash"].contains(row.id)
        case .models: return row.id == "qwen4"
        case .extras: return ["trend","tailscale"].contains(row.id)
        case .jars: return false
        }
    }
}

struct EnvironmentPanel: View {
    let tab: EnvironmentTab
    @ObservedObject var model: Standards
    let refresh: Int
    let navigate: (Int,String)->Void
    var body: some View {
        if tab.kind == .jars {
            JarPanel(refresh:refresh)
        } else {
            if tab.needsChecks {
                Section {
                    if tab.kind == .extras {
                        Text("추론 필수 항목에 포함되지 않습니다. MARU Trend는 공개 기사 제목을 번역하고 요약합니다.")
                    } else if tab.profile == "llm" {
                        Text("로컬 LLM · 기존 SSH 연결로 조회합니다. 구성에서 세부 상태를 확인하세요.")
                    } else if tab.profile == "public" && tab.kind == .runtime {
                        Text("이 Mac의 서비스 실행·로그·HTTP 점검 도구입니다. 원격 서버의 실행 상태가 아닙니다.")
                    } else {
                        Text(tab.profile == "si" ? "이 Mac · eGovFrame 5.0 웹 MVC 기준" : "이 Mac · 운영 도구와 직접 확인 기록")
                    }
                    if model.busy { ProgressView("상태 확인 중").controlSize(.small) }
                    if !model.error.isEmpty { Text(model.error).foregroundStyle(.orange) }
                    if let data=model.report, let settings=data.settings, tab.kind != .packages && tab.kind != .runtime {
                        Button("적용 범위·제품 선택…") { model.scope=true }.disabled(model.busy)
                            .sheet(isPresented:$model.scope) {
                                EnvironmentScope(profile:data.profile,settings:settings) { model.report=$0 }
                            }
                    }
                    if tab.kind == .packages { Button("패키지 설치 관리…") { navigate(10,tab.profile) } }
                    if tab.kind == .runtime { Button("이 Mac의 언어 런타임 관리…") { navigate(11,tab.profile) } }
                }
                if let data=model.report, data.profile == tab.profile {
                    if let notice=data.notice { Text(notice).foregroundStyle(.orange) }
                    let source = tab.kind == .extras ? data.rows : data.dashboard
                    CheckList(model:model,data:data,rows:source.filter(tab.includes),navigate:navigate)
                }
            }
            if tab.kind == .database || tab.kind == .containers {
                Section("이 Mac · 개발 환경과 공유") {
                    Text("아래 작업은 이 Mac에만 적용됩니다. 원격 서버를 변경하지 않습니다.").foregroundStyle(.secondary)
                }
                if let page = StudioPage.at(tab.kind == .database ? 13:14) {
                    StudioPanel(page:page,refresh:refresh,initialFolder:nil)
                }
            }
        }
    }
}

private struct JarPanel: View {
    struct Jar: Decodable, Identifiable {
        let id,label,filename,version,state,detail: String
        var status:String {
            ["ready":"설치 확인","missing":"미설치","different":"설치 · 기준 차이","unknown":"확인 불가"][state] ?? "미확인"
        }
    }
    let refresh:Int
    @MainActor private final class Inventory: ObservableObject {
        @Published var files:[Jar]?
        @Published var error=""
        @Published var search=""
    }
    @StateObject private var inventory=Inventory()
    nonisolated private static func read() async throws -> [Jar] {
        try JSONDecoder().decode([Jar].self,from:Data(query("baseline",["si","jars"]).utf8))
    }
    var body: some View {
        Section("이 Mac · Maven 로컬 저장소") {
            Text("~/.m2/repository에서 JAR 파일과 클래스, 버전을 확인합니다. 미설치는 이 캐시 기준이며 프로젝트 적용·배포 여부는 별도입니다.").foregroundStyle(.secondary)
            TextField("라이브러리 또는 파일명 검색",text:$inventory.search)
        }.task(id:refresh) {
            inventory.files=nil; inventory.error=""
            do {
                let result=try await Self.read()
                if !Task.isCancelled { inventory.files=result }
            } catch { if !Task.isCancelled { inventory.error=error.localizedDescription } }
        }
        if let files=inventory.files {
            let search=inventory.search
            let matches=files.filter { search.isEmpty || ($0.label+" "+$0.filename).localizedCaseInsensitiveContains(search) }
            Section("라이브러리 · \(matches.count)건") {
                if matches.isEmpty { Text("일치하는 항목이 없습니다.") }
                ForEach(matches) { jar in
                    VStack(alignment:.leading,spacing:4) {
                        HStack {
                            Text(jar.label).bold()
                            Spacer()
                            Text(jar.status).foregroundStyle(jar.state == "ready" ? Color.teal : Color.orange)
                        }
                        if !jar.filename.isEmpty { Text(jar.filename).font(.callout.monospaced()).textSelection(.enabled) }
                        Text(jar.detail).font(.caption).foregroundStyle(.secondary)
                    }
                }
            }
        } else if inventory.error.isEmpty { ProgressView("JAR 확인 중") }
        else { Text(inventory.error).foregroundStyle(.orange) }
    }
}

struct StandardsPanel: View {
    @ObservedObject var model: Standards
    let navigate: (Int,String)->Void
    let jade = Color(red:0.12,green:0.49,blue:0.45)
    var body: some View {
        Section("환경 기준") {
            Picker("비교 기준",selection:Binding(get:{model.profile},set:{model.load($0)})) {
                Text("개발환경").tag("personal")
                Text("실행환경").tag("si")
                Text("운영환경").tag("public")
                Text("로컬 LLM 환경").tag("llm")
            }.pickerStyle(.segmented).labelsHidden()
            if model.busy { ProgressView().controlSize(.small) }
            if !model.error.isEmpty { Text(model.error).foregroundStyle(.orange).textSelection(.enabled) }
            if model.profile == "llm" {
                Text("로컬 LLM · 기존 SSH 연결로 추론 엔진, 모델과 이미지 입력 상태를 확인합니다.").foregroundStyle(.secondary)
            } else {
                Text(["personal":"eGovFrame 5.0 개발 도구 · 구현, 단위 테스트와 빌드",
                      "si":"eGovFrame 5.0 웹 MVC 예제 기준 · 로컬 라이브러리는 실제 배포 상태와 다를 수 있습니다.",
                      "public":"모니터링·소통·백업·보안 기능을 확인합니다. 서버는 자동 조회하지 않습니다."][model.profile] ?? "")
                if let data = model.report, data.profile == model.profile, data.settings != nil {
                    Button("적용 범위·제품 선택…",systemImage:"slider.horizontal.3") { model.scope = true }
                }
            }
            if model.profile == "llm" || model.profile == "personal" {
                Button("Home · Brain 최적화 도구 점검 및 복원…",systemImage:"server.rack") { navigate(28,model.profile) }
            }
        }.disabled(model.busy)
        .sheet(isPresented:$model.scope) {
            if let data = model.report, let settings = data.settings {
                EnvironmentScope(profile:data.profile,settings:settings) { report in
                    model.report = report
                    model.saved = nil
                    model.error = ""
                }
            }
        }
        if let data = model.report, data.profile==model.profile {
            let dashboard = data.dashboard
            let required = dashboard.filter(\.required).count
            let ready = dashboard.filter { $0.required && $0.state == "ready" }.count
            if let notice = data.notice { Text(notice).foregroundStyle(.orange).textSelection(.enabled) }
            Section {
                HStack(spacing:18) {
                    ZStack {
                        Circle().stroke(.secondary.opacity(0.15),lineWidth:7)
                        Circle().trim(from:0,to:CGFloat(ready)/CGFloat(max(required,1)))
                            .stroke(jade,style:StrokeStyle(lineWidth:7,lineCap:.round)).rotationEffect(.degrees(-90))
                        Text("\(ready)/\(required)").bold().monospacedDigit()
                    }.frame(width:76,height:76).padding(6)
                    VStack(alignment:.leading,spacing:5) {
                        Text(ready==required ? "필수 항목 모두 확인" : "필수 항목 \(required-ready)개 점검 필요").font(.title3.bold())
                        Text((data.source=="dotfiles" ? "chezmoi-dotfiles":"앱 내장 기준 포함")+" · "+data.revision).font(.caption.monospaced())
                        Text(data.profile == "llm" ? "Tailscale은 선택 항목이지만 기존 접속 경로에 따라 필요할 수 있습니다." : "기관 승인과 보안 적합성은 별도 확인이 필요합니다.").foregroundStyle(.secondary)
                    }
                }
                HStack {
                    Button("점검표 저장…",systemImage:"square.and.arrow.down") { model.confirm = true }.buttonStyle(.borderedProminent).tint(jade).disabled(data.probed == false)
                    if let url = model.saved {
                        Button("파일 보기"){ NSWorkspace.shared.activateFileViewerSelecting([url]) }
                    }
                    Spacer()
                    Toggle("확인 필요만",isOn:$model.issuesOnly).toggleStyle(.checkbox)
                }
            }.disabled(model.busy)
            .confirmationDialog("이 Mac에 JSON 점검표를 저장할까요?",isPresented:$model.confirm,titleVisibility:.visible) {
                Button("점검표 저장") { model.load(export:true) }
                Button("취소",role:.cancel) {}
            } message: {
                Text((data.profile == "llm" ? "SSH로 로컬 LLM 상태를 다시 확인합니다. " : "")+"프로필, 기준 식별자, 도구명과 판정만 저장합니다. 파일은 외부에 전송하지 않습니다.")
            }
            if data.probed != false { Section("이전 점검표와 비교") {
                Text(data.previous ?? "이 프로필에 저장한 점검표가 없습니다.").foregroundStyle(.secondary)
                if data.previous != nil && data.changes.isEmpty { Text("변경 없음") }
                ForEach(data.changes,id:\.self) { Text($0) }
            } }
            CheckList(model:model,data:data,rows:dashboard.filter { row in
                !model.issuesOnly || (row.state != "ready" && (row.required || row.state != "unconfigured"))
            },navigate:navigate)
        }
    }
}
