import AppKit
import SwiftUI

struct ProjectIntegrity: View {
    let project: Inventory.Project
    let navigate: (Int,String?) -> Void

    var body: some View {
        IntegrityInspector(project:project,navigate:navigate).id(project.id)
    }
}

private struct IntegrityReport: Decodable {
    struct Row: Decodable, Identifiable {
        let path, status: String
        let actual, expected: String?
        var id: String { path }
        var display: String {
            path.replacingOccurrences(of:"\\",with:"\\\\").replacingOccurrences(of:"\n",with:"\\n")
                .replacingOccurrences(of:"\r",with:"\\r").replacingOccurrences(of:"\t",with:"\\t")
        }
    }
    let folder: Bool
    let skipped: Int
    let rows: [Row]
    let text: String
}

@MainActor private final class IntegrityCheck: ObservableObject {
    @Published var policy = false
    @Published var target: URL?
    @Published var reference: URL?
    @Published var expected = ""
    @Published var report: IntegrityReport?
    @Published var busy = false
    @Published var error = ""
    @Published var notice = ""
    @Published var filter = "전체"
    @Published var search = ""
    private(set) var counts = [String:Int]()
    private(set) var folder = false

    func choose(folder: Bool, start: URL?) {
        let picker = NSOpenPanel()
        picker.directoryURL = start
        picker.canChooseDirectories = folder
        picker.canChooseFiles = !folder
        picker.resolvesAliases = false
        picker.prompt = "SHA-256 계산"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        select(url,folder:folder)
    }

    func select(_ url: URL, folder: Bool) {
        target = url
        self.folder = folder
        expected = ""
        run()
    }

    func compare() {
        let picker = NSOpenPanel()
        picker.directoryURL = folder ? target : target?.deletingLastPathComponent()
        picker.resolvesAliases = false
        picker.prompt = "목록과 비교"
        guard picker.runModal() == .OK, let url = picker.url else { return }
        expected = ""
        run(reference:url)
    }

    func run(reference: URL? = nil, hash: Bool = false) {
        guard let target else { return }
        self.reference = reference
        var args = [folder || reference != nil ? "scan" : "file",target.path]
        if let reference { args.append(reference.path) }
        if hash { args.append(expected.trimmingCharacters(in:.whitespacesAndNewlines)) }
        busy = true; error = ""; notice = ""; filter = "전체"; search = ""; report = nil
        Task {
            defer { busy = false }
            do {
                let (result,totals) = try await Task.detached(priority:.utility) { [args] in
                    let result = try JSONDecoder().decode(IntegrityReport.self,from:queryData("integrity",args))
                    let totals = result.rows.reduce(into:[String:Int]()) { $0[$1.status,default:0] += 1 }
                    return (result,totals)
                }.value
                counts = totals
                report = result
            } catch { self.error = error.localizedDescription }
        }
    }

    func copy(_ text: String) {
        let board = NSPasteboard.general
        board.clearContents()
        notice = board.setString(text,forType:.string) ? "클립보드에 복사했습니다." : "복사하지 못했습니다."
    }

    func save(_ text: String) {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = "SHA256SUMS.txt"
        panel.directoryURL = target?.deletingLastPathComponent()
        panel.message = "기존 파일과 다른 이름으로 저장하세요. 검사 폴더 밖에 저장하는 것을 권장합니다."
        guard panel.runModal() == .OK, let url = panel.url else { return }
        busy = true; error = ""; notice = ""
        Task {
            defer { busy = false }
            do {
                _ = try await Task.detached(priority:.utility) {
                    try query("integrity",["save",url.path],input:text)
                }.value
                notice = "저장 완료 · " + url.path
            } catch { self.error = error.localizedDescription }
        }
    }
}

struct IntegrityInspector: View {
    var project: Inventory.Project? = nil
    var navigate: ((Int,String?) -> Void)? = nil
    @StateObject private var check = IntegrityCheck()

