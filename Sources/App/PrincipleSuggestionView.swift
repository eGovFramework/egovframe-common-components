import SwiftUI

/// 근거 태그·관련 사례·중복 계보 제안. 이유와 근거 위치를 보여 주고, 사용자가 고른 제안만 검토 후 반영한다.
/// 반영은 철회할 수 있으며, 철회해도 원문과 이전 분류로 정확히 돌아간다.
@MainActor struct PrincipleSuggestionView: View {
    typealias Record = PrincipleSuggestionRecord
    @Binding var study: PrincipleStudy
    @ObservedObject var library: KnowledgeStore
    let visible: Set<UUID>
    let labels: [UUID: String]
    var checking = false
    var file = PrincipleAdjustmentFile()

    private struct Review: Equatable {
        enum Target: Equatable { case item(String), record(UUID) }
        let target: Target
        let contract: PrincipleContract
        let summary: String
    }

    @ViewState private var log = PrincipleAdjustmentLog()
    @ViewState private var loadError = ""
    @ViewState private var review: Review?
    @ViewState private var job: Task<Void, Never>?
    @ViewState private var notice = ""

    private var hidden: Set<UUID> { Set(study.cases.map(\.id)).subtracting(visible) }
    private var tags: [UUID: String] {
        Dictionary(study.cases.map { ($0.id, library.catalog.marks[$0.reference.documentID]?.tags ?? "") },
                   uniquingKeysWith: { first, _ in first })
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("근거 태그 · 관련 사례 · 중복 제안").font(.headline)
            Text("제안은 이유와 근거 위치를 함께 보여 주며, 선택한 것만 검토 후 반영됩니다. 취소하거나 철회하면 원문과 기존 분류는 그대로입니다. 접근 범위가 다른 문서는 병합하지 않습니다.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            if !loadError.isEmpty {
                Label(loadError, systemImage: "exclamationmark.triangle").foregroundStyle(.orange)
                Button("조정 기록 다시 읽기") { load() }
            } else if checking {
                ProgressView("원문과 접근 권한 확인 중 · 제안을 숨깁니다").controlSize(.small)
            } else { content }
            if !notice.isEmpty { Text(notice).font(.callout).textSelection(.enabled) }
        }
        .onAppear { load() }
        .onChange(of: study.id) { review = nil; notice = ""; load() }
        .onDisappear { job?.cancel() }
    }

    @ViewBuilder private var content: some View {
        let items = PrincipleSuggestions.items(study: study, hidden: hidden, labels: labels, tags: tags, log: log)
        let applied = log.activeSuggestions(study.projectID, study.id)
        if items.isEmpty && applied.isEmpty {
            Text("지금 제안할 태그·관계·중복이 없습니다.").foregroundStyle(.secondary)
        }
        ForEach(items) { item in
            GroupBox {
                VStack(alignment: .leading, spacing: 6) {
                    Label(item.kind.rawValue + " · " + item.value, systemImage: symbol(item.kind)).font(.headline)
                    Text("이유 · " + item.reason).fixedSize(horizontal: false, vertical: true)
                    if !item.location.isEmpty { Text("근거 위치 · " + item.location).font(.caption).foregroundStyle(.secondary) }
                    if item.kind != .relation {
                        Text("변경 · ‘\(item.before.isEmpty ? "없음" : item.before)’ → ‘\(item.after)’").font(.caption)
                    }
                    if let blocked = item.blocked {
                        Label(blocked, systemImage: "nosign").font(.callout).foregroundStyle(.secondary)
                    } else if let review, review.target == .item(item.id) {
                        confirm(review) { applyItem(item, review) }
                    } else {
                        Button("반영 검토") {
                            notice = ""
                            review = Review(target: .item(item.id),
                                            contract: PrincipleSuggestions.contract(for: item, now: Date()),
                                            summary: item.kind.rawValue + " · " + item.value)
                        }.disabled(job != nil)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
        if !applied.isEmpty {
            Text("반영한 제안 · 철회할 수 있습니다").font(.subheadline.weight(.medium))
            ForEach(applied) { record in
                VStack(alignment: .leading, spacing: 4) {
                    if !visible.contains(record.subject) || record.other.map({ !visible.contains($0) }) == true ||
                        record.version != study.version || !study.cases.contains(where: { $0.id == record.subject && $0.reference.documentID == record.document }) {
                        Label("접근 회수됨 · 제안 내용을 숨겼습니다 · \(record.at.formatted())", systemImage: "lock.slash")
                    } else {
                        if let other = record.other, let first = labels[record.subject], let second = labels[other] {
                            Label(first + " ↔ " + second, systemImage: "link").textSelection(.enabled)
                        }
                        Text(verbatim: "\(record.kind.rawValue) · ‘\(record.before.isEmpty ? "없음" : record.before)’ → ‘\(record.after)’ · \(record.at.formatted())")
                            .textSelection(.enabled)
                    }
                    if let review, review.target == .record(record.id) {
                        confirm(review) { withdraw(record, review) }
                    } else {
                        Button("철회 검토") {
                            notice = ""
                            review = Review(target: .record(record.id),
                                            contract: PrincipleSuggestions.contract(withdrawing: record, state: state(record), now: Date()),
                                            summary: "반영 이전 값으로 복원")
                        }.disabled(job != nil)
                    }
                }.font(.caption)
            }
        }
    }

    private func confirm(_ review: Review, action: @escaping () -> Void) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("검토한 차이 · " + review.summary).font(.callout.weight(.medium))
            Text("승인 만료 \(review.contract.expires.formatted(date: .omitted, time: .shortened)) · 적용 직전에 권한·판본·현재 값을 다시 확인합니다.")
                .font(.caption).foregroundStyle(.secondary)
            HStack {
                Button("승인하고 적용", action: action)
                    .keyboardShortcut(.return, modifiers: .command).buttonStyle(.borderedProminent).disabled(job != nil)
                Button("검토 취소") { self.review = nil }.keyboardShortcut(.cancelAction)
                if job != nil { ProgressView().controlSize(.small) }
            }
        }
    }

    private func symbol(_ kind: Record.Kind) -> String {
        switch kind {
        case .tag: return "tag"
        case .relation: return "link"
        case .duplicate: return "square.on.square"
        }
    }

    private func load() {
        do { log = try file.read(); loadError = "" }
        catch { loadError = "조정 기록을 읽을 수 없어 제안을 표시하지 않습니다. " + error.localizedDescription }
    }

    private func state(_ record: Record) -> String? {
        switch record.kind {
        case .tag: return library.catalog.marks[record.document]?.tags ?? ""
        case .duplicate: return study.cases.first { $0.id == record.subject }?.lineage ?? record.before
        case .relation: return record.after
        }
    }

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

    // 분류 변경은 원문을 다시 확인한 뒤에만 한다. 현재 값이 검토 때와 다르면 덮어쓰지 않는다.
    private func setTags(_ id: UUID, from old: String, to new: String) async throws {
        guard let entry = study.cases.first(where: { $0.id == id }) else { throw PrincipleApplyError.changed("사례") }
        let evidence = try await PrincipleCases.resolve(entry.reference, policy: entry.policy, in: library)
        try Task.checkCancellation()
        guard study.cases.contains(entry) else { throw PrincipleApplyError.changed("사례") }
        var mark = library.mark(evidence.hit)
        guard mark.tags == old else { throw PrincipleApplyError.changed("문서 분류") }
        mark.tags = new
        guard library.setMark(evidence.hit, mark) else { throw PrincipleApplyError.refused("저장소 연결을 확인한 뒤 다시 시도하세요.") }
    }

    private func setLineage(_ id: UUID, from old: String, to new: String) throws {
        guard let index = study.cases.firstIndex(where: { $0.id == id }), study.cases[index].lineage == old else {
            throw PrincipleApplyError.changed("계보")
        }
        study.cases[index].lineage = new
    }

    private func applyItem(_ item: PrincipleSuggestions.Item, _ review: Review) {
        guard job == nil else { return }
        notice = ""
        job = Task { @MainActor in
            defer { job = nil }
            do {
                try await PrincipleSuggestions.apply(review.contract, item: item.id, current: { study }, labels: { labels },
                                                     tags: { tags }, file: file, recheck: { try await recheck() },
                                                     commit: { chosen in
                    switch chosen.kind {
                    case .tag: try await setTags(chosen.subject, from: chosen.before, to: chosen.after)
                    case .duplicate: try setLineage(chosen.subject, from: chosen.before, to: chosen.after)
                    case .relation: break
                    }
                })
                self.review = nil
                notice = "반영했습니다. 철회하면 이전 값으로 돌아갑니다."
            } catch { finish(error) }
            load()
        }
    }

    private func withdraw(_ record: Record, _ review: Review) {
        guard job == nil else { return }
        notice = ""
        job = Task { @MainActor in
            defer { job = nil }
            do {
                try await PrincipleSuggestions.withdraw(record, contract: review.contract, state: { state(record) }, file: file,
                                                        restore: { target in
                    switch target.kind {
                    case .tag: try await setTags(target.subject, from: target.after, to: target.before)
                    case .duplicate: try setLineage(target.subject, from: target.after, to: target.before)
                    case .relation: break
                    }
                })
                self.review = nil
                notice = "철회했습니다. 이전 값으로 복원했고 철회 기록도 남겼습니다."
            } catch { finish(error) }
            load()
        }
    }

    private func finish(_ error: Error) {
        if Task.isCancelled { return }
        // 결과 불명이면 같은 승인을 다시 쓰지 않도록 검토를 닫는다.
        if let failure = error as? PrincipleApplyError, failure == .unknown { review = nil }
        notice = error.localizedDescription
    }
}
