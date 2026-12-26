import SwiftUI

@MainActor private final class DevelopmentSession: ObservableObject {
    enum Result { case completed, failed, held }
    @Published var inventory = DevelopmentInventory(rows: [])
    @Published var review: [DevelopmentItem] = []
    @Published var progress = ""
    @Published var message = ""
    @Published var outcomes: [String: Result] = [:]
    @Published var reasons: [String: String] = [:]
    @Published var cancelling = false
    @Published var reviewing = false
    @Published var applying = false
    private struct Receipt: Decodable { let request: String? }
    private var pendingApproval = [String: String]()
    var busy: Bool { !progress.isEmpty }
    var failed: [String] { inventory.rows.compactMap { outcomes[$0.id] == .failed ? $0.id : nil } }

    private func fetch(_ names: [String]? = nil) async throws -> [DevelopmentItem] {
        try await Task.detached {
            let args = [names == nil ? "selection" : "review", "personal"] + (names ?? [])
            return try JSONDecoder().decode(DevelopmentInventory.self, from: queryData("package-catalog", args)).rows
        }.value
    }

    func reload(importing value: SetupChoices? = nil, then: @escaping () -> Void = {}) {
        guard !busy else { return }
        progress = value == nil ? "설치 상태 확인 중…" : "이 Mac의 설치 정책과 비교 중…"
        message = ""
        Task {
            defer { progress = "" }
            do {
                inventory = DevelopmentInventory(rows: try await fetch())
                for row in inventory.rows where pendingApproval[row.id] != nil {
                    guard let result = row.approval, result.id == pendingApproval[row.id] else { continue }
                    if row.state == "installed" {
                        pendingApproval[row.id] = nil
                        outcomes[row.id] = .completed
                        reasons[row.id] = row.status
                    } else if result.status == "failed" {
                        pendingApproval[row.id] = nil
                        outcomes[row.id] = .failed
                        reasons[row.id] = "설치 또는 대상 확인 실패 · 터미널의 안내를 확인하세요."
                    } else if result.status == "held" {
                        reasons[row.id] = "승인 보류 · 설치 진행 중이거나 직접 승인이 필요합니다."
                    }
                }
                then()
            } catch { message = error.localizedDescription }
        }
    }

    func prepare(_ names: [String], retry: Bool = false) {
        guard !busy, !names.isEmpty else { return }
        progress = "현재 설치 상태·공식 출처·추가 의존성 확인 중…"
        message = ""
        Task {
            defer { progress = "" }
            do {
                review = try await fetch(names)
                if !retry { outcomes = [:]; reasons = [:]; pendingApproval.removeAll() }
                else {
                    for item in review where item.route == "hold" && item.state == "installed" {
                        outcomes[item.id] = .held
                        reasons[item.id] = "재확인 · \(item.status) · 변경 없음"
                    }
                }
                reviewing = true
            } catch { message = error.localizedDescription }
        }
    }

    func apply(_ items: [DevelopmentItem]) {
        guard !busy else { return }
        reviewing = false
        cancelling = false
        message = ""
        applying = true
        progress = "시작 중…"
        Task {
            for (index, item) in items.enumerated() {
                if item.route == "hold" || cancelling {
                    outcomes[item.id] = .held
                    reasons[item.id] = cancelling ? "취소 · 미실행" : item.status
                    continue
                }
                if item.route != "install" && items.count > 1 {
                    outcomes[item.id] = .held
                    reasons[item.id] = "개별 승인 필요"
                    continue
                }
                guard let token = item.token else { continue }
                progress = "\(index+1)/\(items.count) · \(item.label) 설치 중…"
                do {
                    let args = ["apply", "personal", "custom", item.id, token]
                    let receipt = try await Task.detached {
                        try JSONDecoder().decode(Receipt.self, from: queryData("package-catalog", args))
                    }.value
                    let terminal = receipt.request != nil
                    pendingApproval[item.id] = receipt.request
                    outcomes[item.id] = terminal ? .held : .completed
                    reasons[item.id] = terminal ? "터미널 승인 후 다시 확인" : "설치 확인 완료"
                } catch {
                    outcomes[item.id] = .failed
                    reasons[item.id] = error.localizedDescription
                }
            }
            cancelling = false
            applying = false
            progress = ""
            reload()
        }
    }
}

