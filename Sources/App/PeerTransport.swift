import CryptoKit
import Foundation
import Network
import Security

enum PeerTransportEvent {
    case listening(UInt16), discovered([String]), pairing(String, String), connected(String)
    case disconnected(String), received(String, Data), failed(String)
}

enum PeerWireError: LocalizedError {
    case identity, address, unavailable, size, approval, incompatible, timeout, limit, network
    case duplicate, rejected, keyMismatch, revoked, paused, disconnected

    // Terminal v1 frames have no payload. Older peers close on an unknown kind.
    private static let terminal: [UInt8: PeerWireError] = [
        4: .duplicate, 5: .rejected, 6: .timeout, 7: .keyMismatch, 8: .revoked,
        9: .approval, 10: .limit, 11: .paused
    ]

    fileprivate var frame: UInt8? { Self.terminal.first { $0.value == self }?.key }
    fileprivate static func reason(_ frame: UInt8) -> Self? { terminal[frame] }

    var errorDescription: String? {
        switch self {
        case .identity: return "이 Mac의 키체인에서 WorkBench 기기 키를 사용할 수 없습니다."
        case .address: return "사설망 IP 주소와 올바른 포트를 입력하세요."
        case .unavailable: return "연결할 수 없습니다. 상대 Mac의 연결 상태를 확인하세요."
        case .size: return "전송할 자료가 비어 있거나 1 MiB를 초과합니다."
        case .approval: return "두 Mac에서 기기 찾기를 열고 확인 번호를 대조하세요."
        case .incompatible: return "상대 기기의 신원 또는 통신 버전을 확인할 수 없습니다."
        case .timeout: return "기기 연결 확인 시간이 만료되었습니다."
        case .limit: return "연결 시도 한도를 초과했습니다. 잠시 후 다시 시도하세요."
        case .network: return "연결에 실패했습니다. 로컬 네트워크 권한과 방화벽을 확인하세요."
        case .disconnected: return "기기 연결이 끊어졌습니다. 상대 앱과 네트워크 상태를 확인하세요."
        case .duplicate: return "이미 연결 중이거나 연결된 기기입니다. 기존 연결을 유지합니다."
        case .rejected: return "기기 연결 요청이 거절되었습니다."
        case .keyMismatch: return "등록된 기기 키가 일치하지 않습니다. 두 Mac에서 기기 정보를 확인하세요."
        case .revoked: return "기기 신뢰가 해제되어 연결할 수 없습니다."
        case .paused: return "일시 정지한 기기입니다. 연결하려면 일시 정지를 해제하세요."
        }
    }
}

@MainActor
final class PeerTransport {
    private static let serviceType = "_maruwb._tcp"
    private static let maxBytes = 1024 * 1024
    private static let protocolVersion: UInt8 = 1
    private static let hello: UInt8 = 1, accept: UInt8 = 2, payload: UInt8 = 3
    private let loopbackOnly: Bool
    private let registrationWindow: TimeInterval
    private let approvalTimeout: TimeInterval
    private var identity: PeerIdentity?
    private var listener: NWListener?
    private var browser: NWBrowser?
    private var services: [String: NWEndpoint] = [:]
    private var serviceName = ""
    private var reconnecting = false
    private var paused: Set<String> = []
    private var denied: [String: String] = [:]
    private var retryAfter: [String: DispatchTime] = [:]
    private var trusted: Set<String> = []
    private var revoked: Set<String> = []
    private var registrationEnd: DispatchTime?
    private var attempts: [DispatchTime] = []
    private var links: [Link] = []
    var onEvent: ((PeerTransportEvent) -> Void)?

    @MainActor private final class Link {
        let connection: NWConnection
        var id: String?
        let expectedID: String?
        let service: String?
        var automatic: Bool
        var pairing = false
        var code: String?
        var pinned = false
        var sawHello = false
        var duplicate = false
        var approved = false
        var remoteApproved = false
        var connected = false
        var deadline: DispatchTime?
        var pendingBytes = 0
        var flushingReason = false

