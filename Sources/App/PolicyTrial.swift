import SwiftUI

struct PolicyTrial: View {
    let input: [String: Any]
    let ready: Bool

    private struct Snapshot: Decodable {
        let revision, status, target, decision: String
        let deadline: TimeInterval
        let canRestore: Bool
    }

    @ViewState private var current: Snapshot?
    @ViewState private var approving = false
    @ViewState private var busy = false
    @ViewState private var error = ""
    @ViewState private var evaluated: [String] = []

    private var probe: [String] {
        [input["address"] as? String ?? "", input["country"] as? String ?? ""]
    }

    var body: some View {
        Section("격리 접근 정책 · 단일 시험 환경") {
            Text("이 앱의 시험 환경만 변경합니다. 실제 방화벽이나 원격 서비스에는 적용하지 않습니다. 관리 연결을 60초 안에 확인하지 않으면 앱을 종료해도 마지막 확정 정책으로 복원합니다.")
                .font(.caption).foregroundStyle(.secondary)
            if let current {
                Text(current.status).font(.headline)
                Text(current.target)
                if current.deadline > 0 {
                    LabeledContent("자동 복원 시각") { Text(Date(timeIntervalSince1970: current.deadline), style: .time) }
                    Text("테스트 IP와 국가 코드에 관리 연결 정보를 입력하고 활성 정책을 판정하세요.")
                } else {
                    Button("검토한 정책 배포…") { approving = true }.disabled(!ready)
                }
                if evaluated == probe && !current.decision.isEmpty {
                    Text("활성 정책: \(current.decision)")
                    if current.deadline > 0 && current.decision.hasPrefix("허용 ·") {
                        Button("관리 연결 확인 및 확정") { run("confirm") }
                    }
                }
                Button("활성 정책으로 테스트 IP 판정") { run("evaluate") }.disabled(probe[0].isEmpty)
                if current.canRestore {
                    Button("이전 확정 정책 복원", role: .destructive) { run("restore") }
                }
            }
            Button("격리 상태 새로고침") { run("status") }
            if !error.isEmpty { Text(error).foregroundStyle(.red) }
        }
        .disabled(busy)
        .alert("격리 환경의 활성 정책을 교체할까요?", isPresented: $approving) {
            Button("취소", role: .cancel) {}
            Button("승인 및 배포") { run("deploy") }.disabled(!ready)
        } message: {
            Text(["device", "service", "path", "owner", "reason"].compactMap { input[$0] as? String }.joined(separator: " · "))
        }
        .task { await request("status") }
        .task(id: current?.deadline) {
            guard let deadline = current?.deadline, deadline > 0 else { return }
            let delay = max(0, deadline - Date().timeIntervalSince1970) + 0.2
            do { try await Task.sleep(for: .seconds(delay)) } catch { return }
            await request("status")
        }
    }

    private func run(_ action: String) {
        Task { await request(action) }
    }

    @MainActor private func request(_ action: String) async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        error = ""
        var args = action == "deploy" ? input : [:]
        if action == "deploy" { args["approved"] = true }
        if action == "confirm" { args["confirmed"] = true }
        if action == "confirm" || action == "evaluate" {
            args["address"] = probe[0]
            args["country"] = probe[1]
        }
        args["revision"] = current?.revision
        do {
            let payload = String(decoding: try JSONSerialization.data(withJSONObject: args), as: UTF8.self)
            current = try await Task.detached(priority: .utility) {
                let data = try queryData("policy-trial", [action], input: payload)
                return try JSONDecoder().decode(Snapshot.self, from: data)
            }.value
            evaluated = action == "evaluate" ? probe : []
        } catch {
            self.error = error.localizedDescription
            evaluated = []
        }
    }
}
