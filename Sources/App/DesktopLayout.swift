import SwiftUI
import AppKit

struct DesktopLayout: Codable, Equatable, Identifiable {
    struct Tile: Codable, Equatable, Identifiable {
        let id, name, bundle: String
        init(_ record: [String:Any]) throws {
            guard let type = record["tile-type"] as? String else { throw MacChangeResult.unsupported }
            let guid = record["GUID"] as? NSNumber
            let data = record["tile-data"] as? [String:Any]
            bundle = data?["bundle-identifier"] as? String ?? ""
            let file = data?["file-data"] as? [String:Any]
            let location = file?["_CFURLString"] as? String ?? ""
            guard guid != nil || (!bundle.isEmpty && !location.isEmpty) else { throw MacChangeResult.unsupported }
            id = ExpertTarget.digest([guid?.stringValue ?? "", type, bundle, location].joined(separator: "\u{0}"))
            name = data?["file-label"] as? String ?? (type.contains("spacer") ? "구분 공간" : "기타 항목")
        }
    }
    enum Key: String, CaseIterable, Codable, Identifiable {
        case orientation, autohide, recent = "show-recents", path = "ShowPathbar", status = "ShowStatusBar", hidden = "AppleShowAllFiles", folders = "_FXSortFoldersFirst"
        var id: String { rawValue }
        var dock: Bool { self == .orientation || self == .autohide || self == .recent }
        var label: String {
            switch self {
            case .orientation: return "Dock 위치"
            case .autohide: return "자동으로 숨기기"
            case .recent: return "최근 앱 표시"
            case .path: return "Finder 경로 막대"
            case .status: return "상태 막대"
            case .hidden: return "숨김 파일 표시"
            case .folders: return "폴더 우선 정렬"
            }
        }
        func display(_ value: String?) -> String {
            guard let value else { return "확인 불가" }
            return ["left":"왼쪽", "right":"오른쪽", "bottom":"아래", "true":"켬", "false":"끔", "default":"기본값", "managed":"관리됨"][value] ?? "지원 안 됨"
        }
    }
    var id = UUID()
    var date = Date()
    var version = 1
    var system = ProcessInfo.processInfo.operatingSystemVersionString
    var name: String
    var apps, others: [Tile]
    var values: [String:String]

    static func merged(_ current: [Tile], from backup: [Tile], selected: Set<String>) throws -> [Tile] {
        let keys = Set(current.map(\.id))
        guard keys.count == current.count, Set(backup.map(\.id)).count == backup.count else { throw MacChangeResult.conflict }
        let anchors = backup.filter { keys.contains($0.id) }
        var result = current.filter { !selected.contains($0.id) || !anchors.contains($0) }
        for (index, tile) in anchors.enumerated() where selected.contains(tile.id) {
            guard current.contains(tile) else { throw MacChangeResult.conflict }
            let before = anchors[..<index].last.flatMap { result.firstIndex(of: $0) }
            let after = anchors.dropFirst(index + 1).first(where: { !selected.contains($0.id) }).flatMap { result.firstIndex(of: $0) }
            if let before, let after, before >= after { throw MacChangeResult.conflict }
            result.insert(tile, at: before.map { $0 + 1 } ?? after ?? index)
        }
        return result
    }
}

