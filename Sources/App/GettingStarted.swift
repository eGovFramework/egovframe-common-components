import SwiftUI
import UniformTypeIdentifiers

struct SetupChoices: Codable, Equatable {
    enum Role: String, Codable, CaseIterable { case workstation = "단말기", server = "서버" }
    enum AI: String, Codable, CaseIterable { case later = "나중에", local = "이 Mac", remote = "원격", both = "둘 다" }
    enum Failure: LocalizedError {
        case invalid
        case duplicate
        var errorDescription: String? {
            switch self {
            case .invalid: return "지원하지 않는 구성입니다. WorkBench에서 내보낸 설정 파일을 선택하세요."
            case .duplicate: return "중복된 항목 또는 선택과 제외가 겹치는 항목이 있어 구성을 적용하지 않았습니다."
            }
        }
    }
    static let storageKey = "setup.choices.v1"
    static let personalKey = "setup.personal.v1"
    static let launchKey = "setup.status"
    var schema = 1
    var profile: String
    var role: Role
    var ai = AI.later
    var selected: [String]
    var excluded: [String]

    init(profile: String = "personal") {
        self.profile = profile
        role = profile == "personal" ? .workstation : .server
        selected = []
        excluded = []
    }

    static func firstLaunch(defaults: UserDefaults, hasHistory: Bool) -> Bool {
        guard defaults.object(forKey: launchKey) == nil else { return false }
        defaults.set(hasHistory ? "existing" : "shown", forKey: launchKey)
        return !hasHistory
    }

    static func readFile(_ url: URL) throws -> Data {
        let values = try url.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values.isRegularFile == true, values.isSymbolicLink == false, (values.fileSize ?? Int.max) <= 65536 else { throw Failure.invalid }
        let data = try Data(contentsOf: url)
        guard data.count <= 65536 else { throw Failure.invalid }
        return data
    }

