import SwiftUI

struct CapabilityPanel: View {
    struct Item: Decodable, Identifiable {
        let scope, source, kind, name, state: String
        let modes: [String]
        var id: String { [scope, source, name].joined(separator: "/") }
    }
    struct Inventory: Decodable { let items: [Item]; let issues: [String] }
    let project: String?
    @Environment(\.dismiss) private var dismiss
    @ViewState private var inventory: Inventory?
    @ViewState private var issue = ""
    @ViewState private var search = ""
    @ViewState private var kind = "전체"
    @ViewState private var revision = 0
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("도구와 스킬").font(.title2.bold())
                Spacer()
                Button("다시 확인") { revision += 1 }
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            }
            Text("연결한 저장소와 선택 프로젝트에서 선언만 읽습니다. 서버 실행이나 로그인, 실제 사용 권한은 확인하지 않습니다.")
                .foregroundStyle(.secondary)
            HStack {
                TextField("이름·저장소·모드 검색", text: $search).textFieldStyle(.roundedBorder)
                Picker("구분", selection: $kind) { ForEach(["전체", "MCP", "스킬"], id: \.self) { Text($0) } }
                    .labelsHidden().pickerStyle(.segmented).fixedSize()
            }
            if let inventory {
                let items = inventory.items.filter { item in
                    (kind == "전체" || kind == item.kind) && (search.isEmpty || ([item.id] + item.modes).contains { $0.localizedStandardContains(search) })
                }
                Table(items) {
                    TableColumn("유형", value: \.kind).width(54)
                    TableColumn("이름", value: \.name)
                    TableColumn("출처") { Text($0.scope).help($0.source) }
                    TableColumn("상태", value: \.state).width(76)
                    TableColumn("모드") { Text($0.modes.joined(separator: ", ")) }
                }.overlay { if items.isEmpty { Text("일치하는 항목 없음") } }
                Text("\(items.count)개 표시 · \(inventory.items.count)개 확인").font(.caption)
                if !inventory.issues.isEmpty {
                    DisclosureGroup("확인 필요 \(inventory.issues.count)건") {
                        ScrollView { Text(inventory.issues.joined(separator: "\n")).textSelection(.enabled) }.frame(maxHeight: 100)
                    }
                }
            } else if !issue.isEmpty { SecurityWarning(issue); Spacer() }
            else { WBLoading("도구 목록 확인 중…") }
        }.padding().frame(width: 760, height: 520)
        .task(id: revision) {
            inventory = nil; issue = ""
            do {
                let args = project.map { [$0] } ?? []
                let value = try await Task.detached(priority: .utility) {
                    try JSONDecoder().decode(Inventory.self, from: queryData("capabilities", args))
                }.value
                if !Task.isCancelled { inventory = value }
            } catch { if !Task.isCancelled { issue = "저장소 연결과 프로젝트를 확인하세요." } }
        }
    }
}