struct DevelopmentSetup: View {
    @Environment(\.dismiss) private var dismiss
    @StateObject private var session = DevelopmentSession()
    @ViewState private var choices: SetupChoices
    @ViewState private var search = ""
    @ViewState private var filter = "전체"
    @ViewState private var category = "전체 분야"
    @ViewState private var onlySelected = false
    @ViewState private var transfer: DevelopmentInventory.Transfer?
    @ViewState private var acceptedImport = false
    @ViewState private var presetName = ""
    @ViewState private var naming = false
    @ViewState private var presets: [String: Data] = UserDefaults.standard.dictionary(forKey: "setup.presets.v1") as? [String: Data] ?? [:]
    private let imported: SetupChoices?
    private let save: (SetupChoices) -> Void

    init(initial: SetupChoices? = nil, imported: SetupChoices? = nil, search: String = "", save: @escaping (SetupChoices) -> Void = { _ in }) {
        _search = ViewState(initialValue: search)
        let defaults = UserDefaults.standard
        let previous = [SetupChoices.storageKey, SetupChoices.personalKey].compactMap { defaults.data(forKey: $0) }
            .compactMap { try? SetupChoices.decode($0) }.first { $0.profile == "personal" }
        _choices = ViewState(initialValue: initial ?? previous ?? SetupChoices())
        self.imported = imported
        self.save = save
    }

    private var selected: [String] { session.inventory.rows.compactMap { choices.wants($0.id) ? $0.id : nil } }
    private var visible: [DevelopmentItem] {
        session.inventory.rows.filter { item in
            guard category == "전체 분야" || item.category == category,
                  !onlySelected || choices.wants(item.id), search.isEmpty || item.name.localizedCaseInsensitiveContains(search) else { return false }
            switch filter {
            case "미설치": return item.state == "missing"
            case "충돌 가능": return item.conflict
            case "확인 제한": return item.limited
            default: return true
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(transfer != nil ? "이 Mac과 구성 비교" : session.reviewing ? "설치 계획 검토" : "개발환경 · 사용자 지정 설치").font(.title2.bold())
                Spacer()
                if !session.busy {
                    Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
                } else if session.applying {
                    Button(session.cancelling ? "현재 항목 완료 후 중단" : "남은 설치 취소") { session.cancelling = true }.disabled(session.cancelling)
                }
            }
            if session.busy { ProgressView(session.progress).controlSize(.small) }
            if !session.message.isEmpty { Text(session.message).foregroundStyle(.orange).textSelection(.enabled) }
            Group {
                if let transfer { comparison(transfer) }
                else if session.reviewing { review }
                else { selection }
            }.disabled(session.busy)
        }
        .padding(22).frame(width: 790, height: 600)
        .interactiveDismissDisabled(session.busy)
        .onAppear {
            session.reload(importing: imported) { if let imported { compare(imported) } }
        }
        .onDisappear {
            guard imported == nil || acceptedImport else { return }
            if let data = try? choices.encoded() {
                let defaults = UserDefaults.standard
                defaults.set(data, forKey: SetupChoices.personalKey)
                if let last = defaults.data(forKey: SetupChoices.storageKey), (try? SetupChoices.decode(last))?.profile == "personal" {
                    defaults.set(data, forKey: SetupChoices.storageKey)
                }
            }
            save(choices)
        }
        .alert("프리셋 저장", isPresented: $naming) {
            TextField("새 이름", text: $presetName)
            Button("저장") {
                let name = presetName.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, name.count <= 60, presets[name] == nil else { session.message = "중복 없이 1~60자의 이름을 사용하세요."; return }
                presets[name] = try? choices.encoded()
                UserDefaults.standard.set(presets, forKey: "setup.presets.v1")
            }
            Button("취소", role: .cancel) {}
        }
    }

