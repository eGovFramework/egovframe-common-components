import SwiftUI

struct InstallPlan: Decodable {
    struct Row: Identifiable, Decodable {
        let id, kind, status, target: String
        let install, remove: Bool
        let suggested: Bool?
    }
    struct Repository: Identifiable, Decodable {
        let id, head, remote, status: String
        let update, build: Bool
    }
    struct Batch: Identifiable, Decodable {
        let id, summary, pending: String
        let undo: Bool
        let retry, owned: [String]
    }
    struct Selection: Identifiable, Decodable {
        let id: String
        let total: Int
        let missing, skipped: [String]
    }
    let changing:Bool?
    let selections: [Selection]
    let profile, token: String
    let rows: [Row]
    let repos: [Repository]
    let batches: [Batch]
    let backups, errors: [String]
}
struct RestorePreview: Decodable {
    let token: String
    let changes: [String]
}

@MainActor final class Operations: ObservableObject {
    @Published var plan: InstallPlan?
    @Published var profile = "personal"
    @Published var removing = false
    @Published var selected = Set<String>()
    @Published var busy = false
    @Published var completed = 0
    @Published var total = 0
    @Published var notice = ""
    @Published var error = ""
    @Published var confirm = false
    @Published var title = ""
    @Published var details = ""
    private var pending = [String]()
    private var requested: Set<String>?
    func prepare(_ key:String,_ items:[String]) {
        profile=key
        removing=false
        selected.removeAll()
        requested=Set(items)
    }
    func ask(_ label: String, _ message: String, _ args: [String]) {
        title = label
        details = message
        pending = args
        confirm = true
    }
    func proceed() { run(pending) }
    struct Activity:Decodable {let changing:Bool}
    func watchChanges() async {
        var delay = 2
        while plan?.changing == true && !busy && !Task.isCancelled {
            do {
                let lowPower = ProcessInfo.processInfo.isLowPowerModeEnabled
                try await Task.sleep(for:.seconds(lowPower ? delay * 4 : delay),tolerance:.milliseconds(500))
                guard !busy, plan?.changing == true else { return }
                let active = try await Task.detached(priority:.utility) {
                    try JSONDecoder().decode(Activity.self,from:queryData("ops",["busy"])).changing
                }.value
                guard !Task.isCancelled, !busy, plan?.changing == true else { return }
                if !active {
                    load()
                    return
                }
                delay = min(8, delay * 2)
            } catch is CancellationError {return}
            catch {
                if !Task.isCancelled { self.error = "작업 상태를 확인할 수 없습니다. ⌘R로 다시 확인하세요." }
                return
            }
        }
    }
    func display(_ data:Data) throws {
        let update = try JSONDecoder().decode(InstallPlan.self,from:data)
        if plan?.profile != update.profile {selected.removeAll()}
        let available = update.rows.filter {removing ? $0.remove : $0.install}
        if let requested, update.profile == profile {
            selected=requested
            self.requested=nil
            let unavailable = requested.subtracting(available.map(\.id))
            if !unavailable.isEmpty {
                notice="설치 계획에서 제외 · "+unavailable.sorted().joined(separator:", ")+" · 상태와 설치 정책을 확인하세요."
            }
        }
        selected.formIntersection(available.map{$0.id})
        plan = update
    }
    func load(_ key: String? = nil) {
        guard !busy else { return }
        if let key { profile = key; requested=nil }
        run(["plan",profile])
    }
    func run(_ args: [String]) {
        guard !busy else { return }
        busy = true
        notice = ""
        error = ""
        let key = profile
        total = args.first=="apply" ? max(0,args.count-4) : 0
        completed = 0
        Task { [self] in
            defer { busy = false; total = 0 }
            do {
                let update: @Sendable (Int)->Void = { [weak self] count in
                    Task { @MainActor [weak self] in
                        if let self, self.busy, count <= self.total { self.completed = count }
                    }
                }
                let output = try await Task.detached {
                    try queryData("ops",args,progress:args.first=="apply" ? update : nil)
                }.value
                if args.first == "rollback-plan" {
                    let preview = try JSONDecoder().decode(RestorePreview.self,from:output)
                    ask("이전 앱으로 복원",preview.changes.joined(separator:"\n")+"\n설정과 프로젝트는 유지됩니다. 완료 후 앱을 다시 열어 주세요.",["rollback",args[1],preview.token])
                    return
                }
                if args.first == "preview" {
                    let preview = try JSONDecoder().decode(RestorePreview.self,from:output)
                    if preview.changes.isEmpty { notice = "현재 설정과 같습니다." }
                    else {
                        ask("설정 복원", "현재 설정을 먼저 백업합니다. 변경할 파일은 다음과 같습니다.\n" + preview.changes.joined(separator:"\n"),
                            ["restore",args[1],preview.token])
                    }
                    return
                }
                if args.first == "plan" || args.first == "fetch" {
                    try display(output)
                    if args.first == "fetch" { notice = "원격 확인을 마쳤습니다. 각 저장소의 결과를 확인하세요." }
                    return
                }
                notice = String(decoding:output,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
            } catch { self.error = error.localizedDescription }
            if error.isEmpty {selected.removeAll()}
            do {
                let json = try await Task.detached { try queryData("ops",["plan",key]) }.value
                try display(json)
            } catch {
                if self.error.isEmpty { self.error = error.localizedDescription }
                plan = nil
            }
        }
    }
}

private struct PlanWarnings: View {
    let messages: [String]

