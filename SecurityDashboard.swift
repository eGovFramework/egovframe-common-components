import AppKit
import SwiftUI
import CryptoKit

struct SystemProtection: View {
    @ObservedObject var model: Model
    private let help = ["macOS 수신 방화벽":"시스템 설정 → 네트워크 → 방화벽", "SIP":"시스템 파일 보호 · macOS 복구에서 관리", "Gatekeeper":"개인정보 보호 및 보안 → 보안", "FileVault":"개인정보 보호 및 보안 → FileVault", "XProtect":"Apple 악성코드 방지 · 설치된 버전 및 최근 배포 정보", "clamscan":"다운로드 파일 검사 엔진", "freshclam":"ClamAV 서명 갱신 도구"]
    var body: some View {
        Section {
            HStack(spacing:14) {
                Image(systemName:"lock.shield").font(.largeTitle).foregroundStyle(.tint)
                VStack(alignment:.leading,spacing:4) {
                    Text(model.summary).font(.headline)
                    Text(model.report.components(separatedBy:"\n").dropFirst(2).first ?? "점검 대기").foregroundStyle(.secondary)
                }
                Spacer()
                Button("다시 점검",systemImage:"arrow.clockwise"){model.refresh()}.disabled(model.busy)
            }
            if !model.attention.isEmpty {
                Label("확인 필요 · "+model.attention.map{$0[0]}.joined(separator:", "),systemImage:"exclamationmark.triangle.fill").foregroundStyle(.orange)
            }
        }
        let rows=model.rows
        checks("macOS 보호 설정",rows.prefix(4))
        checks("보안 도구",rows.dropFirst(4))
        Text("조회 불가는 비활성 상태와 다릅니다. 이 점검은 설정을 변경하거나 파일 검사를 시작하지 않습니다.").foregroundStyle(.secondary)
    }
    private func checks(_ title:String,_ rows:ArraySlice<[String]>) -> some View {
        Section(title) {
            ForEach(rows,id:\.self) { row in
                let issue=Model.issue(row[1])
                HStack {
                    VStack(alignment:.leading) {
                        Text(row[0]).bold()
                        if let hint=help[row[0]] { Text(hint).font(.caption).foregroundStyle(.secondary) }
                    }
                    Spacer()
                    Label(row[1],systemImage:issue == nil ? "checkmark.circle":"exclamationmark.triangle.fill")
                        .foregroundStyle(issue == nil ? Color.teal : .orange).multilineTextAlignment(.trailing)
                        .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
                }
            }
        }
    }
}

@MainActor private final class FileCheck: ObservableObject {
    @Published var busy=false
    @Published var result=""
    @Published var failure=""
    func choose() {
        let picker=NSOpenPanel()
        picker.canChooseDirectories=false
        picker.prompt="SHA-256 계산"
        guard picker.runModal() == .OK,let url=picker.url else { return }
        busy=true; result=""; failure=""
        Task {
            defer { busy=false }
            do {
                result=try await Task.detached(priority:.utility) {
                    guard try url.resourceValues(forKeys:[.isRegularFileKey]).isRegularFile == true else {throw CocoaError(.fileReadUnsupportedScheme)}
                    let input=try FileHandle(forReadingFrom:url)
                    defer {try? input.close()}
                    var hash=SHA256()
                    while let chunk=try input.read(upToCount:1024*1024), !chunk.isEmpty { hash.update(data:chunk) }
                    return url.lastPathComponent+"\n"+hash.finalize().map{String(format:"%02x",$0)}.joined()
                }.value
            } catch {failure="일반 파일을 선택하고 읽기 권한을 확인하세요."}
        }
    }
}

