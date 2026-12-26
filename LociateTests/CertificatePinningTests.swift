import CryptoKit
import Security
import XCTest

@testable import Lociate

/// US-274: every pin the app computes has to equal what openssl prints for the same key.
/// The keys below are public keys; expected values come from
/// `openssl pkey -pubin -outform der | openssl dgst -sha256 -binary | base64`.
final class CertificatePinningTests: XCTestCase {

    // MARK: - Fixtures

    private struct Fixture {
        let algorithm: PublicKeyAlgorithm
        let rawKeyBase64: String
        let expectedPin: String
    }

    private static let isrgRootX1 = Fixture(
        algorithm: .rsa,
        rawKeyBase64: """
        MIICCgKCAgEAregkc/QUN/ObnitXKByHvty33ziQjG485legePd1wqL+9Wpu9gBPKNveaIZsRJO2sWP9FBJrvx/S6jGbIX7RMzy6
        SPXded+zuP8S8SGaS8GKhnFpSmZmbI9+PHC/rSkiBvPkwOaAruJLj7eZfpQDn9NHl3yZSCNT6DiuTwpvgy7RSVeMgHS22i/QOI17
        A3AhG3XyMDz6j67d2mOr6xZPwo4RS37PC+j/tXcu9LJ7SuBMEiUMcI0DKaDhUyTsE9nuGb8Qs0qMP4mjYVHerIcHlPRjcewu4m9b
        mIHhiVw0eWx27zuQYnnm26SaLybF0BDhDt7ZEI4W+7f3qPfH5QIHmI82CJXn4jeWDTZ1nvsOcrEdm7wD+UkF2IHdBbQq1kHprAF2
        lQoP2N/VvRIfNS8oF2zSmMGoCWR3bkc3us6sWV5onX9y1onFBkEpPlk+3Sb1JMkRp1qjTEAfRqGZtac6UW6GO559cqcSBXhZ7T5R
        eBULA4+N0C8Fsj57ShxLcwUS/Mbq4FATfEOTdLPKdOeOHwEI0DDUW3E2tAe6wTAwXEi3gjuYpn1giqKjKYLMur2DBBuigwNBodYF
        8RvCtvCofIY7RqhIKojcdpp2vx9qpT0Zj+s482TeyCsNCij/99viFULUItAnXeF5/hjncIitTubZizrG3SdRbv+8ZPUzQ08CAwEA
        AQ==
        """,
        expectedPin: "C5+lpZ7tcVwmwQIMcRtPbsQtWLABXhQzejna0wHFr8M="
    )

    private static let rsa2048 = Fixture(
        algorithm: .rsa,
        rawKeyBase64: """
        MIIBCgKCAQEAthmL4dH8NaQlkZQ3HAJb5CB4PeAFoJ+D5gncVgrIEvrg0kJLA0zQXRcH2cyzBepfgC6EC0BxHvS7Y9taUPgJI5yd
        qBewqc8HpnKnfagqBhXZFIgXWDGnyqgHSOqNepddNcke927yl0118O4EHQzVrdmyh2cqi/mCGbABeZj0uwBc4mtYqw/CWERdrNZg
        2p2rxVo8xB8jZQVlcbnQxl2YSvDguDWU7K7+9P7Q4l4JhZREyMSiTPWrbwfqP9W/sKPRxEwds8CREanDv1hqvDQmTdI1/Imwj+Rs
        7/WQUPue6/PBBIgLsEf3mnxKyGE3Z7WYKTPwFqwoRGn3cURAJyJSuQIDAQAB
        """,
        expectedPin: "YQtVqwkL+b89qWUp3uUVR/K9JOOzFu3yayv55xryQRc="
    )

    private static let rsa4096 = Fixture(
        algorithm: .rsa,
        rawKeyBase64: """
        MIICCgKCAgEAwc5rKc7gXyV6J8wEmcPuCtiKEgjUZttpA4pMcPXYtf+L6+suIjeiuVay/kGQb8vlzSHWhjWjT04a3IsLoOGSj7aK
        ZW5DIAqHJ17oWRe7C6j+UaJvwb7KYl1d5Kj2iew0BfQONk5T/HnhpH3dDOrc5XnfjTw7YjEEqD4nQLAGvkRHCGbvzpvpGX8hMwkI
        O1sqf6awwm8s4+LhQjuvt0eRwjjzVO8UFhSqmO+n5wqlN9b7rdw6wDlZtmXEWAcUx86pg7xaYOBF0hBc8EPkY5ZM7THuOYH6q/tw
        Aw49v5xwg1T1sKJfRc4g3WtJJVxyzPYm5TeJdotibmFZhtRGJqTwlLxnSlmD2EMDOp9ahWTb2+oea9Tbi2uB810P3EF1lUjRzkD7
        Z8rZ4plubTckjEZTBtiHJ2cDSJoh2kS3j1RvBhWn0DGr5aevustOzkw+3hYxWityCmCJPx/ygm+0PKfiXDekeWGTTpfB2vonFWZm
        wIOMCN5xVlyhJk7cofTfqm5mRTuZ47CruCW4YUXcUAMRlSiUdazQ6F+gH+ss/2dvzsBJ6uiGsycWi7fry6KX1wrYUGuXGXDHTEjt
        /b7dwghTl05fIiaA6gy16jeEkRUlt2ABYqT53IbGopPGn+ZYyH5Qw0saKYcNSI092Fx+xxMbj7I7QFsDkN7E6vnhUWhyNu0CAwEA
        AQ==
        """,
        expectedPin: "778IXNRNsr+AtDWxN4bsrGVeYkSNVRwc7ln/cES6id0="
    )

