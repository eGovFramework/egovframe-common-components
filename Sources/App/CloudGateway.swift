import SwiftUI
import Security

private final class GatewayRedirectPolicy: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask, willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest, completionHandler: @escaping (URLRequest?) -> Void) { completionHandler(nil) }
}

enum CloudGateway: String, CaseIterable, Codable {
    case baze = "BAZE", compute = "Compute Cheap"
    var host: String { self == .baze ? "api.baze.co" : "inference.compute.cheap" }
    var console: URL { URL(string: self == .baze ? "https://app.baze.co/auth" : "https://compute.cheap/app/api-keys")! }
    var service: String { "local.maru.gateway." + host }
    var target: KeyTarget { .init(service: service, base: host) }
    enum Resource { case models, balance, test }
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ message: String) { errorDescription = message }
    }
    struct Catalog: Decodable {
        struct Model: Decodable { let id: String; let type: String? }
        let data: [Model]
    }
    struct Credits: Decodable {
        struct Total: Decodable { let remaining: Decimal; let used: Decimal? }
        let total: Total
    }
    struct WalletReply: Decodable {
        struct Wallet: Decodable {
            let spendableNanocredits, activeReservationsNanocredits, provisionalUsageNanocredits: String
            let state: String
            let calculatedAt: String
        }
        struct Usage: Decodable {
            struct Summary: Decodable { let inputTokens, cachedTokens, outputTokens: String }
            let summary: Summary
        }
        let wallet: Wallet
        let usage: Usage?
    }
    struct Balance: Equatable { let available: Decimal; let details: String }
    struct Reply: Decodable {
        struct Choice: Decodable {
            struct Message: Decodable { let content: String? }
            let message: Message
        }
        struct Tokens: Decodable { let prompt_tokens, completion_tokens: Int }
        let choices: [Choice]
        let usage: Tokens?
    }
    func url(_ resource: Resource) -> URL {
        let path: String
        switch (self, resource) {
        case (.baze, .models): path = "/v1/gateway/models/?type=llm"
        case (.baze, .balance): path = "/v1/gateway/credits/"
        case (.baze, .test): path = "/v1/gateway/chat/completions/"
        case (.compute, .models): path = "/v1/models"
        case (.compute, .balance): path = "/v1/me/usage?limit=1"
        case (.compute, .test): path = "/v1/chat/completions"
        }
        return URL(string: "https://" + host + path)!
    }
    func catalog(_ bytes: Data) throws -> [String] {
        let models = try JSONDecoder().decode(Catalog.self, from: bytes).data
        return Set(models.compactMap { model -> String? in
            guard model.type == nil || model.type == "llm", !model.id.isEmpty, model.id.utf8.count <= 256,
                  model.id.unicodeScalars.allSatisfy({ !CharacterSet.controlCharacters.contains($0) }) else { return nil }
            return model.id
        }).sorted()
    }
    func balance(_ bytes: Data) throws -> Balance {
        if self == .baze {
            let total = try JSONDecoder().decode(Credits.self, from: bytes).total
            return Balance(available: total.remaining, details: total.used.map { "사용 \($0) 크레딧" } ?? "사용량 미제공")
        }
        func amount(_ text: String) throws -> Decimal {
            guard (1...30).contains(text.utf8.count), text.utf8.allSatisfy({ (48...57).contains($0) }),
                  let number = Decimal(string: text, locale: Locale(identifier: "en_US_POSIX")) else { throw Failure("잔액 형식 오류") }
            return number / 1_000_000_000
        }
        let account = try JSONDecoder().decode(WalletReply.self, from: bytes)
        let wallet = account.wallet
        guard wallet.state == "active" else { throw Failure("사용할 수 없는 계정입니다.") }
        var detail = "예약 \(try amount(wallet.activeReservationsNanocredits)) · 잠정 사용 \(try amount(wallet.provisionalUsageNanocredits)) USD · \(wallet.calculatedAt)"
        if let usage = account.usage?.summary {
            detail += "\n입력 \(usage.inputTokens) · 캐시 \(usage.cachedTokens) · 출력 \(usage.outputTokens) 토큰"
        }
        return Balance(available: try amount(wallet.spendableNanocredits), details: detail)
    }
    private var match: [String:Any] {
        [kSecClass as String: kSecClassGenericPassword, kSecAttrAccount as String: NSUserName(), kSecAttrService as String: service]
    }
    func forget() throws {
        let status = SecItemDelete(match as CFDictionary)
        guard status == errSecSuccess || status == errSecItemNotFound else { throw Failure("키체인에서 삭제할 수 없습니다.") }
    }
    func stored() throws -> Data {
        var result: CFTypeRef?
        let query = match.merging([kSecReturnData as String: true]) { _, new in new }
        guard SecItemCopyMatching(query as CFDictionary, &result) == errSecSuccess, let key = result as? Data else {
            throw Failure("저장된 키가 없거나 키체인 접근이 거부됐습니다.")
        }
        return key
    }
    func request(_ resource: Resource, key: Data, model: String? = nil) async throws -> Data {
        guard (1...4096).contains(key.count), key.allSatisfy({ (33...126).contains($0) }) else { throw Failure("키 형식을 확인하세요.") }
        _ = try await Task.detached(priority: .userInitiated) { try query("ai", ["gateway-guard"]) }.value
        try Task.checkCancellation()
        let config = URLSessionConfiguration.ephemeral
        config.httpShouldSetCookies = false
        config.urlCredentialStorage = nil
        config.urlCache = nil
        config.timeoutIntervalForResource = 30
        let session = URLSession(configuration: config, delegate: GatewayRedirectPolicy(), delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        var request = URLRequest(url: url(resource))
        request.setValue("Bearer " + String(decoding: key, as: UTF8.self), forHTTPHeaderField: "Authorization")
        if resource == .test {
            guard let model, !model.isEmpty else { throw Failure("모델을 선택하세요.") }
            request.httpMethod = "POST"
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: ["model":model, "messages":[["role":"user", "content":"Reply only with OK."]], "max_tokens":16, "stream":false])
        }
        let (bytes, response) = try await session.bytes(for: request)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        guard code == 200 else {
            throw Failure([401:"키 만료·권한 확인 필요",402:"잔액 부족",403:"계정 또는 조직 정책에 의해 거부됨",429:"호출 한도 도달 · 잠시 후 다시 시도하세요."][code] ?? "요청 실패 · HTTP \(code)")
        }
        var result = Data()
        for try await b in bytes {
            guard result.count < 2_097_152 else { throw Failure("응답 용량을 초과했습니다.") }
            result.append(b)
        }
        try Task.checkCancellation()
        return result
    }
}

