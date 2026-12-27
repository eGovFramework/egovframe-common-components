import SwiftUI
import AppKit

struct EnvironmentCheck: Decodable {
    struct Item: Decodable, Identifiable {
        let id, category, state, detail: String
        let label: String?
        let required: Bool
        let conditional: Bool?
        var installable: Bool { category == "package" && state == "missing" }
        var applicable: Bool { conditional != true || required }
        var key: String { category+"/"+id }
        func matches(_ text:String) -> Bool {
            text.isEmpty || id.localizedCaseInsensitiveContains(text) ||
                label?.localizedCaseInsensitiveContains(text) == true ||
                detail.localizedCaseInsensitiveContains(text) || status.localizedCaseInsensitiveContains(text)
        }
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
    var scopeToken: String?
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
    @Published var selected = Set<String>()
    @Published var configuring: EnvironmentCheck.Item?
    @Published var scope = false
    @Published var inference: EnvironmentCheck.Item?
    @Published var saved: URL?
    private var generation = 0
    private var needsReload = false
    private var previousData: Data?
    func load(_ key:String? = nil,export:Bool = false,force:Bool = false) {
        if let key, key != profile {
            profile = key
            report = nil
            saved = nil
            selected.removeAll()
            confirm = false
            previousData = nil
        } else if busy {
            if force { needsReload = true }
            return
        }
        needsReload = false
        generation += 1
        let ticket = generation
        var args = [profile]
        if profile == "llm" { args.append("probe") }
        if export,let report { args += ["export",report.token] }
        let request = args
        let previous = previousData
        busy = true
        error = ""
        Task {
            defer {
                if generation == ticket {
                    busy = false
                    if needsReload { load() }
                }
            }
            do {
                guard let (result,data) = try await Self.read(request,previous:previous),
                      generation == ticket, result.profile == profile else { return }
                if let path = result.saved { saved = URL(fileURLWithPath:path) }
                guard !needsReload else { return }
                accept(result)
                previousData = data
            } catch {
                guard generation == ticket, !needsReload else { return }
                self.error = error.localizedDescription
                report = nil
                previousData = nil
            }
        }
    }
    func apply(_ result:EnvironmentCheck) {
        guard result.profile == profile else { return }
        // The saved scope supersedes any read started before the write completed.
        generation += 1
        busy = false
        needsReload = false
        previousData = nil
        accept(result)
    }
    private func accept(_ result:EnvironmentCheck) {
        report = result
        selected.formIntersection(result.rows.lazy.filter(\.installable).map(\.id))
        error = ""
    }
    nonisolated private static func read(_ args:[String],previous:Data?) async throws -> (EnvironmentCheck,Data)? {
        let data = try queryData("baseline",args)
        guard data != previous else { return nil }
        return (try JSONDecoder().decode(EnvironmentCheck.self,from:data),data)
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
        let neutral = !row.applicable || (row.state == "unconfigured" && !row.required)
        let ready = row.state == "ready"
        return HStack(alignment:.firstTextBaseline) {
            VStack(alignment:.leading,spacing:3) {
                Text(row.label ?? row.id).fontWeight(.medium)
                Text(row.detail).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
            }
            Spacer()
            Label {
                Text(row.status)
            } icon: {
                Image(systemName:neutral ? "circle.dashed" : (ready ? "checkmark.circle.fill" : "exclamationmark.circle"))
                    .foregroundStyle(neutral ? Color.secondary : (ready ? Color.teal : Color.orange))
            }.fixedSize()
        }
        .accessibilityElement(children:.combine)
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

private typealias InstallPackages = (String,[String])->Void

private struct ScopeButton: View {
    @ObservedObject var model: Standards
    let data: EnvironmentCheck
    var body: some View {
        if let settings = data.settings, !settings.isEmpty, let token = data.scopeToken {
            Button("적용 범위 및 제품…",systemImage:"slider.horizontal.3") { model.scope=true }
                .disabled(model.busy)
                .sheet(isPresented:$model.scope) {
                    EnvironmentScope(profile:data.profile,settings:settings,token:token) { model.apply($0) }
                }
        }
    }
}

private struct CheckList: View {
    @ObservedObject var model: Standards
    let data: EnvironmentCheck
    let rows: [EnvironmentCheck.Item]
    let navigate: (Int,String)->Void
    var install: InstallPackages? = nil
    var tab: EnvironmentTab.Kind? = nil

    @ViewBuilder private func action(_ row:EnvironmentCheck.Item) -> some View {
        if tab == .packages || tab == .runtime || tab == .database || tab == .containers {
            // These pages already expose the corresponding management tools.
            EmptyView()
        } else if row.installable, let install {
            Button("설치…") { install(data.profile,[row.id]) }
        } else if row.category == "package" && row.state != "ready" {
            Button("설치 관리…") { navigate(10,data.profile) }
        } else if row.category == "runtime" && row.state != "ready" {
            Button("버전 관리…") { navigate(11,data.profile) }
        } else if row.category == "environment" {
            switch row.id {
            case "splash","qwen4": Button("구성…") { model.inference = row }
            case "monitor","notify","logs","cert": Button("구성…") { model.configuring = row }
            case "muse","dots","duet","antigravity","copilot","nim": Button("연동") { navigate(7,row.id) }
            case "security": Button("보안 점검") { navigate(1,data.profile) }
            case "jdk17","jdk21","gradle": Button("런타임") { navigate(11,data.profile) }
            case "container": Button("컨테이너") { navigate(EnvironmentTab.start+5,data.profile) }
            case "database","jdbc": Button("데이터베이스") { navigate(EnvironmentTab.start+4,data.profile) }
            case "rte","spring-mvc","mybatis","jpa": Button("JAR 확인") { navigate(EnvironmentTab.start+3,data.profile) }
            default: EmptyView()
            }
        }
    }
    var body: some View {
        ForEach(["필수 항목","조건부 필수","선택 항목"],id:\.self) { section in
            let items = rows.filter { $0.section == section }
            if !items.isEmpty {
                Section("\(section) · \(items.count)") {
                    ForEach(items,id:\.key) { row in
                        HStack(alignment:.firstTextBaseline) {
                            if install != nil && row.installable {
                                Toggle("선택",isOn:Binding(get:{model.selected.contains(row.id)},set:{ enabled in
                                    if enabled { model.selected.insert(row.id) } else { model.selected.remove(row.id) }
                                })).labelsHidden().toggleStyle(.checkbox).accessibilityLabel(row.id+" 설치 선택")
                            }
                            CheckLine(row:row)
                            let label = row.label ?? row.id
                            action(row).fixedSize().accessibilityLabel(label.hasSuffix(" 관리") ? label : label+" 관리")
                        }
                    }
                }
            }
        }
        .disabled(model.busy)
        .sheet(item:$model.inference) { row in InferenceSheet(id:row.id,data:data) }
        .sheet(item:$model.configuring) { row in OperationsSheet(category:row.id) { model.load(force:true) } }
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
        .init("public",.services,"서비스","server.rack","백업 보안 모니터링 운영 소통 로그 통합 인증서 관리 Loki Alloy Caddy Certbot"),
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
                !["curl","log","launchctl","monitor","notify","backup"].contains(row.id))
        case .database: return ["database","jdbc"].contains(row.id)
        case .containers: return row.id == "container"
        case .engine: return ["apple-silicon","splash"].contains(row.id)
        case .models: return row.id == "qwen4"
        case .extras: return ["trend","tailscale"].contains(row.id)
        case .jars: return false
        }
    }
}

private struct CheckFeedback: View {
    @ObservedObject var model: Standards

