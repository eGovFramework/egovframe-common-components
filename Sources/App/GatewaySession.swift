import Foundation

actor GatewayBilling {
    static let shared = GatewayBilling()
    private var active = Set<CloudGateway>()

    struct Receipt {
        let reply: CloudGateway.Reply
        let before: Decimal
        let after: Decimal?
    }

    func submit(provider: CloudGateway, key: Data, model: String, prompt: String, reserve: Int,
                throughOMP: Bool, anthropic: Bool, toolProbe: Bool) async throws -> Receipt {
        guard !throughOMP || !toolProbe else { throw CloudGateway.Failure("도구 왕복은 앱에서만 시험할 수 있습니다.") }
        guard active.insert(provider).inserted else { throw CloudGateway.Failure("같은 제공자에서 승인된 응답을 기다리고 있습니다.") }
        defer { active.remove(provider) }
        let session = throughOMP ? try GatewaySession() : nil
        defer { session?.close() }
        if let session { try await session.authorize(provider: provider, model: model, prompt: prompt) }
        try Task.checkCancellation()
        let refreshed = try await provider.balance(provider.request(.balance, key: key))
        guard refreshed.available > Decimal(reserve) else { throw CloudGateway.Failure("사용 가능 잔액이 예비량 이하입니다.") }
        try Task.checkCancellation()
        let endpoint: CloudGateway.Resource = anthropic ? .anthropicTest : .test
        var phase = GatewayToolProbe.Phase.text
        if toolProbe {
            let first = try await provider.request(endpoint, key: key, model: model, prompt: prompt, phase: .request)
            let id = try GatewayToolProbe.callID(first, anthropic: anthropic)
            try Task.checkCancellation()
            let balance = try await provider.balance(provider.request(.balance, key: key))
            guard balance.available > Decimal(reserve) else {
                throw CloudGateway.Failure("첫 응답 후 잔액이 예비량 이하입니다. 도구 결과를 전송하지 않았습니다.")
            }
            phase = .result(id)
        }
        try Task.checkCancellation()
        let data = try await provider.request(endpoint, key: key, model: model, prompt: prompt, phase: phase)
        if toolProbe { try GatewayToolProbe.requireFinalText(data, anthropic: anthropic) }
        let reply = try CloudGateway.decodeReply(data, anthropic: anthropic)
        guard let text = reply.choices.first?.message.content, !text.isEmpty, text.utf8.count <= 65536 else {
            throw CloudGateway.Failure("확인 가능한 텍스트 응답이 없습니다. 사용량을 먼저 확인하세요.")
        }
        if let session { try await session.deliver(text) }
        let after = try? await provider.balance(provider.request(.balance, key: key))
        return Receipt(reply: reply, before: refreshed.available, after: after?.available)
    }
}

// Only the approved public text and the returned answer cross this process boundary.
private final class GatewaySession: @unchecked Sendable {
    private let process = Process()
    private let input = Pipe(), output = Pipe()
    init() throws {
        guard let script = Bundle.main.url(forResource: "gateway_session", withExtension: "py") else {
            throw CloudGateway.Failure("OMP 연결 도구를 찾을 수 없습니다.")
        }
        process.executableURL = URL(fileURLWithPath: "/usr/bin/python3")
        process.arguments = ["-I", "-B", script.path]
        process.environment = ["PATH":"/usr/bin:/bin:/usr/sbin:/sbin:/opt/homebrew/bin:/usr/local/bin",
                               "HOME":FileManager.default.homeDirectoryForCurrentUser.path,"USER":NSUserName()]
        process.standardInput = input
        process.standardOutput = output
        process.standardError = FileHandle.nullDevice
        try process.run()
    }
    func close() { try? input.fileHandleForWriting.close() }
    private func send(_ body: [String:String], expecting state: String) async throws {
        try Task.checkCancellation()
        try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) { [self] in
                var message = try JSONEncoder().encode(body)
                message.append(10)
                try input.fileHandleForWriting.write(contentsOf: message)
                let data = try output.fileHandleForReading.read(upToCount: state.utf8.count + 1)
                guard data == Data((state + "\n").utf8) else {
                    throw CloudGateway.Failure(state == "approved" ? "격리된 OMP 세션에서 모델과 질문을 확인하지 못했습니다. 과금 요청을 보내지 않았습니다." : "제공자 응답 이후 OMP 수신이 확인되지 않았습니다. 재시도 전에 사용량을 확인하세요.")
                }
            }.value
        } onCancel: { [self] in close() }
        try Task.checkCancellation()
    }
    func authorize(provider: CloudGateway, model: String, prompt: String) async throws {
        try await send(["provider":provider == .baze ? "baze" : "compute-cheap", "model":model, "prompt":prompt], expecting: "approved")
    }
    func deliver(_ text: String) async throws { try await send(["answer":text], expecting: "received") }
}