    @ViewBuilder private var selection: some View {
        let items = visible
        HStack {
            TextField("이름 또는 ID 검색", text: $search).textFieldStyle(.roundedBorder)
            Picker("분야", selection: $category) {
                Text("전체 분야").tag("전체 분야")
                ForEach(Set(session.inventory.rows.map(\.category)).sorted(), id: \.self) { Text($0).tag($0) }
            }.labelsHidden().frame(width: 155)
            Picker("상태", selection: $filter) {
                ForEach(["전체", "미설치", "충돌 가능", "확인 제한"], id: \.self) { Text($0).tag($0) }
            }.labelsHidden().frame(width: 108)
            Toggle("선택만 보기", isOn: $onlySelected)
        }
        HStack {
            Text("선택 \(selected.count) / \(session.inventory.rows.count)").bold()
            Button("권장 복원") { choices.selected = []; choices.excluded = [] }
            Button("전체 해제") { choices.selected = []; choices.excluded = session.inventory.rows.map(\.id) }
            Menu("분야별 선택") {
                ForEach(Set(session.inventory.rows.map(\.category)).sorted(), id: \.self) { group in
                    Menu(group) {
                        Button("모두 선택") { choose(group, true) }
                        Button("모두 해제") { choose(group, false) }
                    }
                }
            }.fixedSize()
            Spacer()
            transferMenu
        }
        if !session.outcomes.isEmpty { results }
        List(items) { item in
            HStack {
                Toggle(isOn: Binding(get: { choices.wants(item.id) }, set: { choices.choose(item.id, enabled: $0) })) {
                    VStack(alignment: .leading, spacing: 3) {
                        Text(item.name).bold()
                        Text(item.category + " · " + item.summary).font(.caption).foregroundStyle(.secondary)
                    }
                }.toggleStyle(.checkbox)
                Spacer()
                if choices.recommended(item.id) { Text("권장").foregroundStyle(.blue) }
                if item.required { Text("필수 진단").font(.caption) }
                if item.conflict { Text("충돌 가능").foregroundStyle(.orange) }
                if let url = item.storeURL { Link("App Store", destination: url) }
            }.padding(.vertical, 3)
        }.overlay { if items.isEmpty && !session.busy { Text("표시할 도구가 없습니다.").foregroundStyle(.secondary) } }
        Text("Git·mise만 권장합니다. 필수 진단과 별개이며, 선택을 해제해도 기존 설치본과 자료는 삭제하지 않습니다.").font(.caption)
        HStack {
            Button("승인 후 다시 확인") { session.reload() }
            Spacer()
            Button("선택 \(selected.count)개 설치 계획 검토…") { session.prepare(selected) }.buttonStyle(.borderedProminent).disabled(selected.isEmpty)
        }
    }

    private func choose(_ group: String, _ enabled: Bool) {
        for item in session.inventory.rows where item.category == group { choices.choose(item.id, enabled: enabled) }
    }

    private var results: some View {
        VStack(alignment: .leading) {
            HStack {
                Text("완료 \(session.outcomes.values.filter { $0 == .completed }.count) · 실패 \(session.failed.count) · 보류 \(session.outcomes.values.filter { $0 == .held }.count)").bold()
                Spacer()
                Button("실패만 다시 검토…") { session.prepare(session.failed, retry: true) }.disabled(session.failed.isEmpty)
            }
            ScrollView {
                VStack(alignment: .leading) {
                    ForEach(session.inventory.rows.filter { session.outcomes[$0.id] != nil }) { item in
                        HStack {
                            Text("\(item.label) · \(session.reasons[item.id] ?? "")").textSelection(.enabled)
                            Spacer()
                            if session.outcomes[item.id] == .held && item.state != "installed" {
                                Button("개별 검토…") { session.prepare([item.id], retry: true) }
                            }
                        }
                    }
                }
            }.frame(maxHeight: 95).font(.caption)
        }
    }