    var body: some View {
        if project != nil {
            Section {
                Picker("파일 무결성", selection:$check.policy) {
                    Text("SHA-256 검사").tag(false)
                    Text("반입 정책 · JSON").tag(true)
                }.pickerStyle(.segmented).labelsHidden()
            }
        }
        if check.policy {
            StudioPanel(page:StudioPage.at(22)!,refresh:0,initialFolder:nil,openReports:{ navigate?(4,nil) })
        } else {
            inspector
        }
    }

    @ViewBuilder private var inspector: some View {
        Section {
            HStack {
                WBSectionTitle(project == nil ? "파일 무결성 · SHA-256" : "검사 대상", symbol: "doc.text.magnifyingglass")
                Spacer()
                if check.busy { ProgressView().controlSize(.small).accessibilityLabel("처리 중") }
                WBBadge("로컬 처리",symbol:"lock",tint:.indigo)
            }
            ViewThatFits(in:.horizontal) {
                HStack { targetButtons }
                VStack(alignment:.leading,spacing:8) { targetButtons }
            }
            WBNotice(project == nil ? "파일을 전송하지 않습니다. 계산 후 배포처에서 받은 SHA-256과 비교하세요." : "하위 폴더와 숨김 파일까지 검사합니다. 심볼릭 링크와 일반 파일이 아닌 항목은 제외합니다.")
            if let target = check.target {
                LabeledContent("대상",value:target.path).textSelection(.enabled)
                if let reference = check.reference {
                    LabeledContent("기준 목록",value:reference.path).textSelection(.enabled)
                }
                if !check.folder {
                    HStack {
                        TextField("배포처 SHA-256 · 64자리",text:$check.expected)
                            .textFieldStyle(.roundedBorder).font(.callout.monospaced())
                            .onSubmit { if !check.expected.isEmpty && !check.busy { check.run(hash:true) } }
                        Button("해시 비교") { check.run(hash:true) }.disabled(check.expected.isEmpty)
                            .buttonStyle(.borderedProminent)
                    }
                }
                HStack {
                    if project != nil {
                        Button("기존 목록 불러와 비교…") { check.compare() }
                            .help("신뢰할 수 있는 SHA256SUMS.txt를 선택하세요.")
                    }
                    if let reference = check.reference { Button("다시 비교") { check.run(reference:reference) } }
                    Button("다시 계산") { check.run() }
                }
            }
            if !check.error.isEmpty {
                WBNotice(check.error,symbol:"exclamationmark.triangle",tint:.orange).textSelection(.enabled)
            }
            if !check.notice.isEmpty { WBNotice(check.notice).textSelection(.enabled) }
        }.disabled(check.busy)
        if let report = check.report {
            Section {
                verification(report)
                if report.skipped > 0 {
                    WBNotice("링크 등 제외 \(report.skipped)개 · 제외 항목은 검증되지 않았습니다.",symbol:"exclamationmark.triangle",tint:.orange)
                }
                if report.folder {
                    comparison(report)
                } else if let row = report.rows.first, let digest = row.actual {
                    hash("현재 SHA-256", digest)
                    if let expected = row.expected { hash("비교에 사용한 기준", expected) }
                    Button("해시 복사",systemImage:"doc.on.doc") { check.copy(digest) }
                }
            }.disabled(check.busy)
            if !report.text.isEmpty {
                Section {
                    HStack {
                        Button("현재 목록 전체 복사") { check.copy(report.text) }
                        Button("TXT 내보내기…",systemImage:"square.and.arrow.up") { check.save(report.text) }
                    }
                    WBNotice("현재 파일 기준 · 필터와 무관하게 누락 항목은 제외합니다. 검사 폴더(단일 파일은 상위 폴더)에서 아래 명령으로 검증하세요.")
                    Text(verbatim:"shasum -a 256 -c 목록경로").font(.callout.monospaced()).textSelection(.enabled)
                }.disabled(check.busy)
            }
        }
    }