    static func decode(_ data: Data) throws -> Self {
        guard data.count <= 65536 else { throw Failure.invalid }
        let value = try JSONDecoder().decode(Self.self, from: data)
        let ids = value.selected + value.excluded
        guard value.schema == 1, ToolArea.tools.contains(where: { $0.id == value.profile }),
              ids.count <= 256,
              ids.allSatisfy({ $0 == "logi-options+" || $0.wholeMatch(of: #/[a-z0-9][a-z0-9_-]{0,62}/#) != nil }),
              try value.encoded() == data else { throw Failure.invalid }
        guard Set(ids).count == ids.count else { throw Failure.duplicate }
        return value
    }

    func encoded() throws -> Data {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .prettyPrinted]
        return try encoder.encode(self)
    }

    mutating func choose(_ id: String, enabled: Bool) {
        selected.removeAll { $0 == id }
        excluded.removeAll { $0 == id }
        if enabled { selected.append(id) } else { excluded.append(id) }
    }

    func recommended(_ id: String) -> Bool {
        profile == "personal" && ["git", "mise"].contains(id)
    }

    func wants(_ id: String) -> Bool {
        !excluded.contains(id) && (selected.contains(id) || recommended(id))
    }

    func pending(_ plan: InstallPlan) -> [String] {
        guard plan.profile == profile else { return [] }
        return plan.rows.filter { $0.install && wants($0.id) }.map(\.id)
    }
}

struct GettingStarted: View {
    @ObservedObject var ops: Operations
    let navigate: (Int) -> Void
    let install: (String, [String]) -> Void
    @ViewState private var choices = UserDefaults.standard.data(forKey: SetupChoices.storageKey)
        .flatMap { try? SetupChoices.decode($0) } ?? SetupChoices()
    @ViewState private var message = ""
    @ViewState private var expanded = false
    @ViewState private var custom = false
    @ViewState private var imported: SetupChoices?
    @AppStorage(SetupChoices.launchKey) private var status = "shown"
    @AppStorage("management.skipSetup") private var skipped = false

    private func save(report: InstallPlan? = nil) {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [report == nil ? .json : (UTType(filenameExtension: "md") ?? .plainText)]
        panel.nameFieldStringValue = report == nil ? "WorkBench-Setup.json" : "WorkBench-Readiness.md"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            if let report {
                let rows = report.rows.map { "- [\(choices.wants($0.id) ? "x" : " ")] \($0.id) · \($0.status)" }
                let title = "# \(report.profileName) · \(choices.role.rawValue)\n\n\(Date().formatted()) · 체크는 요청 항목입니다. 설치 가능 항목은 변경 계획에서 검토하세요.\n\n"
                try (title + rows.joined(separator: "\n")).write(to: url, atomically: true, encoding: .utf8)
            } else {
                try choices.encoded().write(to: url, options: .atomic)
            }
            message = "저장 완료 · " + url.lastPathComponent
        } catch { message = error.localizedDescription }
    }

    private func load() {
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.json]
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let value = try SetupChoices.decode(SetupChoices.readFile(url))
            if value.profile == "personal" {
                imported = value
                custom = true
                return
            }
            choices = value
            expanded = true
            message = "구성을 불러왔습니다. 이 Mac의 설치 가능 항목과 비교하세요. 아직 설치하지 않았습니다."
        } catch let failure as SetupChoices.Failure { message = failure.localizedDescription }
        catch { message = SetupChoices.Failure.invalid.localizedDescription }
    }

    var body: some View {
        Section {
            Picker("사용 환경", selection: Binding(get: { choices.profile }, set: { id in
                guard choices.profile != id else { return }
                if id == "personal", let data = UserDefaults.standard.data(forKey: SetupChoices.personalKey),
                   let personal = try? SetupChoices.decode(data), personal.profile == id { choices = personal }
                else { choices = SetupChoices(profile: id) }
                message = ""
            })) {
                ForEach(ToolArea.tools) { Text($0.title).tag($0.id) }
            }.pickerStyle(.segmented).disabled(ops.busy)
            Picker("기기 역할", selection: $choices.role) {
                ForEach(SetupChoices.Role.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            Picker("LLM 사용 방식", selection: $choices.ai) {
                ForEach(SetupChoices.AI.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }.pickerStyle(.segmented)
            HStack {
                if choices.profile == "personal" {
                    Button("사용자 지정 설치…") { imported = nil; custom = true }
                        .buttonStyle(.borderedProminent).disabled(ops.busy)
                }
                Button("구성 가져오기…", action: load).disabled(ops.busy)
                Button("구성 내보내기…") { save() }
                Spacer()
                Button("건너뛰기") { skipped = true; status = "skipped"; navigate(18) }
            }
            if !message.isEmpty { Text(message).foregroundStyle(.secondary) }
        } header: { Text("이 Mac 시작하기") } footer: {
            Text(choices.profile == "personal" ? "Git과 mise만 권장합니다. 추가 도구는 직접 선택하세요." : "서버는 설치를 미리 선택하지 않습니다. 실행할 서비스에 필요한 항목만 추가하세요.")
        }
        .sheet(isPresented: $custom, onDismiss: { ops.load(choices.profile) }) {
            DevelopmentSetup(initial: choices.profile == "personal" ? choices : nil, imported: imported) { value in
                choices = value
            }
        }
        .task(id: choices.profile) {
            if !ops.busy { ops.load(choices.profile) }
        }
        .onChange(of: choices) { _, value in
            if let data = try? value.encoded() {
                UserDefaults.standard.set(data, forKey: SetupChoices.storageKey)
                if value.profile == "personal" { UserDefaults.standard.set(data, forKey: SetupChoices.personalKey) }
            }
            status = "editing"
        }
        if ops.busy { WBLoading("이 Mac의 도구 확인 중…") }
        else if !ops.error.isEmpty || ops.plan?.profile != choices.profile {
            Section {
                if !ops.error.isEmpty { Text(ops.error).textSelection(.enabled) }
                Button("설치 상태 다시 확인") { ops.load(choices.profile) }
            }
        } else if let plan = ops.plan { selection(plan) }
    }

    @ViewBuilder private func selection(_ plan: InstallPlan) -> some View {
        let pending = choices.pending(plan)
        let missing = Set(choices.selected).subtracting(plan.rows.map(\.id))
        let needsMise = plan.rows.contains { pending.contains($0.id) && $0.status == "mise 필요" } && !pending.contains("mise")
        Section {
            HStack {
                Button("추천 복원") { choices.selected = []; choices.excluded = [] }
                Button("모두 해제") { choices.selected = []; choices.excluded = plan.rows.map(\.id) }
                Spacer()
                Button("준비 상태 저장…") { save(report: plan) }
            }
            ForEach(plan.rows.filter { expanded || choices.recommended($0.id) || choices.wants($0.id) }) { row in
                HStack {
                    Toggle(row.id, isOn: Binding(get: { choices.wants(row.id) }, set: { choices.choose(row.id, enabled: $0) }))
                        .toggleStyle(.checkbox)
                    if choices.recommended(row.id) { Text("권장").font(.caption) }
                    Spacer()
                    Text([row.version, row.status].compactMap { $0 }.joined(separator: " · ")).foregroundStyle(.secondary)
                }
            }
            Button(expanded ? "선택·권장 항목만 보기" : "전체 \(plan.rows.count)개 도구 보기") { expanded.toggle() }
            if !missing.isEmpty {
                Text((plan.profile == "personal" ? "사용자 지정 설치에서 별도 검토: " : "현재 정책에 없어 제외: ") + missing.sorted().joined(separator: ", "))
            }
            if needsMise { Text("선택한 도구에 mise가 필요합니다. mise를 추가하거나 해당 도구를 해제하세요.") }
            HStack {
                Button(plan.profile == "personal" ? "기본 도구 설치 계획 검토…" : "설치 계획 검토…") { status = "review"; install(plan.profile, pending) }
                    .buttonStyle(.borderedProminent).disabled(pending.isEmpty || needsMise)
                if choices.ai == .local || choices.ai == .both { Button("로컬 LLM 준비") { navigate(WorkPage.macLLM.rawValue) } }
                if choices.ai == .remote || choices.ai == .both { Button("원격 LLM 연결") { navigate(WorkPage.remoteLLM.rawValue) } }
                Spacer()
                Button("설정 마치기") { skipped = true; status = "finished"; navigate(18) }
            }
        } header: { Text("설치할 도구 · \(pending.count)개") } footer: {
            Text("선택은 다른 Mac에도 가져갈 수 있습니다. 이미 설치된 도구와 정책상 설치할 수 없는 항목은 실행에서 제외합니다. 해제해도 삭제하지 않습니다.")
        }
    }
}
