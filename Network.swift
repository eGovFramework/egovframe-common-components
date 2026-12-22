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
}
@MainActor final class NetworkActions: ObservableObject {
    @Published var confirmGit = false
    @Published var result = ""
    @Published var busy = false
    func perform(_ args: [String], model: Model) {
        guard !busy, !model.busy else { return }
        busy = true
        result = ""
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
            } catch { result = error.localizedDescription }
        }
    }
}
struct NetworkPanel: View {
    @ObservedObject var model: Model
    @StateObject private var actions = NetworkActions()
    let services = ["Tailscale", "Proton VPN", "AdGuard", "LuLu"]
    var body: some View {
        if let state = model.diagnostics {
            Section("네트워크 진단 프로필") {
                Picker("환경", selection: Binding(get: { state.profile }, set: { actions.perform(["profile",$0],model:model) })) {
                    Text("개인").tag("personal")
                    Text("SI 프로젝트").tag("si")
                    Text("공공기관").tag("public")
                }.pickerStyle(.segmented).disabled(model.busy || actions.busy)
                Text("이 화면의 진단 범위에만 적용됩니다. 프로필별로 최근 \(state.policy.retain)건을 비교합니다. 기존 보고서는 유지됩니다.")
                    .foregroundStyle(.secondary)
                if !state.policy.valid {
                    Label("dotfiles 규격을 확인하세요. 제한 모드로 동작합니다.", systemImage: "exclamationmark.triangle")
                }
            }
            if let entry = state.history.first {
                Section("VPN · DNS · 방화벽") {
                    ForEach(services, id: \.self) { service in
                        LabeledContent(service, value: entry.values[service] ?? "확인 불가")
                    }
                    if let monitor = ["/Applications/LuLu.app", NSHomeDirectory() + "/Applications/LuLu.app"]
                        .map({ URL(fileURLWithPath: $0).appendingPathComponent("Contents/Resources/Netiquette.app") })
                        .first(where: { FileManager.default.fileExists(atPath:$0.path) }), state.policy.processNames {
                        LuLuControls(monitor:monitor)
                    }
                    LabeledContent("DNS 유형", value: entry.values["DNS 유형"] ?? "확인 불가")
                    LabeledContent("기본 경로", value: "IPv4  " + (entry.values["IPv4"] ?? "—") + "   ·   IPv6  " + (entry.values["IPv6"] ?? "—"))
                    ForEach(entry.notes, id: \.self) { Label($0,systemImage: "exclamationmark.triangle").foregroundStyle(.orange) }
                }
                Section("연결 진단") {
                    LabeledContent("관측된 TCP 소켓", value: entry.values["TCP 소켓"] ?? "확인 불가")
                    Text("점검 순간에 보이는 연결 수입니다. LuLu의 허용·차단 기록은 포함하지 않습니다.").foregroundStyle(.secondary)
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
                        if state.policy.github {
                            Text("인증 확인 시 GitHub에 연결합니다. 앱별 연결 수는 화면에만 표시됩니다.").foregroundStyle(.secondary)
                        }
                        if !actions.result.isEmpty { Text(actions.result).textSelection(.enabled) }
                    } else {
                        Label("외부 인증 진단과 앱별 조회가 꺼져 있습니다.", systemImage: "lock")
                    }
                }
                Section("직전 점검과 비교") {
                    if entry.changes.isEmpty { Text(state.history.count == 1 ? "첫 점검입니다." : "관측값이 같습니다.") }
                    ForEach(entry.changes, id: \.self) { Text($0).textSelection(.enabled) }
                    ForEach(["DNS 지문","네트워크 지문"], id: \.self) { key in
                        LabeledContent(key, value: entry.values[key] ?? "확인 불가")
                    }
                }
                Section("통합 보고서") {
                    ForEach(state.history, id: \.path) { row in
                        HStack {
                            VStack(alignment: .leading, spacing: 3) {
                                Text(row.date).monospacedDigit()
                                Text((row.weekly ? "정기" : "일반") + " · TCP " + (row.values["TCP 소켓"] ?? "—") + " · 변경 \(row.changes.count)건").foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Finder에서 보기") {
                                NSWorkspace.shared.activateFileViewerSelecting([URL(fileURLWithPath:row.path)])
                            }
                        }
                    }
                }
            }
        } else { Text(model.busy ? "네트워크 점검 중…" : "점검 결과가 없습니다.") }
    }
}

