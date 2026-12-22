import Foundation
import Testing
@testable import AnglesiteCore

struct TLSCertificateAuditTests {
    private let domain = "example.com"
    private let now = Date(timeIntervalSince1970: 1_800_000_000)
    private let day: TimeInterval = 24 * 60 * 60

    @Test("no answer from the probe produces no finding")
    func indeterminateProducesNoFinding() {
        #expect(TLSCertificateAudit.evaluate(domain: domain, result: .indeterminate, now: now).isEmpty)
    }

    @Test("a trusted certificate with 14 days or more left produces no finding")
    func longValidityProducesNoFinding() {
        let result = TLSCertificateResult.trusted(expires: now.addingTimeInterval(14 * day))
        #expect(TLSCertificateAudit.evaluate(domain: domain, result: result, now: now).isEmpty)
    }

    @Test("a trusted certificate with less than 14 days left is a warning")
    func shortValidityIsAWarning() throws {
        let result = TLSCertificateResult.trusted(expires: now.addingTimeInterval(14 * day - 1))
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
        let result = TLSCertificateResult.trusted(expires: now.addingTimeInterval(10 * day))
        let first = TLSCertificateAudit.evaluate(domain: domain, result: result, now: now)
        let later = TLSCertificateAudit.evaluate(domain: domain, result: result, now: now.addingTimeInterval(3 * day))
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
        let trusted = TLSCertificateResult.trusted(expires: .distantFuture)
        let (result, _) = await probe(.problem(.noCertificate), trusted)
        #expect(result == trusted)
    }

    @Test("any other answer is final", arguments: [
        TLSCertificateResult.indeterminate, .problem(.expired), .trusted(expires: .distantFuture),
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
