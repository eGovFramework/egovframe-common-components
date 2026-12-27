import SwiftUI

struct NetworkSnapshot: Decodable {
    let date, path: String
    let values: [String:String]
    let changes, notes: [String]
    let weekly: Bool
}
struct NetworkState: Decodable {
    struct Policy: Decodable {
        let github, processNames, valid: Bool
        let retain: Int
    }
    let profile: String
    let policy: Policy
    let history: [NetworkSnapshot]
    let notice: String?
}
@MainActor final class NetworkActions: ObservableObject {
    @Published var lulu: URL?

    func locateLuLu() async {
        let app = await Task.detached {
            let manager = FileManager.default
            let folders = [URL(fileURLWithPath:"/Applications"),manager.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
            return folders.lazy.map { $0.appendingPathComponent("LuLu.app") }.first { manager.fileExists(atPath:$0.path) }
        }.value
        if !Task.isCancelled { lulu = app }
    }
    @Published var confirmGit = false
    @Published var result = ""
    @Published var profileError = ""
    @Published var busy = false
    func perform(_ args: [String], model: Model) {
        guard !busy, !model.busy else { return }
        busy = true
        result = ""
        profileError = ""
        Task {
            defer { busy = false }
            do {
                let response = try await Task.detached { try query("network", args) }.value
                if args.first == "profile" {
                    model.diagnostics = nil
                    model.report = ""
                    model.file = nil
                    model.refresh()
                } else { result = response }
            } catch {
                if args.first == "profile" { profileError = error.localizedDescription }
                else { result = error.localizedDescription }
            }
        }
    }
}
struct NetworkPanel: View {
    @ObservedObject var model: Model
    @StateObject private var actions = NetworkActions()
    let services = ["Tailscale", "Proton VPN", "AdGuard", "LuLu"]
    var body: some View {
        if let state = model.diagnostics {
            Section {
                if model.busy { WBInlineProgress("네트워크 갱신 중…") }
                if let notice = state.notice, !notice.isEmpty {
                    SecurityWarning(notice)
                }
                Picker("환경", selection: Binding(get: { state.profile }, set: { actions.perform(["profile",$0],model:model) })) {
                    Text("개발환경").tag("personal")
                    Text("실행환경").tag("si")
                    Text("운영환경").tag("public")
                }.pickerStyle(.segmented).disabled(model.busy || actions.busy)
                if state.policy.valid {
                    switch state.profile {
                    case "personal":
                        Text("이 Mac의 홈 폴더에서 Git·SSH 명령을 확인합니다. 홈 폴더가 Git 작업 트리 안에 있을 때만 Git 설정 여부를 기록합니다. 선택한 프로젝트는 검사하지 않습니다.")
                        Button("Git 계정 열기",systemImage:"arrow.triangle.branch") { model.navigate(6) }
                    case "si":
                        Text("시스템 프록시의 활성 유형만 확인합니다. 앱별 설정이나 실제 접속 여부는 확인하지 않습니다.")
                    case "public":
                        Text("macOS 앱 방화벽 상태를 확인하고 직전 운영 점검과 기본 경로·DNS·네트워크 지문이 다르면 알립니다.")
                    default:
                        EmptyView()
                    }
                } else {
                    Label("dotfiles 정책을 확인할 수 없어 공통 항목만 점검합니다.", systemImage: "exclamationmark.triangle")
                        .foregroundStyle(.orange)
                }
                LabeledContent("GitHub 인증 진단", value:state.policy.github ? "확인 후 연결" : "차단")
                LabeledContent("앱별 TCP 연결 수", value:state.policy.processNames ? "요청 시 상위 15개" : "차단")
                if !actions.profileError.isEmpty {
                    Text(actions.profileError).foregroundStyle(.orange).textSelection(.enabled)
                }
            } header: { WBSectionTitle("네트워크 진단 프로필",symbol:"network") } footer: {
                Text("수동·정기 점검은 로컬 상태만 읽고 네트워크 설정을 바꾸지 않습니다. 같은 환경의 최근 \(state.policy.retain)건을 표시하며 기존 보고서 파일은 유지됩니다. 업무 서비스 열기 등도 선택한 환경의 정책을 따릅니다.")
            }
            .task(id: state.policy.processNames) {
                if state.policy.processNames { await actions.locateLuLu() }
            }
            if state.policy.processNames, let app = actions.lulu {
                Section("LuLu 연결 정책") { LuLuControls(app:app) }
            }
            if let entry = state.history.first {
                Section("VPN · DNS · 방화벽") {
                    ForEach(services, id: \.self) { service in
                        LabeledContent(service, value: entry.values[service] ?? "확인 불가")
                    }
                    LabeledContent("DNS 유형", value: entry.values["DNS 유형"] ?? "확인 불가")
                    LabeledContent("기본 경로") {
                        Text("IPv4  \(entry.values["IPv4"] ?? "—")   ·   IPv6  \(entry.values["IPv6"] ?? "—")")
                            .multilineTextAlignment(.trailing).textSelection(.enabled)
                    }
                    ForEach(["Git 명령", "SSH 명령", "시스템 프록시", "macOS 앱 방화벽"], id: \.self) { key in
                        if let value = entry.values[key] { LabeledContent(key, value:value) }
                    }
                    ForEach(entry.notes, id: \.self) { Label($0,systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                }
                Section("연결 진단") {
                    HStack(spacing:12) {
                        WBMetric("점검 시각",value:entry.date,symbol:"clock")
                        WBMetric("관측된 TCP 소켓",value:entry.values["TCP 소켓"] ?? "확인 불가",symbol:"point.3.connected.trianglepath.dotted",tint:.teal)
                    }.padding(.vertical,4)
                    Text("점검 순간의 연결 수입니다. LuLu의 허용·차단 기록은 포함하지 않습니다.")
                        .font(.caption).foregroundStyle(.secondary)
                    if state.policy.github || state.policy.processNames {
                        HStack {
                            if state.policy.github {
                                Button("GitHub API·SSH 인증 확인…") { actions.confirmGit = true }
                                    .alert("GitHub 연결을 확인할까요?",isPresented:$actions.confirmGit) {
                                        Button("취소",role:.cancel) {}
                                        Button("연결 확인") { actions.perform(["github"],model:model) }
                                    } message:{Text("현재 계정의 GitHub CLI와 SSH 설정으로 github.com에 연결합니다.")}
                            }
                            if state.policy.processNames {
                                Button("현재 앱별 연결 수") { actions.perform(["processes"],model:model) }
                            }
                            if actions.busy { ProgressView().controlSize(.small) }
                        }.disabled(actions.busy || model.busy)
                        if state.policy.processNames {
                            Text("앱별 연결 수는 화면에만 표시됩니다.").font(.caption).foregroundStyle(.secondary)
                        }
                        if !actions.result.isEmpty { Text(actions.result).textSelection(.enabled).fixedSize(horizontal:false,vertical:true) }
                    } else {
                        Label("외부 인증 진단과 앱별 조회가 꺼져 있습니다.", systemImage: "lock")
                    }
                }
                Section("직전 점검과 비교") {
                    if entry.changes.isEmpty { Text(state.history.count == 1 ? "첫 점검입니다." : "관측값이 같습니다.") }
                    ForEach(entry.changes, id: \.self) { Text($0).textSelection(.enabled) }
                    DisclosureGroup("네트워크 및 DNS 지문") {
                        ForEach(["DNS 지문","네트워크 지문"], id: \.self) { key in
                            LabeledContent(key) {
                                Text(entry.values[key] ?? "확인 불가").font(.caption.monospaced())
                                    .textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                            }
                        }
                    }
                }
                Section("통합 보고서") {
                    ForEach(state.history, id: \.path) { row in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.date).monospacedDigit()
                                Text((row.weekly ? "정기" : "일반") + " · TCP " + (row.values["TCP 소켓"] ?? "—") + " · 변경 \(row.changes.count)건")
                                    .font(.caption).monospacedDigit().foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Finder에서 보기",systemImage:"folder") {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:row.path)])
                            }.accessibilityLabel("\(row.date) 보고서를 Finder에서 보기")
                        }
                    }
                }
            }
        } else if model.busy {
            WBLoading("네트워크 점검 중…")
        } else {
            if model.error.isEmpty {
                WBRecovery(title:"네트워크 점검 결과를 읽지 못했습니다",detail:"프로필과 기록 파일의 접근 권한을 확인하세요.") { model.refresh() }
            }
        }
    }
}

