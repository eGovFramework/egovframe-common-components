import SwiftUI

struct CapabilityChanges: View {
    struct Change: Decodable, Identifiable {
        let scope, name, token: String
        let restore: Bool
        var id: String { token }
        var label: String { restore ? "복원" : "연결 해제" }
        var diff: String { restore ? "등록 없음 → 직전 등록 복원" : "MARU 등록 → 등록 해제" }
        var effect: String {
            guard restore else { return "선택한 서버만 제거합니다. 실행 중인 세션은 변경되지 않습니다." }
            return name == "qmd" ? "이 프로젝트의 색인 문서가 다른 프로젝트의 세션과 외부 모델에도 전달될 수 있습니다."
                : "새 세션에서 로컬 코드 실행과 검색 도구가 노출될 수 있습니다. 자동 승인은 추가하지 않습니다."
        }
    }
    struct Review: Decodable { let changes: [Change]; let issues: [String] }
    struct Result: Decodable { let message: String }

    let args: [String]
    let changed: () -> Void
    @Environment(\.dismiss) private var dismiss
    @ViewState private var review: Review?
    @ViewState private var pending: Change?
    @ViewState private var saving = false
    @ViewState private var issue = ""
    @ViewState private var notice = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Text("연결 변경·복원").font(.title2.bold())
                Spacer()
                Button("다시 확인") { Task { await reload() } }
                    .disabled(saving || pending != nil || (review == nil && issue.isEmpty))
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction).disabled(saving)
            }
            Text("기본 OMP·Claude Code의 사용자 설정과 MARU 백업을 대조합니다. 설치 경로가 일치하는 기존 등록과 직전 해제만 관리합니다. QMD는 같은 프로젝트의 격리 색인이 필요합니다.")
            Text("다른 클라이언트와 사용자 등록, 프로젝트·저장소 선언, 스킬은 표시만 가능합니다.").foregroundStyle(.secondary)
            if !issue.isEmpty { SecurityWarning(issue) }
            if !notice.isEmpty { Text(notice) }
            if saving { WBLoading("선택한 연결을 변경하고 재확인하는 중…") }
            else if let review {
                ScrollView {
                    VStack(alignment: .leading, spacing: 10) {
                        if review.changes.isEmpty { Text("안전하게 변경하거나 복원할 등록이 없습니다.") }
                        ForEach(review.changes) { change in
                            Divider()
                            HStack {
                                VStack(alignment: .leading) {
                                    Text("\(change.scope) · \(change.name)").bold()
                                    Text(change.diff)
                                }
                                Spacer()
                                Button(change.label + "…") { pending = change }
                            }
                        }
                        ForEach(review.issues, id: \.self) { Text($0) }
                    }.frame(maxWidth: .infinity, alignment: .leading)
                }
            } else if issue.isEmpty { WBLoading("설정 소유권 확인 중…") }
            Spacer(minLength: 0)
        }.padding().frame(width: 590, height: 410)
        .interactiveDismissDisabled(saving)
        .task { await reload() }
        .confirmationDialog("선택한 사용자 설정을 변경할까요?", isPresented: Binding(
            get: { pending != nil }, set: { if !$0 { pending = nil } }
        ), presenting: pending) { change in
            Button(change.label + " 승인") { Task { await apply(change) } }
            Button("취소", role: .cancel) { }
        } message: { change in
            Text("\(change.scope) · \(change.name) · \(change.diff)\n\(change.effect)\n기본 프로필 전체에 적용됩니다. 앱을 종료하고 진행하세요. 설정 파일별 직전 변경만 비공개 백업하며 이후 수정되면 복원을 차단합니다.")
        }
    }

    private func reload() async {
        review = nil
        issue = ""
        let arguments = ["--changes"] + args
        do {
            review = try await Task.detached(priority: .utility) {
                try JSONDecoder().decode(Review.self, from: queryData("capabilities", arguments))
            }.value
        } catch { issue = capabilityIssue(error, fallback: "설정과 비공개 백업을 확인하세요.") }
    }

    private func apply(_ change: Change) async {
        guard !saving else { return }
        saving = true
        notice = ""
        issue = ""
        review = nil
        defer { saving = false; changed() }
        let arguments = ["--apply", change.token] + args
        do {
            let result = try await Task.detached(priority: .utility) {
                let data = try runCommand(Process(), "capabilities", arguments, input: nil, progress: nil)
                return try JSONDecoder().decode(Result.self, from: data)
            }.value
            notice = result.message + " 새 세션부터 적용됩니다."
            await reload()
        } catch { issue = capabilityIssue(error, fallback: "변경 결과가 불확실합니다. 설정과 백업을 다시 확인하세요.") }
    }
}
