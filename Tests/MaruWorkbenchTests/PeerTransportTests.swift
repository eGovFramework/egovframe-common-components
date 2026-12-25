import Foundation
import Security
import Testing
@testable import MaruWorkbench

@MainActor
struct PeerTransportTests {
    // Real TLS sockets, non-persistent keys, no Bonjour or external interfaces.
    @MainActor private final class Endpoint {
        let wire: PeerTransport
        let id: String
        private let events: AsyncStream<PeerTransportEvent>

        init(timeout: TimeInterval = 90) throws {
            let attributes: [CFString: Any] = [
                kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256,
            ]
            let key = try #require(SecKeyCreateRandomKey(attributes as CFDictionary, nil))
            let identity = try PeerIdentity(key: key)
            id = identity.id
            wire = PeerTransport(identity: identity, approvalTimeout: timeout, loopbackOnly: true)
            let (stream, continuation) = AsyncStream<PeerTransportEvent>.makeStream()
            events = stream
            wire.onEvent = { continuation.yield($0) }
            DispatchQueue.main.asyncAfter(deadline: .now() + 8) { continuation.finish() }
        }

        func next() async throws -> PeerTransportEvent {
            for await event in events { return event }
            throw PeerWireError.timeout
        }

        @discardableResult
        func start(trusted: Set<String> = [], discover: Bool = true) async throws -> UInt16 {
            try wire.start(trusted: trusted, discover: discover)
            guard case let .listening(port) = try await next() else { throw PeerWireError.network }
            return port
        }

        func code(for peer: Endpoint) async throws -> String {
            guard case let .pairing(id, code) = try await next(), id == peer.id else { throw PeerWireError.approval }
            return code
        }

        func requireConnected(to peer: Endpoint) async throws {
            guard case let .connected(id) = try await next(), id == peer.id else { throw PeerWireError.unavailable }
        }

        func requireDisconnected(from peer: Endpoint) async throws {
            guard case let .disconnected(id) = try await next(), id == peer.id else { throw PeerWireError.unavailable }
        }
    }

    @Test func mutualApprovalFramingAndRevocation() async throws {
        let a = try Endpoint(), b = try Endpoint()
        defer { a.wire.stop(); b.wire.stop() }
        let port = try await a.start()
        try await b.start(trusted: [a.id])
        try b.wire.connect(host: "127.0.0.1", port: port)
        let first = try await a.code(for: b)
        let second = try await b.code(for: a)
        #expect(first == second)
        #expect(first.count == 8)
        a.wire.approve(b.id)
        #expect(throws: PeerWireError.approval) { try a.wire.send(Data([42]), to: b.id) }
        #expect(throws: PeerWireError.approval) { try b.wire.send(Data([42]), to: a.id) }
        b.wire.approve(a.id)
        try await a.requireConnected(to: b)
        try await b.requireConnected(to: a)
        let bytes = Data(repeating: 18, count: 1024 * 1024)
        #expect(throws: PeerWireError.size) { try a.wire.send(bytes + Data([1]), to: b.id) }
        try a.wire.send(bytes, to: b.id)
        try a.wire.send(Data([42]), to: b.id)
        for expected in [bytes, Data([42])] {
            guard case let .received(id, data) = try await b.next() else { throw PeerWireError.network }
            #expect(id == a.id)
            #expect(data == expected)
        }
        a.wire.revoke(b.id)
        #expect(throws: PeerWireError.approval) { try a.wire.send(Data([42]), to: b.id) }
        try await a.requireDisconnected(from: b)
        try await b.requireDisconnected(from: a)
        try b.wire.connect(host: "127.0.0.1", port: port)
        guard case .failed = try await a.next() else { throw PeerWireError.approval }
    }