        init(_ connection: NWConnection, expectedID: String?, service: String?) {
            self.connection = connection
            self.expectedID = expectedID
            self.service = service
            automatic = expectedID != nil
        }

        deinit {
            if !flushingReason { connection.forceCancel() }
        }
    }

    init(identity: PeerIdentity? = nil, registrationWindow: TimeInterval = 120, approvalTimeout: TimeInterval = 90,
         loopbackOnly: Bool = false) {
        self.identity = identity
        self.loopbackOnly = loopbackOnly
        self.registrationWindow = registrationWindow
        self.approvalTimeout = approvalTimeout
    }

    var localID: String {
        get throws { try credentials().id }
    }

    private func credentials() throws -> PeerIdentity {
        if let identity { return identity }
        let loaded = try PeerIdentityStore.load()
        identity = loaded
        return loaded
    }

    // TLS CertificateVerify proves possession. This private PKI has no public CA:
    // anchor the peer leaf for X.509 validation, then enforce its public key pin or
    // compare the TLS exporter on both screens before allowing application data.
    private func parameters() throws -> NWParameters {
        let tls = NWProtocolTLS.Options()
        let options = tls.securityProtocolOptions
        sec_protocol_options_set_local_identity(options, try credentials().tls)
        sec_protocol_options_set_min_tls_protocol_version(options, .TLSv13)
        sec_protocol_options_set_peer_authentication_required(options, true)
        sec_protocol_options_set_tls_tickets_enabled(options, false)
        sec_protocol_options_set_tls_resumption_enabled(options, false)
        sec_protocol_options_set_verify_block(options, { _, reference, finish in
            let trust = sec_trust_copy_ref(reference).takeRetainedValue()
            guard SecTrustSetNetworkFetchAllowed(trust, false) == errSecSuccess,
                  SecTrustSetPolicies(trust, SecPolicyCreateBasicX509()) == errSecSuccess,
                  let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
                  let leaf = chain.first, PeerIdentity.fingerprint(of: leaf) != nil,
                  SecTrustSetAnchorCertificates(trust, [leaf] as CFArray) == errSecSuccess,
                  SecTrustSetAnchorCertificatesOnly(trust, true) == errSecSuccess else { finish(false); return }
            finish(SecTrustEvaluateWithError(trust, nil))
        }, DispatchQueue.global(qos: .userInitiated))
        let tcp = NWProtocolTCP.Options()
        tcp.enableKeepalive = true
        tcp.keepaliveIdle = 30
        tcp.keepaliveInterval = 10
        tcp.keepaliveCount = 3
        let parameters = NWParameters(tls: tls, tcp: tcp)
        if loopbackOnly { parameters.requiredInterfaceType = .loopback }
        return parameters
    }

    // All Network.framework objects below are started on DispatchQueue.main.
    // Keep callbacks synchronous there, including stop/revoke ordering.
    private func onMain<T: Sendable>(_ body: @escaping @MainActor (T) -> Void) -> @Sendable (T) -> Void {
        { value in MainActor.assumeIsolated { body(value) } }
    }

    func start(trusted: Set<String>, discover: Bool) throws {
        stop()
        let server = try NWListener(using: parameters())
        self.trusted = trusted
        revoked.removeAll()
        listener = server
        server.newConnectionHandler = onMain { [weak self, weak server] connection in
            guard let self, let server, server === self.listener,
                  case let .hostPort(host, _) = connection.endpoint, Self.privateHost("\(host)") != nil else {
                connection.forceCancel()
                return
            }
            self.open(connection)
        }
        server.stateUpdateHandler = onMain { [weak self, weak server] state in
            guard let self, let server, server === self.listener else { return }
            switch state {
            case .ready:
                if let port = server.port { self.onEvent?(.listening(port.rawValue)) }
            case .failed:
                self.stop()
                self.onEvent?(.failed(PeerWireError.network.localizedDescription))
            case .waiting: self.onEvent?(.failed(PeerWireError.network.localizedDescription))
            default: break
            }
        }
        setDiscovery(discover)
        server.start(queue: .main)
    }