    @ViewBuilder private var review: some View {
        let automatic = session.review.filter { $0.route == "install" }
        Text(systemSummary).bold()
        Text("예상 용량·호환성·비용은 미확인입니다. 권한이나 재시동이 필요할 수 있습니다. 설치 패키지와 스토어 앱은 개별 승인만 가능하며 구매·로그인·확장 및 필터 활성화는 하지 않습니다.").font(.callout)
        List(session.review) { item in
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(item.name).bold()
                    Spacer()
                    if let url = item.storeURL { Link("스토어 직접 승인", destination: url) }
                    if item.route == "terminal" || item.route == "store" {
                        Button(item.route == "store" ? "기취득 확인 · mas 요청…" : "터미널에서 개별 승인…") { session.apply([item]) }
                    } else { Text(item.route == "install" ? "설치 예정" : "보류 · 변경 없음").bold() }
                }
                Text(item.summary + " · " + item.target).textSelection(.enabled)
                if item.route != "hold" {
                    let release = item.release ?? ""
                    let dependencies = item.dependencies ?? []
                    Text("버전 \(release.isEmpty ? "미확인" : release) · 라이선스 \(item.license ?? "미확인") · 직접 의존성 \(dependencies.isEmpty ? "없음" : dependencies.joined(separator: ", "))")
                    if let requirements = item.requirements, !requirements.isEmpty { Text("설치 조건 · " + requirements) }
                    if let bytes = item.downloadBytes {
                        Text("예상 다운로드 · " + ByteCountFormatter.string(fromByteCount: bytes, countStyle: .file))
                    }
                }
                if !item.note.isEmpty { Text(item.note).foregroundStyle(.secondary) }
                if item.kind == "mas" { Text("로그인·지역·취득이 불확실하거나 구매가 필요하면 직접 승인하세요. mas는 별도 선택 후 설치·재조회합니다.").foregroundStyle(.orange) }
            }.font(.callout).padding(.vertical, 4)
        }
        HStack {
            Button("선택으로 돌아가기") { session.reviewing = false }
            Spacer()
            Button("의존성 포함 \(automatic.count)개 설치 승인") { session.apply(session.review) }
                .buttonStyle(.borderedProminent).disabled(automatic.isEmpty)
        }
    }

    private var systemSummary: String {
        let home = FileManager.default.homeDirectoryForCurrentUser
        let free = try? home.resourceValues(forKeys: [.volumeAvailableCapacityForImportantUsageKey]).volumeAvailableCapacityForImportantUsage
        let capacity = free.map { ByteCountFormatter.string(fromByteCount: $0, countStyle: .file) } ?? "미확인"
        #if arch(arm64)
        let chip = "Apple Silicon"
        #else
        let chip = "Intel 또는 Rosetta"
        #endif
        return "macOS \(ProcessInfo.processInfo.operatingSystemVersionString) · \(chip) · 가용 공간 \(capacity)"
    }

    private var transferMenu: some View {
        Menu("프리셋·이전") {
            Button("프리셋 저장…") { presetName = ""; naming = true }
            ForEach(presets.keys.sorted(), id: \.self) { name in
                Menu(name) {
                    Button("비교·복원…") {
                        if let data = presets[name], let value = try? SetupChoices.decode(data) { session.reload(importing: value) { compare(value) } }
                    }
                    Button("삭제", role: .destructive) {
                        presets[name] = nil
                        UserDefaults.standard.set(presets, forKey: "setup.presets.v1")
                    }
                }
            }
            Divider()
            Button("JSON 또는 Brewfile 가져오기…", action: load)
            Button("JSON 내보내기…") { export(brewfile: false) }
            Button("Brewfile 내보내기…") { export(brewfile: true) }
        }.fixedSize().disabled(session.inventory.rows.isEmpty)
    }

    private func export(brewfile: Bool) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = brewfile ? "Brewfile" : "WorkBench-Setup.json"
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            var notices = [String]()
            if brewfile {
                let output = session.inventory.brewfile(choices)
                try output.0.write(to: url, atomically: true, encoding: .utf8)
                notices = output.1
            } else { try choices.encoded().write(to: url, options: .atomic) }
            session.message = (["저장 완료"] + notices).joined(separator: " · ")
        } catch { session.message = error.localizedDescription }
    }

    private func load() {
        let panel = NSOpenPanel()
        guard panel.runModal() == .OK, let url = panel.url else { return }
        do {
            let data = try SetupChoices.readFile(url)
            if url.pathExtension.lowercased() == "json" {
                let value = try SetupChoices.decode(data)
                session.reload(importing: value) { compare(value) }
            } else {
                guard let text = String(data: data, encoding: .utf8) else { throw SetupChoices.Failure.invalid }
                session.reload {
                    do { transfer = try session.inventory.parse(text, previous: choices) }
                    catch { session.message = error.localizedDescription }
                }
            }
        } catch { session.message = error.localizedDescription }
    }

    private func compare(_ value: SetupChoices) {
        do { transfer = try session.inventory.compare(value, previous: choices) }
        catch { session.message = error.localizedDescription }
    }

    @ViewBuilder private func comparison(_ value: DevelopmentInventory.Transfer) -> some View {
        Text("개발환경 · \(value.choices.role.rawValue) · LLM \(value.choices.ai.rawValue)")
        List(Array(value.notes.enumerated()), id: \.offset) { Text($0.element).textSelection(.enabled) }
        HStack {
            Button("취소") {
                if imported != nil && !acceptedImport { dismiss() }
                else { transfer = nil }
            }
            Spacer()
            Button("차이 확인 · 선택만 적용") {
                choices = value.choices
                acceptedImport = true
                transfer = nil
            }.buttonStyle(.borderedProminent)
        }
    }
}
