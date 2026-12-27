import SwiftUI

extension ProjectCommandResult {
    static let failedExit: Int32 = 2
    var succeeded: Bool { status == "성공" && code == 0 }
}

private struct ProjectInspection: Decodable {
    struct Row: Decodable {
        let label, source, detail, state: String
        let required: Bool
        let route: Int
        var status: String {
            switch state {
            case "ready": return "충족"
            case "different": return "버전 불일치"
            case "missing": return "미설치"
            case "configure": return "설정 필요"
            case "na": return "해당 없음"
            default: return "미확인"
            }
        }
        var color: Color {
            switch state {
            case "ready": return .teal
            case "different", "missing", "configure": return required ? .orange : .secondary
            default: return .secondary
            }
        }
        var needsAttention: Bool { state != "ready" && state != "na" }
        var guidance: String {
            switch label {
            case "Swift", "Clang", "Make", "Xcode · macOS SDK":
                if source.hasSuffix(".xcodeproj") {
                    return "Xcode 설정 → Locations에서 사용할 Xcode를 선택한 뒤 다시 점검하세요."
                }
                return "터미널에서 xcode-select -p와 xcrun --show-sdk-path를 확인하세요. 도구가 없을 때만 xcode-select --install을 실행하세요."
            case "가상환경":
                return "프로젝트별로 패키지를 분리하려면 루트에서 uv venv를 실행하세요. 별도 환경을 쓰면 생략해도 됩니다."
            case "CI/CD":
                return "팀에서 자동 검사가 필요할 때만 워크플로를 추가하세요. 외부 CI의 실행 여부는 여기에서 확인하지 않습니다."
            case "작업 지침":
                return "빌드 방법과 주의사항을 루트의 AGENTS.md에 적으면 협업할 때 참고할 수 있습니다."
            default:
                switch state {
                case "different": return "요구 버전과 현재 버전을 비교하고, 전역 설정보다 이 프로젝트의 버전을 먼저 조정하세요."
                case "missing": return "이미 설치했다면 실행 경로를 확인하세요. 설치하거나 경로를 변경한 뒤 다시 점검하세요."
                case "unknown": return "자동으로 판정하지 못했습니다. 선언과 실제 환경을 확인한 뒤 필요한 경우에만 변경하세요."
                default: return "위 파일의 설정을 확인한 뒤 다시 점검하세요."
                }
            }
        }
        var destination: String {
            switch route {
            case 3,10: return "패키지 관리"
            case 11: return "런타임 관리"
            case 13: return "DB 관리"
            case 14: return "컨테이너 관리"
            case 16: return "개발 터미널"
            case 26: return "토큰 최적화"
            case 32: return "실행환경 · eGovFrame JAR"
            case 40: return "원격 · 추론 엔진"
            case 41: return "원격 · LLM 모델"
            default: return ""
            }
        }
    }
    struct Command: Decodable, Identifiable {
        let id, kind, command, source, token: String
        let available: Bool
    }
    let stack: [String]
    let rows: [Row]
    let commands: [Command]
    let commandBlock: String?
    let java: Bool
    let ready, required: Int
}

@MainActor private final class ProjectCheckModel: ObservableObject {
    @Published var report: ProjectInspection?
    @Published var busy = false
    @Published var error = ""
    @Published var refresh = 0

    func request(_ path: String) {
        guard !busy else { return }
        busy = true
        error = ""
        Task {
            defer { busy = false }
            do {
                report = try await Task.detached {
                    try JSONDecoder().decode(ProjectInspection.self,from:queryData("project-check",[path]))
                }.value
                refresh += 1
            } catch {
                report = nil
                self.error = error.localizedDescription
            }
        }
    }
}

struct ProjectChecks: View {
    let project: Inventory.Project
    let navigate: (Int,String?) -> Void
    var body: some View {
        ProjectInspectionPanel(path:project.path, tests:false, navigate:navigate).id(project.path)
    }
}

struct ProjectTests: View {
    let project: Inventory.Project
    let navigate: (Int,String?) -> Void
    var body: some View {
        Section {
            Button("이 프로젝트의 Python 작업표 열기", systemImage: "checklist") {
                openWindow(id: "project-sheet")
                sheet.inventory(project.path)
            }.disabled(sheet.submitting)
        }
        ProjectInspectionPanel(path:project.path, tests:true, navigate:navigate).id(project.path)
    }
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var sheet: ProjectSheetModel
}

private struct ProjectInspectionPanel: View {
    let path: String
    let tests: Bool
    let navigate: (Int,String?) -> Void
    @StateObject private var model = ProjectCheckModel()
    @ObservedObject private var runs = ProjectRuns.shared
    private var running: Bool { runs.latest(path)?.running == true }
    @ViewState private var approval: ProjectInspection.Command?
    private enum Filter { case all, required, optional }
    @ViewState private var filter = Filter.all

