import AppKit
import SwiftUI

struct SecurityWarning: View {
    let message: String

    init(_ message: String) { self.message = message }

    var body: some View {
        Label {
            Text(verbatim: message).foregroundStyle(.primary)
        } icon: {
            Image(systemName: "exclamationmark.triangle.fill").foregroundStyle(.orange)
        }
        .fixedSize(horizontal: false, vertical: true)
        .accessibilityLabel("주의: \(message)")
        .textSelection(.enabled)
    }
}

struct SystemProtection: View {
    @ObservedObject var model: Model
    @ViewState private var issuesOnly = false
    private let help = ["macOS 수신 방화벽":"시스템 설정 → 네트워크 → 방화벽", "SIP":"시스템 파일 보호 · macOS 복구에서 관리", "Gatekeeper":"개인정보 보호 및 보안 → 보안", "FileVault":"개인정보 보호 및 보안 → FileVault", "XProtect":"Apple 악성코드 방지 · 설치된 버전 및 최근 배포 정보", "clamscan":"다운로드 파일 검사 엔진", "freshclam":"ClamAV 서명 갱신 도구"]
    var body: some View {
        let rows = model.rows
        let warning = !model.error.isEmpty || !model.attention.isEmpty
        let focused = issuesOnly && !model.attention.isEmpty
        Section {
            HStack(spacing: 12) {
                if model.busy && rows.isEmpty {
                    WBLoading("보안 상태 확인 중…")
                } else if model.busy {
                    ProgressView().controlSize(.small).accessibilityLabel("보안 상태 갱신 중")
                } else {
                    WBIcon(warning ? "exclamationmark.shield" : "lock.shield",
                           tint: warning ? .orange : rows.isEmpty ? .secondary : .teal)
                }
                VStack(alignment: .leading, spacing: 4) {
                    Text(model.summary).font(.headline)
                    if let date = model.report.split(separator: "\n", maxSplits: 3, omittingEmptySubsequences: false).dropFirst(2).first, !date.isEmpty {
                        Text(verbatim: String(date)).font(.caption).foregroundStyle(.secondary)
                    }
                }
                Spacer()
                Button("다시 점검", systemImage: "arrow.clockwise") { model.refresh() }
                    .fixedSize().disabled(model.busy)
            }
            if !model.error.isEmpty {
                SecurityWarning(model.error)
                if !rows.isEmpty { WBNotice("아래는 이전 점검 결과입니다.", symbol: "clock") }
            }
            if !model.attention.isEmpty {
                Toggle("확인 필요한 항목만 보기 · \(model.attention.count)/\(rows.count)", isOn: $issuesOnly)
                    .toggleStyle(.checkbox)
            }
        } header: {
            Text("점검 결과")
        } footer: {
            Text("조회 불가는 비활성 상태와 다릅니다. 이 점검은 설정을 변경하거나 파일 검사를 시작하지 않습니다.")
        }
        Section("사이트 암호") {
            Text("사이트별 암호와 안전성 경고는 Apple 암호에서 관리하세요. WorkBench는 암호나 방문 기록을 읽지 않습니다.")
                .foregroundStyle(.secondary)
            if let app = NSWorkspace.shared.urlForApplication(withBundleIdentifier: "com.apple.Passwords") {
                Button("Apple 암호 열기", systemImage: "key") { NSWorkspace.shared.open(app) }
            } else {
                Link("시스템 설정에서 암호 관리", destination: URL(string: "x-apple.systempreferences:com.apple.Passwords")!)
            }
        }
        if focused {
            checks("확인 필요", model.attention[...])
        } else {
            if !rows.isEmpty { checks("macOS 보호 설정", rows.prefix(4)) }
            if rows.count > 4 { checks("보안 도구", rows.dropFirst(4)) }
        }
    }
    private func checks(_ title:String,_ rows:ArraySlice<[String]>) -> some View {
        Section(title) {
            ForEach(rows,id:\.self) { row in
                let issue=Model.issue(row[1])
                let title = VStack(alignment: .leading, spacing: 3) {
                    Text(row[0]).fontWeight(.medium)
                    if let hint = help[row[0]] { Text(hint).font(.caption).foregroundStyle(.secondary) }
                }
                let status = Group {
                    if issue != nil {
                        SecurityWarning(row[1])
                    } else {
                        Label { Text(verbatim: row[1]) } icon: {
                            Image(systemName: "checkmark.circle").foregroundStyle(.teal)
                        }.textSelection(.enabled)
                    }
                }
                ViewThatFits(in: .horizontal) {
                    HStack { title.fixedSize(); Spacer(); status.fixedSize() }
                    VStack(alignment: .leading, spacing: 6) { title; status }
                }
                .accessibilityElement(children: .combine)
            }
        }
    }
}