    var body: some View {
        if model.busy && model.report == nil {
            WBLoading("상태 확인 중…")
        } else if model.busy {
            WBInlineProgress("상태 갱신 중…")
        } else if !model.error.isEmpty {
            SecurityWarning(model.error)
            Button("다시 점검", systemImage: "arrow.clockwise") { model.load(force: true) }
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
            JarPanel(refresh:refresh) { model.load("si",force:true) }
        } else {
            if tab.needsChecks {
                Section {
                    if tab.kind == .extras {
                        Text("추론 필수 항목에 포함되지 않습니다. MARU Trend는 공개 기사 제목을 번역하고 요약합니다.")
                    } else if tab.profile == "llm" {
                        Text("SSH로 지정한 원격 추론 서버만 점검합니다. 다른 등록 서버는 포함하지 않습니다.")
                    } else if tab.profile == "public" && tab.kind == .runtime {
                        Text("이 Mac의 서비스 실행·로그·HTTP 점검 도구입니다. 원격 서버의 실행 상태가 아닙니다.")
                    } else {
                        Text(tab.profile == "si" ? "이 Mac · eGovFrame 5.0 웹 MVC 기준" : "이 Mac · 운영 도구와 직접 확인 기록")
                    }
                    CheckFeedback(model: model)
                    if let data=model.report, data.profile == tab.profile, tab.kind != .packages && tab.kind != .runtime {
                        ScopeButton(model:model,data:data)
                    }
                    if tab.kind == .packages { Button("패키지 설치 관리…") { navigate(10,tab.profile) } }
                    if tab.kind == .runtime { Button("이 Mac의 언어 런타임 관리…") { navigate(11,tab.profile) } }
                }
                if let data=model.report, data.profile == tab.profile {
                    if let notice = data.notice { SecurityWarning(notice) }
                    let source = tab.kind == .extras ? data.rows : data.dashboard
                    let rows = source.filter(tab.includes)
                    if rows.isEmpty {
                        WBNotice("현재 범위에 해당하는 점검 항목이 없습니다.")
                    } else {
                        CheckList(model:model,data:data,rows:rows,navigate:navigate,tab:tab.kind)
                    }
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

struct OperationsCategory: View {
    @ObservedObject var model: Standards
    let id: String
    let navigate: (Int,String)->Void
    var body: some View {
        Section {
            WBNotice(id == "backup" ? "백업 제품을 선택하거나 외부 백업의 복구 시험 결과를 직접 확인하세요." :
                     "저장된 장비와 도구의 최근 점검 기록입니다. 구성에서 대상을 선택해 다시 확인하세요.",
                     symbol: id == "backup" ? "externaldrive" : "clock")
            CheckFeedback(model: model)
            if id == "backup", let data=model.report, data.profile == "public" {
                ScopeButton(model:model,data:data)
            }
        }
        if let data=model.report, data.profile == "public" {
            CheckList(model:model,data:data,rows:data.rows.filter { $0.category == "environment" && $0.id == id },navigate:navigate)
        }
    }
}

struct JarPanel: View {
    struct Jar: Decodable, Identifiable {
        let id,label,filename,version,state,detail: String
        var status:String {
            ["ready":"설치 확인","missing":"미설치","different":"설치 · 기준 차이","unknown":"확인 불가"][state] ?? "미확인"
        }
    }
    let refresh:Int
    let onInstalled: () -> Void
    private struct Preparation: Decodable, Identifiable {
        let message: String
        let token: String?
        var id: String { token ?? message }
    }
    @MainActor private final class Inventory: ObservableObject {
        @Published var plan: Preparation?
        @Published var busy = false
        @Published var notice = ""
        @Published var failure = ""
        @Published var files:[Jar]?
        @Published var error=""
        @Published var search=""
        @Published var issuesOnly = false
        @Published var retry = 0
    }
    @StateObject private var inventory=Inventory()

    private func prepareMyBatis(token: String? = nil) {
        guard !inventory.busy else { return }
        inventory.busy = true
        inventory.notice = ""
        inventory.failure = ""
        let args = ["si","mybatis"] + (token.map { ["apply",$0] } ?? ["preview"])
        Task {
            defer { inventory.busy = false }
            do {
                let result = try await Task.detached {
                    try JSONDecoder().decode(Preparation.self, from:queryData("baseline",args))
                }.value
                if token != nil {
                    inventory.notice = result.message
                    inventory.retry += 1
                    onInstalled()
                } else if result.token?.isEmpty == false {
                    inventory.plan = result
                } else {
                    inventory.failure = result.message
                }
            } catch {
                inventory.failure = error.localizedDescription
                if token != nil { inventory.retry += 1 }
            }
        }
    }
    nonisolated private static func read() async throws -> [Jar] {
        try Task.checkCancellation()
        let data = try queryData("baseline",["si","jars"])
        try Task.checkCancellation()
        return try JSONDecoder().decode([Jar].self,from:data)
    }
    var body: some View {
        Section("이 Mac · Maven 로컬 저장소") {
            WBNotice("~/.m2/repository에서 JAR 파일과 클래스, 버전을 확인합니다. 미설치는 이 캐시 기준이며 프로젝트 적용·배포 여부는 별도입니다.", symbol: "internaldrive")
            if inventory.busy { WBLoading("MyBatis 설치 상태 확인 중…") }
            if !inventory.failure.isEmpty { SecurityWarning(inventory.failure) }
            if !inventory.notice.isEmpty { WBNotice(inventory.notice) }
            HStack {
                TextField("라이브러리 또는 파일명 검색",text:$inventory.search).textFieldStyle(.roundedBorder)
                if let files = inventory.files {
                    Toggle("점검 필요 \(files.lazy.filter { $0.state != "ready" }.count)건", isOn: $inventory.issuesOnly)
                        .toggleStyle(.checkbox).fixedSize()
                }
            }
        }.alert(item:$inventory.plan) { plan in
            Alert(title:Text("MyBatis를 이 Mac에 준비할까요?"),message:Text(plan.message),
                  primaryButton:.default(Text("승인하고 설치")) { if let token = plan.token { prepareMyBatis(token:token) } },
                  secondaryButton:.cancel(Text("취소")))
        }.task(id: [refresh, inventory.retry]) {
            inventory.files=nil; inventory.error=""
            do {
                let result=try await Self.read()
                if !Task.isCancelled { inventory.files=result }
            } catch { if !Task.isCancelled { inventory.error=error.localizedDescription } }
        }
        if let files=inventory.files {
            let search=inventory.search
            let matches = files.filter {
                (!inventory.issuesOnly || $0.state != "ready") &&
                    (search.isEmpty || $0.label.localizedCaseInsensitiveContains(search) || $0.filename.localizedCaseInsensitiveContains(search))
            }
            Section("라이브러리 · \(matches.count)건") {
                if matches.isEmpty {
                    HStack {
                        Text("일치하는 항목이 없습니다.")
                        if !search.isEmpty || inventory.issuesOnly {
                            Button("전체 보기") { inventory.search = ""; inventory.issuesOnly = false }
                        }
                    }
                }
                ForEach(matches) { jar in
                    VStack(alignment:.leading,spacing:4) {
                        HStack {
                            Text(jar.label).bold()
                            Spacer()
                            if jar.id == "mybatis" && jar.state == "missing" {
                                Button("MyBatis 설치 미리보기…") { prepareMyBatis() }.disabled(inventory.busy)
                            }
                            Text(jar.status).foregroundStyle(jar.state == "ready" ? Color.teal : Color.orange)
                        }
                        if !jar.filename.isEmpty { Text(jar.filename).font(.callout.monospaced()).textSelection(.enabled) }
                        Text(jar.detail).font(.caption).foregroundStyle(.secondary)
                        if jar.id == "embedded" && jar.state == "missing" {
                            Text("내장 WAS를 쓰는 프로젝트에서만 필요합니다. 별도 Tomcat·Jetty 설치 여부는 실행환경의 WAS 점검에서 확인하세요.")
                                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                        }
                    }
                }
            }
        } else if inventory.error.isEmpty { WBLoading("JAR 확인 중…") }
        else {
            SecurityWarning(inventory.error)
            Button("다시 확인", systemImage: "arrow.clockwise") { inventory.retry += 1 }
        }
    }
}

private enum CheckFilter: String, CaseIterable {
    case all="전체", required="필수", conditional="조건부 필수", optional="선택"
    case issues="점검 필요", missing="누락", different="기준 차이", unknown="미확인", ready="확인"

    func accepts(_ item:EnvironmentCheck.Item) -> Bool {
        switch self {
        case .all: return true
        case .required: return item.required && item.conditional != true
        case .conditional: return item.conditional == true
        case .optional: return !item.required && item.conditional != true
        case .issues: return item.applicable && item.state != "ready"
        case .missing: return item.applicable && item.state == "missing"
        case .different: return item.applicable && item.state == "different"
        case .unknown: return item.applicable && (item.state == "unknown" || item.state == "unconfigured")
        case .ready: return item.applicable && item.state == "ready"
        }
    }
}

private struct DashboardChecks: View {
    @ObservedObject var model: Standards
    let data: EnvironmentCheck
    let navigate: (Int,String)->Void
    let install: InstallPackages?
    @ViewState private var search = ""
    @ViewState private var filter = CheckFilter.all
    @ViewState private var alphabetical = false

    private func matches(_ item:EnvironmentCheck.Item) -> Bool {
        guard filter.accepts(item) else { return false }
        if item.matches(search) { return true }
        return data.profile == "llm" && ["splash","qwen4"].contains(item.id) &&
            data.components(item.id).contains { $0.matches(search) }
    }

    private func summary(_ items:[EnvironmentCheck.Item]) -> some View {
        let required = items.lazy.filter(\.required)
        let total = required.count
        let ready = required.filter { $0.state == "ready" }.count
        let issues = items.lazy.filter(CheckFilter.issues.accepts).count
        return VStack(alignment: .leading, spacing: 12) {
            HStack(spacing: 16) {
                WBMetric("필수 확인", value: total == 0 ? "해당 없음" : "\(ready)/\(total)", symbol: "checklist",
                         tint: total == 0 ? .secondary : ready == total ? .teal : .orange)
                WBMetric("필수 점검 필요", value: "\(total - ready)개", symbol: "exclamationmark.circle",
                         tint: ready == total ? .secondary : .orange)
                Spacer()
                Button(filter == .issues ? "전체 보기" : "점검 필요 \(issues)개 보기") {
                    search = ""
                    filter = filter == .issues ? .all : .issues
                }.disabled(issues == 0 && filter != .issues)
            }
            if total > 0 {
                ProgressView(value: Double(ready), total: Double(total))
                    .tint(ready == total ? .teal : .indigo)
                    .accessibilityLabel("필수 항목 확인률")
            }
            Text((data.source=="dotfiles" ? "chezmoi-dotfiles":"앱 내장 기준 포함")+" · "+data.revision)
                .font(.caption.monospaced()).foregroundStyle(.secondary)
        }
    }

    private var exportActions: some View {
        HStack {
            Button("점검표 저장…",systemImage:"square.and.arrow.down") { model.confirm = true }
                .help("전체 점검표를 JSON과 Markdown으로 저장")
                .disabled(data.probed == false)
            if let url = model.saved {
                Button("저장 파일 보기") {
                    NSWorkspace.shared.activateFileViewerSelecting([url,url.deletingPathExtension().appendingPathExtension("md")])
                }
            }
        }
        .confirmationDialog("이 Mac에 JSON과 Markdown으로 점검표를 저장할까요?",isPresented:$model.confirm,titleVisibility:.visible) {
            Button("점검표 저장") { model.load(export:true) }
            Button("취소",role:.cancel) {}
        } message: {
            Text((data.profile == "llm" ? "SSH로 원격 추론 서버 상태를 다시 확인합니다. " : "")+"필터와 관계없이 전체 항목의 기준·판정과 이전 결과 대비 변경 사항을 저장합니다. 상세 경로는 제외합니다.")
        }
    }

    var body: some View {
        let items = data.dashboard
        let results = items.filter(matches)
        Section {
            summary(items)
            HStack {
                ScopeButton(model:model,data:data)
                Spacer()
                exportActions
            }
            if data.probed != false {
                Comparison(previous:data.previous,changes:data.changes)
            }
        } footer: {
            Text(data.profile == "llm" ? "추론 엔진과 모델은 구성별로 묶어 집계합니다. Tailscale은 접속 경로에 따라 필요합니다." :
                 "필수 집계에는 적용 중인 조건부 항목만 포함됩니다. 미확인에는 미구성이 포함됩니다.")
        }.disabled(model.busy)
        Section {
            HStack {
                TextField("항목·상세 검색",text:$search).textFieldStyle(.roundedBorder)
                Picker("필터",selection:$filter) {
                    ForEach(CheckFilter.allCases,id:\.self) { choice in
                        Text("\(choice.rawValue) \(items.lazy.filter(choice.accepts).count)").tag(choice)
                    }
                }.labelsHidden().fixedSize()
                Toggle("이름순",isOn:$alphabetical).toggleStyle(.checkbox).fixedSize()
                if !search.isEmpty { Text("\(results.count)건").foregroundStyle(.secondary).fixedSize() }
            }
            if data.profile != "llm" {
                HStack {
                    Button("패키지 일괄 설치…") { navigate(10,data.profile) }
                    if let install, !model.selected.isEmpty {
                        Spacer()
                        Button("선택 해제") { model.selected.removeAll() }
                        Button("선택 설치 \(model.selected.count)개…") {
                            install(data.profile,model.selected.sorted())
                        }
                    }
                }
            }
            if results.isEmpty {
                HStack {
                    Text("검색 또는 필터에 맞는 항목이 없습니다.").foregroundStyle(.secondary)
                    if !search.isEmpty || filter != .all {
                        Button("전체 보기") { search = ""; filter = .all }
                    }
                }
            }
        }.disabled(model.busy)
        CheckList(model:model,data:data,rows:alphabetical ? results.sorted {
            ($0.label ?? $0.id).localizedStandardCompare($1.label ?? $1.id) == .orderedAscending
        } : results,navigate:navigate,install:install)
    }
}

struct StandardsPanel: View {
    @ObservedObject var model: Standards
    let navigate: (Int,String)->Void
    var install: ((String,[String])->Void)? = nil
    var body: some View {
        Section("환경 점검") {
            Text(["personal":"eGovFrame 5.0 개발 도구 · 구현, 단위 테스트와 빌드",
                  "si":"eGovFrame 5.0 웹 MVC 예제 기준 · 로컬 라이브러리는 실제 배포 상태와 다를 수 있습니다.",
                  "public":"모니터링·소통·백업·보안 기능을 확인합니다. 서버는 자동 조회하지 않습니다.",
                  "llm":"원격 SSH · 기존 연결로 추론 엔진, 모델과 이미지 입력 상태를 확인합니다."][model.profile] ?? "")
                .foregroundStyle(.secondary)
            CheckFeedback(model: model)
            if model.profile == "llm" || model.profile == "personal" {
                Button(pages[28],systemImage:"server.rack") { navigate(28,model.profile) }
            }
        }.disabled(model.busy)
        if let data = model.report, data.profile == model.profile {
            if let notice = data.notice { SecurityWarning(notice) }
            DashboardChecks(model:model,data:data,navigate:navigate,install:install).id(data.profile)
        }
    }
}

private struct Comparison: View {
    let previous: String?
    let changes: [String]
    var body: some View {
        if let previous {
            DisclosureGroup(changes.isEmpty ? "이전 점검표와 동일" : "이전 점검표 대비 \(changes.count)건 변경") {
                Text("비교 대상 · "+previous).font(.caption.monospaced()).foregroundStyle(.secondary)
                ForEach(changes,id:\.self) { Text($0).textSelection(.enabled) }
            }
        } else {
            Text("이전 점검표가 없습니다.").foregroundStyle(.secondary)
        }
    }
}

struct StandardsHistory: View {
    @ObservedObject var model: Standards
    private struct Entry: Identifiable, Decodable {
        let id: String
        let revision, json, markdown, previous: String?
        let ready, required: Int?
        let changes: [String]
    }
    @ViewState private var entries: [Entry]?
    @ViewState private var error = ""
    @ViewState private var refresh = 0

    nonisolated private static func read(_ key:String) async throws -> [Entry] {
        try Task.checkCancellation()
        let data = try queryData("baseline",[key,"history"])
        try Task.checkCancellation()
        return try JSONDecoder().decode([Entry].self,from:data)
    }

    private func reveal(_ path:String) {
        NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:path)])
    }

    var body: some View {
        Section("점검 기록") {
            Text("이 Mac에 저장한 점검표를 최신순으로 표시합니다. 필수 집계는 세부 항목 기준입니다. 서버에는 접속하지 않습니다.")
                .foregroundStyle(.secondary)
            if !error.isEmpty {
                SecurityWarning(error)
                Button("기록 다시 확인", systemImage: "arrow.clockwise") { refresh += 1 }
            }
            else if entries == nil { WBLoading("기록 확인 중…") }
            else if entries?.isEmpty == true { Text("환경 점검에서 점검표를 저장하면 여기에 표시됩니다.") }
        }
        .onWorkbenchRefresh {
            refresh += 1
        }
        .task(id:model.profile+String(refresh)) {
            entries=nil
            error=""
            do {
                let result = try await Self.read(model.profile)
                if !Task.isCancelled { entries=result }
            } catch {
                if !Task.isCancelled { self.error=error.localizedDescription }
            }
        }
        ForEach(entries ?? []) { entry in
            Section(entry.id) {
                if let json=entry.json, let revision=entry.revision, let ready=entry.ready, let total=entry.required {
                    HStack {
                        WBBadge("필수 \(ready)/\(total)", symbol: "checklist", tint: ready == total ? .teal : .orange)
                        Text("기준 " + revision).font(.caption.monospaced()).foregroundStyle(.secondary)
                        Spacer()
                        Button("JSON 보기") { reveal(json) }
                        if let markdown=entry.markdown { Button("Markdown 보기") { reveal(markdown) } }
                    }
                    Comparison(previous:entry.previous,changes:entry.changes)
                } else {
                    Text("점검표 형식 또는 접근 권한을 확인하세요.").foregroundStyle(.orange)
                }
            }
        }
    }
}