    var body: some View {
        Section {
            HStack(spacing: 12) {
                if model.busy && model.report == nil && runs.latest(path) == nil {
                    WBLoading("환경 점검 중…")
                } else if model.busy {
                    WBInlineProgress("환경 갱신 중…")
                } else if let report = model.report {
                    WBIcon(tests ? "hammer" : "checklist")
                    VStack(alignment: .leading, spacing: 4) {
                        Text(tests ? "빌드·테스트 명령 \(report.commands.count)개" : "개발 환경 점검").font(.headline)
                        Text(report.stack.isEmpty ? "기술 스택 미확인" : report.stack.joined(separator:" · "))
                            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    }
                }
                Spacer(minLength: 0)
                Button("다시 점검",systemImage:"arrow.clockwise") { model.request(path) }
                    .keyboardShortcut("r").help("프로젝트 환경 다시 점검 (⌘R)").disabled(model.busy).fixedSize()
            }
            if !model.error.isEmpty {
                WBNotice(model.error,symbol:"exclamationmark.triangle",tint:.orange).textSelection(.enabled)
                Button("프로젝트 목록으로 돌아가기") { navigate(18,nil) }
            }
            if let report = model.report {
                if tests {
                    WBNotice("점검한 소스나 테스트가 바뀌면 다시 승인해야 합니다. 출력은 수집하지 않고 종료 코드와 소요 시간만 표시합니다.",symbol:"lock")
                } else {
                    readiness(report)
                }
            }
        }
        .task { if model.report == nil { model.request(path) } }
        .alert("프로젝트 명령을 실행할까요?", isPresented:Binding(get:{ approval != nil },set:{ if !$0 { approval = nil } }), presenting:approval) { item in
            Button("승인 후 실행",role:.destructive) {
                let args = ["run",path,item.id,"--approve",item.token]
                runs.start(path,command:item.command) {
                    try JSONDecoder().decode(ProjectCommandResult.self,from:queryData("project-check",args))
                }
            }.disabled(running || model.busy)
            Button("취소",role:.cancel) {}
        } message: { item in
            Text("\(path)\n\(item.command)\n근거: \(item.source)\n스크립트와 의존성이 사용자 권한으로 실행되어 파일 또는 외부 서비스에 영향을 줄 수 있습니다. 내용을 검토한 신뢰하는 프로젝트에서만 승인하세요. 최대 5분 동안 실행됩니다.")
        }
        if tests, let run = runs.latest(path) {
            execution(run)
        }
        if let report = model.report {
            if tests {
                commands(report)
            } else {
                checklist(report)
            }
        }
        if !tests, model.report?.java == true, let page = StudioPage.at(12) {
            StudioPanel(page:page,refresh:model.refresh,initialFolder:path)
        }
    }

