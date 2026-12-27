import SwiftUI

struct InstallPlan: Decodable {
    struct Row: Identifiable, Decodable {
        let id, kind, status, target: String
        let install, remove: Bool
        let suggested: Bool?
        let version, presence: String?
    }
    struct Repository: Identifiable, Decodable {
        let id, head, remote, status: String
        let update, build: Bool
    }
    struct Batch: Identifiable, Decodable {
        let id, summary, pending: String
        let undo: Bool
        let retry, owned: [String]
        let status, profile, action, finished, undoToken: String?
        let completed, requested: [String]?
    }
    struct Selection: Identifiable, Decodable {
        let id: String
        let total: Int
        let missing, skipped: [String]
        let versions: [String:String]?
        let packages: [String]?
    }
    let changing:Bool?
    let observed: Double?
    let unlinked: [String]?
    let fetchRequested: Bool?
    var sourceCheck: String {
        if unlinked?.contains("maru-workbench") == true { return "구성 저장소에서 앱 저장소를 먼저 연결하세요." }
        guard repos.contains(where: { $0.id == "maru-workbench" }) else {
            return fetchRequested == true ? "앱 저장소 원격 확인 실패 · 연결과 인증을 확인하세요." : "앱 저장소의 Git 상태를 확인할 수 없습니다."
        }
        guard fetchRequested == true, let observed else { return "마지막으로 가져온 로컬 기록입니다. GitHub 원격 확인으로 갱신하세요." }
        return "앱 저장소 원격 확인 완료 · " + Date(timeIntervalSince1970: observed).formatted(date: .abbreviated, time: .shortened)
    }
    var profileName: String { profile == "personal" ? "개발환경" : profile == "si" ? "실행환경" : "운영환경" }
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
    let blocked: Bool?
    let previous: [String:String]?
    let remove, keep: [String]?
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
    enum Focus: Equatable {
        case batch(String), terminal(String), app(String), selection(String)
        var isDevelopment: Bool {
            if case .app = self { return false }
            return true
        }
    }
    @Published var focus: Focus?
    @Published var review: OperationReview?
    @Published private(set) var checkedAt: Date?
    @Published private(set) var runningRoute: Int?
    @Published private(set) var appBackups: [String]?
    @Published private(set) var backupFailure = false
    private var loadingBackups = false
    private var refreshBackups = false
    private var retryID: String?
    private var requested: Set<String>?
    func prepare(_ key:String,_ items:[String]) {
        review = nil
        focus = nil
        profile=key
        removing=false
        selected.removeAll()
        requested=Set(items)
    }
    func ask(_ label: String, _ message: String, _ args: [String], blocked: Bool = false) {
        review = OperationReview(title: label, details: message, args: args, blocked: blocked)
    }

    func proceed(_ item: OperationReview) {
        guard !busy, review?.id == item.id, !item.blocked else { return }
        if item.replacesApp && replacementBlocker != nil { return }
        if !item.replacesApp { review = nil }
        run(item.args)
    }

    var replacementBlocker: String? {
        if ProjectRuns.shared.entries.contains(where: \.running) || !PerformanceMonitor.shared.activeCommands.isEmpty || plan?.changing == true {
            return "진행 중인 작업이 있습니다. 작업 목록(⇧⌘J)에서 완료를 확인한 뒤 다시 점검하세요."
        }
        if NSDocumentController.shared.hasEditedDocuments || NSApp.windows.contains(where: \.isDocumentEdited) {
            return "저장하지 않은 문서가 있습니다. 먼저 저장하거나 변경을 취소하세요."
        }
        if !selected.isEmpty { return "개발 환경에 적용하지 않은 선택이 있습니다. 먼저 실행하거나 선택을 해제하세요." }
        return nil
    }

    func loadBackups() async {
        if loadingBackups { refreshBackups = true; return }
        loadingBackups = true
        repeat {
            refreshBackups = false
            let result = await Task.detached(priority: .utility) {
                try JSONDecoder().decode([String].self, from: queryData("ops", ["versions"]))
            }.result
            if !refreshBackups {
                appBackups = try? result.get()
                backupFailure = appBackups == nil
            }
        } while refreshBackups
        loadingBackups = false
    }

