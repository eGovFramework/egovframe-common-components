import SwiftUI

struct HandoffTarget: Decodable, Identifiable, Equatable, Sendable {
    let id, label: String
    let ready: Bool
}

struct HandoffReceipt: Decodable, Identifiable, Sendable {
    let id, action, result: String
    let epoch, at: Int
    let pending: Bool
    let generation: Int?
    let sha, check, reviewer: String?
    let before, after, servers: [String]?

    var observation: String {
        guard let before, let after, let servers else { return result }
        let previous = before.joined(separator: ", ")
        let current = after.isEmpty ? "확인 불가" : after.joined(separator: ", ")
        let herdr = servers.isEmpty ? "없음" : servers.joined(separator: ", ")
        return "\(result)\n정리 전 탭 · \(previous)\n조회한 탭 · \(current)\n정리 전 Herdr 서버·표면 · \(herdr)"
    }
}

struct HandoffCard: Decodable, Sendable {
    let id, revision, actor, sha, location, check: String
    let confirmed, unknown, reason, issue, next, scope, reviewer, recovery, owner: String
    let tab, cleanup: String
    let holding: Bool
    let generation, children, epoch, until: Int
    let actions: [String]
    let targets: [HandoffTarget]
    let history: [HandoffReceipt]
}

struct HandoffPlan: Decodable, Identifiable, Sendable {
    let id, action, revision, scope: String
    let expires, until: Int
    let target: HandoffTarget?

    func matches(_ card: HandoffCard, at now: Date) -> Bool {
        guard card.revision == revision, card.actions.contains(action),
              now.timeIntervalSince1970 < Double(min(expires, until)) else { return false }
        if action == "transfer" {
            guard let target else { return false }
            return target.ready && card.targets.contains(target)
        }
        return target == nil
    }
}

private func handoffTime(_ stamp: Int) -> String {
    Date(timeIntervalSince1970: TimeInterval(stamp)).formatted(date: .abbreviated, time: .standard)
}

private enum HandoffAPI {
    static let session = UUID().uuidString.replacingOccurrences(of: "-", with: "").lowercased()
    struct Fault: Decodable { let error: String }
    static func query<T: Decodable & Sendable>(_ data: [String: String], approve: Bool = false) async throws -> T {
        var payload: [String: Any] = data
        payload["session"] = session
        payload["actor"] = "user"
        if approve { payload["approved"] = true }
        let input = String(decoding: try JSONSerialization.data(withJSONObject: payload), as: UTF8.self)
        return try await Task.detached(priority: .userInitiated) {
            let reply = try queryData("team-run", ["handoff"], input: input)
            let decoder = JSONDecoder()
            if let fault = try? decoder.decode(Fault.self, from: reply) { throw SprintIssue(fault.error) }
            return try decoder.decode(T.self, from: reply)
        }.value
    }
}

struct HerdrHandoffRoster: View {
    private struct Roster: Decodable, Sendable { let targets: [HandoffTarget]; let issue: String }
    let project: String
    @ViewState private var roster: Roster?
    @ViewState private var busy = false
    @ViewState private var error = ""

    var body: some View {
        DisclosureGroup("Herdr 실행자 · OMP, Claude, Codex") {
            VStack(alignment: .leading, spacing: 6) {
                Button("이 프로젝트의 실행 영수증 조회") { load() }.disabled(busy)
                Text("현재 권한과 실행이 일치하는 세션만 표시합니다. 입력·공유 상태와 하위 실행을 증명할 수 없는 Herdr 탭은 직접 정리하세요.")
                    .font(.caption).foregroundStyle(.secondary)
                if busy { ProgressView().controlSize(.small) }
                if !error.isEmpty { Text(error).foregroundStyle(.orange) }
                if let roster {
                    if !roster.issue.isEmpty { Text(roster.issue).foregroundStyle(.orange) }
                    else if roster.targets.isEmpty { Text("일치하는 실행 영수증이 없습니다.") }
                    ForEach(roster.targets) { target in
                        HStack {
                            Text(target.label + (target.ready ? " · 입력 대기" : " · 진행 또는 확인 필요"))
                            Button("기존 탭 이동") { load(target.id) }.disabled(busy)
                                .accessibilityLabel("\(target.label) 기존 탭 이동")
                        }
                    }
                }
            }.frame(maxWidth: .infinity, alignment: .leading)
        }
    }

