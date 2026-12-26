import SwiftUI

private struct MobileInboxState: Decodable, Equatable {
    struct Device: Decodable, Identifiable, Equatable {
        let id, code, scope: String
        let expires: TimeInterval
    }
    struct Receipt: Decodable, Identifiable, Equatable {
        let id, task, action, status, project, agent: String
        let at: TimeInterval
        var title: String {
            switch action {
            case "resume": return "이어보기"
            case "prompt": return "질문 전송"
            case "start": return "채팅 시작"
            case "enable": return "작업 기억 켜기"
            case "disable": return "작업 기억 삭제"
            default: return "요청"
            }
        }
        var result: String {
            switch status {
            case "selected": return "열기 대기 · 선택 후 5분"
            case "opened": return "기존 창 열림"
            case "expired": return "선택 만료 · 휴대폰에서 다시 선택하세요"
            case "processing", "opening": return "처리 중"
            case "not_sent": return "전송 전 거부"
            case "sent": return "전달 확인"
            case "checked": return "Mac에서 확인함"
            default: return "결과 미확인 · 재실행하지 말고 Herdr에서 확인하세요"
            }
        }
    }
    let devices: [Device]
    let receipts: [Receipt]
    let project, agent: String
}

struct MobileInbox: View {
    let sharing: Bool
    let protectingDraft: Bool
    let selectProject: (String, String) -> Void
    @ObservedObject private var model = HerdrModel.shared
    @Environment(\.scenePhase) private var phase
    @ViewState private var list: MobileInboxState?
    @ViewState private var issue = ""
    @ViewState private var message = ""
    @ViewState private var revision = 0
    @ViewState private var writing = false
    @ViewState private var approval: [String] = []
    @ViewState private var explanation = ""

    @MainActor private func update(_ action: [String] = ["list"]) async {
        guard !writing else { return }
        let read = action == ["list"]
        if !read { writing = true; message = "" }
        defer { if !read { writing = false } }
        revision += 1
        let ticket = revision
        do {
            let result = try await Task.detached(priority: .utility) {
                try JSONDecoder().decode(MobileInboxState.self, from: queryData("spaces", ["mobile"] + action))
            }.value
            guard ticket == revision else { return }
            if list != result { list = result }
            issue = ""
            if !result.project.isEmpty {
                selectProject(result.project, result.agent)
                message = "Herdr에서 같은 작업을 선택했습니다. 대화나 입력은 복원하지 않습니다."
            } else if action.first == "revoke" {
                message = "기기 접근을 회수했습니다. 이미 시작된 작업은 계속됩니다."
            } else if action.first == "allow" {
                message = "연결했습니다. 휴대폰은 상태 조회 화면에서 시작합니다."
            }
        } catch {
            guard ticket == revision else { return }
            issue = read ? "기기와 처리 기록을 읽지 못했습니다. 연결 상태를 다시 확인하세요."
                : "대상·공유·권한이 바뀌었거나 결과가 확인되지 않았습니다. 재시도 전에 기록과 Herdr를 확인하세요."
        }
    }

    private func ask(_ action: [String], _ detail: String) {
        approval = action
        explanation = detail
    }

