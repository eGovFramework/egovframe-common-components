import SwiftUI

struct CapabilityDetail: View {
    struct Skill: Decodable {
        let fields: [String: String]
        let scripts: [String]
        let executables: [String: Bool]
        let revision: String
    }

    let item: CapabilityPanel.Item
    let args: [String]
    let catalog: [CapabilityPanel.Item]
    let records: [String: CapabilityHistory]
    @Binding var publicOnly: Bool
    @Binding var history: CapabilityHistory
    @Environment(\.dismiss) private var dismiss
    @ViewState private var skill: Skill?
    @ViewState private var issue = ""
    @ViewState private var approval = false
    @ViewState private var reading: UUID?
    @ViewState private var session = CapabilitySession.omp
    @ViewState private var report = ""
    @ViewState private var reference = ""
    @ViewState private var search = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text(verbatim: item.name).font(.title2.bold())
                Spacer()
                Button("Finder에서 원본 보기") { Task { await reveal() } }
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("\(item.scope) · \(item.source) · \(item.state)").foregroundStyle(.secondary)
            if !issue.isEmpty { SecurityWarning(issue) }
            ScrollView {
                VStack(alignment: .leading, spacing: 12) {
                    otherSources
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

    @ViewBuilder private var otherSources: some View {
        let others = catalog.filter { $0.kind == item.kind && $0.name == item.name && $0.id != item.id }
        if !others.isEmpty {
            DisclosureGroup("같은 이름의 다른 출처 \(others.count)곳 · 실제 선택 경로 미확인") {
                ForEach(others) { other in
                    Text("\(other.scope) · \(other.source) · \(other.state) · \(other.identity.prefix(10))")
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        }
    }

    @ViewBuilder private var skillDetails: some View {
        Text("발견 경로 · \((item.aliases ?? []).joined(separator: ", "))")
        Text("본문과 실행 파일은 표시하지 않습니다. 단순 선언만 읽으며 설치 여부·실제 선택은 미확인입니다. allowed-tools는 승인이 아닙니다.")
            .foregroundStyle(.secondary)
        if let skill {
            Text("파일 판본 · \(skill.revision.prefix(12))").font(.caption)
            if let name = skill.fields["name"], name != item.name {
                Text("선언 이름 \(name) · 발견한 폴더 이름과 다릅니다.")
            }
            ForEach(["description", "compatibility", "packages", "mcp", "allowed-tools"], id: \.self) { key in
                LabeledContent(key) { Text(verbatim: skill.fields[key].flatMap { $0.isEmpty ? nil : $0 } ?? "미확인") }
            }
            dependencies(skill)
            Text("스크립트 후보 · 루트 및 scripts 각 128항목 이내")
            Text(verbatim: skill.scripts.isEmpty ? "발견되지 않음" : skill.scripts.joined(separator: ", "))
        } else if issue.isEmpty { WBLoading("선언 확인 중…") }
    }

    @ViewBuilder private func dependencies(_ skill: Skill) -> some View {
        let required = Set((skill.fields["mcp"] ?? "").components(separatedBy: ", ")).subtracting([""])
        let allowed = Set((skill.fields["allowed-tools"] ?? "").components(separatedBy: ", ")).subtracting([""])
        if !skill.executables.isEmpty {
            Text("필수 패키지와 같은 이름의 실행 파일 · 설치 판정은 아님")
            ForEach(skill.executables.keys.sorted(), id: \.self) { name in
                Text("\(name) · \(skill.executables[name] == true ? "실행 경로에 있음" : "실행 경로에서 찾지 못함")")
            }
        }
        if !required.isEmpty || !allowed.isEmpty {
            Divider()
            Text("선언·관측 대조 · 현재 읽은 출처만").bold()
            ForEach(required.sorted(), id: \.self) { name in
                let servers = catalog.filter { $0.kind == "MCP" && $0.name == name }
                if servers.isEmpty { Text("\(name) · MCP 선언 찾지 못함") }
                ForEach(servers) { server in
                    Text("\(name) · \(server.scope) · \(server.source) · \(server.state)")
                }
            }
            if publicOnly {
                Text("공개 전용 모델 · 사설 자료와 이전 세션 관측을 사용하지 않습니다.")
            } else if !allowed.isEmpty {
                Text("allowed-tools와 이름이 같은 관측만 표시합니다. 이름 일치가 스킬의 호출 권한을 뜻하지 않습니다.")
                ForEach(allowed.sorted(), id: \.self) { tool in
                    let found = exposures(tool, required: required)
                    Text("\(tool) · \(found.isEmpty ? "관측 미확인" : found.joined(separator: ", "))")
                }
            }
        }
    }

    private func exposures(_ tool: String, required: Set<String>) -> [String] {
        var matches = [String]()
        for server in catalog where server.kind == "MCP" {
            guard let record = records[server.id] else { continue }
            let requiredServer = required.contains(server.name)
            guard requiredServer || (required.isEmpty && tool.hasPrefix("mcp__")) else { continue }
            if requiredServer, record.latest?.status == "complete",
               record.latest?.tools.contains(where: { $0.name == tool }) == true {
                matches.append("직접 조회 / \(server.scope) / \(server.name)")
            }
            for session in CapabilitySession.allCases where record.observations[session]?.names.contains(tool) == true {
                matches.append("\(session.rawValue) / \(server.scope) / \(server.name)")
            }
        }
        return matches
    }

    private var declaredTools: [String]? {
        if reference.isEmpty { return item.declaredTools }
        return catalog.first { $0.id == reference }?.declaredTools
    }

    @ViewBuilder private var declarations: some View {
        let choices = catalog.filter {
            $0.kind == "MCP" && $0.name == item.name && $0.id != item.id && $0.declaredTools != nil
        }
        if !choices.isEmpty {
            Picker("비교할 도구 선언", selection: $reference) {
                Text("현재 선택한 출처").tag("")
                ForEach(choices) { source in Text("\(source.scope) · \(source.source)").tag(source.id) }
            }
            if !reference.isEmpty {
                Text("같은 이름인 다른 출처의 선언과 비교합니다. 같은 서버나 권한으로 간주하지 않습니다.").font(.caption)
            }
        }
        if let declaredTools {
            DisclosureGroup("선언 도구 \(declaredTools.count)개 · 실제 노출과 다를 수 있습니다.") {
                Text(verbatim: declaredTools.joined(separator: ", "))
            }
            if !publicOnly, let names = history.completeNames {
                difference("선언", CapabilityDifference(expected: declaredTools, observed: names))
            }
        } else { Text("선언 도구 수 미확인").font(.caption) }
    }

    @ViewBuilder private var serverDetails: some View {
        Text("이 Mac · \(item.transport ?? "미확인") · \(item.reason ?? "상태 미확인") · 원본 설정은 변경하지 않습니다.")
        Text("선언 판본 \(item.version ?? "미확인") · 기본 모드 \(item.defaultMode ?? "미확인") · 설정 ID \(item.identity.prefix(12))")
            .font(.caption)
        declarations
        Toggle("공개 전용 모델로 비교", isOn: $publicOnly).onChange(of: publicOnly) {
            approval = false; reading = nil; report = ""; search = ""; issue = ""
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
                        history.observations[session] = snapshot; issue = ""
                    } else { issue = "서버명과 상태 출력 형식을 확인하세요." }
                    report = ""
                }
                ForEach(CapabilitySession.allCases, id: \.self) { key in
                    Text("\(key.rawValue) · \(key.loading)").bold()
                    let snapshot = history.observations[key]
                    Text(key.diagnosis(disabled: item.state == "비활성", observation: snapshot))
                    if let snapshot {
                        HStack {
                            Text("\(snapshot.connected ? "노출 \(snapshot.names.count)개" : "연결되지 않음") · \(snapshot.observed.formatted())")
                            Button("관측 지우기") { history.observations[key] = nil }.buttonStyle(.link)
                        }
                        if snapshot.connected {
                            Text(verbatim: snapshot.names.joined(separator: ", "))
                            if let declared = declaredTools {
                                difference("선언", CapabilityDifference(expected: declared, observed: snapshot.names, server: item.name))
                            }
                            if let direct = history.completeNames {
                                difference("직접 조회", CapabilityDifference(expected: direct, observed: snapshot.names, server: item.name))
                            }
                            if key != .omp, let regular = history.observations[.omp], regular.connected {
                                difference("일반 OMP", CapabilityDifference(expected: regular.names, observed: snapshot.names))
                            }
                        }
                    } else { Text("실제 노출 미확인").foregroundStyle(.secondary) }
                }
            }.font(.caption)
        }
    }

    @ViewBuilder private func difference(_ baseline: String, _ diff: CapabilityDifference) -> some View {
        if diff.missing.isEmpty && diff.added.isEmpty { Text("\(baseline)과 도구 이름 일치") }
        if !diff.missing.isEmpty { Text("\(baseline)에만 있음 · \(diff.missing.joined(separator: ", "))") }
        if !diff.added.isEmpty { Text("\(baseline) 대비 관측에만 있음 · \(diff.added.joined(separator: ", "))") }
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

    private func reveal() async {
        let arguments = ["--reveal", item.id] + args
        do {
            _ = try await Task.detached(priority: .utility) {
                try runCommand(Process(), "capabilities", arguments, input: nil, progress: nil)
            }.value
        } catch { issue = capabilityIssue(error, fallback: "목록과 원본 위치를 확인하세요.") }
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