    func setDiscovery(_ discover: Bool) {
        guard let server = listener else { return }
        guard discover else {
            guard let end = registrationEnd else { return }
            registrationEnd = nil
            updateBonjour()
            let expired = end <= .now()
            for link in links where link.pairing && !link.connected {
                deny(link, expired ? .timeout : .rejected, report: expired)
            }
            return
        }

        let end = DispatchTime.now() + registrationWindow
        registrationEnd = end
        DispatchQueue.main.asyncAfter(deadline: end) { [weak self, weak server] in
            guard let self, let server, self.listener === server, self.registrationEnd == end else { return }
            self.setDiscovery(false)
        }

        updateBonjour()
    }

    func setReconnection(_ enabled: Bool, paused: Set<String> = []) {
        guard listener != nil, enabled != reconnecting || paused != self.paused else { return }
        reconnecting = enabled
        for id in self.paused.subtracting(paused) { denied[id] = nil }
        self.paused = paused
        if !enabled { denied.removeAll(); retryAfter.removeAll() }
        for link in links {
            if let id = link.expectedID ?? link.id, paused.contains(id) {
                deny(link, .paused, report: false)
            } else if !enabled && link.automatic && !link.connected {
                deny(link, .rejected, report: false)
            }
        }
        // A fresh name lets a previously declined peer retry after resuming.
        serviceName = ""
        updateBonjour()
    }

    // A per-advertisement hint, not a credential. Never broadcast a stable key
    // fingerprint or use the hint in place of the full TLS public key pin.
    static func reconnectToken(name: String, id: String) -> String {
        Data(SHA256.hash(data: Data((name + id).utf8)).prefix(16)).base64EncodedString()
    }

    private func updateBonjour() {
        guard !loopbackOnly, let server = listener, let identity else { return }
        guard registrationEnd != nil || reconnecting else { endBonjour(); return }
        if serviceName.isEmpty { serviceName = "WorkBench-" + UUID().uuidString.prefix(8) }
        var record = NWTXTRecord()
        if reconnecting { record["r"] = Self.reconnectToken(name: serviceName, id: identity.id) }
        if registrationEnd == nil { record["d"] = "0" }
        server.service = NWListener.Service(name: serviceName, type: Self.serviceType, txtRecord: record)
        if let browser { updateResults(browser.browseResults); return }
        let browser = NWBrowser(for: .bonjourWithTXTRecord(type: Self.serviceType, domain: "local."), using: .tcp)
        self.browser = browser
        let updateResults = onMain { [weak self, weak browser] (results: Set<NWBrowser.Result>) in
            guard let self, let browser, browser === self.browser else { return }
            self.updateResults(results)
        }
        browser.browseResultsChangedHandler = { results, _ in updateResults(results) }
        browser.stateUpdateHandler = onMain { [weak self, weak browser] state in
            guard let self, let browser, browser === self.browser else { return }
            switch state {
            case .failed, .waiting: self.onEvent?(.failed(PeerWireError.network.localizedDescription))
            default: break
            }
        }
        browser.start(queue: .main)
    }

    private func updateResults(_ results: Set<NWBrowser.Result>) {
        services.removeAll(keepingCapacity: true)
        for result in results {
            guard case .service(let name, _, _, _) = result.endpoint, name != serviceName,
                  name.hasPrefix("WorkBench-"), name.count == serviceName.count,
                  name.suffix(8).allSatisfy(\.isHexDigit) else { continue }
            if case .bonjour(let record) = result.metadata {
                if let token = record["r"] {
                    reconnect(name: name, token: token, endpoint: result.endpoint)
                }
                if record["d"] == "0" { continue }
            }
            if registrationEnd != nil { services[name] = result.endpoint }
        }
        onEvent?(.discovered(services.keys.sorted()))
    }