    var body: some View {
        ForEach(messages.indices,id:\.self) { index in
            Label(messages[index],systemImage:"exclamationmark.triangle")
                .foregroundStyle(.orange).textSelection(.enabled)
        }
    }
}

private struct OperationsSummary<Content: View>: View {
    @ObservedObject var ops: Operations
    @Environment(\.scenePhase) private var phase
    @ViewBuilder let content: () -> Content

    var body: some View {
        Section {
            content()
            if ops.plan?.changing == true && !ops.busy {
                HStack {
                    ProgressView().controlSize(.small)
                    Text("다른 작업이 진행 중입니다. 완료되면 설치 목록을 자동으로 갱신합니다.")
                }
            }
            if ops.total > 0 {
                ProgressView("패키지 처리 · \(ops.completed) / \(ops.total)개 완료",value:Double(ops.completed),total:Double(ops.total))
            } else if ops.busy { ProgressView("처리 중…").controlSize(.small) }
            if !ops.notice.isEmpty { WBNotice(ops.notice, tint: .primary).textSelection(.enabled) }
            if !ops.error.isEmpty {
                SecurityWarning(ops.error)
                Button("상태 다시 확인", systemImage: "arrow.clockwise") { ops.load() }
                    .disabled(ops.busy)
            }
        }.task(id:phase == .active && ops.plan?.changing == true && !ops.busy) {
            if phase == .active { await ops.watchChanges() }
        }
        .confirmationDialog(ops.title, isPresented:$ops.confirm,titleVisibility:.visible) {
            Button(ops.title) { ops.proceed() }
            Button("취소",role:.cancel) {}
        } message: { Text(ops.details) }
    }
}

struct OperationsPanel: View {
    @ObservedObject var ops: Operations
    private enum Scope { case all, available, selected }
    @ViewState private var scope = Scope.all
    var body: some View {
        OperationsSummary(ops:ops) {
            Picker("설치 프로필",selection:Binding(get:{ops.profile},set:{ops.load($0)})) {
                Text("개발환경").tag("personal")
                Text("실행환경").tag("si")
                Text("운영환경").tag("public")
            }.pickerStyle(.segmented).disabled(ops.busy)
            .onChange(of: ops.profile) { _, _ in scope = .all }
            WBNotice("설치 후보만 바뀌며 네트워크와 업무 프로필은 유지됩니다.")
            if let plan = ops.plan, plan.profile == ops.profile {
                HStack(spacing: 16) {
                    WBMetric("설치 가능", value: "\(plan.rows.lazy.filter(\.install).count)개", symbol: "shippingbox")
                    WBMetric("제거 가능", value: "\(plan.rows.lazy.filter(\.remove).count)개", symbol: "archivebox", tint: .secondary)
                    WBMetric("설정 백업", value: "\(plan.backups.count)개", symbol: "externaldrive", tint: .teal)
                }
            }
        }
        if let plan = ops.plan, plan.profile == ops.profile {
            Group {
                PlanWarnings(messages:plan.errors)
                Section {
                    DisclosureGroup("프로필별 설치 목록 복구") {
                        Button("관리 항목 저장") { ops.run(["checkpoint",plan.profile,plan.token]) }
                            .disabled(!plan.rows.contains{$0.remove})
                        Text("패키지 이름만 저장합니다. 외부 설치와 정책에서 빠진 항목은 제외합니다. 누락 항목을 선택한 뒤 변경 계획을 검토하세요.")
                            .font(.callout).foregroundStyle(.secondary)
                        ForEach(plan.selections) { saved in
                            VStack(alignment:.leading,spacing:4) {
                                HStack {
                                    Text(saved.id+" · "+String(saved.total)+"개").monospacedDigit()
                                    Spacer()
                                    if saved.missing.isEmpty {
                                        Text("누락 없음").foregroundStyle(.secondary)
                                    } else {
                                        Button("누락 \(saved.missing.count)개 선택") {
                                            ops.selected = Set(saved.missing)
                                        }.disabled(ops.removing)
                                    }
                                }
                                if !saved.skipped.isEmpty {
                                    Text("제외 · "+saved.skipped.joined(separator:", ")).foregroundStyle(.secondary)
                                }
                            }
                        }
                    }
                }
                let pending = plan.batches.filter { !$0.pending.isEmpty || !$0.retry.isEmpty }
                if !pending.isEmpty {
                    Section("확인할 작업 · \(pending.count)건") { batches(pending) }
                }
                packages(plan)
                Section("터미널 설정") {
                    Button("현재 설정 백업",systemImage:"externaldrive.badge.plus") { ops.run(["backup"]) }
                    Text("Ghostty 설정과 Maru 테마, Herdr, Starship 설정을 이 Mac에 보관합니다.")
                        .font(.callout).foregroundStyle(.secondary)
                    if !plan.backups.isEmpty {
                        DisclosureGroup("백업에서 복원") {
                            ForEach(plan.backups.prefix(5),id:\.self) { id in
                                HStack {
                                    Text(id).monospacedDigit()
                                    Spacer()
                                    Button("복원 미리보기…") { ops.run(["preview",id]) }
                                }
                            }
                        }
                    }
                }
                if pending.count < plan.batches.count {
                    Section {
                        DisclosureGroup("최근 작업 · \(plan.batches.count - pending.count)건") {
                            batches(plan.batches.filter { $0.pending.isEmpty && $0.retry.isEmpty })
                        }
                    }
                }
            }.disabled(ops.busy || plan.changing == true)
        }
    }

