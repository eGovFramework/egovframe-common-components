import SwiftUI

/// 카드에 보여 줄 문구와 판정. 화면과 분리해 경계 사례를 시험할 수 있게 한다.
struct ProjectContextPresentation: Equatable {
    enum Age: Equatable { case unknown, future, recent, stale }

    static let staleAfter: TimeInterval = 14 * 24 * 3600
    static let clockSkewTolerance: TimeInterval = 60
    static let detailLimit = 240
    static let titleLimit = 80
    /// 과거 기록임을 항상 먼저 말한다. 현재 실행 중인 작업처럼 읽히면 안 된다.
    static let status = "과거 기록 · 현재 실행 아님"
    static let notRestored = "권한·명령·승인·입력 내용은 복원되지 않습니다. 필요하면 직접 다시 허용하세요."

    let title: String
    let detail: String
    let age: Age
    let updatedText: String

    init(title: String, detail: String, updated: Date?, now: Date = Date()) {
        let cleanTitle = Self.clean(title, limit: Self.titleLimit)
        let cleanDetail = Self.clean(detail, limit: Self.detailLimit)
        self.title = cleanTitle.isEmpty ? "최근 작업 위치" : cleanTitle
        self.detail = cleanDetail.isEmpty ? "저장된 세부 위치가 없습니다. 이 프로젝트의 기본 화면으로 이동합니다." : cleanDetail
        guard let updated else {
            age = .unknown
            updatedText = "저장 시각을 알 수 없음"
            return
        }
        let elapsed = now.timeIntervalSince(updated)
        if elapsed < -Self.clockSkewTolerance {
            age = .future
            updatedText = "저장 시각 확인 필요 · 기기 시계보다 미래입니다"
        } else {
            age = elapsed > Self.staleAfter ? .stale : .recent
            let absolute = updated.formatted(date: .abbreviated, time: .shortened)
            updatedText = "저장 " + absolute
        }
    }

    var needsCaution: Bool { age == .stale || age == .future || age == .unknown }

    var cautionText: String? {
        switch age {
        case .stale: return "오래된 기록입니다. 이동한 뒤 현재 상태를 다시 확인하세요."
        case .future: return "저장 시각이 올바르지 않아 최근 기록인지 알 수 없습니다. 이동한 뒤 현재 상태를 확인하세요."
        case .unknown: return "언제 저장됐는지 알 수 없습니다. 이동한 뒤 현재 상태를 확인하세요."
        case .recent: return nil
        }
    }

    /// VoiceOver가 한 번에 읽는 문장.
    var spoken: String {
        [Self.status, title, detail, updatedText, "권한은 복원되지 않습니다"].joined(separator: ". ")
    }

    // 줄바꿈·제어 문자를 공백으로 바꾸고 연속 공백을 줄여 카드 높이가 저장 문자열 때문에 무너지지 않게 한다.
    static func clean(_ text: String, limit: Int) -> String {
        var scalars = String.UnicodeScalarView()
        for scalar in text.unicodeScalars {
            if CharacterSet.controlCharacters.contains(scalar) || CharacterSet.newlines.contains(scalar) {
                scalars.append(" ")
            } else {
                scalars.append(scalar)
            }
        }
        let collapsed = String(scalars).split(whereSeparator: { $0 == " " }).joined(separator: " ")
        guard collapsed.count > limit else { return collapsed }
        return String(collapsed.prefix(limit - 1)) + "…"
    }
}

/// 프로젝트를 다시 열 때 보여 주는 "마지막으로 본 화면" 카드.
/// 이동만 한다. 어떤 것도 자동으로 실행하지 않으며 권한·승인·명령은 되살리지 않는다.
struct ProjectContextCard: View {
    let title: String
    let detail: String
    let updated: Date?
    let resume: () -> Void
    let clear: () -> Void

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @ViewState private var confirming = false
    @ViewState private var cleared = false
    @ViewState private var cooldown = false

    init(title: String, detail: String, updated: Date?, resume: @escaping () -> Void, clear: @escaping () -> Void) {
        self.title = title
        self.detail = detail
        self.updated = updated
        self.resume = resume
        self.clear = clear
    }

    private var presentation: ProjectContextPresentation {
        ProjectContextPresentation(title: title, detail: detail, updated: updated)
    }

    var body: some View {
        let shown = presentation
        Group {
            if cleared {
                VStack(alignment: .leading, spacing: 8) {
                    WBNotice("이 프로젝트의 복원 기록을 지웠습니다. 프로젝트 파일과 작업, 열린 창은 그대로 남아 있습니다.",
                             symbol: "checkmark.circle", tint: .green)
                }.wbSurface().accessibilityElement(children: .combine)
            } else {
                card(shown)
            }
        }
        .animation(reduceMotion ? nil : .default, value: cleared)
    }

    private func card(_ shown: ProjectContextPresentation) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                WBIcon("clock.arrow.circlepath", tint: .indigo, size: 30)
                VStack(alignment: .leading, spacing: 3) {
                    Text("마지막으로 본 화면").font(.callout).foregroundStyle(.secondary)
                    Text(verbatim: shown.title).font(.headline)
                        .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
                        .accessibilityAddTraits(.isHeader)
                }
                Spacer(minLength: 8)
                WBBadge("현재 실행 아님", symbol: "pause.circle", tint: .secondary)
            }
            Text(verbatim: shown.detail).font(.body).lineSpacing(2)
                .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            Label(shown.updatedText, systemImage: "calendar").font(.callout).foregroundStyle(.secondary)
            WBNotice(ProjectContextPresentation.notRestored, symbol: "lock.shield")
            if let caution = shown.cautionText {
                WBNotice(caution, symbol: "exclamationmark.triangle", tint: .orange)
            }
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 10) { actions }.fixedSize()
                VStack(alignment: .leading, spacing: 8) { actions }
            }
        }
        .wbSurface()
        .accessibilityElement(children: .contain)
        .accessibilityLabel("최근 맥락 카드")
        .accessibilityValue(shown.spoken)
        .confirmationDialog("이 프로젝트의 복원 기록을 지울까요?", isPresented: $confirming, titleVisibility: .visible) {
            Button("복원 기록 지우기", role: .destructive) { eraseRecord() }
            Button("취소", role: .cancel) {}
        } message: {
            Text("저장된 메뉴·선택·필터 기록만 지웁니다. 프로젝트 파일, 작업, 열린 창은 삭제되지 않습니다.")
        }
    }

    // 이동 버튼은 기본 버튼이 아니다. Return만으로 실수로 이동하지 않는다.
    @ViewBuilder private var actions: some View {
        Button("이 화면으로 이동", systemImage: "arrow.uturn.forward") { goBack() }
            .buttonStyle(.borderedProminent).disabled(cooldown)
            .help("마지막으로 본 화면으로 이동만 합니다. 아무것도 실행하지 않습니다.")
        Button("복원 기록 지우기", systemImage: "trash") { confirming = true }
            .help("이 프로젝트의 복원 기록만 지웁니다.")
    }

    // 같은 이동을 연달아 두 번 보내지 않는다.
    private func goBack() {
        guard !cooldown else { return }
        cooldown = true
        AccessibilityNotification.Announcement("마지막으로 본 화면으로 이동합니다. 권한은 복원되지 않습니다.").post()
        resume()
        Task {
            try? await Task.sleep(for: .milliseconds(800))
            cooldown = false
        }
    }

    private func eraseRecord() {
        guard !cleared else { return }
        clear()
        cleared = true
        AccessibilityNotification.Announcement("복원 기록을 지웠습니다. 파일과 작업은 그대로입니다.").post()
    }
}