    @discardableResult
    func reconnect(name: String, token: String, endpoint: NWEndpoint) -> Bool {
        // Elect one dialer so a simultaneous restart cannot produce crossed sessions.
        guard reconnecting, let identity, links.count < 12,
              let id = trusted.first(where: {
                  identity.id < $0 && !paused.contains($0) && Self.reconnectToken(name: name, id: $0) == token
              }), denied[id] != name, retryAfter[id] == nil,
              !links.contains(where: { $0.id == id || $0.expectedID == id }) else { return false }
        do {
            open(NWConnection(to: endpoint, using: try parameters()), expectedID: id, service: name)
            return true
        } catch {
            onEvent?(.failed(error.localizedDescription))
            return false
        }
    }

    private func endBonjour() {
        serviceName = ""
        guard let browser else { return }
        listener?.service = nil
        self.browser = nil
        browser.cancel()
        services.removeAll()
        onEvent?(.discovered([]))
    }

    func stop() {
        registrationEnd = nil
        reconnecting = false
        paused.removeAll()
        denied.removeAll()
        retryAfter.removeAll()
        endBonjour()
        listener?.cancel()
        listener = nil
        trusted.removeAll()
        for link in links { close(link) }
    }

    func connect(host: String, port: UInt16) throws {
        guard let port = NWEndpoint.Port(rawValue: port), port.rawValue != 0,
              let address = Self.privateHost(host) else { throw PeerWireError.address }
        try connect(.hostPort(host: address, port: port))
    }

    nonisolated static func privateHost(_ host: String) -> NWEndpoint.Host? {
        if let v4 = IPv4Address(host) {
            let bytes = v4.rawValue
            switch (bytes[0], bytes[1]) {
            case (10, _), (127, _), (172, 16...31), (192, 168), (169, 254), (100, 64...127): return .ipv4(v4)
            default: return nil
            }
        }
        guard let v6 = IPv6Address(host) else { return nil }
        let bytes = v6.rawValue
        guard v6.isLoopback || v6.isLinkLocal || bytes[0] & 0xfe == 0xfc else { return nil }
        return .ipv6(v6)
    }

    func connect(service: String) throws {
        guard let endpoint = services[service] else { throw PeerWireError.unavailable }
        try connect(endpoint)
    }

    private func connect(_ endpoint: NWEndpoint) throws {
        guard listener != nil else { throw PeerWireError.unavailable }
        open(NWConnection(to: endpoint, using: try parameters()))
    }

    private func open(_ connection: NWConnection, expectedID: String? = nil, service: String? = nil) {
        guard links.count < 12 else { connection.forceCancel(); onEvent?(.failed(PeerWireError.limit.localizedDescription)); return }
        let link = Link(connection, expectedID: expectedID, service: service)
        links.append(link)
        setDeadline(link, .now() + 15)
        connection.stateUpdateHandler = onMain { [weak self, weak link] state in
            guard let self, let link, self.active(link) else { return }
            switch state {
            case .ready: self.authenticate(link)
            case .failed, .waiting: self.close(link, .network)
            case .cancelled: self.close(link)
            default: break
            }
        }
        connection.start(queue: .main)
    }

    private func setDeadline(_ link: Link, _ deadline: DispatchTime) {
        link.deadline = deadline
        DispatchQueue.main.asyncAfter(deadline: deadline) { [weak self, weak link] in
            guard let self, let link, link.deadline == deadline, self.active(link) else { return }
            if link.pairing { self.deny(link, .timeout) }
            else { self.close(link, .network) }
        }
    }

    private func active(_ link: Link) -> Bool { links.contains { $0 === link } }

