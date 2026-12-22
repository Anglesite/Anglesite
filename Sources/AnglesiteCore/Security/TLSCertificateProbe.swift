import Foundation
#if canImport(Security)
import Security
#endif

/// Why a browser would refuse, or warn about, a secure connection to a site.
public enum TLSCertificateProblem: Sendable, Equatable {
    /// The server refused the TLS handshake before it presented a certificate. Cloudflare answers
    /// this way for a hostname whose certificate isn't issued yet.
    case noCertificate
    /// The certificate's validity period is over.
    case expired
    /// The certificate was issued for a different hostname.
    case nameMismatch
    /// The system doesn't trust the certificate for any other reason, such as an unknown issuer.
    case untrusted
}

/// What a TLS probe learned about a host. "Don't know" is its own case for the same reason as
/// ``SitemapPreflightResult`` and ``DomainResolutionResult``: this probe is advisory, so only a
/// definitive answer may be reported to the owner (#1994).
public enum TLSCertificateResult: Sendable, Equatable {
    /// The system trusts the certificate for this host. The dates are its validity period, whose
    /// length decides how early a host renews it.
    case trusted(issued: Date, expires: Date)
    /// The server answered, and a browser would refuse or warn.
    case problem(TLSCertificateProblem)
    /// Anything that isn't a definitive answer: no DNS answer, a timeout, a dropped connection, or
    /// a platform without Security.framework.
    case indeterminate
}

/// Probes the certificate a live site presents, so `DomainConfigAuditModel` can report one that is
/// missing, wrong, or close to its end. Seam-shaped like ``DomainResolutionProbing``: tests stub
/// it and never open a connection.
public protocol TLSCertificateProbing: Sendable {
    /// Opens a TLS connection to `host` on port 443. Never throws: every failure to get an answer
    /// is ``TLSCertificateResult/indeterminate``.
    func probe(host: String) async -> TLSCertificateResult
}

/// One TLS handshake with a host, reduced to what it proved.
public typealias TLSHandshake = @Sendable (String) async -> TLSCertificateResult

/// Live implementation. The certificate is read with Security.framework, so the default handshake
/// answers only on Apple platforms; elsewhere it is always `.indeterminate`, which reports nothing.
public struct SystemTLSCertificateProbe: TLSCertificateProbing {
    private let handshake: TLSHandshake

    /// The handshake parameter exists for tests; production uses ``defaultHandshake``.
    public init(handshake: @escaping TLSHandshake = SystemTLSCertificateProbe.defaultHandshake) {
        self.handshake = handshake
    }

    public func probe(host: String) async -> TLSCertificateResult {
        let first = await handshake(host)
        // A network that breaks one connection looks the same as a server that refuses the
        // handshake, so that answer counts only when a second attempt agrees.
        guard first == .problem(.noCertificate) else { return first }
        return await handshake(host)
    }

    #if canImport(Security)
    /// Short deliberately, for the reason `HTTPSitemapPreflight.timeout` gives: an advisory answer
    /// must not hold the owner hostage.
    private static let timeout: TimeInterval = 5

    /// Production handshake: starts an `https` request, reads the certificate from the
    /// server-trust challenge, then cancels. No HTTP request is ever sent, so a redirect or a bot
    /// challenge can't change the answer.
    public static let defaultHandshake: TLSHandshake = { host in
        guard let url = URL(string: "https://\(host)/") else { return .indeterminate }
        let observer = ServerTrustObserver()
        let session = URLSession(configuration: .ephemeral, delegate: observer, delegateQueue: nil)
        defer { session.invalidateAndCancel() }
        do {
            _ = try await session.data(for: URLRequest(url: url, timeoutInterval: SystemTLSCertificateProbe.timeout))
            return observer.result ?? .indeterminate
        } catch {
            if let result = observer.result { return result }
            return (error as? URLError)?.code == .secureConnectionFailed
                ? .problem(.noCertificate) : .indeterminate
        }
    }

    /// Reads the certificate and the system's verdict from a server's trust object.
    static func result(for trust: SecTrust) -> TLSCertificateResult {
        var error: CFError?
        guard SecTrustEvaluateWithError(trust, &error) else {
            return result(forTrustErrorCode: error.map { OSStatus(truncatingIfNeeded: CFErrorGetCode($0)) })
        }
        guard let chain = SecTrustCopyCertificateChain(trust) as? [SecCertificate],
              let leaf = chain.first, let period = validity(of: leaf)
        else { return .indeterminate }
        return .trusted(issued: period.start, expires: period.end)
    }

    /// A certificate's validity period.
    static func validity(of certificate: SecCertificate) -> DateInterval? {
        guard let start = SecCertificateCopyNotValidBeforeDate(certificate) as Date?,
              let end = SecCertificateCopyNotValidAfterDate(certificate) as Date?,
              start <= end
        else { return nil }
        return DateInterval(start: start, end: end)
    }

    static func result(forTrustErrorCode code: OSStatus?) -> TLSCertificateResult {
        switch code {
        case errSecCertificateExpired: .problem(.expired)
        case errSecHostNameMismatch: .problem(.nameMismatch)
        // Issued in the future: this Mac's clock is wrong far more often than the certificate is.
        case errSecCertificateNotValidYet: .indeterminate
        default: .problem(.untrusted)
        }
    }

    /// Records what the server's certificate proved, then cancels the request.
    private final class ServerTrustObserver: NSObject, URLSessionDelegate, @unchecked Sendable {
        private let lock = NSLock()
        private var stored: TLSCertificateResult?

        var result: TLSCertificateResult? { lock.withLock { stored } }

        func urlSession(
            _ session: URLSession, didReceive challenge: URLAuthenticationChallenge
        ) async -> (URLSession.AuthChallengeDisposition, URLCredential?) {
            guard challenge.protectionSpace.authenticationMethod == NSURLAuthenticationMethodServerTrust,
                  let trust = challenge.protectionSpace.serverTrust
            else { return (.performDefaultHandling, nil) }
            let result = SystemTLSCertificateProbe.result(for: trust)
            lock.withLock { stored = result }
            return (.cancelAuthenticationChallenge, nil)
        }
    }
    #else
    /// No Security.framework here, so there is no certificate to read.
    public static let defaultHandshake: TLSHandshake = { _ in .indeterminate }
    #endif
}
