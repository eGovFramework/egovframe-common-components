import SwiftUI

struct ProjectSummary: Decodable {
    let tasks, todos, ready, required, commands: Int?
    let pending: [String]?
    let warnings: [String]

    var next: (route: Int, title: String, detail: String) {
        guard let ready, let required else {
            return (12, "환경을 다시 확인하세요", "필수 도구의 상태를 읽지 못했습니다.")
        }
        if ready < required {
            return (12, "필수 항목 \(required - ready)개 확인 필요", "설치 여부와 요구 버전을 비교하세요.")
        }
        guard let tasks, let todos else {
            return (ProjectSection.tasks, "작업 목록을 다시 확인하세요", "로컬 작업과 TODO를 읽지 못했습니다.")
        }
        if tasks + todos > 0 {
            return (ProjectSection.tasks, "열린 항목 \(tasks + todos)개", "진행할 작업을 고르고 상태를 업데이트하세요.")
        }
        if let commands, commands > 0 {
            return (ProjectSection.tests, "검증할 명령이 있습니다", "명령과 근거 파일을 검토한 뒤 실행하세요.")
        }
        return (16, "개발 환경 열기", "터미널에서 브랜치와 실행 환경을 확인하세요.")
    }
}

struct ProjectPulse: View {
    let summary: ProjectSummary
    let open: (Int) -> Void

    private func metric(_ name: String, _ value: String, _ symbol: String, _ route: Int, tint: Color = .indigo) -> some View {
        Button { open(route) } label: {
            WBMetric(name, value: value, symbol: symbol, tint: tint)
                .frame(maxWidth: .infinity, alignment: .leading).contentShape(Rectangle())
        }
        .buttonStyle(.plain).help(pages[route]+" 열기")
        .accessibilityLabel("\(name), \(value)").accessibilityHint(pages[route]+" 열기")
    }

    var body: some View {
        let action = summary.next
        let environment = summary.required.flatMap { count in
            summary.ready.map { count == 0 ? "선언 없음" : "\($0) / \(count) 충족" }
        }
        let environmentTint: Color = action.route == 12 ? .orange : summary.required == 0 ? .secondary : .teal
        let work = summary.tasks.flatMap { n in summary.todos.map { "\(n)건 · \($0)건" } }
        VStack(alignment: .leading, spacing: 16) {
            HStack(spacing: 12) {
                WBIcon(icons[action.route], tint: action.route == 12 ? .orange : .indigo, size: 36)
                VStack(alignment: .leading, spacing: 4) {
                    Text(action.title).font(.headline)
                    Text(action.detail).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 0)
                Button(pages[action.route]) { open(action.route) }
                    .buttonStyle(.borderedProminent).fixedSize()
            }
            Divider()
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 144), spacing: 12)], alignment: .leading, spacing: 12) {
                metric("필수 환경", environment ?? "미확인", "checklist", 12, tint: environmentTint)
                metric("작업 · TODO", work ?? "미확인", "checkmark.square", ProjectSection.tasks)
                metric("빌드 및 테스트", summary.commands.map { "명령 \($0)개" } ?? "미확인", "hammer", ProjectSection.tests)
            }
        }.padding(.vertical, 8)
    }
}