struct LuLuPolicy: Codable, Equatable {
    enum Action: String, Codable { case allow, ask, block }
    let newConnections: Action
    let createRules: Bool

    static let location = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/MARU WorkBench/network/lulu-policy.json")
    static let preferences = URL(fileURLWithPath:"/Library/Objective-See/LuLu/preferences.plist")

    static func prepareForEditing(_ file: URL = location) throws {
        if !FileManager.default.fileExists(atPath:file.path) {
            try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
            try encoder.encode(Self(newConnections:.allow,createRules:false)).write(to:file,options:.withoutOverwriting)
        }
    }

    static func read(_ file: URL = location) throws -> Self {
        let data = try Data(contentsOf:file)
        guard let fields = try JSONSerialization.jsonObject(with:data) as? [String:Any], fields.count == 2
        else { throw CocoaError(.fileReadCorruptFile) }
        return try JSONDecoder().decode(Self.self,from:data)
    }

    var instruction: String {
        if newConnections == .ask { return "패시브 모드 끄기" }
        return "패시브 모드 켜기 → " + (newConnections == .allow ? "허용" : "차단") +
            " → 새 규칙 생성 " + (createRules ? "예" : "아니요")
    }

    enum Status: String {
        case matched = "설정 일치"
        case different = "설정 다름"
        case disabled = "방화벽 꺼짐"
        case blocking = "차단 모드"
        case unavailable = "설정 확인 불가"
    }

