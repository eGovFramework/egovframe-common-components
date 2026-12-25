import CryptoKit
import Foundation
import Security

struct PeerIdentity {
    let id: String
    let tls: sec_identity_t

    init(key: SecKey) throws {
        guard let publicKey = SecKeyCopyPublicKey(key),
              let bytes = SecKeyCopyExternalRepresentation(publicKey, nil) as Data?, bytes.count == 65,
              let certificate = PeerCertificate.make(key: key, publicBytes: bytes),
              let identity = Self.makeIdentity(certificate, key),
              let tls = sec_identity_create(identity) else { throw PeerWireError.identity }
        self.tls = tls
        id = Self.fingerprint(bytes)
    }

    // Security exports this API since macOS 10.12, but older SDK headers omit it.
    // Keep the key non-exportable and fail closed if the symbol is unavailable.
    private static func makeIdentity(_ certificate: SecCertificate, _ key: SecKey) -> SecIdentity? {
        typealias Create = @convention(c) (CFAllocator?, SecCertificate, SecKey) -> Unmanaged<SecIdentity>?
        let defaultScope = UnsafeMutableRawPointer(bitPattern: -2) // RTLD_DEFAULT on Darwin
        guard let symbol = dlsym(defaultScope, "SecIdentityCreate") else { return nil }
        return unsafeBitCast(symbol, to: Create.self)(nil, certificate, key)?.takeRetainedValue()
    }

    private static func fingerprint(_ bytes: Data) -> String {
        SHA256.hash(data: bytes).map { String(format: "%02x", $0) }.joined()
    }

    static func fingerprint(of certificate: SecCertificate) -> String? {
        guard let key = SecCertificateCopyKey(certificate),
              let bytes = SecKeyCopyExternalRepresentation(key, nil) as Data?,
              (try? P256.Signing.PublicKey(x963Representation: bytes)) != nil else { return nil }
        return fingerprint(bytes)
    }
}

enum PeerIdentityStore {
    // Personal-signature builds cannot assume a provisioned keychain access group.
    // Use a non-exportable login Keychain key, never a password containing key bytes.
    static func load() throws -> PeerIdentity {
        var host = UUID().uuid
        var timeout = timespec(tv_sec: 1, tv_nsec: 0)
        guard gethostuuid(&host, &timeout) == 0 else { throw PeerWireError.identity }
        let tag = Data("maruwb.peer.v1.\(UUID(uuid: host).uuidString)".utf8)
        let query: [CFString: Any] = [
            kSecClass: kSecClassKey, kSecAttrKeyClass: kSecAttrKeyClassPrivate,
            kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrApplicationTag: tag,
            kSecAttrSynchronizable: false, kSecReturnRef: true, kSecMatchLimit: kSecMatchLimitOne,
        ]
        var item: CFTypeRef?
        switch SecItemCopyMatching(query as CFDictionary, &item) {
        case errSecSuccess:
            guard let item, CFGetTypeID(item) == SecKeyGetTypeID() else { throw PeerWireError.identity }
            return try PeerIdentity(key: item as! SecKey)
        case errSecItemNotFound:
            let attributes: [CFString: Any] = [
                kSecAttrKeyType: kSecAttrKeyTypeECSECPrimeRandom, kSecAttrKeySizeInBits: 256,
                kSecPrivateKeyAttrs: [
                    kSecAttrIsPermanent: true, kSecAttrApplicationTag: tag,
                    kSecAttrLabel: "MARU WorkBench \(UUID().uuidString)",
                    kSecAttrIsExtractable: false, kSecAttrIsSensitive: true,
                    kSecAttrSynchronizable: false, kSecAttrAccessible: kSecAttrAccessibleWhenUnlockedThisDeviceOnly,
                ] as [CFString: Any],
            ]
            guard let key = SecKeyCreateRandomKey(attributes as CFDictionary, nil) else { throw PeerWireError.identity }
            return try PeerIdentity(key: key)
        default:
            // Locked Keychain, access denied, etc. must not silently rotate identity.
            throw PeerWireError.identity
        }
    }
}

// Security.framework has no certificate issuer API. Encode only the fixed X.509
// template for our own key; peer parsing and all cryptography stay in Apple APIs.
private enum PeerCertificate {
    private static func der(_ tag: UInt8, _ content: Data) -> Data {
        var bytes = Data([tag])
        switch content.count {
        case 0..<128: bytes.append(UInt8(content.count))
        case 128..<256: bytes.append(contentsOf: [0x81, UInt8(content.count)])
        default: bytes.append(contentsOf: [0x82, UInt8(content.count >> 8), UInt8(truncatingIfNeeded: content.count)])
        }
        bytes.append(content)
        return bytes
    }

    static func make(key: SecKey, publicBytes: Data) -> SecCertificate? {
        let ecdsaSHA256 = Data([0x30, 0x0a, 0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x04, 0x03, 0x02])
        let p256 = Data([0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01,
                         0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07])
        let subject = der(0x30, der(0x31, der(0x30, Data([0x06, 0x03, 0x55, 0x04, 0x03]) + der(0x0c, Data("MARU WorkBench".utf8)))))
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = TimeZone(secondsFromGMT: 0)
        formatter.dateFormat = "yyMMddHHmmss'Z'"
        func time(_ days: Int) -> Data {
            der(0x17, Data(formatter.string(from: Date(timeIntervalSinceNow: Double(days) * 86400)).utf8))
        }
        let validity = der(0x30, time(-1) + time(365))
        let serial = der(0x02, Data([1]) + withUnsafeBytes(of: UUID().uuid) { Data($0) })
        let spki = der(0x30, p256 + der(0x03, Data([0]) + publicBytes))
        let body = der(0x30, serial + ecdsaSHA256 + subject + validity + subject + spki)
        guard let signature = SecKeyCreateSignature(key, .ecdsaSignatureMessageX962SHA256, body as CFData, nil) as Data? else { return nil }
        let bytes = der(0x30, body + ecdsaSHA256 + der(0x03, Data([0]) + signature))
        return SecCertificateCreateWithData(nil, bytes as CFData)
    }
}
