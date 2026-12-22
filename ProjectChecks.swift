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
            try JSONDecoder().decode(T.self,from:Data(query("project-check",arguments).utf8))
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
    @ViewState private var issuesOnly = false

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
                    if report.required > 0 {
                        ProgressView("필수 \(report.ready)/\(report.required) 충족",value:Double(report.ready),total:Double(report.required))
                    } else { Text("필수 선언 없음") }
                    Text("루트의 선언과 이 Mac의 설치 경로·홈 런타임을 비교합니다. 환경변수 값과 .env 내용은 표시하지 않으며 서비스에 연결하지 않습니다.")
                        .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal:false,vertical:true)
                    Toggle("미설치·불일치·설정 필요·미확인만",isOn:$issuesOnly)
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
        let rows = report.rows.filter { !issuesOnly || ($0.state != "ready" && $0.state != "na") }
        if rows.isEmpty {
            if report.rows.isEmpty {
                Label("점검할 환경 선언이 없습니다.",systemImage:"checklist").foregroundStyle(.secondary)
            } else {
                Label("확인이 필요한 항목이 없습니다.",systemImage:"checkmark.circle").foregroundStyle(.secondary)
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
                        if !row.destination.isEmpty {
                            Button(row.destination) { navigate(row.route == 10 ? 3:row.route,path) }
                                .controlSize(.small).fixedSize().accessibilityLabel(row.label+" · "+row.destination)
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
                .foregroundStyle(result.code == 0 ? Color.green : Color.orange).textSelection(.enabled)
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