struct GatewayAccessButton: View {
    @ViewState private var shown = false
    var body: some View {
        Button("BAZE · Compute Cheap", systemImage: "key") { shown = true }
            .sheet(isPresented: $shown) { CloudConnections() }
    }
}

struct CloudConnections: View {
    @Environment(\.dismiss) private var dismiss
    @ViewState private var provider = CloudGateway.baze
    @ViewState private var key = ""
    @ViewState private var models: [String] = []
    @ViewState private var selected = ""
    @ViewState private var credits: CloudGateway.Balance?
    @ViewState private var verifiedKey = ""
    @AppStorage("gateway.baze.reserve") private var bazeReserve = 0
    @AppStorage("gateway.compute.reserve") private var computeReserve = 0
    private var reserve: Int { provider == .baze ? bazeReserve : computeReserve }
    @ViewState private var status = ""
    @ViewState private var pending: Task<Void, Never>?
    @ViewState private var confirm: Action?
    private enum Action: String, Identifiable {
        case save = "확인한 키를 이 Mac의 키체인에 저장할까요? 기존 키가 있으면 교체합니다."
        case forget = "이 Mac에 저장된 키를 삭제할까요? 제공자 계정의 키는 폐기되지 않습니다."
        case test = "선택한 모델에 ‘Reply only with OK.’를 전송할까요? 최대 출력 16토큰이며 비용이 발생합니다."
        var id: String { rawValue }
    }
    private func clear() { models = []; selected = ""; status = ""; credits = nil; verifiedKey = "" }
    private func run(test: Bool = false) {
        guard pending == nil else { return }
        if !test { clear() }
        pending = Task { @MainActor in
            defer { pending = nil }
            do {
                let candidate = try key.isEmpty ? provider.stored() : Data(key.utf8)
                let identity = ExpertTarget.digest(String(decoding: candidate, as: UTF8.self))
                if test {
                    guard identity == verifiedKey, models.contains(selected) else { clear(); throw CloudGateway.Failure("키가 변경됐습니다. 다시 조회하세요.") }
                    let refreshed = try await provider.balance(provider.request(.balance, key: candidate))
                    credits = refreshed
                    guard refreshed.available > Decimal(reserve) else { throw CloudGateway.Failure("사용 가능 잔액이 예비량 이하입니다.") }
                    let data = try await provider.request(.test, key: candidate, model: selected)
                    let reply = try JSONDecoder().decode(CloudGateway.Reply.self, from: data)
                    guard let text = reply.choices.first?.message.content, !text.isEmpty else { throw CloudGateway.Failure("모델의 텍스트 응답이 없습니다.") }
                    status = selected + " · 텍스트 응답 확인" + (reply.usage.map { " · 입력 \($0.prompt_tokens) / 출력 \($0.completion_tokens) 토큰" } ?? "")
                    credits = nil
                } else {
                    let list = try await provider.catalog(provider.request(.models, key: candidate))
                    verifiedKey = identity
                    models = list
                    selected = list.first ?? ""
                    status = list.isEmpty ? "사용 가능한 대화 모델이 없습니다." : "모델 \(list.count)개 확인 · 도구 호출 별도 검증 필요"
                    do { credits = try await provider.balance(provider.request(.balance, key: candidate)) }
                    catch { status += " · 잔액 미확인" }
                }
            } catch {
                status = error is CancellationError ? "중단됨" : (error as? CloudGateway.Failure)?.errorDescription ?? "연결할 수 없습니다. 개발환경 프로필·오프라인 설정과 연결을 확인하세요."
            }
        }
    }
    private func apply(_ action: Action) {
        do {
            switch action {
            case .test: run(test: true)
            case .save:
                try ModelKey.store(provider.target, Data(key.utf8))
                key = ""; status = "키체인에 저장했습니다."
            case .forget:
                try provider.forget(); key = ""; clear(); status = "이 Mac에서 삭제했습니다."
            }
        } catch { status = "키체인 작업 실패 · 기존 연결을 확인하세요." }
    }
    var body: some View {
        VStack {
            Form {
                Section("원격 LLM · 제공자 연결") {
                    Picker("제공자", selection: $provider) {
                        ForEach(CloudGateway.allCases, id: \.self) { Text($0.rawValue).tag($0) }
                    }.pickerStyle(.segmented).onChange(of: provider) { key = ""; clear() }
                    LabeledContent("연결 대상", value: provider.host)
                    Link("공식 키 발급 화면", destination: provider.console)
                    SecureField("API 키", text: Binding(get: { key }, set: { key = $0; clear() }), prompt: Text("비워두면 저장한 키 사용"))
                    HStack {
                        Button("모델과 잔액 조회") { run() }.buttonStyle(.borderedProminent)
                        Button("키 저장…") { confirm = .save }.disabled(key.isEmpty || models.isEmpty)
                        Button("저장된 키 삭제…", role: .destructive) { confirm = .forget }
                    }
                }
                if let credits {
                    Section("사용 가능 잔액") {
                        Text(verbatim: "\(credits.available) " + (provider == .baze ? "크레딧" : "USD")).font(.headline)
                        Text(verbatim: credits.details)
                        Stepper("호출 전 최소 잔액 · \(reserve) \(provider == .baze ? "크레딧" : "USD")", value: provider == .baze ? $bazeReserve : $computeReserve, in: 0...1000000)
                        Text("호출 직전에 다시 확인합니다. 실제 청구액에 따라 호출 후 잔액은 이보다 낮을 수 있습니다.").font(.caption)
                    }
                }
                if !models.isEmpty {
                    Picker("모델", selection: $selected) { ForEach(models, id: \.self) { Text(verbatim: $0).tag($0) } }
                    Button("유료 응답 시험…") { confirm = .test }.disabled(credits == nil || (credits?.available ?? 0) <= Decimal(reserve))
                }
                Text("조회할 때는 모델 목록과 잔액만 요청합니다. 프로젝트 파일이나 대화를 보내지 않습니다.").foregroundStyle(.secondary)
                Text("앱에서만 사용합니다. OMP·Herdr에 단기 권한을 안전하게 전달하는 경로가 검증되지 않아 키를 공유하지 않습니다.").font(.caption).foregroundStyle(.secondary)
                if !status.isEmpty { Text(verbatim: status).textSelection(.enabled) }
            }.formStyle(.grouped).disabled(pending != nil)
            HStack {
                if let pending { ProgressView().controlSize(.small); Button("중단") { pending.cancel() } }
                Spacer()
                Button("닫기") { dismiss() }.keyboardShortcut(.cancelAction)
            }.padding([.horizontal,.bottom])
        }.frame(width: 560, height: 540)
        .confirmationDialog(confirm?.rawValue ?? "", isPresented: Binding(get: { confirm != nil }, set: { if !$0 { confirm = nil } }), titleVisibility: .visible, presenting: confirm) { action in
            Button("확인") { apply(action) }
            Button("취소", role: .cancel) {}
        }.onDisappear { pending?.cancel(); key = "" }
    }
}