struct SecurityUtilities: View {
    @StateObject private var check=FileCheck()
    private let tools=[("LuLu","앱의 외부 연결 제어"),("KnockKnock","자동 실행 항목 조사"),("BlockBlock","새 자동 실행 항목 감시"),("OverSight","카메라·마이크 사용 감지")]
    var body: some View {
        Section("파일 무결성") {
            HStack {
                Button("파일 선택…",systemImage:"doc.badge.magnifyingglass"){check.choose()}.disabled(check.busy)
                if check.busy { ProgressView().controlSize(.small) }
                Text("SHA-256 · 배포처의 값과 비교하세요. 파일을 전송하지 않습니다.").font(.callout).foregroundStyle(.secondary)
            }
            if !check.result.isEmpty { Text(check.result).font(.callout.monospaced()).textSelection(.enabled) }
            if !check.failure.isEmpty { Text(check.failure).foregroundStyle(.orange) }
        }
        Section("추가 보안 도구 · 선택") {
            ForEach(tools,id:\.0) { name,description in
                let folders=[URL(fileURLWithPath:"/Applications"),FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Applications")]
                let app=folders.map{$0.appendingPathComponent(name+".app")}.first{Bundle(url:$0)?.executableURL != nil}
                HStack {
                    VStack(alignment:.leading) {Text(name).bold();Text(description).font(.caption).foregroundStyle(.secondary)}
                    Spacer()
                    if let app {
                        Button("Finder에서 보기"){ NSWorkspace.shared.activateFileViewerSelecting([app]) }
                    } else {
                        Text("설치 미확인").foregroundStyle(.secondary)
                        Link("공식 안내",destination:URL(string:"https://objective-see.org/products/"+name.lowercased()+".html")!)
                    }
                }
            }
            Text("응용 프로그램 폴더의 설치 여부만 확인합니다. 실행·보호 상태를 뜻하지 않습니다.").font(.caption).foregroundStyle(.secondary)
        }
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
    @Published var files:[URL]=[]
    @Published var selected:URL?
    @Published var snapshot=""
    @Published var summary=""
    @Published var saved:URL?
    @Published var error=""
    @Published var busy=false
    private let format:DateFormatter = {
        let date=DateFormatter(); date.locale=Locale(identifier:"en_US_POSIX"); date.dateFormat="yyyy-MM-dd"; return date
    }()
    var text:String { showingMac ? snapshot:summary }
    var valid:Bool { Calendar.current.startOfDay(for:start) <= Calendar.current.startOfDay(for:end) }
    func period(_ count:Int) {
        days=count
        if count>0 { end=Date(); start=Calendar.current.date(byAdding:.day,value:1-count,to:end)! }
        refresh()
    }
    func select(_ file:URL?) {
        selected=file
        snapshot=""
        guard let file else { return }
        do {
            let values=try file.resourceValues(forKeys:[.isRegularFileKey,.isSymbolicLinkKey,.fileSizeKey])
            if values.isRegularFile == true && values.isSymbolicLink != true && (values.fileSize ?? 0)<1048576 {
                snapshot=try String(contentsOf:file,encoding:.utf8)
            }
        } catch { snapshot="" }
    }
    func refresh(export:Bool=false) {
        guard !busy else { return }
        saved=nil; error=""
        guard valid else { summary=""; files=[]; select(nil); return }
        let from=format.string(from:start), through=format.string(from:end)
        busy=true
        if !export { summary="" }
        Task {
            defer { busy=false }
            if !export {
                files=await Task.detached {
                    let folder=FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Library/Logs/dotfiles-security")
                    let low=from.replacingOccurrences(of:"-",with:""), high=through.replacingOccurrences(of:"-",with:"")
                    let urls=(try? FileManager.default.contentsOfDirectory(at:folder,includingPropertiesForKeys:nil)) ?? []
                    return urls.filter { file in
                        let name=file.lastPathComponent
                        let date=String(name.prefix(8))
                        return date>=low && date<=high && name.range(of:"^[0-9]{8}-[0-9]{6}[.][A-Za-z0-9]+[.]md$",options:.regularExpression) != nil
                    }.sorted{$0.lastPathComponent>$1.lastPathComponent}
                }.value
                select(files.first)
            }
            do {
                let report=try await Task.detached {
                    let value=try query("security",[export ? "export":"preview",from,through])
                    return try JSONDecoder().decode(PeriodReport.self,from:Data(value.utf8))
                }.value
                summary=report.markdown
                if let path=report.saved { saved=URL(fileURLWithPath:path) }
            } catch { self.error=error.localizedDescription }
        }
    }
}

struct SecurityReports:View {
    @ObservedObject var model:Model
    @StateObject private var history=ReportBrowser()
    var body: some View {
        Section("점검 기간 · 이 Mac의 날짜 기준") {
            Picker("기간",selection:Binding(get:{history.days},set:history.period)) {
                ForEach([1,7,30],id:\.self) { Text("\($0)일").tag($0) }
                Text("날짜 지정").tag(0)
            }.pickerStyle(.segmented).labelsHidden()
            HStack {
                DatePicker("시작",selection:Binding(get:{history.start},set:{history.start=$0;history.period(0)}),in:...Date(),displayedComponents:.date)
                Spacer()
                DatePicker("종료",selection:Binding(get:{history.end},set:{history.end=$0;history.period(0)}),in:...Date(),displayedComponents:.date)
            }.environment(\.locale,Locale(identifier:"ko_KR")).datePickerStyle(.field)
            if !history.valid { Label("종료일은 시작일과 같거나 늦어야 합니다.",systemImage:"exclamationmark.triangle").foregroundStyle(.orange) }
        }.disabled(history.busy).onAppear { history.refresh() }.onChange(of:model.file) { _,_ in if !history.busy {history.refresh()} }
        Section {
            Picker("보고서 종류",selection:$history.showingMac) {
                Text("공급망·백신 요약").tag(false)
                Text("시스템 기록 \(history.files.count)").tag(true)
            }.pickerStyle(.segmented).labelsHidden()
            if history.busy { ProgressView("보고서 준비 중").controlSize(.small) }
            if history.showingMac {
                if history.files.isEmpty { Text("이 기간에 저장된 시스템 보고서가 없습니다.").foregroundStyle(.secondary) }
                else {
                    Picker("점검 시각",selection:Binding(get:{history.selected},set:history.select)) {
                        ForEach(history.files,id:\.self) { file in
                            let stamp=Array(file.lastPathComponent.prefix(15))
                            Text(String(stamp[0..<4])+"-"+String(stamp[4..<6])+"-"+String(stamp[6..<8])+"  "+String(stamp[9..<11])+":"+String(stamp[11..<13])+":"+String(stamp[13..<15])).tag(Optional(file))
                        }
                    }
                    if history.snapshot.isEmpty {Text("보고서 파일을 읽을 수 없습니다.").foregroundStyle(.orange)}
                }
            } else if !history.error.isEmpty { Text(history.error).foregroundStyle(.orange) }
            if !history.text.isEmpty {
                HStack {
                    Toggle("원문",isOn:$history.raw).toggleStyle(.checkbox)
                    Spacer()
                    if !history.showingMac { Button("요약 저장",systemImage:"square.and.arrow.down"){history.refresh(export:true)}.disabled(history.busy) }
                    if let file=history.showingMac ? history.selected:history.saved {
                        Button("Finder에서 보기",systemImage:"folder"){NSWorkspace.shared.activateFileViewerSelecting([file])}
                    }
                }
            }
        }
        if !history.text.isEmpty {
            if history.raw { Text(verbatim:history.text).font(.callout.monospaced()).textSelection(.enabled) }
            else { ReportDocument(text:history.text) }
        }
    }
}

// Render the app's local Markdown dialect as native controls, without HTML, links or remote images.
struct ReportDocument:View {
    let text:String
    enum Block { case title(String,Int), paragraph(String), row([String],Bool), code(String) }
    static func parse(_ text:String) -> [Block] {
        var result=[Block](), code=[String](), fenced=false, table=false
        for line in text.components(separatedBy:"\n") {
            if line=="~~~" || line=="```" {
                if fenced { result.append(.code(code.joined(separator:"\n"))); code=[] }
                fenced.toggle(); continue
            }
            if fenced {code.append(line);continue}
            if line.hasPrefix("| ") {
                let parts=line.split(separator:"|").map{$0.trimmingCharacters(in:.whitespaces)}
                if parts.first != "---" { result.append(.row(parts,!table)) }
                table=true; continue
            }
            table=false
            if line.isEmpty {continue}
            let hashes=line.prefix{$0=="#"}.count
            if hashes>0 { result.append(.title(String(line.dropFirst(hashes)).trimmingCharacters(in:.whitespaces),hashes)) }
            else { result.append(.paragraph(line)) }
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
            ForEach(blocks.indices,id:\.self) { index in
                switch blocks[index] {
                case let .title(value,level): Text(value).font(level==1 ? .title2.bold():.headline).padding(.top,4)
                case let .code(value): DisclosureGroup("진단 세부 정보") {Text(verbatim:value).font(.callout.monospaced())}
                case let .row(parts,heading):
                    HStack {
                        ForEach(parts.indices,id:\.self) { i in
                            let warn=Self.warning(parts[i])
                            HStack(spacing:5) {
                                if warn { Image(systemName:"exclamationmark.triangle.fill") }
                                Text(verbatim:parts[i]).fontWeight(heading ? .bold:.regular)
                            }.foregroundStyle(warn ? Color.orange : .primary).frame(maxWidth:.infinity,alignment:i==0 ? .leading:.trailing)
                        }
                    }
                case let .paragraph(line):
                    if Self.warning(line) {
                        Label(line.hasPrefix("> ") || line.hasPrefix("- ") ? String(line.dropFirst(2)):line,systemImage:"exclamationmark.triangle.fill").foregroundStyle(.orange)
                    } else if line.hasPrefix("- ") { Text("• "+line.dropFirst(2)) }
                    else { Text(verbatim:line).foregroundStyle(.secondary) }
                }
            }
        }.textSelection(.enabled)
    }
}
