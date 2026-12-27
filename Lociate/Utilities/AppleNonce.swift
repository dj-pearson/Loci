import CryptoKit
import Foundation
import Security

/// The one-time value that ties an Apple sign-in to our request (US-175). Apple gets its
/// hash and the auth server the value itself, so a stolen token cannot be used again.
enum AppleNonce {
    /// From SecRandomCopyBytes, so it cannot be predicted.
    static func make(length: Int = 32) -> String {
        precondition(length > 0)
        let charset: [Character] = Array("0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz-._")
        var result = ""
        var remaining = length
        while remaining > 0 {
            var randoms = [UInt8](repeating: 0, count: 16)
            let status = SecRandomCopyBytes(kSecRandomDefault, randoms.count, &randoms)
            precondition(status == errSecSuccess, "Unable to generate secure random bytes")
            for byte in randoms where remaining > 0 && byte < charset.count {
                result.append(charset[Int(byte)])
                remaining -= 1
            }
        }
        return result
    }

    static func hash(_ nonce: String) -> String {
        SHA256.hash(data: Data(nonce.utf8)).map { String(format: "%02x", $0) }.joined()
    }
}
