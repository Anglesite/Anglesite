#if canImport(Security)
import Foundation
import Security
import Testing
@testable import AnglesiteCore

/// The Security.framework half of ``SystemTLSCertificateProbe``. The retry rule and the owner
/// copy are in `AnglesiteCorePortableTests/TLSCertificateAuditTests`, which also runs on Linux.
struct TLSCertificateTrustTests {
    /// Self-signed for `example.com`, valid from 1 January to 1 March 2025. Its key was discarded.
    private static let expiredCertificate = """
        MIIBSzCB8aADAgECAgIHyjAKBggqhkjOPQQDAjAWMRQwEgYDVQQDDAtleGFtcGxlLmNvbTAeFw0yNTAxMDEwMDAw
        MDBaFw0yNTAzMDEwMDAwMDBaMBYxFDASBgNVBAMMC2V4YW1wbGUuY29tMFkwEwYHKoZIzj0CAQYIKoZIzj0DAQcD
        QgAEJyuO542/kyPHyg+fDsBtjJcE/v3OzWuAX1Vj36dV91AxP9dzvreVhRi/uGC+PFilQIq1yNp5xms9RKY5BchP
        JKMvMC0wFgYDVR0RBA8wDYILZXhhbXBsZS5jb20wEwYDVR0lBAwwCgYIKwYBBQUHAwEwCgYIKoZIzj0EAwIDSQAw
        RgIhAIkiUKWIzsEXWt1JGmT+BhhyGqnt4yFtIbs0IFzJh8FmAiEA/ah6TLIskFkuXv76Iw/y5PjIYKKHNjxwXsZz
        fCZ7vww=
        """

    private func certificate() throws -> SecCertificate {
        let der = try #require(Data(base64Encoded: Self.expiredCertificate, options: .ignoreUnknownCharacters))
        return try #require(SecCertificateCreateWithData(nil, der as CFData))
    }

    @Test("reads a certificate's validity period")
    func readsValidity() throws {
        let validity = try #require(SystemTLSCertificateProbe.validity(of: certificate()))
        #expect(validity.start == Date(timeIntervalSince1970: 1_735_689_600))
        #expect(validity.end == Date(timeIntervalSince1970: 1_740_787_200))
    }

    @Test("a certificate the system rejects is a problem, not \"don't know\"")
    func rejectedCertificateIsAProblem() throws {
        var trust: SecTrust?
        let policy = SecPolicyCreateSSL(true, "example.com" as CFString)
        #expect(SecTrustCreateWithCertificates(try certificate(), policy, &trust) == errSecSuccess)
        let result = SystemTLSCertificateProbe.result(for: try #require(trust))
        guard case .problem = result else {
            Issue.record("expected .problem, got \(result)")
            return
        }
    }

    @Test("trust error codes map to the problem the owner sees", arguments: [
        (errSecCertificateExpired, TLSCertificateResult.problem(.expired)),
        (errSecHostNameMismatch, .problem(.nameMismatch)),
        (errSecCertificateNotValidYet, .indeterminate),
        (errSecNotTrusted, .problem(.untrusted)),
    ])
    func mapsTrustErrorCodes(code: OSStatus, expected: TLSCertificateResult) {
        #expect(SystemTLSCertificateProbe.result(forTrustErrorCode: code) == expected)
    }
}
#endif
