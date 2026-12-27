import CryptoKit
import Foundation
import os.log
import Security

// MARK: - Certificate Pinning Configuration

enum CertificatePinningConfig {
    /// SHA-256 hashes of the public keys for pinned certificates.
    /// Generated via BuildSecrets from environment variables.
    ///
    /// To obtain the pin hash for your server, run:
    /// ```
    /// openssl s_client -connect your-project.supabase.co:443 -servername your-project.supabase.co 2>/dev/null \
    ///   | openssl x509 -pubkey -noout \
    ///   | openssl pkey -pubin -outform der \
    ///   | openssl dgst -sha256 -binary \
    ///   | base64
    /// ```
    ///
    /// Pin an intermediate or root as the primary (add `-showcerts` and hash that
    /// certificate instead). The whole chain is checked, so a CA pin survives leaf
    /// renewal, whereas a leaf pin locks every installed app out on the next renewal.
    ///
    /// Empty when no primary pin is configured, which turns pinning off.
    static let pinnedPublicKeyHashes = CertificatePinPolicy.hashes(
        primary: BuildSecrets.certificatePinHash,
        backup: BuildSecrets.certificateBackupPinHash
    )

    /// Domains that should have certificate pinning enforced.
    static let pinnedDomains = CertificatePinPolicy.domains(
        primary: BuildSecrets.certificatePinHash,
        backup: BuildSecrets.certificateBackupPinHash,
        host: SupabaseConfig.url.host
    )
}

// MARK: - Certificate Pinning Delegate

final class CertificatePinningDelegate: NSObject, URLSessionDelegate {

    #if DEBUG
    private let logger = Logger(subsystem: "app.lociate.ios", category: "CertificatePinning")
    #endif

    func urlSession(
        _ session: URLSession,
        didReceive challenge: URLAuthenticationChallenge,
        completionHandler: @escaping (URLSession.AuthChallengeDisposition, URLCredential?) -> Void
    ) {
        guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
              let serverTrust = challenge.protectionSpace.serverTrust,
              let host = Optional(challenge.protectionSpace.host),
              CertificatePinningConfig.pinnedDomains.contains(host)
        else {
            // Not a server trust challenge or not a pinned domain — use default handling
            completionHandler(.performDefaultHandling, nil)
            return
        }

        // Evaluate the server trust
        var error: CFError?
        let isValid = SecTrustEvaluateWithError(serverTrust, &error)

        guard isValid else {
            #if DEBUG
            logger.error("Server trust evaluation failed for \(host): \(error?.localizedDescription ?? "unknown")")
            #endif
            completionHandler(.cancelAuthenticationChallenge, nil)
            return
        }

        // Check certificate chain for pinned public key hash.
        //
        // SecTrustCopyCertificateChain returns a CFArray, which Swift cannot subscript
        // — the previous `…?[index] as? SecCertificate` did not compile. Bridging the
        // whole chain to [SecCertificate] once also drops the deprecated
        // SecTrustGetCertificateCount and the index arithmetic.
        let chain = SecTrustCopyCertificateChain(serverTrust) as? [SecCertificate] ?? []

        for certificate in chain {
            if let publicKeyHash = publicKeyHashForCertificate(certificate),
               CertificatePinningConfig.pinnedPublicKeyHashes.contains(publicKeyHash) {
                // Pin matched — allow connection
                let credential = URLCredential(trust: serverTrust)
                completionHandler(.useCredential, credential)
                return
            }
        }

        // No pin matched — reject connection
        #if DEBUG
        logger.error("Certificate pinning failed for \(host): no matching public key hash found in chain of \(chain.count) certificates")
        logCertificateChain(serverTrust, host: host)
        #endif

        completionHandler(.cancelAuthenticationChallenge, nil)
    }

    // MARK: - Private

    /// Extracts the SHA-256 hash of the certificate's SubjectPublicKeyInfo, base64-encoded.
    private func publicKeyHashForCertificate(_ certificate: SecCertificate) -> String? {
        guard let publicKey = SecCertificateCopyKey(certificate) else { return nil }
        return Self.publicKeyHash(for: publicKey)
    }

    /// Internal so the tests can compare it with openssl output.
    static func publicKeyHash(for publicKey: SecKey) -> String? {
        guard let algorithm = algorithm(of: publicKey),
              let rawKey = SecKeyCopyExternalRepresentation(publicKey, nil) as Data?,
              let encoded = SubjectPublicKeyInfo.encode(algorithm: algorithm, rawKey: rawKey) else {
            return nil
        }
        return Data(SHA256.hash(data: encoded)).base64EncodedString()
    }

    private static func algorithm(of publicKey: SecKey) -> PublicKeyAlgorithm? {
        guard let attributes = SecKeyCopyAttributes(publicKey) as? [CFString: Any],
              let type = attributes[kSecAttrKeyType] as? String else {
            return nil
        }

        if type == kSecAttrKeyTypeRSA as String {
            return .rsa
        }
        if type == kSecAttrKeyTypeECSECPrimeRandom as String,
           let bits = attributes[kSecAttrKeySizeInBits] as? Int {
            return .ellipticCurve(bits: bits)
        }
        return nil
    }

    #if DEBUG
    private func logCertificateChain(_ serverTrust: SecTrust, host: String) {
        guard let chain = SecTrustCopyCertificateChain(serverTrust) as? [SecCertificate] else {
            return
        }

        for (index, certificate) in chain.enumerated() {
            let summary = SecCertificateCopySubjectSummary(certificate) as String? ?? "unknown"
            let hash = publicKeyHashForCertificate(certificate) ?? "unable to extract"
            logger.debug("  Certificate[\(index)] subject=\(summary) publicKeyHash=\(hash)")
        }
    }
    #endif
}