    func retry(_ batch: InstallPlan.Batch) {
        guard !busy, !removing, !batch.retry.isEmpty else { return }
        selected.removeAll()
        retryID = batch.id
        load()
    }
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
        if let retryID {
            if let batch = update.batches.first(where: { $0.id == retryID }) {
                selected = Set(batch.retry).subtracting(batch.completed ?? [])
                notice = selected.isEmpty ? "재확인 결과 다시 설치할 항목이 없습니다." :
                    "재확인한 미완료 항목만 선택했습니다 · " + selected.sorted().joined(separator: ", ")
            } else { notice = "작업 기록을 다시 확인할 수 없어 선택하지 않았습니다." }
        }
        selected.formIntersection(available.map(\.id))
        review = nil
        plan = update
        checkedAt = update.observed.map(Date.init(timeIntervalSince1970:)) ?? Date()
        Task { await loadBackups() }
    }
    func load(_ key: String? = nil) {
        guard !busy else { return }
        review = nil
        if let key { profile = key; requested=nil; focus=nil }
        run(["plan",profile])
    }
    func run(_ args: [String]) {
        guard !busy else { return }
        busy = true
        runningRoute = ["deploy", "deploy-plan", "rollback", "rollback-plan", "retire", "retire-plan", "fetch", "sync"].contains(args.first ?? "") ? WorkPage.app.rawValue : 10
        notice = ""
        error = ""
        let key = profile
        total = args.first=="apply" ? max(0,args.count-4) : 0
        completed = 0
        Task { [self] in
            defer {
                retryID = nil
                runningRoute = nil
                busy = false
                total = 0
                if review?.replacesApp == true && review?.args == args { review = nil }
            }
            do {
                let update: @Sendable (Int)->Void = { [weak self] count in
                    Task { @MainActor [weak self] in
                        if let self, self.busy, count <= self.total { self.completed = count }
                    }
                }
                let output = try await Task.detached {
                    try queryData("ops",args,progress:args.first=="apply" ? update : nil)
                }.value
                if args.first == "retire-plan" {
                    let preview = try JSONDecoder().decode(RestorePreview.self, from: output)
                    ask("앱과 CLI 제거", preview.changes.joined(separator: "\n") +
                        "\n\n응용 프로그램과 CLI 폴더 쓰기 권한이 필요합니다. 작업·설정·개발 도구·인증서는 유지됩니다. 보관본은 직접 정리하거나 정식판을 다시 설치하세요. 제거 후 앱이 종료됩니다.", ["retire", preview.token])
                    return
                }
                if args.first == "retire" {
                    review = nil
                    NSApp.terminate(nil)
                    return
                }
                if args.first == "rollback-plan" || args.first == "deploy-plan" {
                    let preview = try JSONDecoder().decode(RestorePreview.self,from:output)
                    let deploy = args.first == "deploy-plan"
                    let effect = deploy ? "확인한 커밋의 빌드 스크립트를 실행하고 현재 앱을 백업합니다." : "선택한 이전 앱으로 교체합니다. 이 백업은 한 번만 사용할 수 있습니다."
                    let details = preview.changes.joined(separator: "\n") + "\n\n" + effect +
                        "\n응용 프로그램·백업 폴더 쓰기 권한이 필요합니다. 설정·프로젝트·작업 데이터는 복원하지 않습니다. 서명이 같아도 macOS 권한이 유지된다는 보장은 없습니다. 완료 후 직접 종료하고 다시 열어 주세요."
                    ask(deploy ? "앱 빌드 및 교체" : "이전 앱으로 복원", details, [deploy ? "deploy" : "rollback", args[1], preview.token],
                        blocked: preview.blocked == true || preview.token.isEmpty)
                    return
                }
                if args.first == "backup-plan" {
                    let preview = try JSONDecoder().decode(RestorePreview.self, from: output)
                    if preview.changes.isEmpty { notice = "백업할 터미널 설정이 없습니다." }
                    else {
                        ask("터미널 설정 백업", "현재 파일 → 새 로컬 백업\n" + preview.changes.joined(separator: "\n") +
                            "\n\n사용자 폴더에 파일 내용을 저장합니다. 원본과 기존 백업은 바뀌지 않습니다. 이후 복원할 파일을 미리 확인할 수 있습니다.", ["backup",preview.token])
                    }
                    return
                }
                if args.first == "preview" {
                    let preview = try JSONDecoder().decode(RestorePreview.self,from:output)
                    let kept = (preview.keep ?? []).map { "\($0) · 복원 후 수정되어 유지" }
                    if preview.changes.isEmpty {
                        notice = kept.isEmpty ? "현재 설정과 같습니다." : kept.joined(separator: "\n")
                    } else {
                        let remove = preview.remove ?? []
                        let changes = preview.changes.map { name in
                            remove.contains(name) ? "\(name) · 이전 복원에서 만든 파일 삭제" :
                                "\(name) · \(preview.previous?[name] ?? "현재 상태") → 백업 \(args[1])"
                        }
                        let details = (changes + kept).joined(separator:"\n") +
                            "\n\n변경 직전 상태를 자동 백업합니다. 이번에 만든 파일은 이후 수정되지 않은 경우에만 자동 백업에서 되돌릴 수 있습니다. 앱·프로젝트는 변경하지 않습니다."
                        ask(remove.isEmpty ? "터미널 설정 복원" : "터미널 설정 복원 및 파일 삭제", details,
                            ["restore",args[1],preview.token])
                    }
                    return
                }
                if args.first == "plan" || args.first == "fetch" {
                    try display(output)
                    return
                }
                notice = String(decoding:output,as:UTF8.self).trimmingCharacters(in:.whitespacesAndNewlines)
            } catch { self.error = error.localizedDescription }
            if args.first == "plan" || args.first == "fetch" {
                await loadBackups()
                return
            }
            if args.first == "apply" { selected.removeAll() }
            do {
                let json = try await Task.detached { try queryData("ops",["plan",key]) }.value
                try display(json)
            } catch {
                if self.error.isEmpty { self.error = error.localizedDescription }
                if args.first == "deploy" || args.first == "rollback" { await loadBackups() }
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
        .sheet(item: $ops.review) { item in
            OperationApproval(ops: ops, item: item)
        }
    }
}

struct OperationsPanel: View {
    @ObservedObject var ops: Operations
    let navigate: (Int) -> Void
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
            HStack {
                Button("개별 패키지 검색") { navigate(3) }
                Button("런타임 버전 선택") { navigate(11) }
            }
            if let plan = ops.plan, plan.profile == ops.profile {
                if let checked = ops.checkedAt { LabeledContent("마지막 비교", value: checked.formatted()) }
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
                if let focus = ops.focus, focus.isDevelopment {
                    Section("개요에서 선택한 항목") {
                        switch focus {
                        case .selection(let id):
                            if let saved = plan.selections.first(where: { $0.id == id }) { comparison(saved, plan) }
                            else { Text("기준을 찾지 못했습니다. 프로필을 확인하세요.") }
                        case .batch(let id):
                            if let batch = plan.batches.first(where: { $0.id == id }) { batches([batch]) }
                            else { Text("최근 작업에서 이 기록을 찾지 못했습니다.") }
                        case .terminal(let id):
                            if plan.backups.contains(id) { terminalBackup(id) }
                            else { Text("이 백업은 더 이상 사용할 수 없습니다.") }
                        case .app: EmptyView()
                        }
                        Button("선택한 항목 닫기") { ops.focus = nil }
                    }
                }
                Section("프로필별 기준 구성") {
                    let managed = plan.rows.filter(\.remove)
                    Button("관리 항목 저장…") {
                        let inventory = managed.map { "\($0.id) · \($0.version ?? "버전 확인 불가")" }
                        ops.ask("기준 구성 저장", "이 Mac · \(plan.profileName) · 새 기준 \(managed.count)개\n" +
                                inventory.joined(separator: "\n") + "\n\n사용자 폴더에 목록을 추가합니다. 외부 설치와 보호 항목은 제외합니다. 설치 상태와 이전 기준은 바뀌지 않습니다.",
                                ["checkpoint",plan.profile,plan.token])
                    }.disabled(managed.isEmpty)
                    if plan.selections.isEmpty { Text("저장한 기준이 없습니다. 현재 관리 항목을 검토해 기준으로 저장하세요.") }
                    else {
                        ForEach(plan.selections) { saved in
                            DisclosureGroup("\(saved.id) · \(saved.total)개") { comparison(saved, plan) }
                        }
                    }
                }
                let pending = plan.batches.filter { !$0.pending.isEmpty || !$0.retry.isEmpty }
                if !pending.isEmpty {
                    Section("확인할 작업 · \(pending.count)건") { batches(pending) }
                }
                packages(plan)
                Section("터미널 설정") {
                    Button("현재 설정 백업…",systemImage:"externaldrive.badge.plus") { ops.run(["backup-plan"]) }
                    Text("Ghostty 설정과 Maru 테마, Herdr, Starship 설정을 이 Mac에 보관합니다.")
                        .font(.callout).foregroundStyle(.secondary)
                    if !plan.backups.isEmpty {
                        DisclosureGroup("백업에서 복원") {
                            ForEach(plan.backups,id:\.self) { id in terminalBackup(id) }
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

    private func terminalBackup(_ id: String) -> some View {
        HStack {
            Text(id).monospacedDigit()
            Spacer()
            Button("복원 미리보기…") { ops.run(["preview",id]) }
        }
    }

    @ViewBuilder private func comparison(_ saved: InstallPlan.Selection, _ plan: InstallPlan) -> some View {
        let delta = plan.comparison(with: saved)
        let versions = delta.changed.map { id in
            "\(id) · \(saved.versions?[id] ?? "—") → \(plan.rows.first { $0.id == id }?.version ?? "—")"
        }
        difference("누락", delta.missing)
        difference("버전 다름", versions)
        difference("추가됨", delta.added)
        difference("확인 불가", delta.unknown)
        Text("버전 변경·추가 항목 제거는 하지 않습니다. 누락 항목은 현재 제공되는 버전으로 설치합니다.")
            .font(.callout).foregroundStyle(.secondary)
        Button("누락 \(delta.missing.count)개 선택") {
            ops.selected = Set(delta.missing)
            scope = .selected
        }.disabled(ops.removing || delta.missing.isEmpty)
    }

    private func difference(_ title: String, _ items: [String]) -> some View {
        Text("\(title) \(items.count)개" + (items.isEmpty ? "" : " · " + items.joined(separator: ", ")))
            .textSelection(.enabled)
    }

    private func batches(_ records: [InstallPlan.Batch]) -> some View {
        ForEach(records) { batch in
            VStack(alignment: .leading, spacing: 6) {
                Text(batch.summary).fontWeight(.medium)
                Text(batch.id).font(.caption.monospaced()).foregroundStyle(.secondary)
                if !batch.pending.isEmpty { SecurityWarning("확인 필요 · " + batch.pending) }
                if !batch.undo {
                    Text(batch.profile != nil && batch.profile != ops.profile ? "해당 설치 프로필에서 다시 확인하세요." : "되돌릴 수 있는 설치 기록이 없거나 현재 상태가 달라졌습니다. 목록에서 직접 확인하세요.")
                        .foregroundStyle(.secondary)
                }
                if batch.undo || !batch.retry.isEmpty {
                    HStack {
                        if !batch.retry.isEmpty {
                            Button("재시도 항목 선택") {
                                ops.retry(batch)
                                scope = .selected
                            }.disabled(ops.removing).help(batch.retry.joined(separator:", "))
                        }
                        if batch.undo, let token = batch.undoToken, !token.isEmpty {
                            Button("설치 되돌리기…") {
                                let changes = batch.owned.reversed().map { "\($0) · 이 기록으로 설치 → 제거" }
                                ops.ask("설치 되돌리기",batch.id + "\n" + changes.joined(separator:"\n") +
                                        "\n관리 폴더 쓰기 권한이 필요합니다. 설치 기록과 일치하는 항목만 역순으로 제거합니다. 이후 재설치는 수동입니다.",["undo",batch.id,token])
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
                    let installed = row.presence == "installed" && row.status == "설치 기록 확인 필요"
                    Text([installed ? "설치됨" : nil, row.version, row.status].compactMap { $0 }.joined(separator: " · "))
                        .foregroundStyle((ops.removing ? row.remove : row.install) ? Color.indigo : .secondary)
                }
            }
            HStack {
                WBNotice("외부 설치는 유지합니다.", symbol: "lock")
                Spacer()
                Button("\(chosen.count)개 \(verb)…") {
                    var paths = chosen.map { "\($0.id) · \($0.version ?? $0.status) → \(ops.removing ? "제거" : "현재 배포 버전 설치")\n\($0.target)" }
                    if ops.removing { paths.reverse() }
                    let caution = ops.removing ? "실행 중인 앱을 닫으세요. 제거한 항목은 다시 설치해야 합니다." : "다운로드와 의존성 변경이 발생할 수 있습니다. 실패해도 완료 항목은 유지합니다. 설치 기록과 현재 상태가 일치하는 관리 항목만 되돌릴 수 있습니다."
                    ops.ask(verb,"이 Mac · \(plan.profileName)\n" + paths.joined(separator:"\n") + "\n\n패키지·앱 폴더 쓰기 권한이 필요합니다. " + caution,
                            ["apply",plan.profile,plan.token,ops.removing ? "remove":"install"] + chosen.map(\.id))
                }.buttonStyle(.borderedProminent).tint(ops.removing ? Color.red : .indigo).disabled(chosen.isEmpty)
            }
        }
    }
}

struct AppMaintenance:View {
    @ObservedObject var ops:Operations
    @ObservedObject var model:Model
    @ViewState private var showingServiceRestore = false
    var body:some View {
        OperationsSummary(ops:ops) {
            let info=Bundle.main.infoDictionary
            HStack(spacing: 16) {
                WBMetric("MARU WorkBench", value: info?["CFBundleShortVersionString"] as? String ?? "—", symbol: "macwindow")
                WBMetric("빌드", value: info?["CFBundleVersion"] as? String ?? "—", symbol: "hammer", tint: .secondary)
                if let backups = ops.appBackups {
                    WBMetric("이전 설치본", value: "\(backups.count)개", symbol: "clock.arrow.circlepath", tint: .teal)
                }
            }
        }
        if let plan=ops.plan {
            if case .app(let id) = ops.focus {
                Section("개요에서 선택한 설치본") {
                    if ops.appBackups?.contains(id) == true {
                        Button("\(id) · 서명·버전 확인…") { ops.run(["rollback-plan",id]) }
                    } else if ops.appBackups != nil { Text("이 설치본은 더 이상 사용할 수 없습니다.") }
                    Button("선택한 항목 닫기") { ops.focus = nil }
                }.disabled(ops.busy || plan.changing == true)
            }
            Section {
                PlanWarnings(messages:plan.errors)
                LabeledContent("실행 중인 앱", value: Bundle.main.bundlePath).textSelection(.enabled)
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
                            ops.ask("저장소 업데이트",repo.id + "\n" + repo.head.prefix(7) + " → " + repo.remote.prefix(7) + "\n저장소 쓰기 권한이 필요합니다. main만 앞으로 이동합니다. 앱은 바뀌지 않으며 이전 커밋 복구는 수동입니다.",
                                    ["sync",repo.id,repo.head,repo.remote])
                        }
                    }
                    if repo.build {
                        Button("업데이트 전 점검…") { ops.run(["deploy-plan",repo.head]) }
                    }
                }
            } header: {
                Text("소스 업데이트")
            } footer: {
                Text(plan.sourceCheck + "\n변경 파일이 없고 이력이 갈라지지 않은 main만 업데이트합니다.")
            }.disabled(ops.busy || plan.changing == true)
        }
        Section("서비스 데이터 복구") {
            Button("새 기기에 서비스 복구…", systemImage: "externaldrive") { showingServiceRestore = true }
                .disabled(ops.busy || ops.plan?.changing == true)
                .sheet(isPresented: $showingServiceRestore) { NodeRestoreView() }
            WBNotice("독립 백업과 격리 복원 결과를 대조합니다. 이 Mac의 앱 버전은 바뀌지 않습니다.")
        }
        Section("이전 버전 복원") {
            if ops.backupFailure {
                HStack {
                    SecurityWarning("백업 목록을 확인하지 못했습니다.")
                    Spacer()
                    Button("다시 확인") { Task { await ops.loadBackups() } }
                }
            } else if let backups = ops.appBackups {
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
        }.disabled(ops.busy || ops.plan?.changing == true)
        Section("앱 제거") {
            Button("앱과 CLI 제거 검토…", role: .destructive) { ops.run(["retire-plan"]) }
                .disabled(ops.busy || ops.plan?.changing == true)
            Text("이 Mac의 정식 설치본과 기본 실행 명령만 별도로 보관한 뒤 설치 위치에서 제거합니다. 작업과 개발 환경은 삭제하지 않습니다.")
                .font(.callout).foregroundStyle(.secondary)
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
