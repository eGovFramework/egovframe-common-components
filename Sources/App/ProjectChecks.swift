import SwiftUI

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
            case "ready": return .green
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
            case 26: return "에이전트 도구"
            case 32: return "JAR 관리"
            case 40: return "추론 엔진"
            case 41: return "모델 관리"
            default: return ""
            }
        }
    }
    struct Command: Decodable, Identifiable {
        let id, kind, command, source, token: String
        let available: Bool
    }
    struct Result: Decodable {
        let status, command: String
        let code: Int
        let seconds: Double
    }
    let stack: [String]
    let rows: [Row]
    let commands: [Command]
    let java: Bool
    let ready, required: Int
}

@MainActor private final class ProjectCheckModel: ObservableObject {
    @Published var report: ProjectInspection?
    @Published var result: ProjectInspection.Result?
    @Published var busy = false
    @Published var error = ""
    @Published var refresh = 0

    func request(_ path: String, approved: ProjectInspection.Command? = nil) {
        guard !busy else { return }
        busy = true
        error = ""
        result = nil
        if approved == nil { report = nil }
        Task {
            defer { busy = false }
            do {
                if let command = approved {
                    result = try await Self.read(["run", path, command.id, "--approve", command.token])
                } else {
                    report = try await Self.read([path])
                    refresh += 1
                }
            } catch { self.error = error.localizedDescription }
        }
    }

    nonisolated private static func read<T: Decodable>(_ arguments: [String]) async throws -> T {
        try await Task.detached {
            try JSONDecoder().decode(T.self,from:queryData("project-check",arguments))
        }.value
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
        ProjectInspectionPanel(path:project.path, tests:true, navigate:navigate).id(project.path)
    }
}

private struct ProjectInspectionPanel: View {
    let path: String
    let tests: Bool
    let navigate: (Int,String?) -> Void
    @StateObject private var model = ProjectCheckModel()
    @ViewState private var approval: ProjectInspection.Command?
    private enum Filter { case all, required, optional }
    @ViewState private var filter = Filter.all

    var body: some View {
        Section(tests ? "빌드·테스트" : "개발환경 체크리스트") {
            HStack {
                if let report = model.report {
                    Text(report.stack.isEmpty ? "기술 스택 미확인" : report.stack.joined(separator:" · ")).font(.headline)
                }
                Spacer()
                if model.busy {
                    ProgressView(model.report == nil ? "환경 점검 중" : "승인한 명령 실행 중").controlSize(.small)
                }
                Button("다시 점검",systemImage:"arrow.clockwise") { model.request(path) }
                    .keyboardShortcut("r").help("프로젝트 환경 다시 점검 (⌘R)").disabled(model.busy)
            }
            if !model.error.isEmpty { Text(model.error).foregroundStyle(.orange).textSelection(.enabled) }
            if let report = model.report {
                if tests {
                    commands(report)
                } else {
                    let remaining = report.required - report.ready
                    let optional = report.rows.filter { !$0.required && $0.needsAttention }.count
                    if report.required > 0 {
                        ProgressView("필수 \(report.ready)/\(report.required) 충족",value:Double(report.ready),total:Double(report.required))
                    } else { Text("필수 선언 없음") }
                    if remaining > 0 {
                        Label("필수 \(remaining)개를 먼저 확인하세요. 미확인은 설치 실패를 뜻하지 않습니다.",systemImage:"exclamationmark.circle")
                            .foregroundStyle(.orange)
                    } else if report.required > 0 {
                        Label("필수 환경이 준비됐습니다.",systemImage:"checkmark.circle").foregroundStyle(.green)
                        Button("빌드·테스트 명령 보기") { navigate(ProjectSection.tests,path) }
                    }
                    Picker("점검 범위",selection:$filter) {
                        Text("전체").tag(Filter.all)
                        Text("필수 확인 \(remaining)").tag(Filter.required)
                        Text("선택 확인 \(optional)").tag(Filter.optional)
                    }.pickerStyle(.segmented).labelsHidden()
                    DisclosureGroup("판정 기준과 개인 정보") {
                        Text("선택 항목은 필수 충족률에 영향을 주지 않습니다. 루트의 선언, Sources 폴더의 소스 종류와 이 Mac의 설치 경로·홈 런타임을 비교하며 실제 빌드는 따로 확인합니다. 환경변수 값과 .env 내용은 표시하지 않으며 서비스에 연결하지 않습니다.")
                    }
                    checklist(report)
                }
            }
        }
        .task { if model.report == nil { model.request(path) } }
        .alert("프로젝트 명령을 실행할까요?", isPresented:Binding(get:{ approval != nil },set:{ if !$0 { approval = nil } }), presenting:approval) { item in
            Button("승인 후 실행",role:.destructive) { model.request(path,approved:item) }
            Button("취소",role:.cancel) {}
        } message: { item in
            Text("\(path)\n\(item.command)\n근거: \(item.source)\n스크립트와 의존성이 사용자 권한으로 실행되어 파일 또는 외부 서비스에 영향을 줄 수 있습니다. 내용을 검토한 신뢰하는 프로젝트에서만 승인하세요. 최대 5분 동안 실행됩니다.")
        }
        if !tests, model.report?.java == true, let page = StudioPage.at(12) {
            StudioPanel(page:page,refresh:model.refresh,initialFolder:path)
        }
    }