struct SecurityUtilities: View {
    @ViewState private var installed: [String:URL]?

    private func findApps() async {
        let names = tools.map(\.0)
        let found = await Task.detached {
            let folders=[URL(fileURLWithPath:"/Applications"),FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
            var result: [String:URL] = [:]
            for name in names {
                result[name] = folders.lazy.map{$0.appendingPathComponent(name+".app")}.first{Bundle(url:$0)?.executableURL != nil}
            }
            return result
        }.value
        if !Task.isCancelled { installed = found }
    }
    private let tools=[("LuLu","앱의 외부 연결 제어"),("KnockKnock","자동 실행 항목 조사"),("BlockBlock","새 자동 실행 항목 감시"),("OverSight","카메라·마이크 사용 감지")]
    var body: some View {
        IntegrityInspector()
        Section {
            ForEach(tools,id:\.0) { name,description in
                let app = installed?[name]
                HStack(spacing: 12) {
                    WBIcon("app", tint: app == nil ? .secondary : .teal)
                    VStack(alignment:.leading) {Text(name).bold();Text(description).font(.caption).foregroundStyle(.secondary)}
                    Spacer()
                    if let app {
                        Button("Finder에서 보기"){ NSWorkspace.shared.activateFileViewerSelecting([app]) }
                            .accessibilityLabel("Finder에서 \(name) 보기")
                    } else if installed == nil {
                        ProgressView().controlSize(.small).accessibilityLabel("\(name) 확인 중")
                    } else {
                        Text("설치 미확인").foregroundStyle(.secondary)
                        Link("공식 안내",destination:URL(string:"https://objective-see.org/products/"+name.lowercased()+".html")!)
                            .accessibilityLabel("\(name) 공식 안내")
                    }
                }
            }
        } header: {
            Text("추가 보안 도구 · 선택")
        } footer: {
            Text("응용 프로그램 폴더의 설치 여부만 확인합니다. 실행·보호 상태를 뜻하지 않습니다.")
        }
        .task { await findApps() }
        .onWorkbenchRefresh { Task { await findApps() } }
    }
}

private struct PeriodReport: Decodable {
    let markdown:String
    let saved:String?
}

@MainActor private final class ReportBrowser:ObservableObject {
    @Published var days=7
    @Published var start=Calendar.current.date(byAdding:.day,value:-6,to:Date())!
    @Published var end=Date()
    @Published var raw=false
    @Published var showingMac=false
    struct FileEntry {
        let url: URL
        let name: String
        let stamp: String
    }
    @Published var files:[FileEntry]=[]
    @Published var selected:URL?
    @Published var snapshot=""
    @Published var loadingSnapshot=false
    private var reader: Task<Void,Never>?
    @Published var summary=""
    @Published var saved:URL?
    @Published var error=""
    @Published var busy=false
    private var refreshPending = false
    private let format:DateFormatter = {
        let date=DateFormatter(); date.locale=Locale(identifier:"en_US_POSIX"); date.dateFormat="yyyy-MM-dd"; return date
    }()
    var text:String { showingMac ? snapshot:summary }
    var valid:Bool { Calendar.current.startOfDay(for:start) <= Calendar.current.startOfDay(for:end) }
    func period(_ count:Int) {
        saved = nil
        days=count
        if count>0 { end=Date(); start=Calendar.current.date(byAdding:.day,value:1-count,to:end)! }
        refresh()
    }
    func select(_ file:URL?) {
        reader?.cancel()
        selected=file
        snapshot=""
        loadingSnapshot = showingMac && file != nil
        guard loadingSnapshot, let file else { return }
        reader = Task {
            let text = await Task.detached {
                guard let values=try? file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey]),
                      values.isRegularFile == true, values.isSymbolicLink != true,
                      let size = values.fileSize, size < 1048576 else { return "" }
                return (try? String(contentsOf:file,encoding:.utf8)) ?? ""
            }.value
            guard !Task.isCancelled else { return }
            snapshot = text
            loadingSnapshot = false
        }
    }

    private nonisolated static func list(from:String, through:String) -> [FileEntry] {
        let folder=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/dotfiles-security")
        let low=from.replacingOccurrences(of:"-",with:""), high=through.replacingOccurrences(of:"-",with:"")
        guard let urls=FileManager.default.enumerator(at:folder,includingPropertiesForKeys:[],options:[.skipsSubdirectoryDescendants,.skipsHiddenFiles]) else { return [] }
        let pattern = try! NSRegularExpression(pattern:"^[0-9]{8}-[0-9]{6}[.][A-Za-z0-9]+[.]md$")
        var entries:[FileEntry]=[]
        for case let file as URL in urls {
            let name=file.lastPathComponent
            let date=name.prefix(8)
            guard date>=low, date<=high, pattern.firstMatch(in:name,range:NSRange(name.startIndex...,in:name)) != nil else { continue }
            let s=Array(name.prefix(15))
            let stamp=String(s[0..<4])+"-"+String(s[4..<6])+"-"+String(s[6..<8])+"  "+String(s[9..<11])+":"+String(s[11..<13])+":"+String(s[13..<15])
            entries.append(FileEntry(url:file,name:name,stamp:stamp))
        }
        entries.sort { $0.name > $1.name }
        return entries
    }
    func refresh(export:Bool=false) {
        guard !busy else {
            if !export { refreshPending = true }
            return
        }
        if export { saved = nil }
        error=""
        guard valid else { summary=""; files=[]; select(nil); return }
        let from=format.string(from:start), through=format.string(from:end)
        busy=true
        if !export && saved == nil { summary="" }
        Task {
            defer {
                busy = false
                if refreshPending {
                    refreshPending = false
                    refresh()
                }
            }
            let preview = Task.detached {
                let data=try queryData("security",[export ? "export":"preview",from,through])
                return try JSONDecoder().decode(PeriodReport.self,from:data)
            }
            if !export {
                files=await Task.detached { Self.list(from:from,through:through) }.value
                if let selected, files.contains(where: { $0.url == selected }) { select(selected) }
                else { select(files.first?.url) }
            }
            do {
                let report=try await preview.value
                if saved != nil && summary != report.markdown { saved = nil }
                summary=report.markdown
                if let path=report.saved { saved=URL(fileURLWithPath:path) }
            } catch { self.error=error.localizedDescription }
        }
    }
}