struct DesktopPreferences {
    let dock, finder: String
    static let current = Self(dock: "com.apple.dock", finder: "com.apple.finder")
    private func read(_ name: String, _ domain: String) throws -> Any? {
        guard CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost) else { throw MacChangeResult.unavailable }
        guard !CFPreferencesAppValueIsForced(name as CFString, domain as CFString),
              CFPreferencesCopyValue(name as CFString, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesCurrentHost) == nil else { throw MacChangeResult.managed }
        return CFPreferencesCopyValue(name as CFString, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
    }
    private func records(_ name: String) throws -> [[String:Any]] {
        guard let items = try read(name, dock) as? [[String:Any]], items.count <= 512 else { throw MacChangeResult.unavailable }
        return items
    }
    func snapshot(_ name: String) throws -> DesktopLayout {
        var values = [String:String]()
        for key in DesktopLayout.Key.allCases {
            do {
                guard let raw = try read(key.rawValue, key.dock ? dock : finder) else { values[key.id] = "default"; continue }
                if key == .orientation, let orientation = raw as? String, ["left","right","bottom"].contains(orientation) { values[key.id] = orientation }
                else if key != .orientation, CFGetTypeID(raw as CFTypeRef) == CFBooleanGetTypeID(), let flag = raw as? Bool { values[key.id] = String(flag) }
            } catch MacChangeResult.managed { values[key.id] = "managed" }
        }
        return try DesktopLayout(name: name, apps: records("persistent-apps").map(DesktopLayout.Tile.init), others: records("persistent-others").map(DesktopLayout.Tile.init), values: values)
    }
    func restore(_ key: DesktopLayout.Key?, original: DesktopLayout, desired: DesktopLayout, folders: Bool = false,
                 protect: (DesktopLayout) throws -> Void) throws {
        guard [14,15,26,27].contains(ProcessInfo.processInfo.operatingSystemVersion.majorVersion), desired.version == 1,
              desired.system == original.system else { throw MacChangeResult.unsupported }
        let domain = key?.dock == false ? finder : dock
        let name: String
        let payload: CFPropertyList?
        var sourceRecords: [[String: Any]]?
        let matches: (DesktopLayout, DesktopLayout) -> Bool
        if let key {
            name = key.id
            guard let value = desired.values[name], original.values[name] != nil, original.values[name] != "managed" else { throw MacChangeResult.managed }
            if value == "default" { payload = nil }
            else if key == .orientation, ["left","right","bottom"].contains(value) { payload = value as CFString }
            else if key != .orientation, let flag = Bool(value) { payload = NSNumber(value: flag) }
            else { throw MacChangeResult.unsupported }
            matches = { $0.values[name] == $1.values[name] }
        } else {
            name = folders ? "persistent-others" : "persistent-apps"
            let items = try records(name)
            sourceRecords = items
            let tiles = try items.map(DesktopLayout.Tile.init)
            let goal = folders ? desired.others : desired.apps
            guard tiles == (folders ? original.others : original.apps), tiles.count == goal.count,
                  Set(goal.map(\.id)).count == goal.count, goal.allSatisfy(tiles.contains) else { throw MacChangeResult.conflict }
            payload = try goal.map { tile -> [String:Any] in
                guard let index = tiles.firstIndex(of: tile) else { throw MacChangeResult.conflict }
                return items[index]
            } as CFArray
            matches = { folders ? $0.others == $1.others : $0.apps == $1.apps }
        }
        let before = try snapshot("복원 직전")
        guard matches(before, original), !matches(before, desired) else { throw MacChangeResult.conflict }
        try protect(before)
        guard try matches(snapshot("재확인"), before) else { throw MacChangeResult.conflict }
        if let sourceRecords, try !NSArray(array: sourceRecords).isEqual(to: records(name)) { throw MacChangeResult.conflict }
        CFPreferencesSetValue(name as CFString, payload, domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost)
        guard CFPreferencesSynchronize(domain as CFString, kCFPreferencesCurrentUser, kCFPreferencesAnyHost),
              try matches(snapshot("검증"), desired) else { throw MacChangeResult.mismatch }
    }
}