    @ViewBuilder private var targetButtons: some View {
        Button("파일 선택…",systemImage:"doc") { check.choose(folder:false,start:project?.url) }
        if let project {
            Button("폴더 선택…",systemImage:"folder") { check.choose(folder:true,start:project.url) }
            Button("현재 프로젝트 검사") { check.select(project.url,folder:true) }
        }
    }

    private func hash(_ title:String, _ value:String) -> some View {
        VStack(alignment:.leading,spacing:4) {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(verbatim:value).font(.callout.monospaced()).textSelection(.enabled)
                .fixedSize(horizontal:false,vertical:true)
        }
    }

    @ViewBuilder private func verification(_ report: IntegrityReport) -> some View {
        let matched = check.counts["정상",default:0]
        let differences = check.counts["변경",default:0] + check.counts["누락",default:0] + check.counts["추가",default:0]
        if differences > 0 {
            WBSectionTitle("기준 불일치 \(differences)개 · 일치 \(matched)개",symbol:"exclamationmark.triangle",tint:.orange)
            WBNotice("변경·누락·추가 항목과 기준의 출처를 확인한 뒤 사용하세요.")
        } else if matched > 0 {
            WBSectionTitle("기준과 일치 \(matched)개",symbol:"checkmark.circle",tint:.teal)
        } else if report.rows.isEmpty {
            WBNotice("검사할 일반 파일이 없습니다.")
        } else {
            WBSectionTitle("계산 완료 \(report.rows.count)개 · 비교 전",symbol:"number")
            WBNotice(report.folder ? "신뢰할 수 있는 SHA256SUMS.txt를 불러와 비교하세요." : "신뢰할 수 있는 배포처의 해시와 비교해야 일치 여부를 알 수 있습니다.")
        }
    }

    @ViewBuilder private func comparison(_ report: IntegrityReport) -> some View {
        if check.reference != nil {
            Picker("상태",selection:$check.filter) {
                Text("전체 \(report.rows.count)").tag("전체")
                ForEach(["정상","변경","누락","추가"],id:\.self) { status in
                    Text("\(status) \(check.counts[status,default:0])").tag(status)
                }
            }.pickerStyle(.segmented).labelsHidden()
        }
        if !report.rows.isEmpty {
            ProjectSearchField(prompt:"상대경로 검색", text:$check.search)
        }
        let query = check.search.trimmingCharacters(in:.whitespacesAndNewlines)
        let rows = check.filter == "전체" && query.isEmpty ? report.rows : report.rows.filter {
            (check.filter == "전체" || $0.status == check.filter) && (query.isEmpty || $0.path.localizedCaseInsensitiveContains(query))
        }
        if rows.isEmpty {
            if !report.rows.isEmpty {
                HStack {
                    Text("표시할 파일이 없습니다.").foregroundStyle(.secondary)
                    Spacer()
                    Button("필터 초기화") { check.search = ""; check.filter = "전체" }
                }
            }
        } else {
            Table(rows) {
                TableColumn("상태") { row in
                    Text(row.status).foregroundStyle(row.status == "정상" ? Color.teal : row.status == "계산" ? .secondary : .orange)
                }.width(50)
                TableColumn("상대경로") { row in
                    Text(row.display).lineLimit(1).truncationMode(.middle).help(row.display).textSelection(.enabled)
                }.width(min:110,ideal:240)
                TableColumn("현재 SHA-256") { row in digestCell(row.actual) }.width(min:105,ideal:200)
                TableColumn("기준 SHA-256") { row in digestCell(row.expected) }.width(min:105,ideal:200)
            }.frame(height:260).accessibilityLabel("SHA-256 결과 \(rows.count)개")
        }
    }

    private func digestCell(_ digest: String?) -> some View {
        Text(digest ?? "—").font(.caption.monospaced()).lineLimit(1).truncationMode(.middle)
            .help(digest ?? "—").textSelection(.enabled)
            .contextMenu { if let digest { Button("해시 복사") { check.copy(digest) } } }
    }
}
