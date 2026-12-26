import SwiftUI

struct FolderViewState: Codable, Equatable, Identifiable {
    struct Options: Codable, Equatable {
        let view, pixels, column, direction, columns: String
        struct Layout {
            let entries: [FolderViewSelection.Column]
            let indices: [String:Int]
            init(_ text: String) throws {
                var items = [FolderViewSelection.Column](), slots = [String:Int]()
                for row in text.split(separator: ";") {
                    let parts = row.components(separatedBy: ",")
                    guard parts.count == 4, let index = Int(parts[1]), index > 0, slots[parts[0]] == nil,
                          let visible = Bool(parts[2]), let width = Int(parts[3]) else { throw Problem.unsupported }
                    slots[parts[0]] = index
                    items.append(.init(name: parts[0], position: 0, visible: visible, width: width))
                }
                guard !items.isEmpty, Set(slots.values).count == items.count else { throw Problem.unsupported }
                let ranks = Dictionary(uniqueKeysWithValues: slots.values.sorted().enumerated().map { ($0.element, $0.offset) })
                entries = items.map { .init(name: $0.name, position: ranks[slots[$0.name]!]!, visible: $0.visible, width: $0.width) }
                indices = slots
            }
            func restoring(_ other: Layout, selected: Set<String>) throws -> String {
                let merged = try FolderViewSelection.restore(live: entries, saved: other.entries, selected: selected)
                guard entries.allSatisfy({ merged[$0.position].name == $0.name }) else { throw Problem.unsupported }
                return entries.map { entry in
                    let new = merged[entry.position]
                    return "\(new.name),\(indices[new.name]!),\(new.visible),\(new.width)"
                }.joined(separator: ";")
            }
        }
        var label: String {
            switch view {
            case "icons": return "아이콘 · \(pixels)px"
            case "list": return "목록 · \(column.replacingOccurrences(of: " column", with: "")) · \(direction == "normal" ? "오름차순" : "내림차순")"
            default: return "열 보기"
            }
        }
    }
    var id = UUID()
    let date: Date
    let options: Options
    let folder, identity, window: String
    var observed: String { [window,options.view,options.pixels,options.column,options.direction,options.columns,folder].joined(separator: "\t") }
    enum Problem: Error { case unsupported, stale, unconfirmed }
    init(_ line: String) throws {
        let parts = line.split(separator: "\t", omittingEmptySubsequences: false).map(String.init)
        guard parts.count == 7, UInt64(parts[0]) != nil, parts[6].hasPrefix("/"),
              !parts[6].contains(where: { $0.isNewline }), ["icons","list","columns"].contains(parts[1]) else { throw Problem.unsupported }
        let url = URL(fileURLWithPath: parts[6], isDirectory: true)
        let values = try url.resourceValues(forKeys: [.volumeIsLocalKey,.isDirectoryKey,.isSymbolicLinkKey])
        guard values.volumeIsLocal == true, values.isDirectory == true, values.isSymbolicLink == false else { throw Problem.unsupported }
        var info = stat()
        guard lstat(url.path, &info) == 0 else { throw Problem.stale }
        identity = "\(info.st_dev):\(info.st_ino):\(info.st_birthtimespec.tv_sec):\(info.st_birthtimespec.tv_nsec)"
        options = Options(view: parts[1], pixels: parts[2], column: parts[3], direction: parts[4], columns: parts[5])
        date = Date(); folder = parts[6]; window = parts[0]
    }
    func matches(_ other: Self) -> Bool { identity == other.identity && folder.utf8.elementsEqual(other.folder.utf8) }

    static func read(_ args: [String] = []) throws -> Self {
        guard let script = Bundle.main.url(forResource: "FolderView", withExtension: "applescript") else { throw Problem.unsupported }
        let process = Process(), pipe = Pipe()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/osascript")
        process.arguments = [script.path] + args
        process.standardOutput = pipe; process.standardError = FileHandle.nullDevice
        try process.run()
        let output = pipe.fileHandleForReading.readDataToEndOfFile()
        process.waitUntilExit()
        guard process.terminationStatus == 0, var line = String(data: output, encoding: .utf8), line.last == "\n" else { throw Problem.unconfirmed }
        line.removeLast()
        return try Self(line)
    }
    func save(in directory: URL) throws {
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true, attributes: [.posixPermissions:0o700])
        guard try directory.resourceValues(forKeys: [.isSymbolicLinkKey]).isSymbolicLink == false else { throw Problem.unsupported }
        let url = directory.appending(path: id.uuidString + ".json")
        try JSONEncoder().encode(self).write(to: url, options: .withoutOverwriting)
        guard try JSONDecoder().decode(Self.self, from: AgencyStore.read(url, limit: 16384)) == self else { throw Problem.unconfirmed }
    }
    static func history(in directory: URL, matching current: Self) throws -> [Self] {
        guard FileManager.default.fileExists(atPath: directory.path) else { return [] }
        return try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { $0.pathExtension == "json" }.compactMap { file in
            let value = try JSONDecoder().decode(Self.self, from: AgencyStore.read(file, limit: 16384))
            return value.matches(current) ? value : nil
        }.sorted { $0.date > $1.date }
    }
    func restore(_ target: Self, in directory: URL, selected: Set<String>) throws {
        let now = try Self.read()
        guard matches(now), now.observed == observed, matches(target), target.options != options else { throw Problem.stale }
        let desired = target.options
        var columns = "-"
        if !selected.isEmpty {
            columns = try Options.Layout(options.columns).restoring(Options.Layout(desired.columns), selected: selected)
        }
        try now.save(in: directory)
        let after = try Self.read([now.observed,desired.view,desired.pixels,desired.column,desired.direction,columns])
        let actual = after.options
        guard matches(after), after.window == window, actual.view == desired.view, actual.pixels == desired.pixels,
              actual.column == desired.column, actual.direction == desired.direction,
              columns == "-" || actual.columns == columns else { throw Problem.unconfirmed }
    }
}