    private func authenticate(_ link: Link) {
        guard link.id == nil, let identity,
              case .hostPort(let host, _)? = link.connection.currentPath?.remoteEndpoint,
              Self.privateHost("\(host)") != nil,
              let tls = link.connection.metadata(definition: NWProtocolTLS.definition) as? NWProtocolTLS.Metadata else {
            close(link, .incompatible); return
        }
        let metadata = tls.securityProtocolMetadata
        var certificate: SecCertificate?
        sec_protocol_metadata_access_peer_certificate_chain(metadata) { peer in
            if certificate == nil { certificate = sec_certificate_copy_ref(peer).takeRetainedValue() }
        }
        let label = "EXPORTER-MARU-WB-pair-v1"
        guard let certificate, let id = PeerIdentity.fingerprint(of: certificate), id != identity.id,
              let secret = sec_protocol_metadata_create_secret(metadata, label.utf8.count, label, 32) else {
            close(link, .incompatible); return
        }
        if let expected = link.expectedID, expected != id { deny(link, .keyMismatch); return }
        guard !revoked.contains(id) else { deny(link, .revoked); return }
        guard !paused.contains(id) else { deny(link, .paused); return }
        // Finish the TLS handshake on both ends before closing a duplicate. It
        // must never own the id or emit a disconnect for the primary session.
        link.duplicate = links.contains(where: { $0.id == id })
        if !link.duplicate { link.id = id }
        link.pinned = trusted.contains(id)
        let pair = min(id, identity.id) + max(id, identity.id)
        let digest = SHA256.hash(data: Data(secret as DispatchData) + Data(pair.utf8))
        let value = digest.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        link.code = String(format: "%08u", value % 100_000_000)
        write(Data([Self.hello, Self.protocolVersion, link.automatic ? 2 : (link.pinned ? 1 : 0)]), link)
        readHeader(link)
    }

    private func handleHello(_ data: Data, _ link: Link) {
        if link.duplicate { deny(link, .duplicate); return }
        guard let id = link.id, data[0] == Self.protocolVersion, data[1] <= 2 else {
            close(link, .incompatible)
            return
        }
        link.sawHello = true
        if data[1] == 2 { link.automatic = true }
        if link.automatic {
            guard reconnecting else { deny(link, .rejected); return }
            guard link.pinned, data[1] != 0 else { deny(link, .keyMismatch); return }
        }
        if link.pinned && data[1] != 0 {
            accept(link)
            return
        }
        let now = DispatchTime.now()
        guard let end = registrationEnd, end > now, let code = link.code else {
            deny(link, link.pinned || data[1] == 1 ? .keyMismatch : .approval)
            return
        }
        attempts.removeAll { $0 + 60 <= now }
        guard attempts.count < 5 else { deny(link, .limit); return }
        attempts.append(now)
        link.pairing = true
        setDeadline(link, min(end, now + approvalTimeout))
        onEvent?(.pairing(id, code))
    }

    func approve(_ id: String) {
        guard let link = links.first(where: { $0.id == id }), link.sawHello, !link.approved,
              let deadline = link.deadline else { return }
        guard deadline > .now() else { deny(link, .timeout); return }
        accept(link)
    }

    private func accept(_ link: Link) {
        link.approved = true
        write(Data([Self.accept]), link)
        establish(link)
    }

    private func establish(_ link: Link) {
        guard link.approved, link.remoteApproved, let id = link.id else { return }
        guard let deadline = link.deadline, deadline > .now() else { deny(link, .timeout); return }
        link.deadline = nil
        link.connected = true
        trusted.insert(id)
        denied[id] = nil
        retryAfter[id] = nil
        onEvent?(.connected(id))
    }

    func reject(_ id: String) {
        if let link = links.first(where: { $0.id == id && $0.pairing && !$0.connected }) {
            deny(link, .rejected)
        }
    }

    func disconnect(_ id: String) {
        if let link = links.first(where: { $0.id == id }) { deny(link, .rejected, report: false) }
    }

    func revoke(_ id: String) {
        trusted.remove(id)
        revoked.insert(id)
        for link in links where link.id == id || link.expectedID == id { deny(link, .revoked, report: false) }
    }

    private func deny(_ link: Link, _ error: PeerWireError, report: Bool = true) {
        close(link, error, notify: true, report: report)
    }

