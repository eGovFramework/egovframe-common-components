import SwiftUI

/// 사례 비교 → 적용 검토. 같은 계보를 접고, 불일치한 조건·판본과 채택/보류·작성자·근거·기한을 함께 읽는다.
/// 읽기에는 실험 승인이 필요 없다. 쓰기(채택·보류·조정·취소)는 검토 → 승인 두 단계와 F01 계약을 거친다.
@MainActor struct PrincipleReconcileView: View {
    typealias Record = PrincipleReconcileRecord
    @Binding var study: PrincipleStudy
    @ObservedObject var library: KnowledgeStore
    /// 원문·권한 확인을 마친 사례. 여기에 없는 사례가 낀 쌍은 파생 내용을 모두 숨긴다.
    let visible: Set<UUID>
    let labels: [UUID: String]
    /// 원문 재확인 중에는 회수와 구별되지 않으므로 판정을 그리지 않는다.
    var checking = false
    var file = PrincipleAdjustmentFile()

    private struct Review: Equatable {
        let row: String
        let action: PrincipleReconcile.Action
        let contract: PrincipleContract
        let summary: String
        let author, reason: String
        let deadline: Date?
    }

    @ViewState private var log = PrincipleAdjustmentLog()
    @ViewState private var loadError = ""
    @ViewState private var choice = Record.Choice.hold
    @ViewState private var author = ""
    @ViewState private var reason = ""
    @ViewState private var deadline = Date().addingTimeInterval(7 * 86400)
    @ViewState private var review: Review?
    @ViewState private var job: Task<Void, Never>?
    @ViewState private var notice = ""

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("적용 검토 · 충돌 쌍 조정").font(.headline)
            Text("같은 계보(복사본·재인용)는 한 사례로 접어 비교합니다. 읽는 데 실험 승인은 필요 없습니다. 기록은 추가만 되며 이전 판정은 지워지지 않습니다. 보류 기한이 지나도 자동으로 채택되지 않습니다.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !loadError.isEmpty {
                Label(loadError, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Button("조정 기록 다시 읽기") { load() }
            } else if checking {
                ProgressView("원문과 접근 권한 확인 중 · 확인이 끝날 때까지 판정을 표시하지 않습니다").controlSize(.small)
            } else {
                let deadlines = log.decisions.compactMap(\.deadline).filter { $0 > Date() }.sorted()
                TimelineView(.explicit([Date()] + deadlines)) { clock in board(at: clock.date) }
            }
            if !notice.isEmpty { Text(notice).font(.callout).textSelection(.enabled) }
        }
        .onAppear { load() }
        .onChange(of: study.id) { review = nil; notice = ""; load() }
        .onDisappear { job?.cancel() }
    }

    private var hidden: Set<UUID> { Set(study.cases.map(\.id)).subtracting(visible) }

    private func board(at now: Date) -> some View {
        let rows = PrincipleReconcile.rows(study: study, hidden: hidden, log: log, now: now)
        return VStack(alignment: .leading, spacing: 10) {
            if rows.isEmpty {
                Text("비교할 충돌 쌍이 없습니다. 성공 관측과 실패·변화 없음 관측이 함께 있어야 쌍이 만들어집니다. 반례가 없다는 뜻은 아닙니다.")
                    .foregroundStyle(.secondary)
            }
            ForEach(rows) { row in card(row) }
        }
    }

    private func icon(_ status: PrincipleReconcile.Status) -> String {
        switch status {
        case .open: return "circle.dashed"
        case .adopted: return "checkmark.circle"
        case .held: return "pause.circle"
        case .expired: return "clock.badge.exclamationmark"
        case .stale: return "arrow.triangle.2.circlepath"
        case .revoked: return "lock.slash"
        }
    }

    private func card(_ row: PrincipleReconcile.Row) -> some View {
        GroupBox {
            VStack(alignment: .leading, spacing: 8) {
                Label(row.status.rawValue, systemImage: icon(row.status)).font(.headline)
                if row.redacted {
                    Text("접근 회수됨 또는 원문 미확인 · 제목·발췌·조건·판본과 파생 요약을 숨겼습니다. 직접 쓴 판정 메모만 남습니다.")
                        .foregroundStyle(.secondary)
                } else if row.detached {
                    Text("근거 구성이 바뀌어 이 판정과 연결되지 않습니다. 기록은 보존되며 새 쌍에서 다시 검토하세요.")
                        .foregroundStyle(.secondary)
                } else if let detail = row.detail { comparison(detail) }
                history(row)
                controls(row)
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func comparison(_ detail: PrincipleReconcile.Detail) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("불일치 · " + detail.mismatches.map(\.rawValue).joined(separator: " · ")).font(.callout.weight(.medium))
            Grid(alignment: .topLeading, horizontalSpacing: 14, verticalSpacing: 4) {
                GridRow { Text(""); Text("A").font(.caption.bold()); Text("B").font(.caption.bold()) }
                line("출처", sideText(detail.a, \.representative), sideText(detail.b, \.representative))
                line("결과", detail.a.outcome.rawValue, detail.b.outcome.rawValue)
                line("같은 계보", folded(detail.a), folded(detail.b))
                line("관측 조건", detail.a.conditions, detail.b.conditions)
                line("행동", detail.a.action, detail.b.action)
                line("비교 대상", detail.a.comparison, detail.b.comparison)
                line("인용 판본", revisions(detail.a), revisions(detail.b))
            }
        }
    }

    private func line(_ title: String, _ a: String, _ b: String) -> some View {
        GridRow {
            Text(title).font(.caption).foregroundStyle(.secondary)
            Text(verbatim: a.isEmpty ? "—" : a).fixedSize(horizontal: false, vertical: true)
            Text(verbatim: b.isEmpty ? "—" : b).fixedSize(horizontal: false, vertical: true)
        }
    }

    private func sideText(_ side: PrincipleReconcile.Side, _ id: KeyPath<PrincipleReconcile.Side, UUID>) -> String {
        labels[side[keyPath: id]] ?? "원문 미확인"
    }
    private func folded(_ side: PrincipleReconcile.Side) -> String {
        side.members.count > 1 ? "\(side.members.count)건을 한 사례로 접음" : "단일 사례"
    }
    private func revisions(_ side: PrincipleReconcile.Side) -> String {
        side.revisions.map { String($0.prefix(12)) }.joined(separator: " / ")
    }

    private func history(_ row: PrincipleReconcile.Row) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            if row.history.isEmpty { Text("판정 기록 없음").font(.caption).foregroundStyle(.secondary) }
            ForEach(row.history.reversed()) { item in
                let withdrawn = row.history.contains { $0.kind == .withdrawal && $0.target == item.id }
                Text(verbatim: entry(item, withdrawn: withdrawn))
                    .font(.caption).foregroundStyle(withdrawn ? Color.secondary : Color.primary)
                    .fixedSize(horizontal: false, vertical: true).textSelection(.enabled)
            }
        }
    }

    private func entry(_ item: Record, withdrawn: Bool) -> String {
        var lines = ["\(item.kind.rawValue) · \(item.choice?.rawValue ?? "이전 판정 복원") · 작성자 \(item.author) · \(item.at.formatted())"]
        if let deadline = item.deadline { lines[0] += " · 기한 \(deadline.formatted())" }
        if !item.reason.isEmpty { lines.append("근거 · \(item.reason)") }
        if withdrawn { lines.append("(취소됨 · 기록은 보존)") }
        return lines.joined(separator: "\n")
    }

    @ViewBuilder private func controls(_ row: PrincipleReconcile.Row) -> some View {
        if let review, review.row == row.id {
            VStack(alignment: .leading, spacing: 6) {
                Text("검토한 차이 · " + review.summary).font(.callout.weight(.medium))
                Text(verbatim: "작성자 \(review.author) · \(review.reason)")
                if let end = review.deadline { Text("보류 기한 \(end.formatted())") }
                Text("승인 만료 \(review.contract.expires.formatted(date: .omitted, time: .shortened)) · 적용 직전에 권한·판본을 다시 확인하며 달라졌으면 기록하지 않습니다.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("승인하고 기록") { commit(review) }
                        .keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent).disabled(job != nil)
                    Button("검토 취소") { self.review = nil }.keyboardShortcut(.cancelAction)
                    if job != nil { ProgressView().controlSize(.small) }
                }
            }
        } else {
            if !row.redacted && !row.detached {
                Picker("판단", selection: $choice) {
                    ForEach(Record.Choice.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                }.pickerStyle(.segmented)
                TextField("작성자", text: $author, prompt: Text(study.hypothesis.author.isEmpty ? "이름" : study.hypothesis.author))
                TextField("채택·보류 근거", text: $reason, axis: .vertical).lineLimit(1...4)
                if choice == .hold { DatePicker("보류 기한", selection: $deadline, displayedComponents: [.date, .hourAndMinute]) }
                let action: PrincipleReconcile.Action = row.effective == nil ? .decide(choice) : .amend(choice)
                Button(row.effective == nil ? "차이 검토" : "조정 추가 검토") { prepare(row, action) }
                    .disabled(PrincipleDigest.blank(effectiveAuthor) || PrincipleDigest.blank(reason) || job != nil
                              || (choice == .hold && deadline <= Date()))
            }
            if row.effective != nil {
                Button("마지막 판정 취소 검토", role: .destructive) { prepare(row, .withdraw) }.disabled(job != nil)
            }
        }
    }

    private var effectiveAuthor: String { PrincipleDigest.blank(author) ? study.hypothesis.author : author }

    private func prepare(_ row: PrincipleReconcile.Row, _ action: PrincipleReconcile.Action) {
        notice = ""
        review = Review(row: row.id, action: action,
                        contract: PrincipleReconcile.contract(for: row, action: action, now: Date()),
                        summary: PrincipleReconcile.describe(action, row: row),
                        author: effectiveAuthor, reason: action == .withdraw ? "" : reason,
                        deadline: action.choice == .hold ? deadline : nil)
    }

    private func load() {
        do { log = try file.read(); loadError = "" }
        catch { loadError = "조정 기록을 읽을 수 없어 판정을 표시하지 않습니다. " + error.localizedDescription }
    }

    // 적용 직전 재조회: 모든 선택 사례를 기존 정책(연결·정책·판본)으로 다시 확인한다.
    private func recheck() async throws -> Set<UUID> {
        var blocked = Set<UUID>()
        for item in study.selected {
            try Task.checkCancellation()
            do { _ = try await PrincipleCases.resolve(item.reference, policy: item.policy, in: library) }
            catch {
                try Task.checkCancellation()
                blocked.insert(item.id)
            }
        }
        return blocked
    }

    private func commit(_ review: Review) {
        guard job == nil else { return }
        notice = ""
        let name = review.author, text = review.reason, until = review.deadline
        job = Task { @MainActor in
            defer { job = nil }
            do {
                try await PrincipleReconcile.apply(review.contract, action: review.action, author: name, reason: text, deadline: until,
                                                   current: { study }, file: file, recheck: { try await recheck() })
                self.review = nil
                reason = ""
                notice = "기록했습니다. 이전 판정은 이력에 그대로 남아 있습니다."
            } catch {
                if Task.isCancelled { return }
                // 결과 불명이면 같은 승인을 다시 쓰지 않는다. 검토를 닫고 다시 읽어 확인하게 한다.
                if let failure = error as? PrincipleApplyError, failure == .unknown { self.review = nil }
                notice = error.localizedDescription
            }
            load()
        }
    }
}
