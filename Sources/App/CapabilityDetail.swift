import SwiftUI

struct CapabilityDetail: View {
    struct Skill: Decodable {
        let fields: [String: String]
        let scripts: [String]
        let revision: String
    }

    let item: CapabilityPanel.Item
    let args: [String]
    @Binding var publicOnly: Bool
    @Binding var history: CapabilityHistory
    @Environment(\.dismiss) private var dismiss
    @ViewState private var skill: Skill?
    @ViewState private var issue = ""
    @ViewState private var approval = false
    @ViewState private var reading: UUID?
    @ViewState private var session = CapabilitySession.omp
    @ViewState private var report = ""
    @ViewState private var observations = [CapabilitySession: CapabilityObservation]()
    @ViewState private var search = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(verbatim: item.name).font(.title2.bold())
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("\(item.scope) · \(item.source) · \(item.state)").foregroundStyle(.secondary)
            if !issue.isEmpty { SecurityWarning(issue) }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    if item.kind == "스킬" { skillDetails } else { serverDetails }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }.padding().frame(width: 690, height: 470)
        .task {
            guard item.kind == "스킬" else { return }
            do {
                let arguments = ["--skill", item.id] + args
                skill = try await Task.detached(priority: .utility) {
                    try JSONDecoder().decode(Skill.self, from: queryData("capabilities", arguments))
                }.value
            } catch { issue = capabilityIssue(error, fallback: "스킬 파일과 판본을 다시 확인하세요.") }
        }
        .task(id: reading) {
            guard let reading else { return }
            await discover(reading)
        }
    }

    @ViewBuilder private var skillDetails: some View {
        Text("발견 경로 · \((item.aliases ?? []).joined(separator: ", "))")
        Text("본문과 실행 파일은 표시하지 않습니다. 단순 선언만 읽으며 설치 여부·실제 선택은 미확인입니다. allowed-tools는 승인이 아닙니다.")
            .foregroundStyle(.secondary)
        if let skill {
            Text("파일 판본 · \(skill.revision.prefix(12))").font(.caption)
            ForEach(["description", "compatibility", "packages", "mcp", "allowed-tools"], id: \.self) { key in
                LabeledContent(key) { Text(verbatim: skill.fields[key].flatMap { $0.isEmpty ? nil : $0 } ?? "미확인") }
            }
            Text("스크립트 후보 · 루트 및 scripts 각 128항목 이내")
            Text(verbatim: skill.scripts.isEmpty ? "발견되지 않음" : skill.scripts.joined(separator: ", "))
        } else if issue.isEmpty { WBLoading("선언 확인 중…") }
    }

    @ViewBuilder private var serverDetails: some View {
        Text("이 Mac · \(item.transport ?? "미확인") · \(item.reason ?? "상태 미확인") · 원본 설정은 변경하지 않습니다.")
        Toggle("공개 전용 모델로 비교", isOn: $publicOnly).onChange(of: publicOnly) {
            reading = nil; report = ""; observations.removeAll(); search = ""; issue = ""
        }
        if publicOnly {
            Text("사설 자료·Vault 검색·화면·공유 메모리 접근 차단 기준 · 목록을 재사용하지 않습니다. 실제 클라이언트의 권한은 별도로 확인하세요.")
        } else {
            if let endpoint = item.endpoint {
                HStack {
                    Text(verbatim: endpoint)
                    Spacer()
                    if reading != nil {
                        ProgressView().controlSize(.small)
                        Button("조회 취소") { reading = nil; issue = "취소됨 · 이전 전체 목록은 참고용입니다." }
                    } else {
                        Button("연결 확인…") { approval = true }
                            .confirmationDialog("선택한 연결만 조회할까요?", isPresented: $approval) {
                                Button("한 번 승인") { issue = ""; reading = UUID() }
                            } message: {
                                Text("\(item.name) · \(endpoint)\n실행 중인 로컬 서버 · 버전 미확인. 앱 이름·판본과 목록 커서만 전송합니다. 로그인·파일 전송·도구 실행 없음. 서버 자체의 동작은 통제할 수 없습니다.")
                            }
                    }
                }
            } else {
                Text("표시만 가능 · 활성 사용자 설정의 인증 없는 http://127.0.0.1:포트/mcp 연결만 직접 확인합니다. 프로젝트 선언·stdio는 실행하지 않습니다.")
                    .foregroundStyle(.secondary)
            }
            comparison
            inventory
        }
    }

    @ViewBuilder private var comparison: some View {
        DisclosureGroup("세션별 실제 노출 비교 · 상태 출력 가져오기") {
            VStack(alignment: .leading, spacing: 8) {
                Text("각 OMP 세션에서 o2ctl mcp status의 해당 서버 출력만 붙여 넣으세요. 이 창에서만 이름과 상태를 비교하며 접근 권한을 부여하지 않습니다.")
                Picker("세션", selection: $session) {
                    ForEach(CapabilitySession.allCases, id: \.self) { Text($0.rawValue) }
                }.onChange(of: session) { report = "" }
                TextEditor(text: $report).font(.caption.monospaced()).frame(height: 62)
                Button("선택 세션에 반영") {
                    if let snapshot = CapabilityObservation(report, server: item.name) {
                        observations[session] = snapshot; issue = ""
                    } else { issue = "서버명과 상태 출력 형식을 확인하세요." }
                    report = ""
                }
                ForEach(CapabilitySession.allCases, id: \.self) { key in
                    Text("\(key.rawValue) · \(key.loading)").bold()
                    if let snapshot = observations[key] {
                        Text(snapshot.connected ? "노출 \(snapshot.names.count)개 · \(snapshot.observed.formatted())" : "연결되지 않음")
                        Text(verbatim: snapshot.names.joined(separator: ", "))
                    } else { Text("실제 노출 미확인").foregroundStyle(.secondary) }
                }
            }.font(.caption)
        }
    }

    @ViewBuilder private var inventory: some View {
        Divider()
        let latest = history.latest
        let count = latest?.status == "complete" ? String(latest?.tools.count ?? 0) : "미확인"
        Text("마지막 실제 전체 수 \(count) · 이 창의 전체 캐시 \(history.cached.map { String($0.tools.count) } ?? "없음")")
        if let date = history.observed { Text("전체 확인 \(date.formatted()) · 현재 권한과 다를 수 있음").font(.caption) }
        if let latest {
            Text("\(latest.pages)페이지 · 서버 \(latest.version.isEmpty ? "미확인" : latest.version) · MCP \(latest.protocol)")
            if !latest.reason.isEmpty { SecurityWarning(latest.reason) }
            if !history.removed.isEmpty { Text("사라짐 · \(history.removed.joined(separator: ", "))") }
            Text("실행 불가 · 위험 태그는 이름과 서버 힌트에서 추정합니다. 파일 범위·외부 전송·변경 가능성은 미확인입니다.").font(.caption)
            TextField("도구 이름·설명·입력·위험 태그", text: $search)
            if latest.status == "partial" {
                Text("일부 결과 · \(latest.tools.count)개")
                toolList(latest.tools)
            }
            if let cached = history.cached {
                if latest.status != "complete" { Text("이전 전체 목록 · 오래된 캐시") }
                toolList(cached.tools)
            }
        }
    }

    private func toolList(_ tools: [CapabilityTool]) -> some View {
        let found = tools.filter { tool in
            search.isEmpty || ([tool.name, tool.summary] + tool.fields + tool.tags).contains { $0.localizedStandardContains(search) }
        }
        let ordered = history.changed.isEmpty ? found : found.filter { history.changed.contains($0.name) } + found.filter { !history.changed.contains($0.name) }
        return LazyVStack(alignment: .leading, spacing: 6) {
            ForEach(ordered) { tool in
                Text("\(history.changed.contains(tool.name) ? "신규·변경 · " : "")\(tool.name) · \(tool.tags.joined(separator: ", "))").bold()
                if !tool.summary.isEmpty { Text(verbatim: tool.summary) }
                Text("입력 \(tool.fields.joined(separator: ", ")) · 출력 \(tool.shape) · 판본 \(tool.revision.prefix(12))").font(.caption)
                Divider()
            }
        }
    }

    private func discover(_ request: UUID) async {
        let process = Process()
        let arguments = ["--discover", item.id] + args
        defer { if reading == request { reading = nil } }
        do {
            let result = try await withTaskCancellationHandler {
                try Task.checkCancellation()
                return try await Task.detached(priority: .utility) {
                    let data = try runCommand(process, "capabilities", arguments, input: nil, progress: nil)
                    return try JSONDecoder().decode(CapabilityResult.self, from: data)
                }.value
            } onCancel: {
                if process.isRunning { process.terminate() }
            }
            guard !Task.isCancelled, reading == request, !publicOnly else { return }
            history.record(result)
        } catch {
            guard !Task.isCancelled, reading == request else { return }
            history = CapabilityHistory()
            issue = capabilityIssue(error, fallback: "MCP 연결 설정을 다시 읽고 승인하세요.")
        }
    }
}
