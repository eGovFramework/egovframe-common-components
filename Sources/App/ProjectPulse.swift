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

    private func metric(_ name: String, _ value: String, _ symbol: String, _ route: Int) -> some View {
        Button { open(route) } label: {
            VStack(alignment: .leading, spacing: 6) {
                Label(name, systemImage: symbol).font(.callout).foregroundStyle(.secondary)
                HStack {
                    Text(value).font(.headline.monospacedDigit())
                    Spacer(minLength: 4)
                    Image(systemName: "chevron.right").font(.caption).foregroundStyle(.tertiary)
                }
            }.padding(12).frame(maxWidth: .infinity, alignment: .leading)
                .background(.background.opacity(0.7), in: RoundedRectangle(cornerRadius: 10))
                .contentShape(Rectangle())
        }.buttonStyle(.plain).accessibilityLabel("\(name), \(value)")
    }

    var body: some View {
        let action = summary.next
        let environment = summary.required.flatMap { count in
            summary.ready.map { count == 0 ? "선언 없음" : "\($0) / \(count) 충족" }
        }
        VStack(alignment: .leading, spacing: 14) {
            HStack(spacing: 12) {
                Image(systemName: icons[action.route]).font(.title2)
                    .foregroundStyle(Color.white).frame(width: 40, height: 40)
                    .background(LinearGradient(colors: [.indigo, .teal], startPoint: .topLeading, endPoint: .bottomTrailing),
                                in: RoundedRectangle(cornerRadius: 12))
                    .accessibilityHidden(true)
                VStack(alignment: .leading, spacing: 3) {
                    Text(action.title).font(.title3.bold())
                    Text(action.detail).font(.callout).foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Spacer(minLength: 4)
                Button(pages[action.route]) { open(action.route) }.buttonStyle(.borderedProminent).fixedSize()
            }
            HStack(spacing: 8) {
                metric("필수 환경", environment ?? "미확인", "checklist", 12)
                metric("작업 · TODO", summary.tasks.flatMap { n in summary.todos.map { "\(n)건 · \($0)건" } } ?? "미확인",
                       "checkmark.square", ProjectSection.tasks)
                metric("빌드 및 테스트", summary.commands.map { "명령 \($0)개" } ?? "미확인", "hammer", ProjectSection.tests)
            }
        }.padding(14)
            .background(LinearGradient(colors: [.indigo.opacity(0.10), .teal.opacity(0.10)],
                                       startPoint: .topLeading, endPoint: .bottomTrailing), in: RoundedRectangle(cornerRadius: 14))
    }
}