struct DesktopLayoutPanel: View {
    @Environment(\.dismiss) private var dismiss
    @ViewState private var live: DesktopLayout?
    @ViewState private var backups = [DesktopLayout]()
    @ViewState private var selected: UUID?
    @ViewState private var name = "개발 작업용"
    @ViewState private var message = ""
    @ViewState private var change: Change?
    private struct Change: Identifiable {
        let id = UUID()
        let expires = Date().addingTimeInterval(300)
        let key: DesktopLayout.Key?
        let folders: Bool
        let before, after: DesktopLayout
        let details: String
    }
    private let directory = URL.applicationSupportDirectory.appending(path: Bundle.main.bundleIdentifier ?? "MaruWorkbench").appending(path: "DesktopLayouts")
    private var saved: DesktopLayout? { backups.first { $0.id == selected } }
    private func load() {
        do {
            live = try DesktopPreferences.current.snapshot("현재")
            if FileManager.default.fileExists(atPath: directory.path) {
                let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.isSymbolicLinkKey,.fileSizeKey])
                backups = try files.filter { $0.pathExtension == "json" }.map { file in
                    let attrs = try file.resourceValues(forKeys: [.isSymbolicLinkKey,.fileSizeKey])
                    guard attrs.isSymbolicLink == false, (attrs.fileSize ?? Int.max) < 1048576 else { throw MacChangeResult.unsupported }
                    return try JSONDecoder().decode(DesktopLayout.self, from: Data(contentsOf: file))
                }.sorted { $0.date > $1.date }
                if selected == nil { selected = backups.first?.id }
            }
        } catch { live = nil; message = "Dock 배치 또는 저장본을 확인할 수 없습니다. 빈 배치로 대체하지 않습니다." }
    }
    private func save(_ snapshot: DesktopLayout) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions:0o700])
        let file = directory.appending(path: snapshot.id.uuidString + ".json")
        let data = try JSONEncoder().encode(snapshot)
        guard data.count < 1048576 else { throw MacChangeResult.unsupported }
        try data.write(to: file, options: .withoutOverwriting)
        guard try Data(contentsOf: file) == data else { throw MacChangeResult.failed }
        selected = snapshot.id
    }
    private func tiles(_ current: DesktopLayout, folders: Bool) -> some View {
        let items = folders ? current.others : current.apps
        let baseline = folders ? saved?.others : saved?.apps
        return Section(folders ? "파일과 폴더" : "고정 앱 · Finder 다음부터") {
            ForEach(Array(items.enumerated()), id: \.element.id) { index, tile in
                HStack {
                    Text("\(index + 1)").monospacedDigit().frame(width: 28)
                    if !tile.bundle.isEmpty, let url = NSWorkspace.shared.urlForApplication(withBundleIdentifier: tile.bundle) {
                        Image(nsImage: NSWorkspace.shared.icon(forFile: url.path)).resizable().frame(width: 22, height: 22)
                    }
                    Text(verbatim: tile.name)
                    Spacer()
                    if let baseline, let old = baseline.firstIndex(of: tile) {
                        Text("저장 위치 \(old + 1)").foregroundStyle(.secondary)
                        Button("위치 복원…") {
                            do {
                                let result = try DesktopLayout.merged(items, from: baseline, selected: [tile.id])
                                guard result != items, var target = saved else { message = "이웃 기준으로 같은 위치입니다."; return }
                                if folders { target.others = result } else { target.apps = result }
                                change = Change(key: nil, folders: folders, before: current, after: target, details: result.map(\.name).joined(separator: " → "))
                            } catch { message = "위치 기준이 충돌합니다. Dock에서 직접 조정하세요." }
                        }
                    } else if baseline != nil { Text("추가됨") }
                }
            }
            ForEach((baseline ?? []).filter { !items.contains($0) }) { tile in Text("누락 · \(tile.name) — 직접 다시 고정하세요.") }
        }
    }
    var body: some View {
        VStack {
            HStack {
                Text("Dock과 Finder").font(.title2.bold()); Spacer()
                Button("다시 읽기") { message = ""; load() }
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            if !message.isEmpty { Text(message).textSelection(.enabled) }
            if let live {
                Form {
                    Section {
                        HStack {
                            TextField("저장본 이름", text: $name)
                            Button("지금 상태 저장") {
                                do { try save(DesktopPreferences.current.snapshot(name)); load(); message = "이 Mac에 저장했습니다." }
                                catch { message = "저장 실패 · 폴더 권한을 확인하세요." }
                            }.disabled(name.isEmpty || name.count > 80)
                        }
                        Picker("비교할 저장본", selection: $selected) {
                            Text("선택 안 함").tag(UUID?.none)
                            ForEach(backups) { Text("\($0.name) · \($0.date.formatted())").tag(Optional($0.id)) }
                        }
                        Text("항목별로 복원 직전 상태를 보관합니다. 실행 중인 앱과 최근 항목, 개별 폴더 보기는 제외합니다.").foregroundStyle(.secondary)
                    }
                    Section("현재 설정 · 저장본") {
                        ForEach(DesktopLayout.Key.allCases) { key in
                            HStack {
                                Text(key.label); Spacer(); Text(key.display(live.values[key.id]))
                                if let saved, saved.values[key.id] != live.values[key.id] {
                                    Button("\(key.display(saved.values[key.id])) 복원…") {
                                        change = Change(key: key, folders: false, before: live, after: saved, details: key.label + " 변경 · " + key.display(live.values[key.id]) + " → " + key.display(saved.values[key.id]))
                                    }.disabled([nil,"managed"].contains(live.values[key.id]) || [nil,"managed"].contains(saved.values[key.id]))
                                }
                            }
                        }
                    }
                    tiles(live, folders: false); tiles(live, folders: true)
                    FolderViewSection(directory: directory.appending(path: "Folders"))
                }.formStyle(.grouped)
            }
        }.padding().frame(width: 620, height: 650).onAppear(perform: load)
        .confirmationDialog("이 Mac에 적용할까요?", isPresented: Binding(get: { change != nil }, set: { if !$0 { change = nil } }), titleVisibility: .visible, presenting: change) { plan in
            Button("백업 후 적용") {
                guard Date() < plan.expires else { message = "검토 기한이 지났습니다. 다시 읽고 재검토하세요."; load(); return }
                do {
                    try DesktopPreferences.current.restore(plan.key, original: plan.before, desired: plan.after, folders: plan.folders, protect: save)
                    message = "저장값 확인 완료 · 화면 반영은 직접 확인하세요. 복원 직전 저장본을 선택했습니다."
                } catch { message = "복원 미확인 · 외부 변경, OS 버전, 관리 정책과 백업을 확인하세요." }
                load()
            }
            Button("취소", role: .cancel) {}
        } message: { plan in Text("\(plan.details)\nDock이나 Finder를 종료하지 않습니다. 설정 관리 도구가 다시 변경할 수 있습니다.") }
    }
}