struct FolderViewSection: View {
    let directory: URL
    @ViewState private var current: FolderViewState?
    @ViewState private var records = [FolderViewState]()
    @ViewState private var plan: FolderViewState?
    @ViewState private var columns = Set<String>()
    @ViewState private var busy = false
    @ViewState private var notice = ""
    private enum Operation { case read, save, restore(FolderViewState) }
    private func perform(_ operation: Operation) {
        guard !busy else { return }
        let before = current, folder = directory, selection = columns
        busy = true
        Task { @MainActor in
            defer { busy = false }
            do {
                let result = try await Task.detached(priority: .userInitiated) {
                    switch operation {
                    case .read: break
                    case .save:
                        let live = try FolderViewState.read()
                        guard let before, before.matches(live), before.observed == live.observed else { throw FolderViewState.Problem.stale }
                        try live.save(in: folder)
                    case .restore(let desired):
                        guard let before else { throw FolderViewState.Problem.stale }
                        try before.restore(desired, in: folder, selected: desired.options.view == "list" ? selection : [])
                    }
                    let live = try FolderViewState.read()
                    return (live, try FolderViewState.history(in: folder, matching: live))
                }.value
                current = result.0; records = result.1
                columns = []
                switch operation {
                case .read: notice = records.isEmpty ? "이 폴더의 저장본이 없습니다." : ""
                case .save: notice = "현재 보기를 이 Mac에 저장했습니다."
                case .restore: notice = "현재 창에서 확인했습니다. 폴더를 다시 연 뒤에도 유지되는지 확인하세요."
                }
            } catch {
                current = nil; records = []
                notice = "확인 실패 · Finder 자동화 권한, 로컬 폴더와 지원 보기를 확인하고 다시 읽으세요. 일부 변경이 적용됐다면 직전 저장본을 선택하세요."
            }
        }
    }
    var body: some View {
        Section("Finder · 개별 폴더 보기") {
            Text("원하는 로컬 폴더를 Finder 맨 앞에 두세요. 아이콘 크기, 목록 정렬 또는 열 보기만 저장합니다.").foregroundStyle(.secondary)
            HStack {
                Button("맨 앞 폴더 읽기") { perform(.read) }
                Button("이 폴더 보기 저장") { perform(.save) }.disabled(current == nil)
                if busy { ProgressView().controlSize(.small) }
            }
            if !notice.isEmpty { Text(notice).foregroundStyle(.secondary) }
            if let current {
                Text(verbatim: current.folder).textSelection(.enabled)
                LabeledContent("현재", value: current.options.label)
                if let live = try? FolderViewState.Options.Layout(current.options.columns) {
                    DisclosureGroup("목록을 복원할 때 포함할 열 · \(columns.count)개") {
                        Text("열 너비와 표시 여부만 적용합니다. 순서가 다르면 Finder에서 먼저 맞추세요.")
                        ForEach(live.entries.sorted(by: { $0.position < $1.position }), id: \.name) { col in
                            Toggle("\(col.name) · \(col.width)px · \(col.visible ? "표시" : "숨김")",
                                   isOn: Binding(get: { columns.contains(col.name) }, set: { selected in
                                       if selected { columns.insert(col.name) } else { columns.remove(col.name) }
                                   }))
                        }
                    }
                }
                ForEach(records) { record in
                    HStack {
                        Text(record.date.formatted()); Spacer(); Text(record.options.label)
                        Button("복원…") { plan = record }.disabled(current.options == record.options)
                    }
                }
            }
        }.disabled(busy).confirmationDialog("이 폴더의 보기를 바꿀까요?", isPresented: Binding(get: { plan != nil }, set: { if !$0 { plan = nil } }), titleVisibility: .visible, presenting: plan) { item in
            Button("직전 보기 저장 후 적용") { perform(.restore(item)) }
            Button("취소", role: .cancel) {}
        } message: { item in
            let rows = (try? FolderViewState.Options.Layout(item.options.columns))?.entries.filter { columns.contains($0.name) } ?? []
            Text(verbatim: ([item.folder, item.options.label] + rows.map { "\($0.name) · \($0.width)px · \($0.visible ? "표시" : "숨김")" }).joined(separator: "\n"))
        }
    }
}