    private func close(_ link: Link, _ error: PeerWireError? = nil, notify: Bool = false, report: Bool = true) {
        links.removeAll { $0 === link }
        let connection = link.connection
        if notify, let kind = error?.frame, connection.state == .ready {
            // Detach synchronously, but let TLS flush the terminal frame before teardown.
            link.flushingReason = true
            connection.send(content: Data([0, 0, 0, 1, kind]), contentContext: .finalMessage,
                            completion: .contentProcessed { _ in connection.cancel() })
            DispatchQueue.main.asyncAfter(deadline: .now() + 2) { [weak connection] in connection?.forceCancel() }
        } else { connection.forceCancel() }
        if reconnecting, let id = link.expectedID ?? link.id, trusted.contains(id), !paused.contains(id) {
            if error == .network {
                let retry = DispatchTime.now() + 15
                retryAfter[id] = retry
                DispatchQueue.main.asyncAfter(deadline: retry) { [weak self] in
                    guard let self, self.retryAfter[id] == retry, let browser = self.browser else { return }
                    self.retryAfter[id] = nil
                    self.updateResults(browser.browseResults)
                }
            } else if let service = link.service { denied[id] = service }
        }
        if let id = link.id { onEvent?(.disconnected(id)) }
        if report, let error {
            let reason: PeerWireError = link.connected && error == .network ? .disconnected : error
            onEvent?(.failed(reason.localizedDescription))
        }
    }

    func send(_ data: Data, to id: String) throws {
        guard !data.isEmpty, data.count <= Self.maxBytes else { throw PeerWireError.size }
        guard let link = links.first(where: { $0.id == id && $0.connected }) else { throw PeerWireError.approval }
        guard link.pendingBytes + data.count <= 8 * Self.maxBytes else { throw PeerWireError.limit }
        write(data, link, payload: true)
    }

    private func write(_ bytes: Data, _ link: Link, payload: Bool = false) {
        let size = bytes.count + (payload ? 1 : 0)
        var frame = Data(capacity: size + 4)
        withUnsafeBytes(of: UInt32(size).bigEndian) { frame.append(contentsOf: $0) }
        if payload { frame.append(Self.payload) }
        frame.append(bytes)
        link.pendingBytes += frame.count
        let completion = onMain { [weak self, weak link] (error: NWError?) in
            guard let self, let link, self.active(link) else { return }
            link.pendingBytes -= size + 4
            if error != nil { self.close(link, .network) }
        }
        link.connection.send(content: frame, completion: .contentProcessed(completion))
    }

    private func readHeader(_ link: Link) {
        read(link, count: 5) { transport, link, header in
            let size = header.prefix(4).reduce(0) { $0 << 8 | Int($1) }
            let kind = header[4]
            if link.connected, let id = link.id, kind == Self.payload, (2...Self.maxBytes + 1).contains(size) {
                transport.read(link, count: size - 1) { transport, link, data in
                    transport.onEvent?(.received(id, data))
                    if transport.active(link) { transport.readHeader(link) }
                }
            } else if size == 1, let reason = PeerWireError.reason(kind) {
                transport.close(link, reason)
            } else if !link.sawHello, kind == Self.hello, size == 3 {
                transport.read(link, count: 2) { transport, link, data in
                    transport.handleHello(data, link)
                    if transport.active(link) { transport.readHeader(link) }
                }
            } else if link.sawHello, !link.remoteApproved, kind == Self.accept, size == 1 {
                link.remoteApproved = true
                transport.establish(link)
                if transport.active(link) { transport.readHeader(link) }
            } else {
                transport.close(link, .incompatible)
            }
        }
    }

    private func read(_ link: Link, count: Int, receive: @escaping @MainActor (PeerTransport, Link, Data) -> Void) {
        let completion = onMain { [weak self, weak link] (data: Data?) in
            guard let self, let link, self.active(link) else { return }
            guard let data, data.count == count else { self.close(link, .network); return }
            receive(self, link, data)
        }
        link.connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, _ in
            completion(data)
        }
    }
}
