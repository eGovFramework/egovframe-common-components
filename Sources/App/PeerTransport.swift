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
    private var trusted: Set<String> = []
    private var revoked: Set<String> = []
    private var registrationEnd: DispatchTime?
    private var attempts: [DispatchTime] = []
    private var links: [Link] = []
    var onEvent: ((PeerTransportEvent) -> Void)?

    @MainActor private final class Link {
        let connection: NWConnection
        var id: String?
        var code: String?
        var pinned = false
        var sawHello = false
        var approved = false
        var remoteApproved = false
        var connected = false
        var deadline: DispatchTime?
        var pendingBytes = 0

        init(_ connection: NWConnection) { self.connection = connection }
        deinit { connection.forceCancel() }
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
            guard registrationEnd != nil else { return }
            endDiscovery()
            for link in links where !link.connected { close(link) }
            return
        }

        let end = DispatchTime.now() + registrationWindow
        registrationEnd = end
        DispatchQueue.main.asyncAfter(deadline: end) { [weak self, weak server] in
            guard let self, let server, self.listener === server, self.registrationEnd == end else { return }
            self.setDiscovery(false)
        }

        guard !loopbackOnly, browser == nil else { return }
        let name = "WorkBench-" + UUID().uuidString.prefix(8)
        server.service = NWListener.Service(name: name, type: Self.serviceType)
        let browser = NWBrowser(for: .bonjour(type: Self.serviceType, domain: "local."), using: .tcp)
        self.browser = browser
        let updateResults = onMain { [weak self, weak browser] (results: Set<NWBrowser.Result>) in
            guard let self, let browser, browser === self.browser else { return }
            self.services.removeAll(keepingCapacity: true)
            for result in results {
                guard case .service(let other, _, _, _) = result.endpoint, other != name,
                      other.hasPrefix("WorkBench-"), other.count == name.count,
                      other.suffix(8).allSatisfy(\.isHexDigit) else { continue }
                self.services[other] = result.endpoint
            }
            self.onEvent?(.discovered(self.services.keys.sorted()))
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

    private func endDiscovery() {
        registrationEnd = nil
        guard let browser else { return }
        listener?.service = nil
        self.browser = nil
        browser.cancel()
        services.removeAll()
        onEvent?(.discovered([]))
    }

    func stop() {
        endDiscovery()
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

    private func open(_ connection: NWConnection) {
        guard links.count < 12 else { connection.forceCancel(); onEvent?(.failed(PeerWireError.limit.localizedDescription)); return }
        let link = Link(connection)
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
            self.close(link, .timeout)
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
              !revoked.contains(id), !links.contains(where: { $0.id == id }),
              let secret = sec_protocol_metadata_create_secret(metadata, label.utf8.count, label, 32) else {
            close(link, .incompatible); return
        }
        link.id = id
        link.pinned = trusted.contains(id)
        let pair = min(id, identity.id) + max(id, identity.id)
        let digest = SHA256.hash(data: Data(secret as DispatchData) + Data(pair.utf8))
        let value = digest.prefix(4).reduce(UInt32(0)) { $0 << 8 | UInt32($1) }
        link.code = String(format: "%08u", value % 100_000_000)
        write(Data([Self.hello, Self.protocolVersion, link.pinned ? 1 : 0]), link)
        readHeader(link)
    }

    private func handleHello(_ data: Data, _ link: Link) {
        guard let id = link.id, data[0] == Self.protocolVersion, data[1] <= 1 else {
            close(link, .incompatible)
            return
        }
        link.sawHello = true
        if link.pinned && data[1] == 1 {
            accept(link)
            return
        }
        let now = DispatchTime.now()
        guard let end = registrationEnd, end > now, let code = link.code else { close(link, .approval); return }
        attempts.removeAll { $0 + 60 <= now }
        guard attempts.count < 5 else { close(link, .limit); return }
        attempts.append(now)
        setDeadline(link, min(end, now + approvalTimeout))
        onEvent?(.pairing(id, code))
    }

    func approve(_ id: String) {
        guard let link = links.first(where: { $0.id == id }), link.sawHello, !link.approved,
              let deadline = link.deadline else { return }
        guard deadline > .now() else { close(link, .timeout); return }
        accept(link)
    }

    private func accept(_ link: Link) {
        link.approved = true
        write(Data([Self.accept]), link)
        establish(link)
    }

    private func establish(_ link: Link) {
        guard link.approved, link.remoteApproved, let id = link.id else { return }
        guard let deadline = link.deadline, deadline > .now() else { close(link, .timeout); return }
        link.deadline = nil
        link.connected = true
        trusted.insert(id)
        onEvent?(.connected(id))
    }

    func disconnect(_ id: String) {
        if let link = links.first(where: { $0.id == id }) { close(link) }
    }

    func revoke(_ id: String) {
        trusted.remove(id)
        revoked.insert(id)
        disconnect(id)
    }

    private func close(_ link: Link, _ error: PeerWireError? = nil) {
        links.removeAll { $0 === link }
        link.connection.forceCancel()
        if let id = link.id { onEvent?(.disconnected(id)) }
        if let error { onEvent?(.failed(error.localizedDescription)) }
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
            guard let data, data.count == count else { self.close(link); return }
            receive(self, link, data)
        }
        link.connection.receive(minimumIncompleteLength: count, maximumLength: count) { data, _, _, error in
            completion(error == nil ? data : nil)
        }
    }
}