    @Test func pinnedReconnectAndKeyChangeWithoutDiscovery() async throws {
        let a = try Endpoint(), b = try Endpoint(), replacement = try Endpoint()
        defer { a.wire.stop(); b.wire.stop(); replacement.wire.stop() }
        let port = try await a.start(trusted: [b.id], discover: false)
        try await b.start(trusted: [a.id], discover: false)
        try b.wire.connect(host: "127.0.0.1", port: port)
        try await a.requireConnected(to: b)
        try await b.requireConnected(to: a)
        b.wire.stop()
        try await a.requireDisconnected(from: b)
        try await replacement.start(trusted: [a.id], discover: false)
        try replacement.wire.connect(host: "127.0.0.1", port: port)
        try await a.requireDisconnected(from: replacement)
        #expect(throws: PeerWireError.approval) { try a.wire.send(Data([1]), to: replacement.id) }
    }

    @Test func liveDiscoveryKeepsSessionsAndCancelsPendingRegistration() async throws {
        let a = try Endpoint(), b = try Endpoint(), c = try Endpoint(), pending = try Endpoint()
        defer { a.wire.stop(); b.wire.stop(); c.wire.stop(); pending.wire.stop() }
        let port = try await a.start(trusted: [b.id], discover: false)
        try await b.start(trusted: [a.id], discover: false)
        try b.wire.connect(host: "127.0.0.1", port: port)
        try await a.requireConnected(to: b)
        try await b.requireConnected(to: a)

        a.wire.setDiscovery(true)
        try a.wire.send(Data([1]), to: b.id)
        guard case let .received(sender, bytes) = try await b.next() else { throw PeerWireError.network }
        #expect(sender == a.id && bytes == Data([1]))

        try await pending.start()
        try pending.wire.connect(host: "127.0.0.1", port: port)
        _ = try await a.code(for: pending)
        _ = try await pending.code(for: a)
        a.wire.approve(pending.id)
        a.wire.setDiscovery(false)
        try await a.requireDisconnected(from: pending)
        try await pending.requireDisconnected(from: a)

        a.wire.setDiscovery(true)
        try await c.start()
        try c.wire.connect(host: "127.0.0.1", port: port)
        let local = try await a.code(for: c)
        let remote = try await c.code(for: a)
        #expect(local == remote)
        a.wire.approve(c.id)
        c.wire.approve(a.id)
        try await a.requireConnected(to: c)
        try await c.requireConnected(to: a)
        a.wire.setDiscovery(false)

        for peer in [b, c] {
            try peer.wire.send(Data([2]), to: a.id)
            guard case let .received(id, data) = try await a.next() else { throw PeerWireError.network }
            #expect(id == peer.id && data == Data([2]))
        }
    }

    @Test func approvalExpiresEvenWhenOnePeerAgrees() async throws {
        let a = try Endpoint(timeout: 0.3), b = try Endpoint()
        defer { a.wire.stop(); b.wire.stop() }
        let port = try await a.start()
        try await b.start()
        try b.wire.connect(host: "127.0.0.1", port: port)
        _ = try await a.code(for: b)
        _ = try await b.code(for: a)
        b.wire.approve(a.id)
        try await a.requireDisconnected(from: b)
        guard case let .failed(message) = try await a.next() else { throw PeerWireError.approval }
        #expect(message == PeerWireError.timeout.localizedDescription)
        a.wire.approve(b.id)
        #expect(throws: PeerWireError.approval) { try a.wire.send(Data([1]), to: b.id) }
    }

    @Test func directAddressesNeverResolvePublicOrNamedDestinations() {
        for host in ["127.0.0.1", "192.168.1.7", "10.2.3.4", "172.31.1.1", "100.64.0.1", "fd00::1", "::1"] {
            #expect(PeerTransport.privateHost(host) != nil)
        }
        for host in ["8.8.8.8", "172.32.0.1", "100.128.0.1", "example.com", "::ffff:8.8.8.8", "2001:db8::1", "0.0.0.0"] {
            #expect(PeerTransport.privateHost(host) == nil)
        }
    }
}