    private func deviceRow(_ device: MobileInboxState.Device) -> some View {
        let pending = device.scope == "pending"
        let code = "기기 확인 번호 \(device.code)"
        let deadline = Date(timeIntervalSince1970: device.expires).formatted(date: .omitted, time: .standard)
        return VStack(alignment: .leading, spacing: 6) {
            Text(code).font(.headline.monospacedDigit())
            Text(pending ? "\(deadline)까지 내 휴대폰의 번호와 대조하세요." : "\(device.scope == "chat" ? "상태 및 개인 채팅" : "상태 조회") · \(deadline)까지")
                .font(.callout).foregroundStyle(.secondary)
            if pending {
                Button("번호 일치 · 상태 조회만 허용…") {
                    ask(["allow", device.id, "status"], "\(code) · \(deadline)까지 확인\n이 휴대폰에 개인 작업 상태 조회와 Mac 이어보기 선택만 허용합니다. 대화와 파일은 공유하지 않습니다. 8시간 또는 공유 중지까지 유효합니다.")
                }
                Button("번호 일치 · 개인 채팅도 허용…") {
                    ask(["allow", device.id, "chat"], "\(code) · \(deadline)까지 확인\n8시간 또는 공유 중지까지 개인 저장소 목록·파일 이름·작업 기억 조회, 기록 삭제와 기존 권한의 채팅 시작·전송을 허용합니다. 모델 제공자에게 자료가 전송되고 사용량이 차감될 수 있습니다. 실행기 권한은 바뀌지 않습니다.")
                }
            }
            Button(pending ? "거절" : "기기 회수", role: .destructive) {
                Task { await update(["revoke", device.id]) }
            }.accessibilityLabel("\(code) \(pending ? "거절" : "기기 회수")")
        }
    }

    private func receiptRow(_ row: MobileInboxState.Receipt) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text("\(row.title) · 대상 \(row.task)").font(.headline)
            if let project = model.list?.projects.first(where: { $0.id == row.project && $0.personalAllowed }) {
                let agent = project.agents.first { $0.id == row.agent }
                Text(verbatim: project.name + (agent.map { " · " + $0.displayName } ?? ""))
                    .font(.callout)
            }
            Text("\(row.result) · 요청 \(row.id.prefix(8)) · \(Date(timeIntervalSince1970: row.at).formatted())")
                .font(.callout).foregroundStyle(.secondary)
            if sharing && row.status == "selected" {
                Button("Mac에서 같은 작업 열기", systemImage: "macwindow") {
                    Task { await update(["open", row.id]) }
                }.disabled(protectingDraft)
                    .accessibilityLabel("대상 \(row.task) Mac에서 같은 작업 열기")
                if protectingDraft {
                    WBNotice("현재 대화의 초안이나 전송을 먼저 마무리하세요.", symbol: "bubble.left")
                }
            } else if row.status == "uncertain" {
                Button("Herdr에서 처리 여부 확인함…") {
                    ask(["checked", row.id], "대상 \(row.task) · 요청 \(row.id.prefix(8))\nMac에서 실제 처리 여부를 직접 확인했을 때만 미확인 표시를 해제하세요. 작업을 다시 실행하거나 성공으로 간주하지 않습니다.")
                }
            }
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if sharing, let list {
                ForEach(list.devices) { device in deviceRow(device) }
            }
            if let list, !list.receipts.isEmpty {
                Text("모바일 처리 영수증").font(.headline)
                ForEach(list.receipts) { row in receiptRow(row) }
            }
            if writing { WBInlineProgress("기기와 요청 확인 중…") }
            if !message.isEmpty { WBNotice(message) }
            if !issue.isEmpty { WBNotice(issue, symbol: "exclamationmark.triangle", tint: .orange) }
            if sharing || !issue.isEmpty || list?.receipts.isEmpty == false {
                Button("기기와 영수증 다시 확인", systemImage: "arrow.clockwise") { Task { await update() } }
            }
        }
        .disabled(writing)
        .confirmationDialog("이 Mac에서 직접 확인했나요?", isPresented: Binding(
            get: { !approval.isEmpty }, set: { if !$0 { approval = [] } }
        ), titleVisibility: .visible, presenting: approval.isEmpty ? nil : approval) { args in
            Button(args.first == "allow" ? "이 범위로 허용" : "확인 기록") { Task { await update(args) } }
            Button("취소", role: .cancel) {}
        } message: { _ in Text(explanation) }
        .task(id: sharing && phase == .active) {
            await update()
            while sharing && phase == .active && !Task.isCancelled {
                do { try await Task.sleep(for: .seconds(3)) } catch { return }
                await update()
            }
        }
    }
}