    @ViewBuilder private func readiness(_ report: ProjectInspection) -> some View {
        let remaining = report.required - report.ready
        let optional = report.rows.lazy.filter { !$0.required && $0.needsAttention }.count
        if report.required > 0 {
            VStack(alignment:.leading,spacing:8) {
                ProgressView("필수 \(report.ready)/\(report.required) 충족",value:Double(report.ready),total:Double(report.required))
                    .tint(remaining > 0 ? Color.orange : Color.teal)
                if remaining > 0 {
                    WBNotice("필수 \(remaining)개를 먼저 확인하세요. 미확인은 설치 실패를 뜻하지 않습니다.",symbol:"exclamationmark.circle",tint:.orange)
                } else {
                    HStack {
                        WBNotice("필수 환경이 준비됐습니다.",symbol:"checkmark.circle",tint:.teal)
                        Spacer()
                        Button("빌드·테스트 명령 보기") { navigate(ProjectSection.tests,path) }.fixedSize()
                    }
                }
            }.padding(.vertical,4)
        } else {
            WBNotice("필수 선언 없음",symbol:"checklist")
        }
        DisclosureGroup("판정 기준과 개인 정보") {
            Text("선택 항목은 필수 충족률에 영향을 주지 않습니다. 루트의 선언, Sources 폴더의 소스 종류와 이 Mac의 설치 경로·홈 런타임을 비교하며 실제 빌드는 따로 확인합니다. 환경변수 값과 .env 내용은 표시하지 않으며 서비스에 연결하지 않습니다.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        }
        Picker("점검 범위",selection:$filter) {
            Text("전체 \(report.rows.count)").tag(Filter.all)
            Text("필수 확인 \(remaining)").tag(Filter.required)
            Text("선택 확인 \(optional)").tag(Filter.optional)
        }.pickerStyle(.segmented).labelsHidden()
    }

    @ViewBuilder private func checklist(_ report: ProjectInspection) -> some View {
        let rows = report.rows
        let visible = rows.indices.lazy.filter { index in
            let row = rows[index]
            return filter == .all || (row.needsAttention && row.required == (filter == .required))
        }
        let groups = Dictionary(grouping:visible) { index in
            let row = rows[index]
            return row.state == "na" ? "해당 없음" : (row.required ? "필수" : "선택")
        }
        if rows.isEmpty {
            Section { WBNotice("점검할 환경 선언이 없습니다.",symbol:"checklist") }
        } else if groups.isEmpty {
            Section {
                HStack {
                    WBNotice("이 범위에 확인할 항목이 없습니다.",symbol:"checkmark.circle")
                    Spacer()
                    Button("전체 보기") { filter = .all }
                }
            }
        } else {
            ForEach(["필수","선택","해당 없음"],id:\.self) { group in
                if let indices = groups[group] {
                    Section {
                        ForEach(indices,id:\.self) { index in
                            checkRow(rows[index])
                        }
                    } header:{
                        WBSectionTitle("\(group) · \(indices.count)",symbol:group == "필수" ? "checklist" : "list.bullet")
                    }
                }
            }
        }
    }

    private func checkRow(_ row: ProjectInspection.Row) -> some View {
        VStack(alignment:.leading,spacing:8) {
            HStack(alignment:.firstTextBaseline,spacing:12) {
                Text(row.label).fontWeight(.semibold).textSelection(.enabled)
                Spacer(minLength:0)
                Label(row.status,systemImage:row.needsAttention ? "exclamationmark.circle" : row.state == "ready" ? "checkmark.circle" : "minus.circle")
                    .font(.callout).foregroundStyle(row.color).fixedSize()
                if row.needsAttention && !row.destination.isEmpty {
                    Button(row.destination) { navigate(row.route == 10 ? 3 : row.route,path) }
                        .controlSize(.small).fixedSize().accessibilityLabel(row.label+" · "+row.destination)
                }
            }
            Text(row.source + " · " + row.detail).font(.callout).foregroundStyle(.secondary)
                .fixedSize(horizontal:false,vertical:true).textSelection(.enabled)
            if row.needsAttention {
                DisclosureGroup("확인 방법") {
                    Text(row.guidance).font(.callout).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                }.accessibilityLabel(row.label+" 확인 방법")
            }
        }.padding(.vertical,4)
    }

    @ViewBuilder private func execution(_ run: ProjectRuns.Run) -> some View {
        Section(run.running ? "실행 중" : "최근 실행 결과") {
            Text(verbatim:run.command).font(.body.monospaced()).textSelection(.enabled)
            switch run.outcome {
            case nil:
                HStack {
                    WBInlineProgress("명령 실행 중")
                    Spacer()
                    Text(run.started,style:.timer).monospacedDigit()
                }
                WBNotice("화면을 옮겨도 실행됩니다. 작업 목록(⇧⌘J)에서 진행 상황을 확인하세요.")
            case .failure(let error):
                SecurityWarning(error.localizedDescription)
                Button("선언 및 실행 도구 다시 확인") { model.request(path) }.disabled(model.busy)
            case .success(let result):
                let success = result.succeeded
                HStack {
                    WBBadge(result.status,symbol:success ? "checkmark.circle" : "exclamationmark.triangle",tint:success ? .teal : .orange)
                    Text("종료 코드 \(result.code) · \(result.seconds.formatted())초").monospacedDigit()
                }
                if !success {
                    WBNotice("명령을 자동으로 다시 실행하지 않습니다. 프로젝트의 개발 터미널에서 위 명령과 실행 환경을 확인하세요.",symbol:"terminal",tint:.orange)
                    Button("개발 터미널 열기") { navigate(16,path) }
                }
            }
        }
    }

    @ViewBuilder private func commands(_ report: ProjectInspection) -> some View {
        Section {
            if let reason = report.commandBlock {
                SecurityWarning(reason)
            } else if report.commands.isEmpty {
                WBNotice("지원하는 빌드·테스트 명령을 찾지 못했습니다.",symbol:"terminal")
            }
            ForEach(report.commands) { item in
                HStack(spacing:12) {
                    VStack(alignment:.leading,spacing:4) {
                        Text(verbatim:item.command).font(.body.monospaced()).fixedSize(horizontal:false,vertical:true)
                        Text(item.kind + " · " + item.source).font(.callout).foregroundStyle(.secondary)
                    }.textSelection(.enabled)
                    Spacer(minLength:0)
                    if item.available {
                        Button("실행 검토…") { approval = item }.disabled(model.busy || running)
                            .fixedSize().accessibilityLabel(item.command+" 실행 검토")
                    } else {
                        Button("실행 도구 확인") { navigate(12,path) }.disabled(model.busy)
                            .fixedSize().accessibilityLabel(item.command+" 실행 도구 확인")
                    }
                }.padding(.vertical,4)
            }
        } header:{
            WBSectionTitle("명령 및 근거 파일",symbol:"terminal")
        }
        Section("개발 도구") {
            HStack(spacing:16) {
                Button("런타임 관리") { navigate(11,path) }
                Button("패키지 관리") { navigate(3,path) }
                Button("개발 터미널") { navigate(16,path) }
            }.buttonStyle(.borderless).disabled(model.busy)
        }
    }
}