    func status(_ file: URL = preferences) -> Status {
        struct Settings: Decodable {
            let disabled, blockMode, passiveMode: Bool
            let passiveModeAction, passiveModeRules: Int?
        }
        guard let data = try? Data(contentsOf:file),
              let s = try? PropertyListDecoder().decode(Settings.self,from:data) else { return .unavailable }
        if s.disabled { return .disabled }
        if s.blockMode { return .blocking }
        if !s.passiveMode { return newConnections == .ask ? .matched : .different }
        guard let action = s.passiveModeAction, (0...1).contains(action),
              (0...1).contains(s.passiveModeRules ?? 0) else { return .unavailable }
        return newConnections != .ask && action == (newConnections == .allow ? 0 : 1)
            && (s.passiveModeRules ?? 0) == (createRules ? 1 : 0) ? .matched : .different
    }
}

@MainActor final class LuLuDraft: ObservableObject {
    @Published var status: LuLuPolicy.Status?
    @Published var detail = ""
    @Published var error = ""

    func refresh(policyFile: URL = LuLuPolicy.location, preferences: URL = LuLuPolicy.preferences) {
        error = ""
        guard FileManager.default.fileExists(atPath:policyFile.path) else {
            status = nil
            detail = "비교할 정책이 없습니다. 정책 파일 편집을 누르면 기본 파일을 만듭니다."
            return
        }
        guard let policy = try? LuLuPolicy.read(policyFile) else {
            status = nil
            detail = "정책 파일을 읽을 수 없습니다. newConnections는 allow, ask, block 중 하나로, createRules는 true 또는 false로 저장하세요."
            return
        }
        let result = policy.status(preferences)
        status = result
        switch result {
        case .disabled: detail = "LuLu가 비활성화되어 연결 정책이 적용되지 않습니다."
        case .blocking: detail = "차단 모드가 우선합니다. LuLu 설정에서 현재 모드를 확인하세요."
        case .unavailable: detail = "LuLu의 저장된 설정을 확인할 수 없습니다. 앱을 열고 초기 설정을 확인하세요."
        case .different: detail = "LuLu 설정 → 모드에서 직접 변경하세요. " + policy.instruction
        case .matched:
            if policy.newConnections == .ask { detail = "새 연결이 있을 때 허용 여부를 묻습니다." }
            else {
                detail = (policy.newConnections == .allow ? "미등록 앱도 경고 없이 연결됩니다." : "미등록 앱의 연결을 경고 없이 차단합니다.")
                    + (policy.createRules ? " 새 규칙을 자동 저장합니다." : " 새 규칙은 저장하지 않습니다.")
            }
        }
    }
}

struct LuLuControls: View {
    let app: URL
    @StateObject private var draft = LuLuDraft()
    private var monitor: URL { app.appendingPathComponent("Contents/Resources/Netiquette.app") }

    private func editPolicy() {
        do { try LuLuPolicy.prepareForEditing() }
        catch { draft.error = error.localizedDescription; return }
        let editor = URL(fileURLWithPath:"/System/Applications/TextEdit.app")
        NSWorkspace.shared.open([LuLuPolicy.location],withApplicationAt:editor,configuration:.init()) { _, error in
            if let error { DispatchQueue.main.async { draft.error = error.localizedDescription } }
        }
    }

    private var actions: some View {
        Group {
            Button("연결 모니터",systemImage:"waveform.path.ecg") {
                if !NSWorkspace.shared.open(monitor) { draft.error = "Netiquette를 열 수 없습니다." }
            }.help("Netiquette에서 현재 연결 보기")
            Button("LuLu 설정 열기…") {
                if !NSWorkspace.shared.open(app) { draft.error = "메뉴 막대에서 LuLu 설정을 여세요." }
            }
            .help("LuLu 설정에서 안내에 따라 정책을 직접 적용합니다.")
            Button("정책 파일 편집…",action:editPolicy).help(LuLuPolicy.location.path)
        }
    }

    var body: some View {
        HStack {
            Label(draft.status?.rawValue ?? "정책 파일 확인 필요",
                  systemImage:draft.status == .matched ? "checkmark.circle" : "exclamationmark.triangle")
                .foregroundStyle(draft.status == .matched ? Color.primary : Color.orange)
            Spacer()
            Button("다시 확인",systemImage:"arrow.clockwise") { draft.refresh() }
                .buttonStyle(.borderless)
        }
        .onAppear { draft.refresh() }
        .onWorkbenchRefresh { draft.refresh() }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in draft.refresh() }
        Text(draft.detail).font(.callout).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
        ViewThatFits(in:.horizontal) {
            HStack { actions }.fixedSize()
            VStack(alignment:.leading) { actions }
        }
        if !draft.error.isEmpty { Text(draft.error).foregroundStyle(.orange) }
        Text("Netiquette에서 연결을 확인하고 LuLu 규칙에서 앱별로 관리하세요. 정책 파일은 비교 기준이며 실제 설정은 LuLu에서 변경합니다.")
            .foregroundStyle(.secondary).font(.caption)
    }
}
