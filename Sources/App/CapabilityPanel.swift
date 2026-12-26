import SwiftUI

func capabilityIssue(_ error: Error, fallback: String) -> String {
    let failure = error as NSError
    let prefix = "도구와 스킬: "
    let message = failure.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
    guard failure.domain == "MARU", failure.code == 2, message.hasPrefix(prefix),
          !message.contains(where: \.isNewline) else { return fallback }
    return String(message.dropFirst(prefix.count))
}

struct CapabilityPanel: View {
    struct Item: Decodable, Identifiable {
        let scope, source, kind, name, state: String
        let modes: [String]
        let identity: String
        let transport, endpoint, reason: String?
        let aliases: [String]?
        var id: String { identity }
    }
    struct Inventory: Decodable { let items: [Item]; let issues: [String] }
    let project: String?
    @Environment(\.dismiss) private var dismiss
    @ViewState private var inventory: Inventory?
    @ViewState private var issue = ""
    @ViewState private var search = ""
    @ViewState private var kind = "전체"
    @ViewState private var clients = false
    @ViewState private var scope = "모든 출처"
    @ViewState private var revision = 0
    @ViewState private var selection: Item?
    @ViewState private var publicOnly = false
    @ViewState private var history = [String: CapabilityHistory]()
    private var arguments: [String] { (clients ? ["--clients"] : []) + (project.map { [$0] } ?? []) }
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("도구와 스킬").font(.title2.bold())
                Spacer()
                Button("다시 확인") { revision += 1 }
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("선언과 파일만 읽습니다. 상세에서 승인한 이 Mac의 연결만 조회하며 서버·도구·스크립트는 실행하지 않습니다.")
                .foregroundStyle(.secondary)
            HStack {
                TextField("이름·저장소·모드 검색", text: $search).textFieldStyle(.roundedBorder)
                Picker("구분", selection: $kind) { ForEach(["전체", "MCP", "스킬"], id: \.self) { Text($0) } }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            HStack {
                Toggle("이 Mac의 에이전트 설정도 읽기", isOn: $clients)
                    .onChange(of: clients) { scope = "모든 출처"; revision += 1 }
                Spacer()
                if let inventory {
                    Picker("출처", selection: $scope) {
                        Text("모든 출처").tag("모든 출처")
                        ForEach(Set(inventory.items.map(\.scope)).sorted(), id: \.self) { Text($0) }
                    }.fixedSize()
                }
            }
            if clients {
                Text("설정과 실행은 다릅니다. 관리형 Herdr 답변과 로컬 전용 협업에서는 일반 MCP와 스킬을 불러오지 않습니다.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            if let inventory {
                let items = inventory.items.filter { item in
                    (scope == "모든 출처" || item.scope == scope) &&
                    (kind == "전체" || kind == item.kind) && (search.isEmpty || ([item.scope, item.source, item.name] + item.modes).contains { $0.localizedStandardContains(search) })
                }
                Table(items) {
                    TableColumn("유형", value: \.kind).width(54)
                    TableColumn("이름", value: \.name)
                    TableColumn("출처") { Text($0.scope).help($0.source) }
                    TableColumn("상태", value: \.state).width(76)
                    TableColumn("모드") { Text($0.modes.joined(separator: ", ")) }
                    TableColumn("도구·상세") { item in
                        Button(item.kind == "스킬" ? "스킬 보기" : item.endpoint == nil ? "비교" : "목록 확인") {
                            selection = item
                        }.buttonStyle(.link)
                    }.width(74)
                }.overlay { if items.isEmpty { Text("일치하는 항목 없음") } }
                let declared = inventory.items.filter { $0.kind == "MCP" }.count
                Text("\(items.count)개 표시 · MCP 선언 \(declared) · 스킬 \(inventory.items.count - declared) · 전체 목록 캐시 \(history.values.filter { $0.cached != nil }.count)건")
                    .font(.caption)
                if !inventory.issues.isEmpty {
                    DisclosureGroup("확인 필요 \(inventory.issues.count)건") {
                        ScrollView { Text(inventory.issues.joined(separator: "\n")).textSelection(.enabled) }.frame(maxHeight: 100)
                    }
                }
            } else if !issue.isEmpty { SecurityWarning(issue); Spacer() }
            else { WBLoading("도구 목록 확인 중…") }
        }.padding().frame(width: 760, height: 520)
        .sheet(item: $selection) { item in
            CapabilityDetail(item: item, args: arguments, publicOnly: Binding(
                get: { publicOnly },
                set: { publicOnly = $0; history.removeAll() }
            ), history: Binding(
                get: { history[item.id] ?? CapabilityHistory() },
                set: { history[item.id] = $0 }
            ))
        }
        .onChange(of: project) { selection = nil; history.removeAll(); revision += 1 }
        .task(id: revision) {
            inventory = nil; issue = ""
            if !clients { history.removeAll() }
            do {
                let args = arguments
                let value = try await Task.detached(priority: .utility) {
                    try JSONDecoder().decode(Inventory.self, from: queryData("capabilities", args))
                }.value
                if !Task.isCancelled {
                    let valid = Set(value.items.map(\.id))
                    history = history.filter { valid.contains($0.key) }
                    inventory = value
                }
            } catch {
                if !Task.isCancelled { issue = capabilityIssue(error, fallback: "저장소 연결과 프로젝트를 확인하세요.") }
            }
        }
    }
}