struct SecurityReports:View {
    @ObservedObject var model:Model
    @StateObject private var history=ReportBrowser()

    private var startDate: some View {
        DatePicker("시작", selection: Binding(get: { history.start }, set: {
            history.start = $0
            history.period(0)
        }), in: ...Date(), displayedComponents: .date)
    }

    private var endDate: some View {
        DatePicker("종료", selection: Binding(get: { history.end }, set: {
            history.end = $0
            history.period(0)
        }), in: ...Date(), displayedComponents: .date)
    }

    var body: some View {
        Section("점검 기간 · 이 Mac의 날짜 기준") {
            Picker("기간",selection:Binding(get:{history.days},set:history.period)) {
                ForEach([1,7,30],id:\.self) { Text("\($0)일").tag($0) }
                Text("날짜 지정").tag(0)
            }.pickerStyle(.segmented).labelsHidden()
            ViewThatFits(in: .horizontal) {
                HStack { startDate.fixedSize(); Spacer(); endDate.fixedSize() }
                VStack(alignment: .leading, spacing: 8) { startDate; endDate }
            }
            .environment(\.locale, Locale(identifier: "ko_KR"))
            .datePickerStyle(.field)
            if !history.valid { SecurityWarning("종료일은 시작일과 같거나 늦어야 합니다.") }
        }
        .disabled(history.busy)
        .onAppear { history.refresh() }
        .onChange(of: model.file) { _, _ in history.refresh() }
        Section("보고서") {
            Picker("보고서 종류",selection:$history.showingMac) {
                Text("공급망·백신 요약").tag(false)
                Text("시스템 기록 \(history.files.count)").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            .onChange(of:history.showingMac) { _, showing in
                if showing && history.snapshot.isEmpty { history.select(history.selected) }
            }
            if history.busy || history.loadingSnapshot { WBInlineProgress("보고서 준비 중…") }
            if history.showingMac && history.valid {
                if history.files.isEmpty {
                    if !history.busy { WBNotice("이 기간에 저장된 시스템 보고서가 없습니다. 점검 기간을 변경해 보세요.", symbol: "calendar") }
                }
                else {
                    Picker("점검 시각",selection:Binding(get:{history.selected},set:history.select)) {
                        ForEach(history.files,id:\.url) { file in
                            Text(file.stamp).tag(Optional(file.url))
                        }
                    }
                    if !history.loadingSnapshot && history.snapshot.isEmpty {
                        SecurityWarning("보고서 파일을 읽을 수 없습니다.")
                        Button("다시 읽기", systemImage: "arrow.clockwise") { history.select(history.selected) }
                            .disabled(history.busy)
                    }
                }
            } else if !history.error.isEmpty {
                SecurityWarning(history.error)
                Button("요약 다시 확인", systemImage: "arrow.clockwise") { history.refresh() }
                    .disabled(history.busy || !history.valid)
            }
            if !history.showingMac, let saved = history.saved {
                WBNotice("저장됨 · " + saved.lastPathComponent, symbol: "checkmark.circle", tint: .teal)
            }
            if !history.text.isEmpty {
                HStack {
                    Toggle("원문 보기",isOn:$history.raw).toggleStyle(.checkbox)
                    Spacer()
                    if !history.showingMac { Button("요약 저장",systemImage:"square.and.arrow.down"){history.refresh(export:true)}.disabled(history.busy) }
                    if let file=history.showingMac ? history.selected:history.saved {
                        Button("Finder에서 보기",systemImage:"folder"){NSWorkspace.shared.activateFileViewerSelecting([file])}
                    }
                }
            }
        }
        if !history.text.isEmpty {
            if history.raw {
                Text(verbatim:history.text).font(.callout.monospaced()).textSelection(.enabled)
                    .frame(maxWidth:.infinity,alignment:.leading)
            }
            else { ReportDocument(text:history.text).equatable() }
        }
    }
}

// Render the app's local Markdown dialect as native controls, without HTML, links or remote images.
struct ReportDocument:View, Equatable {
    let text:String
    enum Block { case title(String,Int), paragraph(String), row([String],Bool), code(String) }
    static func parse(_ text:String) -> [Block] {
        var result=[Block](), code=[String](), fenced=false, table=false
        for line in text.split(separator:"\n",omittingEmptySubsequences:false) {
            if line=="~~~" || line=="```" {
                if fenced { result.append(.code(code.joined(separator:"\n"))); code=[] }
                fenced.toggle(); continue
            }
            if fenced {code.append(String(line));continue}
            if line.hasPrefix("| ") {
                let parts=line.split(separator:"|").map{$0.trimmingCharacters(in:.whitespaces)}
                if parts.first != "---" { result.append(.row(parts,!table)) }
                table=true; continue
            }
            table=false
            if line.isEmpty {continue}
            let hashes=line.prefix{$0=="#"}.count
            if hashes>0 { result.append(.title(String(line.dropFirst(hashes)).trimmingCharacters(in:.whitespaces),hashes)) }
            else { result.append(.paragraph(String(line))) }
        }
        if !code.isEmpty { result.append(.code(code.joined(separator:"\n"))) }
        return result
    }
    static func warning(_ line:String) -> Bool {
        if line.hasPrefix("> ") || Model.issue(line) != nil || line.contains("확인 필요") || line=="미검사" { return true }
        return line.range(of:"([1-9][0-9]*건 발견|(?:미완료|실패|한도 초과) [1-9][0-9]*(회| ·|$))",options:.regularExpression) != nil
    }
    var body:some View {
        let blocks=Self.parse(text)
        Section {
            LazyVStack(alignment:.leading,spacing:9) {
                ForEach(blocks.indices,id:\.self) { index in
                    block(blocks[index])
                }
            }.padding(.vertical,8).textSelection(.enabled)
        }
    }