    private func load(_ target: String = "") {
        busy = true
        error = ""
        Task { @MainActor in
            defer { busy = false }
            do {
                let result: Roster = try await HandoffAPI.query(["project": project, "target": target,
                                                              "phase": target.isEmpty ? "roster" : "focusHerdr"])
                roster = result
            } catch { roster = nil; self.error = error.localizedDescription }
        }
    }
}

struct ExecutionHandoff: View {
    let project, taskID: String
    var runID = ""
    var changed: () -> Void = {}
    @ViewState private var card: HandoffCard?
    @ViewState private var plan: HandoffPlan?
    @ViewState private var busy = false
    @ViewState private var message = ""
    @ViewState private var outstanding = ""
    @ViewState private var showing = false

    var body: some View {
        DisclosureGroup("담당 전환 · 결과 확인 · 탭 정리") {
            VStack(alignment: .leading, spacing: 8) {
                Text("이 Mac에서만 검토합니다. 입력·명령·대화·로컬 경로·토큰·권한은 넘기지 않습니다. 모델 호출과 추가 비용은 없습니다.")
                    .font(.caption).foregroundStyle(.secondary)
                HStack {
                    Button("인계 카드 조회") { load() }.disabled(busy)
                    if !outstanding.isEmpty {
                        Button("같은 영수증 조회") { receipt(outstanding, phase: "receipt") }.disabled(busy)
                        Button("미사용 승인 취소") { receipt(outstanding, phase: "cancel") }.disabled(busy)
                    }
                    if busy { ProgressView().controlSize(.small) }
                }
                if !message.isEmpty { Text(message).foregroundStyle(.orange).textSelection(.enabled) }
                if let card {
                    details(card)
                    if outstanding.isEmpty { actions(card).disabled(busy) }
                    else if card.actions.contains("revoke") {
                        Button("미확인 승인 회수 검토") { prepare("revoke", card) }.disabled(busy)
                    }
                    if !card.history.isEmpty { history(card) }
                }
            }.frame(maxWidth: .infinity, alignment: .leading).padding(.vertical, 4)
        }
        .confirmationDialog("한 번만 승인", isPresented: $showing, titleVisibility: .visible, presenting: plan) { item in
            Button(item.scope, role: item.action == "release" ? .destructive : nil) {
                guard let card, item.matches(card, at: Date()) else {
                    receipt(item.id, phase: "cancel")
                    return
                }
                receipt(item.id, phase: "commit", revision: item.revision)
            }
            Button("취소", role: .cancel) { receipt(item.id, phase: "cancel") }
        } message: { item in
            Text(summary(item))
        }
    }

