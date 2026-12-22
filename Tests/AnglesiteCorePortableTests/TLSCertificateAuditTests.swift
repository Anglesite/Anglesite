import Foundation
import Testing
@testable import AnglesiteCore

struct TLSCertificateAuditTests {
    private let domain = "example.com"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private static let day: TimeInterval = 24 * 60 * 60

    /// A trusted certificate with this many days of validity in total and left from `now`.
    private func trusted(lifetime: Double, left: Double) -> TLSCertificateResult {
        let expires = now.addingTimeInterval(left * Self.day)
        return .trusted(issued: expires.addingTimeInterval(-lifetime * Self.day), expires: expires)
    }

    @Test("no answer from the probe produces no finding")
    func indeterminateProducesNoFinding() {
        #expect(TLSCertificateAudit.evaluate(domain: domain, result: .indeterminate, now: now).isEmpty)
    }

    /// The days left are where Cloudflare starts to renew a certificate of that lifetime.
    @Test("a certificate its host is on time to renew produces no finding", arguments: [
        (90.0, 30.0), (90.0, 14.0), (30.0, 7.0), (14.0, 3.0), (365.0, 14.0),
    ])
    func healthyCertificateProducesNoFinding(lifetime: Double, left: Double) {
        let result = trusted(lifetime: lifetime, left: left)
        #expect(TLSCertificateAudit.evaluate(domain: domain, result: result, now: now).isEmpty)
    }

    @Test("a certificate past the time its host should have renewed it is a warning", arguments: [
        (90.0, 13.9), (30.0, 5.9), (14.0, 2.7), (365.0, 13.9),
    ])
    func lateRenewalIsAWarning(lifetime: Double, left: Double) throws {
        let result = trusted(lifetime: lifetime, left: left)
        let findings = TLSCertificateAudit.evaluate(domain: domain, result: result, now: now)
        let finding = try #require(findings.first)
        #expect(findings.count == 1)
        #expect(finding.category == .edge)
        #expect(finding.remediation == .informational)
        #expect(finding.title == "Security certificate ends soon")
        #expect(finding.detail.contains(domain))
    }

    @Test("the same certificate keeps the same finding id on a later check")
    func findingIDIsStable() {
        let result = trusted(lifetime: 90, left: 10)
        let first = TLSCertificateAudit.evaluate(domain: domain, result: result, now: now)
        let later = TLSCertificateAudit.evaluate(domain: domain, result: result, now: now.addingTimeInterval(3 * Self.day))
        #expect(first.count == 1)
        #expect(first.map(\.id) == later.map(\.id))
    }

    @Test("each certificate problem has its own finding that names the domain", arguments: [
        (TLSCertificateProblem.noCertificate, "Secure connection doesn't work"),
        (.expired, "Security certificate has expired"),
        (.nameMismatch, "Security certificate is for a different address"),
        (.untrusted, "Browsers don't trust the security certificate"),
    ])
    func problemsHaveTheirOwnFinding(problem: TLSCertificateProblem, title: String) throws {
        let findings = TLSCertificateAudit.evaluate(domain: domain, result: .problem(problem), now: now)
        let finding = try #require(findings.first)
        #expect(findings.count == 1)
        #expect(finding.title == title)
        #expect(finding.detail.contains(domain))
        #expect(finding.remediation == .informational)
    }
}

/// Answers each handshake with the next canned result and counts the calls.
private actor HandshakeScript {
    private var results: [TLSCertificateResult]
    private(set) var hosts: [String] = []

    init(_ results: [TLSCertificateResult]) { self.results = results }

    func next(_ host: String) -> TLSCertificateResult {
        hosts.append(host)
        return results.isEmpty ? .indeterminate : results.removeFirst()
    }
}

struct SystemTLSCertificateProbeTests {
    private func probe(_ results: TLSCertificateResult...) async -> (TLSCertificateResult, hosts: [String]) {
        let script = HandshakeScript(results)
        let result = await SystemTLSCertificateProbe(handshake: { await script.next($0) }).probe(host: "example.com")
        return (result, await script.hosts)
    }

    @Test("a refused handshake counts only when a second attempt agrees")
    func refusedTwiceIsReported() async {
        let (result, hosts) = await probe(.problem(.noCertificate), .problem(.noCertificate))
        #expect(result == .problem(.noCertificate))
        #expect(hosts == ["example.com", "example.com"])
    }

    @Test("a refused handshake that then succeeds reports the second answer")
    func refusedOnceIsNotReported() async {
        let trusted = TLSCertificateResult.trusted(issued: .distantPast, expires: .distantFuture)
        let (result, _) = await probe(.problem(.noCertificate), trusted)
        #expect(result == trusted)
    }

    @Test("any other answer is final", arguments: [
        TLSCertificateResult.indeterminate, .problem(.expired), .trusted(issued: .distantPast, expires: .distantFuture),
    ])
    func otherAnswersAreFinal(answer: TLSCertificateResult) async {
        let (result, hosts) = await probe(answer)
        #expect(result == answer)
        #expect(hosts.count == 1)
    }

    #if !canImport(Security)
    @Test("without Security.framework the probe never claims an answer")
    func noSecurityFrameworkIsIndeterminate() async {
        #expect(await SystemTLSCertificateProbe().probe(host: "example.com") == .indeterminate)
    }
    #endif
}