    private func batches(_ records: [InstallPlan.Batch]) -> some View {
        ForEach(records) { batch in
            VStack(alignment: .leading, spacing: 6) {
                Text(batch.summary).fontWeight(.medium)
                Text(batch.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                if !batch.pending.isEmpty { SecurityWarning("확인 필요 · " + batch.pending) }
                if batch.undo || !batch.retry.isEmpty {
                    HStack {
                        if !batch.retry.isEmpty {
                            Button("재시도 항목 선택") {
                                ops.selected = Set(batch.retry)
                                scope = .selected
                                ops.notice = "설치 목록에서 확인하세요 · " + batch.retry.joined(separator:", ")
                            }.disabled(ops.removing).help(batch.retry.joined(separator:", "))
                        }
                        if batch.undo {
                            Button("설치 되돌리기…") {
                                ops.ask("설치 되돌리기",batch.owned.joined(separator:", ") + "\n이 설치 기록과 일치하는 항목만 역순으로 제거합니다.",["undo",batch.id])
                            }
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder func packages(_ plan: InstallPlan) -> some View {
        let available = plan.rows.filter { ops.removing ? $0.remove : $0.install }
        let chosen = available.filter { ops.selected.contains($0.id) }
        let visible = scope == .all ? plan.rows : (scope == .available ? available : chosen)
        let verb = ops.removing ? "제거" : "설치"
        Section("변경 계획") {
            HStack {
                Picker("작업",selection:$ops.removing) {
                    Text("설치").tag(false)
                    Text("제거").tag(true)
                }.labelsHidden().pickerStyle(.segmented).frame(width:150)
                    .onChange(of:ops.removing) { _,_ in ops.selected.removeAll(); scope = .all }
                Spacer()
                if !ops.removing {
                    Button("기본 항목 선택") {
                        ops.selected = Set(available.filter { $0.suggested == true }.map(\.id))
                    }.disabled(!available.contains { $0.suggested == true })
                }
                Button("선택 해제") { ops.selected.removeAll() }.disabled(chosen.isEmpty)
            }
            Picker("표시할 패키지", selection: $scope) {
                Text("전체 \(plan.rows.count)").tag(Scope.all)
                Text("\(verb) 가능 \(available.count)").tag(Scope.available)
                Text("선택 \(chosen.count)").tag(Scope.selected)
            }.pickerStyle(.segmented).labelsHidden()
            if visible.isEmpty {
                HStack {
                    Text(scope == .selected ? "선택한 패키지가 없습니다." : "표시할 패키지가 없습니다.")
                        .foregroundStyle(.secondary)
                    if scope != .all { Button("전체 보기") { scope = .all } }
                }
            }
            ForEach(visible) { row in
                HStack {
                    Toggle(row.id,isOn:Binding(get:{ops.selected.contains(row.id)},set:{ on in
                        if on { ops.selected.insert(row.id) } else { ops.selected.remove(row.id) }
                    })).toggleStyle(.checkbox).disabled(ops.removing ? !row.remove : !row.install)
                    Text(row.kind).help(row.target).font(.caption).foregroundStyle(.secondary)
                    if row.suggested == false { Text("선택").font(.caption).foregroundStyle(.secondary) }
                    Spacer()
                    Text(row.status).foregroundStyle((ops.removing ? row.remove : row.install) ? Color.indigo : .secondary)
                }
            }
            HStack {
                WBNotice("외부 설치는 유지합니다.", symbol: "lock")
                Spacer()
                Button("\(chosen.count)개 \(verb)…") {
                    var paths = chosen.map(\.target)
                    if ops.removing { paths.reverse() }
                    let caution = ops.removing ? "실행 중인 앱을 닫으세요. 제거한 항목은 다시 설치해야 합니다." : "Homebrew 의존성도 바뀔 수 있습니다. 실패 시 이번에 설치한 항목의 제거를 시도합니다."
                    ops.ask(verb,paths.joined(separator:"\n") + "\n" + caution,
                            ["apply",plan.profile,plan.token,ops.removing ? "remove":"install"] + chosen.map(\.id))
                }.buttonStyle(.borderedProminent).tint(ops.removing ? Color.red : .indigo).disabled(chosen.isEmpty)
            }
        }
    }
}

struct AppMaintenance:View {
    @ObservedObject var ops:Operations
    @ObservedObject var model:Model
    @ViewState private var backups:[String]? = nil
    @ViewState private var failed=false
    @ViewState private var retry = 0
    private struct BackupRequest: Equatable {
        let busy: Bool
        let retry: Int
    }
    var body:some View {
        OperationsSummary(ops:ops) {
            let info=Bundle.main.infoDictionary
            HStack(spacing: 16) {
                WBMetric("MARU WorkBench", value: info?["CFBundleShortVersionString"] as? String ?? "—", symbol: "macwindow")
                WBMetric("빌드", value: info?["CFBundleVersion"] as? String ?? "—", symbol: "hammer", tint: .secondary)
                if let backups, !failed {
                    WBMetric("이전 설치본", value: "\(backups.count)개", symbol: "clock.arrow.circlepath", tint: .teal)
                }
            }
        }
        if let plan=ops.plan {
            Section {
                PlanWarnings(messages:plan.errors)
                Button("GitHub 원격 확인",systemImage:"arrow.triangle.2.circlepath") { ops.run(["fetch",ops.profile]) }
                if let repo = plan.repos.first(where: { $0.id == "maru-workbench" }) {
                    HStack(spacing: 12) {
                        WBIcon("arrow.triangle.branch")
                        VStack(alignment: .leading, spacing: 4) {
                            Text(repo.id).font(.headline)
                            Text(repo.status).textSelection(.enabled)
                        }
                        Spacer()
                        Text(repo.head.prefix(7)).font(.callout.monospaced()).textSelection(.enabled)
                    }
                    if repo.update {
                        Button("업데이트…") {
                            ops.ask("저장소 업데이트",repo.id + "\n" + repo.head.prefix(7) + " → " + repo.remote.prefix(7),
                                    ["sync",repo.id,repo.head,repo.remote])
                        }
                    }
                    if repo.build {
                        Button("MARU 빌드 및 교체…") {
                            ops.ask("앱 교체", "GitHub main과 일치하는 커밋 " + repo.head.prefix(7) + "의 빌드 스크립트를 실행합니다. 기존 앱을 백업하고 교체합니다.",
                                    ["deploy",repo.head])
                        }
                    }
                }
            } header: {
                Text("소스 업데이트")
            } footer: {
                Text("원격 확인 전에는 마지막으로 가져온 기록을 표시합니다. 변경 파일이 없고 이력이 갈라지지 않은 main만 업데이트합니다.")
            }.disabled(ops.busy || plan.changing == true)
        }
        Section("이전 버전 복원") {
            if failed {
                HStack {
                    SecurityWarning("백업 목록을 확인하지 못했습니다.")
                    Spacer()
                    Button("다시 확인") { retry += 1 }
                }
            } else if let backups {
                if backups.isEmpty {
                    Text("보관한 이전 설치본이 없습니다.").foregroundStyle(.secondary)
                } else {
                    DisclosureGroup("보관한 설치본 \(backups.count)개") {
                        ForEach(backups,id:\.self) { id in
                            HStack {
                                Text(id).monospacedDigit()
                                Spacer()
                                Button("서명·버전 확인…"){ops.run(["rollback-plan",id])}
                            }
                        }
                    }
                }
            } else if !ops.busy {
                ProgressView("백업 확인 중…").controlSize(.small)
            }
        }.disabled(ops.busy || ops.plan?.changing == true).task(id: BackupRequest(busy: ops.busy, retry: retry)) {
            guard !ops.busy else { return }
            failed = false
            backups = nil
            do {
                let versions = try await Task.detached {
                    try JSONDecoder().decode([String].self,from:queryData("ops",["versions"]))
                }.value
                guard !Task.isCancelled else { return }
                backups=versions
                failed=false
            } catch { if !Task.isCancelled { failed=true } }
        }
        PerformanceDiagnostics()
        Section("진단 및 로그") {
            LabeledContent("이 Mac",value:model.summary)
            HStack {
                Button("다시 점검"){model.refresh()}.disabled(model.busy)
                if let url=model.file { Button("최근 보고서 보기"){NSWorkspace.shared.activateFileViewerSelecting([url])} }
                Button("콘솔 열기"){NSWorkspace.shared.open(URL(fileURLWithPath:"/System/Applications/Utilities/Console.app"))}
            }
            if let batches = ops.plan?.batches, !batches.isEmpty {
                DisclosureGroup("최근 작업") {
                    ForEach(batches.prefix(5)) { item in
                        LabeledContent(item.id,value:item.summary)
                    }
                }
            }
        }
    }
}