    @ViewBuilder private func checklist(_ report: ProjectInspection) -> some View {
        let rows = report.rows.filter { filter == .all || ($0.needsAttention && $0.required == (filter == .required)) }
        if rows.isEmpty {
            if report.rows.isEmpty {
                Label("점검할 환경 선언이 없습니다.",systemImage:"checklist").foregroundStyle(.secondary)
            } else {
                Label("이 범위에 확인할 항목이 없습니다.",systemImage:"checkmark.circle").foregroundStyle(.secondary)
                Button("전체 보기") { filter = .all }
            }
        }
        ForEach(["필수","선택","해당 없음"],id:\.self) { group in
            let indices = rows.indices.filter { index in
                let row = rows[index]
                return (row.state == "na" ? "해당 없음" : (row.required ? "필수" : "선택")) == group
            }
            if !indices.isEmpty {
                Text("\(group) · \(indices.count)").font(.headline)
                ForEach(indices,id:\.self) { index in
                    let row = rows[index]
                    HStack(alignment:.firstTextBaseline) {
                        VStack(alignment:.leading,spacing:3) {
                            Text(row.label).fontWeight(.medium)
                            Text(row.source + " · " + row.detail).font(.caption).foregroundStyle(.secondary)
                                .fixedSize(horizontal:false,vertical:true)
                        }.textSelection(.enabled)
                        Spacer()
                        Text(row.status).foregroundStyle(row.color).fixedSize()
                        if row.needsAttention && !row.destination.isEmpty {
                            Button(row.destination) { navigate(row.route == 10 ? 3 : row.route,path) }
                                .controlSize(.small).fixedSize().accessibilityLabel(row.label+" · "+row.destination)
                        }
                    }
                    if row.needsAttention {
                        DisclosureGroup("\(row.label) 확인 방법") {
                            Text(row.guidance).font(.callout).textSelection(.enabled).fixedSize(horizontal:false,vertical:true)
                        }
                    }
                }
            }
        }
    }

    @ViewBuilder private func commands(_ report: ProjectInspection) -> some View {
        Text("선언에서 찾은 명령만 표시합니다. 승인 전에는 실행하지 않습니다. 비밀값 보호를 위해 출력은 수집하지 않고 종료 코드와 소요 시간만 표시합니다.")
            .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
        if report.commands.isEmpty {
            Label("지원하는 빌드·테스트 명령을 찾지 못했습니다.",systemImage:"terminal").foregroundStyle(.secondary)
        }
        if let result = model.result {
            Text("\(result.command) · \(result.status) · 종료 코드 \(result.code) · \(result.seconds.formatted())초")
                .foregroundStyle(result.status == "성공" ? Color.green : Color.orange).textSelection(.enabled)
            if result.status != "성공" {
                Text("명령을 자동으로 다시 실행하지 않습니다. 프로젝트의 개발 터미널에서 위 명령과 실행 환경을 확인하세요.")
                Button("개발 터미널 열기") { navigate(16,path) }
            }
        }
        ForEach(report.commands) { item in
            HStack {
                VStack(alignment:.leading) {
                    Text(item.command).font(.system(.body,design:.monospaced)).textSelection(.enabled)
                    Text(item.kind + " · " + item.source).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                if item.available {
                    Button("실행 검토…") { approval = item }.disabled(model.busy)
                        .fixedSize().accessibilityLabel(item.command+" 실행 검토")
                } else { Text("실행 도구 확인 필요").foregroundStyle(.orange) }
            }
        }
        LabeledContent("개발 도구") {
            Menu("도구 열기") {
                Button("런타임 관리") { navigate(11,path) }
                Button("패키지 관리") { navigate(3,path) }
                Button("개발 터미널") { navigate(16,path) }
            }.fixedSize().disabled(model.busy)
        }
    }
}