    @ViewBuilder private func block(_ block:Block) -> some View {
        switch block {
        case let .title(value,level):
            if level > 1 { Divider().padding(.top,6) }
            Text(verbatim:value).font(level == 1 ? .title3.bold() : .headline)
                .accessibilityAddTraits(.isHeader)
        case let .code(value):
            DisclosureGroup("진단 세부 정보") {
                Text(verbatim:value).font(.callout.monospaced()).frame(maxWidth:.infinity,alignment:.leading)
            }
        case let .row(parts,heading):
            HStack(alignment:.firstTextBaseline,spacing:12) {
                ForEach(parts.indices,id:\.self) { i in
                    Group {
                        if Self.warning(parts[i]) { SecurityWarning(parts[i]) }
                        else { Text(verbatim:parts[i]) }
                    }
                    .font(heading ? .caption.bold() : .body).monospacedDigit()
                    .fixedSize(horizontal:false,vertical:true)
                    .frame(maxWidth:.infinity,alignment:i == 0 ? .leading : .trailing)
                }
            }.padding(.horizontal,8).padding(.vertical,heading ? 6 : 2)
                .background(Color.secondary.opacity(heading ? 0.1 : 0),in:RoundedRectangle(cornerRadius:6))
                .accessibilityElement(children:.combine)
        case let .paragraph(line):
            if Self.warning(line) {
                SecurityWarning(line.hasPrefix("> ") || line.hasPrefix("- ") ? String(line.dropFirst(2)) : line)
            } else if line.hasPrefix("- ") { Text(verbatim:"• "+line.dropFirst(2)) }
            else { Text(verbatim:line).foregroundStyle(.secondary) }
        }
    }
}