struct LuLuPolicy: Codable, Equatable {
    enum Action: String, Codable { case allow, ask, block }
    let newConnections: Action
    let createRules: Bool

    static let location = FileManager.default.homeDirectoryForCurrentUser
        .appendingPathComponent("Library/Application Support/MARU WorkBench/network/lulu-policy.json")
    static let preferences = URL(fileURLWithPath:"/Library/Objective-See/LuLu/preferences.plist")

    static func read(_ file: URL = location) throws -> Self {
        if !FileManager.default.fileExists(atPath:file.path) {
            try FileManager.default.createDirectory(at:file.deletingLastPathComponent(),withIntermediateDirectories:true)
            let encoder = JSONEncoder()
            encoder.outputFormatting = [.prettyPrinted,.sortedKeys]
            try encoder.encode(Self(newConnections:.allow,createRules:false)).write(to:file,options:.withoutOverwriting)
        }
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

    func matches(_ file: URL = preferences) throws -> Bool {
        struct Settings: Decodable {
            let disabled, blockMode, passiveMode: Bool
            let passiveModeAction, passiveModeRules: Int?
        }
        let s = try PropertyListDecoder().decode(Settings.self,from:Data(contentsOf:file))
        guard !s.disabled && !s.blockMode else { return false }
        if newConnections == .ask { return !s.passiveMode }
        return s.passiveMode && s.passiveModeAction == (newConnections == .allow ? 0 : 1)
            && (s.passiveModeRules ?? 0) == (createRules ? 1 : 0)
    }
}

final class LuLuDraft: ObservableObject {
    @Published var notice = ""
    @Published var pending = false
}

struct LuLuControls: View {
    let monitor: URL
    @StateObject private var draft = LuLuDraft()
    private func check(openSettings: Bool) {
        do {
            let policy = try LuLuPolicy.read()
            if (try? policy.matches()) == true {
                draft.notice = "LuLu 설정 일치 · " + policy.instruction
                draft.pending = false
                return
            }
            draft.pending = true
            draft.notice = "LuLu 설정의 모드에서 직접 선택하세요. " + policy.instruction + " 후 다시 확인하세요."
            if openSettings {
                let app = monitor.deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
                if !NSWorkspace.shared.open(app) { draft.notice += " 메뉴 막대에서 LuLu 설정을 여세요." }
            }
        } catch { draft.notice = "정책 파일을 확인하세요. " + error.localizedDescription }
    }
    var body: some View {
        VStack(alignment:.leading,spacing:7) {
            HStack {
                Button("LuLu 네트워크 모니터 열기") { NSWorkspace.shared.open(monitor) }
                Button("기본 정책 적용하기…") { check(openSettings:true) }
                Button("정책 파일 편집…") {
                    do {
                        if !FileManager.default.fileExists(atPath:LuLuPolicy.location.path) { _ = try LuLuPolicy.read() }
                        let editor = URL(fileURLWithPath:"/System/Applications/TextEdit.app")
                        NSWorkspace.shared.open([LuLuPolicy.location],withApplicationAt:editor,configuration:.init()) { _, error in
                            if let error { DispatchQueue.main.async { draft.notice = error.localizedDescription } }
                        }
                        draft.notice = "newConnections에 allow, ask, block 중 하나를 입력하세요. createRules는 true 또는 false입니다."
                    } catch { draft.notice = error.localizedDescription }
                }.help(LuLuPolicy.location.path)
            }
            if !draft.notice.isEmpty { Text(draft.notice).font(.callout).textSelection(.enabled) }
            if draft.pending { Button("적용 상태 다시 확인") { check(openSettings:false) } }
            Text("Netiquette에서 현재 연결을 확인하고 LuLu 규칙에서 앱별로 차단하세요. 기본 정책은 미등록 앱의 연결도 경고 없이 허용합니다. 정책이 다르면 LuLu 설정에서 직접 변경합니다.")
                .foregroundStyle(.secondary).font(.callout)
        }.onAppear { if FileManager.default.fileExists(atPath:LuLuPolicy.location.path) { check(openSettings:false) } }
        .onReceive(NotificationCenter.default.publisher(for:NSApplication.didBecomeActiveNotification)) { _ in
            if draft.pending { check(openSettings:false) }
        }
    }
}