    @ViewBuilder private func details(_ value: HandoffCard) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("작업 \(value.id) · 실행 \(value.generation)세대 · 담당 \(value.epoch)세대").font(.caption.monospaced())
            Text("실행자 \(value.actor) · 자식 작업 \(value.children)개")
            Text("기준 SHA · \(value.sha.isEmpty ? "확인 전" : value.sha)").font(.caption.monospaced())
            Text("허용 범위 · \(value.scope)\n결과 위치 · \(value.location)\n검사 · \(value.check)")
            Text("확인 · \(value.confirmed)\n미확인 · \(value.unknown)\n검토자 · \(value.reviewer)\n복구 · \(value.recovery)")
            if !value.owner.isEmpty { Text("담당 · \(value.owner)") }
            if value.until > 0 { Text("기한 · \(handoffTime(value.until))") }
            if !value.reason.isEmpty { Text("보류 · \(value.reason)").foregroundStyle(.orange) }
            if !value.issue.isEmpty { Text(value.issue).foregroundStyle(.orange) }
            Text("다음 · \(value.next)").bold()
            if runID.isEmpty {
                if !value.tab.isEmpty {
                    Text("Ghostty 탭 \(value.tab) · \(value.holding ? "전용 대기" : "연결됨")")
                }
                Text(value.cleanup).font(.caption)
            }
        }.textSelection(.enabled)
    }

    @ViewBuilder private func actions(_ value: HandoffCard) -> some View {
        if !value.tab.isEmpty {
            Button("선택한 Ghostty 탭 이동") { load(focus: value.revision) }
        }
        if value.actions.contains("watch") {
            Button("실행 종료 후 전용 탭 대기 검토") { prepare("watch", value) }
        }
        if value.actions.contains("transfer") {
            ForEach(value.targets) { target in
                Button("\(target.label)에 검토 작성권 인계 검토") { prepare("transfer", value, target: target.id) }
            }
        }
        if value.actions.contains("verify") {
            Button("결과·검토자·복구 지점 대조") { prepare("verify", value) }
        }
        if value.actions.contains("release") {
            Button("선택한 탭 \(value.tab) 정리 검토") { prepare("release", value) }
        }
        if value.actions.contains("revoke") { Button("인계·대기 회수 검토") { prepare("revoke", value) } }
    }

    private func history(_ value: HandoffCard) -> some View {
        DisclosureGroup("최근 인계 영수증 · 소유권 이력") {
            ForEach(value.history.reversed()) { row in
                VStack(alignment: .leading) {
                    Text("\(handoffTime(row.at)) · \(row.epoch)세대 · \(row.result)")
                    Text("영수증 \(row.id)").font(.caption.monospaced()).textSelection(.enabled)
                    if let check = row.check, let reviewer = row.reviewer { Text("\(check) · \(reviewer)") }
                    if row.pending || row.action == "release" {
                        Button("처리 영수증·남은 탭 대조") { receipt(row.id, phase: "receipt") }.disabled(busy)
                    }
                }.frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }

    private func summary(_ item: HandoffPlan) -> String {
        guard let card else { return "카드를 다시 조회하세요." }
        let restriction: String
        switch item.action {
        case "watch": restriction = "OMP를 직접 마친 뒤 입력 없는 전용 탭을 최대 10분 대기합니다. 탭 종료는 따로 승인합니다."
        case "release": restriction = "탭 \(card.tab) 한 곳의 대기만 종료합니다. 닫힌 탭은 복원할 수 없습니다. 다른 탭과 Herdr 서버는 유지합니다."
        case "verify": restriction = "결과와 복구 지점을 직접 확인했습니까? 완료 기록만 남기며 재실행·게시하지 않습니다."
        case "revoke": restriction = "기존 세대를 폐기합니다. 탭과 실행 중인 작업을 종료하지 않습니다."
        default: restriction = "\(card.scope)만 허용합니다. 명령·입력·원문·경로·권한은 제외합니다."
        }
        let recipient = item.target?.label ?? (card.owner.isEmpty ? "이 Mac" : card.owner)
        return "\(item.scope)\n작업 \(card.id) · 실행 \(card.generation)세대\n대상 \(recipient) · 0원\n승인 만료 \(handoffTime(item.expires)) · 범위 만료 \(handoffTime(item.until))\n\(restriction)"
    }

    private func request(_ phase: String) -> [String:String] {
        ["phase": phase, "project": project, "taskID": taskID, "runID": runID]
    }

    private func load(focus: String = "", notice: String = "") {
        busy = true
        message = notice
        var payload = request(focus.isEmpty ? "inspect" : "focus")
        payload["revision"] = focus
        Task { @MainActor in
            defer { busy = false }
            do {
                let result: HandoffCard = try await HandoffAPI.query(payload)
                card = result
            } catch { card = nil; message = notice + " " + error.localizedDescription }
        }
    }

    private func prepare(_ action: String, _ value: HandoffCard, target: String = "") {
        busy = true
        message = ""
        var payload = request("plan")
        payload["action"] = action
        payload["target"] = target
        payload["revision"] = value.revision
        Task { @MainActor in
            defer { busy = false }
            do {
                let item: HandoffPlan = try await HandoffAPI.query(payload)
                guard item.matches(value, at: Date()) else { throw SprintIssue("승인이 만료되었습니다. 다시 조회하세요.") }
                plan = item
                showing = true
            } catch { card = nil; message = error.localizedDescription }
        }
    }

    private func receipt(_ id: String, phase: String, revision: String = "") {
        busy = true
        plan = nil
        outstanding = id
        var payload = request(phase)
        payload["request"] = id
        payload["revision"] = revision
        Task { @MainActor in
            do {
                let row: HandoffReceipt = try await HandoffAPI.query(payload, approve: phase == "commit")
                if row.pending {
                    message = row.result
                    busy = false
                } else {
                    outstanding = ""
                    changed()
                    load(notice: row.observation)
                }
            } catch {
                busy = false
                message = "처리 응답 미확인 · 다시 실행하지 말고 같은 영수증을 조회하세요. \(error.localizedDescription)"
            }
        }
    }
}