    private static let p256 = Fixture(
        algorithm: .ellipticCurve(bits: 256),
        rawKeyBase64: """
        BNLV3jcSHorJTr0uoVUvZmEVnAX0m3pIrFbhvropn5tLa9A6ftMXQJdhl79k2YIXeFy/jVbdDz91+r4pOb6Bnh8=
        """,
        expectedPin: "jJHmIQEQ+/o4zaW7TtRWtEF8AE7+mSpoql5zOiFkt7I="
    )

    private static let p384 = Fixture(
        algorithm: .ellipticCurve(bits: 384),
        rawKeyBase64: """
        BAGuiC1V+FZy4T72s1VzLgMMIWl1x/kpH4hKuJM8OsBTqBQDU2xy4i80PU/grmqcBuVf3WXTb08JjzRTnNw4F8gBLmq50LjJcBvP
        riikPT/RihSEpKugGqo+/1TUlOGAng==
        """,
        expectedPin: "JWQdZpLrobFP8WoVw6kIJipTKnefBS4GPDfmFp8bxm0="
    )

    private func rawKey(_ fixture: Fixture) throws -> Data {
        try XCTUnwrap(Data(base64Encoded: fixture.rawKeyBase64, options: .ignoreUnknownCharacters))
    }

    private func assertEncodes(_ fixture: Fixture, line: UInt = #line) throws {
        let encoded = try XCTUnwrap(
            SubjectPublicKeyInfo.encode(algorithm: fixture.algorithm, rawKey: rawKey(fixture)),
            line: line
        )
        XCTAssertEqual(Data(SHA256.hash(data: encoded)).base64EncodedString(), fixture.expectedPin, line: line)
    }

    // MARK: - Hashing

    func testISRGRootX1MatchesItsPublishedPin() throws {
        XCTAssertEqual(Self.isrgRootX1.expectedPin, "C5+lpZ7tcVwmwQIMcRtPbsQtWLABXhQzejna0wHFr8M=")
        try assertEncodes(Self.isrgRootX1)
    }

    func testRSAKeysMatchOpenSSL() throws {
        try assertEncodes(Self.rsa2048)
        try assertEncodes(Self.rsa4096)
    }

    func testEllipticCurveKeysMatchOpenSSL() throws {
        try assertEncodes(Self.p256)
        try assertEncodes(Self.p384)
    }

    /// Same fixtures through SecKey, which covers reading the type and size from Security.
    func testSecKeyPathMatchesOpenSSL() throws {
        for fixture in [Self.isrgRootX1, Self.rsa2048, Self.rsa4096, Self.p256, Self.p384] {
            let type = fixture.algorithm == .rsa ? kSecAttrKeyTypeRSA : kSecAttrKeyTypeECSECPrimeRandom
            let attributes: [CFString: Any] = [
                kSecAttrKeyType: type,
                kSecAttrKeyClass: kSecAttrKeyClassPublic,
            ]
            let key = try XCTUnwrap(
                SecKeyCreateWithData(rawKey(fixture) as CFData, attributes as CFDictionary, nil)
            )
            XCTAssertEqual(CertificatePinningDelegate.publicKeyHash(for: key), fixture.expectedPin)
        }
    }

    func testUnknownKeysAreNotEncoded() throws {
        XCTAssertNil(SubjectPublicKeyInfo.encode(algorithm: .ellipticCurve(bits: 521), rawKey: Data([0x04])))
        XCTAssertNil(try SubjectPublicKeyInfo.encode(algorithm: .ellipticCurve(bits: 384), rawKey: rawKey(Self.p256)))
        XCTAssertNil(SubjectPublicKeyInfo.encode(algorithm: .rsa, rawKey: Data()))
    }

    // MARK: - Policy

    func testEmptyPrimaryPinTurnsPinningOff() {
        // The backup has a non-empty default, so it must not enable pinning by itself.
        XCTAssertTrue(CertificatePinPolicy.domains(primary: "", backup: "backup", host: "api.example.com").isEmpty)
        XCTAssertTrue(CertificatePinPolicy.domains(primary: "  ", backup: "backup", host: "api.example.com").isEmpty)
        XCTAssertTrue(CertificatePinPolicy.hashes(primary: "", backup: "backup").isEmpty)
    }

    func testPrimaryPinEnforcesTheConfiguredHost() {
        XCTAssertEqual(
            CertificatePinPolicy.domains(primary: "primary", backup: "backup", host: "api.example.com"),
            ["api.example.com"]
        )
        XCTAssertEqual(CertificatePinPolicy.hashes(primary: "primary", backup: "backup"), ["primary", "backup"])
        XCTAssertEqual(CertificatePinPolicy.hashes(primary: "primary", backup: ""), ["primary"])
    }
}
