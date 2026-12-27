import Foundation

/// The kind of public key a certificate carries, as reported by `SecKeyCopyAttributes`.
enum PublicKeyAlgorithm: Equatable {
    case rsa
    case ellipticCurve(bits: Int)
}

/// Rebuilds the DER `SubjectPublicKeyInfo` structure around a raw public key.
///
/// A certificate pin is the SHA-256 of that structure, which is what
/// `openssl pkey -pubin -outform der` prints. The Security framework only exposes the
/// raw key inside it, so the algorithm wrapper has to be put back, and it differs per
/// key type and size. Foundation only, so it can be tested against openssl anywhere.
enum SubjectPublicKeyInfo {
    /// AlgorithmIdentifier { rsaEncryption, NULL }
    private static let rsaAlgorithm: [UInt8] = [
        0x30, 0x0d, 0x06, 0x09, 0x2a, 0x86, 0x48, 0x86, 0xf7, 0x0d, 0x01, 0x01, 0x01, 0x05, 0x00,
    ]

    /// AlgorithmIdentifier { ecPublicKey, prime256v1 }
    private static let p256Algorithm: [UInt8] = [
        0x30, 0x13, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01,
        0x06, 0x08, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x03, 0x01, 0x07,
    ]

    /// AlgorithmIdentifier { ecPublicKey, secp384r1 }
    private static let p384Algorithm: [UInt8] = [
        0x30, 0x10, 0x06, 0x07, 0x2a, 0x86, 0x48, 0xce, 0x3d, 0x02, 0x01,
        0x06, 0x05, 0x2b, 0x81, 0x04, 0x00, 0x22,
    ]

    /// Returns the DER encoding, or nil for a key type this app does not know how to
    /// encode. Nil never matches a pin, so an unknown key fails closed.
    ///
    /// - Parameter rawKey: PKCS#1 `RSAPublicKey` for RSA, or the uncompressed
    ///   `04 || X || Y` point for elliptic curves. That is exactly what
    ///   `SecKeyCopyExternalRepresentation` returns.
    static func encode(algorithm: PublicKeyAlgorithm, rawKey: Data) -> Data? {
        let identifier: [UInt8]
        switch algorithm {
        case .rsa:
            guard rawKey.first == 0x30 else { return nil }
            identifier = rsaAlgorithm
        case .ellipticCurve(bits: 256):
            guard rawKey.count == 65, rawKey.first == 0x04 else { return nil }
            identifier = p256Algorithm
        case .ellipticCurve(bits: 384):
            guard rawKey.count == 97, rawKey.first == 0x04 else { return nil }
            identifier = p384Algorithm
        case .ellipticCurve:
            return nil
        }

        // BIT STRING with zero unused bits, wrapping the raw key.
        var bitString = Data([0x00])
        bitString.append(rawKey)

        var body = Data(identifier)
        body.append(0x03)
        body.append(derLength(bitString.count))
        body.append(bitString)

        var encoded = Data([0x30])
        encoded.append(derLength(body.count))
        encoded.append(body)
        return encoded
    }

    /// DER length octets: short form below 128, otherwise a byte count then big-endian bytes.
    private static func derLength(_ length: Int) -> Data {
        guard length >= 0x80 else { return Data([UInt8(length)]) }
        var bytes: [UInt8] = []
        var remaining = length
        while remaining > 0 {
            bytes.insert(UInt8(remaining & 0xff), at: 0)
            remaining >>= 8
        }
        return Data([0x80 | UInt8(bytes.count)] + bytes)
    }
}

/// Decides what is pinned, from the configured values alone.
enum CertificatePinPolicy {
    /// Pinning is on only when a primary pin is configured. The backup pin has a
    /// non-empty default, so letting it switch pinning on by itself would cut off
    /// every build that deliberately left the primary empty.
    static func hashes(primary: String, backup: String) -> Set<String> {
        let primary = primary.trimmingCharacters(in: .whitespacesAndNewlines)
        let backup = backup.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !primary.isEmpty else { return [] }
        return backup.isEmpty ? [primary] : [primary, backup]
    }

    static func domains(primary: String, backup: String, host: String?) -> Set<String> {
        guard !hashes(primary: primary, backup: backup).isEmpty, let host, !host.isEmpty else { return [] }
        return [host]
    }
}
