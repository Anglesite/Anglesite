import Foundation

/// Pure evaluator: turns a ``TLSCertificateResult`` into ``DomainConfigAudit/Finding``s, so the
/// app shows certificate trouble in the same list as DNS and Cloudflare drift (#1994). Companion
/// to ``DomainResolutionAudit``.
///
/// Every finding is `.informational`: Cloudflare and GitHub Pages issue and renew the certificate
/// themselves, so the app has nothing to apply.
public enum TLSCertificateAudit {
    /// The longest remainder worth a warning (#1994).
    private static let longestWarning: TimeInterval = 14 * 24 * 60 * 60

    /// How close to its end a certificate should already have been replaced. Hosts renew a short
    /// certificate later than a long one: Cloudflare starts 30 days before the end of a 90-day
    /// certificate, but only 3 days before the end of a 14-day one. A fixth of the lifetime is
    /// inside each of those windows, so a healthy certificate never reaches it.
    static func warningPeriod(issued: Date, expires: Date) -> TimeInterval {
        min(longestWarning, expires.timeIntervalSince(issued) / 5)
    }

    /// Grades the certificate the live site presents.
    ///
    /// - Parameters:
    ///   - domain: The site's declared hostname, used in the finding text.
    ///   - result: What the probe learned. `.indeterminate` yields no finding.
    ///   - now: The time to measure the remaining validity from.
    /// - Returns: Zero or one finding. The text names the end date and not the days left, so the
    ///   same certificate keeps the same `Finding.id` on every check.
    public static func evaluate(
        domain: String, result: TLSCertificateResult, now: Date = Date()
    ) -> [DomainConfigAudit.Finding] {
        switch result {
        case .indeterminate:
            return []
        case .trusted(let issued, let expires):
            guard expires.timeIntervalSince(now) < warningPeriod(issued: issued, expires: expires) else { return [] }
            let date = expires.formatted(date: .long, time: .omitted)
            return [finding(
                title: "Security certificate ends soon",
                detail: "The certificate that keeps \(domain) secure ends on \(date) and hasn't been renewed. If it ends, browsers will warn visitors before they show your site. Your host renews it automatically, so check the certificate's status there.")]
        case .problem(.noCertificate):
            return [finding(
                title: "Secure connection doesn't work",
                detail: "\(domain) didn't accept a secure (https) connection, so visitors see a browser error instead of your site. A new domain can take up to a day to get its certificate. If it has been longer than that, check the certificate's status with your host.")]
        case .problem(.expired):
            return [finding(
                title: "Security certificate has expired",
                detail: "The certificate that keeps \(domain) secure has expired, so browsers warn visitors before they show your site. Your host renews it automatically, so check the certificate's status there.")]
        case .problem(.nameMismatch):
            return [finding(
                title: "Security certificate is for a different address",
                detail: "\(domain) answers with a certificate that belongs to a different address, so browsers warn visitors before they show your site. Usually the domain still points to an earlier host, or its new certificate isn't ready yet.")]
        case .problem(.untrusted):
            return [finding(
                title: "Browsers don't trust the security certificate",
                detail: "\(domain) answers with a certificate that this Mac doesn't trust, so browsers warn visitors before they show your site. Usually the domain still points to an earlier host, or its new certificate isn't ready yet.")]
        }
    }

    private static func finding(title: String, detail: String) -> DomainConfigAudit.Finding {
        .init(category: .edge, title: title, detail: detail, remediation: .informational)
    }
}
