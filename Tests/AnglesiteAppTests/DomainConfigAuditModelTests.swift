import Foundation
import Testing
import AnglesiteCore
import AnglesiteTestSupport
@testable import AnglesiteAppCore

/// A `CloudflareReading` whose `resolveZoneID` calls suspend until the test explicitly resolves
/// them — mirrors `HardenModelTests`/`AISearchModelTests`' `ControllableReader`, used to exercise
/// a run still in flight when the sheet is dismissed/reopened out from under it (#1506).
private actor ControllableReader: CloudflareReading {
    private var continuations: [(domain: String, continuation: CheckedContinuation<String?, any Error>)] = []
    private let state: CloudflareZoneState

    init(state: CloudflareZoneState = StubCloudflareReader.cleanState) {
        self.state = state
    }

    func resolveZoneID(domain: String, apiToken: String) async throws -> String? {
        try await withCheckedThrowingContinuation { continuation in
            continuations.append((domain, continuation))
        }
    }
    func zoneState(zoneID: String, domain: String, apiToken: String) async throws -> CloudflareZoneState { state }
    func listDNSRecords(zoneID: String, apiToken: String) async throws -> [DNSRecord] { [] }
    func workerScriptNames(apiToken: String) async throws -> [String] { [] }

    func resolve(callIndex index: Int, zoneID: String?) {
        continuations[index].continuation.resume(returning: zoneID)
    }
    func callCount() -> Int { continuations.count }
}

/// Records every domain it was asked about and always answers with the same fixed `headers`
/// (#2007) — the model-level tests only need to see whether the probe fired and what it returned,
/// not the transport-level behavior `ServedHeadersProbeTests` already covers.
private final class StubServedHeadersProbe: ServedHeadersProbing, @unchecked Sendable {
    private(set) var requestedDomains: [String] = []
    private let headers: [String: String]
    init(headers: [String: String]) { self.headers = headers }
    func fetchHeaders(domain: String) async -> [String: String]? {
        requestedDomains.append(domain)
        return headers
    }
}

/// Deterministic `DomainResolutionProbing` stub, keyed by host — the model's `SystemDomainResolutionProbe`
/// default never appears in tests (#2006).
private struct StubDomainResolutionProbe: DomainResolutionProbing {
    var resultsByHost: [String: DomainResolutionResult] = [:]
    func resolve(host: String) async -> DomainResolutionResult {
        resultsByHost[host] ?? .indeterminate
    }
}

/// Fixed `TLSCertificateProbing` answer, so no test opens a TLS connection to a real host: the
/// time left on example.com's certificate would otherwise change the finding counts below (#1994).
private struct StubTLSCertificateProbe: TLSCertificateProbing {
    var result: TLSCertificateResult = .indeterminate
    func probe(host: String) async -> TLSCertificateResult { result }
}

/// Answers each host with where it leads, or "don't know"; no request is ever sent (#1994).
private struct StubLandingAddressProbe: LandingAddressProbing {
    var landings: [String: String] = [:]
    func landingHost(from host: String) async -> String? { landings[host] }
}

/// "Don't know" for every DNS question, so no test asks a real resolver (#1994).
private struct NoPublicDNS: PublicDNSLooking {
    func addresses(of host: String) async -> [String]? { nil }
    func nameservers(of domain: String) async -> [String]? { nil }
}

/// `.timeLimit`: see #1349 — the full `AnglesiteAppTests` target has hung indefinitely under
/// local machine contention (many concurrent `swift test` runs oversubscribing the cooperative
/// thread pool), with this suite one of the observed stall points. A wedged test now fails as an
/// unambiguous time-limit violation instead of hanging the whole run forever.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct DomainConfigAuditModelTests {
    /// A per-case scratch service (see `KeychainStore`'s own doc comment) so these tests never
    /// touch the developer's real login keychain — every test that claims `CLOUDFLARE_API_TOKEN`
    /// via `CloudflareAPITokenTestEnvironment` should never fall through to the keychain at all,
    /// but a scratch service keeps the model's `try? keychain.readCloudflareToken()` call from
    /// racing a concurrent keychain read/prompt in another worktree if it ever does.
    private let keychain = KeychainStore(service: "io.dwk.anglesite.tests.domainConfigAudit." + UUID().uuidString)

    private func tempSite(declaring config: DomainConfig? = nil) throws -> (CurrentSite, () -> Void) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        if let config {
            try DomainConfigStore(sourceDirectory: tmp).save(config)
        }
        let site = CurrentSite(id: "s1", packageURL: tmp, sourceDirectory: tmp)
        return (site, { try? FileManager.default.removeItem(at: tmp) })
    }

    @MainActor
    @Test("runAudit() surfaces a clear error when no domain is declared")
    func runAuditNoDomainDeclared() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let (site, cleanup) = try tempSite()
        defer { cleanup() }
        let model = DomainConfigAuditModel(reader: StubCloudflareReader(), writer: StubCloudflareWriter(), keychain: keychain, certificateProbe: StubTLSCertificateProbe(), landingProbe: StubLandingAddressProbe())
        model.configure(site: site)

        model.runAudit()
        try await waitUntil("the audit to finish") { !model.isRunning }

        guard case .failed(_, let reason, _) = model.phase else {
            Issue.record("expected .failed, got \(model.phase)")
            return
        }
        #expect(reason.contains("domain"))
    }

    @MainActor
    @Test("runAudit() surfaces a clear error when the zone isn't found")
    func runAuditZoneNotFound() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let declared = DomainConfig(domain: .init(hostname: "example.com"))
        let (site, cleanup) = try tempSite(declaring: declared)
        defer { cleanup() }
        let model = DomainConfigAuditModel(reader: StubCloudflareReader(zoneID: nil), writer: StubCloudflareWriter(), keychain: keychain, certificateProbe: StubTLSCertificateProbe(), landingProbe: StubLandingAddressProbe())
        model.configure(site: site)

        model.runAudit()
        try await waitUntil("the audit to finish") { !model.isRunning }

        guard case .failed(_, let reason, let detail) = model.phase else {
            Issue.record("expected .failed, got \(model.phase)")
            return
        }
        let expected = OwnerFacingCopy.addressNotOnAccount("example.com", safe: "Nothing was changed.")
        #expect(reason == expected.summary)
        #expect(detail == expected.detail)
    }

    // MARK: - Owner copy (#2292): message says what happened, what is safe, the next step;
    // the raw error is only in `detail`, behind Show Details.

    @MainActor
    @Test("unreadable domain settings keep the raw error under Show Details only")
    func runAuditUnreadableSettings() async throws {
        let (site, cleanup) = try tempSite()
        defer { cleanup() }
        try Data("{ not json".utf8).write(to: site.sourceDirectory.appendingPathComponent("anglesite.json"))
        let model = DomainConfigAuditModel(reader: StubCloudflareReader(), writer: StubCloudflareWriter(), keychain: keychain, certificateProbe: StubTLSCertificateProbe(), landingProbe: StubLandingAddressProbe())
        model.configure(site: site)

        model.runAudit()

        guard case .failed(let title, let message, let detail) = model.phase else {
            Issue.record("expected .failed, got \(model.phase)")
            return
        }
        #expect(title == "Couldn't Check Domain Settings")
        #expect(message == "Anglesite couldn't read this site's domain settings. Nothing was changed. Choose Website ▸ Connect a Domain… to set up the domain again, then try again.")
        #expect(detail?.isEmpty == false)
    }

    @MainActor
    @Test("a rejected API token points at Settings, with Cloudflare's error under Show Details")
    func runAuditUnauthorized() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let (site, cleanup) = try tempSite(declaring: DomainConfig(domain: .init(hostname: "example.com")))
        defer { cleanup() }
        let reader = StubCloudflareReader(zoneID: "z1")
        reader.resolveZoneIDError = CloudflareError.unauthorized
        let model = DomainConfigAuditModel(reader: reader, writer: StubCloudflareWriter(), keychain: keychain, certificateProbe: StubTLSCertificateProbe(), landingProbe: StubLandingAddressProbe())
        model.configure(site: site)

        model.runAudit()
        try await waitUntil("the audit to finish") { !model.isRunning }

        guard case .failed(let title, let message, let detail) = model.phase else {
            Issue.record("expected .failed, got \(model.phase)")
            return
        }
        #expect(title == "Couldn't Check Domain Settings")
        #expect(message == "Anglesite couldn't read the settings for example.com from Cloudflare. Nothing was changed. Your Cloudflare sign-in doesn't allow this. Sign out of Cloudflare in Settings, sign in again at the next Publish Site, then try again.")
        #expect(detail?.isEmpty == false)
    }

    @MainActor
    @Test("a Cloudflare 4xx other than 429 points at Cloudflare's reason, not a retry")
    func runAuditClientErrorStatus() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let (site, cleanup) = try tempSite(declaring: DomainConfig(domain: .init(hostname: "example.com")))
        defer { cleanup() }
        let reader = StubCloudflareReader(zoneID: "z1")
        reader.resolveZoneIDError = CloudflareError.http(status: 404)
        let model = DomainConfigAuditModel(reader: reader, writer: StubCloudflareWriter(), keychain: keychain, certificateProbe: StubTLSCertificateProbe(), landingProbe: StubLandingAddressProbe())
        model.configure(site: site)

        model.runAudit()
        try await waitUntil("the audit to finish") { !model.isRunning }

        guard case .failed(_, let message, _) = model.phase else {
            Issue.record("expected .failed, got \(model.phase)")
            return
        }
        #expect(message.hasSuffix("Cloudflare refused the request. Show Details has Cloudflare's reason."))
    }

    @MainActor
    @Test("Apply stops, rather than applying an empty declaration, when the settings went bad after Check")
    func reconcileUnreadableSettings() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let record = DomainConfig.DNSRecord(
            type: "TXT", name: "_atproto", content: "did=did:plc:abc", purpose: "verification:bluesky")
        let declared = DomainConfig(domain: .init(hostname: "example.com"), dns: .init(managedRecords: [record]))
        let (site, cleanup) = try tempSite(declaring: declared)
        defer { cleanup() }
        let model = DomainConfigAuditModel(reader: StubCloudflareReader(zoneID: "z1"), writer: StubCloudflareWriter(), keychain: keychain, certificateProbe: StubTLSCertificateProbe(), landingProbe: StubLandingAddressProbe())
        model.configure(site: site)
        model.runAudit()
        try await waitUntil("the audit to finish") { !model.isRunning }
        guard case .results = model.phase else {
            Issue.record("expected .results before exercising reconcile(), got \(model.phase)")
            return
        }
        try Data("{ not json".utf8).write(to: site.sourceDirectory.appendingPathComponent("anglesite.json"))

        model.reconcile()

        guard case .failed(let title, let message, let detail) = model.phase else {
            Issue.record("expected .failed, got \(model.phase)")
            return
        }
        #expect(title == "Couldn't Apply Domain Changes")
        #expect(message == "Anglesite couldn't read this site's domain settings. Nothing was changed on Cloudflare. Choose Website ▸ Connect a Domain… to set up the domain again, then try again.")
        #expect(detail?.isEmpty == false)
    }

    @MainActor
    @Test("a connection failure says to check the connection, with the raw error under Show Details")
    func runAuditConnectionFailure() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let (site, cleanup) = try tempSite(declaring: DomainConfig(domain: .init(hostname: "example.com")))
        defer { cleanup() }
        let reader = StubCloudflareReader(zoneID: "z1")
        reader.resolveZoneIDError = URLError(.notConnectedToInternet)
        let model = DomainConfigAuditModel(reader: reader, writer: StubCloudflareWriter(), keychain: keychain, certificateProbe: StubTLSCertificateProbe(), landingProbe: StubLandingAddressProbe())
        model.configure(site: site)

        model.runAudit()
        try await waitUntil("the audit to finish") { !model.isRunning }

        guard case .failed(_, let message, let detail) = model.phase else {
            Issue.record("expected .failed, got \(model.phase)")
            return
        }
        #expect(message == "Anglesite couldn't read the settings for example.com from Cloudflare. Nothing was changed. Check your internet connection, then try again.")
        #expect(detail?.isEmpty == false)
    }

    /// Regression coverage for the #1211 restructuring: the token check moved from a synchronous
    /// pre-`Task` guard into the async task body, since resolving via `CloudflareAPICredentials`
    /// needs an `await` hop. `phase` must still flip to `.auditing` synchronously (so `isRunning`
    /// is observably true) before the in-task token check can land on `.failed` — this pins both
    /// halves of that contract, not just the eventual outcome.
    @MainActor
    @Test("runAudit() surfaces the no-token failure after isRunning has already flipped true")
    func runAuditNoTokenAvailable() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimClear()
        defer { cfToken.release() }
        let declared = DomainConfig(domain: .init(hostname: "example.com"))
        let (site, cleanup) = try tempSite(declaring: declared)
        defer { cleanup() }
        let model = DomainConfigAuditModel(reader: StubCloudflareReader(), writer: StubCloudflareWriter(), keychain: InMemorySecretStore(), certificateProbe: StubTLSCertificateProbe(), landingProbe: StubLandingAddressProbe())
        model.configure(site: site)

        model.runAudit()
        #expect(model.isRunning)
        try await waitUntil("the audit to finish") { !model.isRunning }

        guard case .failed(_, let reason, _) = model.phase else {
            Issue.record("expected .failed, got \(model.phase)")
            return
        }
        #expect(reason.contains("signed in to Cloudflare"))
    }

    /// Same regression coverage as ``runAuditNoTokenAvailable()``, for `reconcile()`'s identical
    /// restructuring.
    @MainActor
    @Test("reconcile() surfaces the no-token failure after isRunning has already flipped true")
    func reconcileNoTokenAvailable() async throws {
        let record = DomainConfig.DNSRecord(
            type: "TXT", name: "_atproto", content: "did=did:plc:abc", purpose: "verification:bluesky")
        let declared = DomainConfig(domain: .init(hostname: "example.com"), dns: .init(managedRecords: [record]))
        let (site, cleanup) = try tempSite(declaring: declared)
        defer { cleanup() }
        // Token available for the audit step, so phase reaches `.results` with a non-empty plan —
        // reconcile()'s own guard requires that starting phase. Claimed explicitly via the shared
        // coordinator (#1211 review) rather than relying on ambient/leaked env state.
        let model = DomainConfigAuditModel(reader: StubCloudflareReader(zoneID: "z1"), writer: StubCloudflareWriter(), keychain: InMemorySecretStore(), certificateProbe: StubTLSCertificateProbe(), landingProbe: StubLandingAddressProbe())
        model.configure(site: site)
        let auditToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        model.runAudit()
        try await waitUntil("the audit to finish") { !model.isRunning }
        auditToken.release()
        guard case .results = model.phase else {
            Issue.record("expected .results before exercising reconcile()'s no-token path, got \(model.phase)")
            return
        }

        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimClear()
        defer { cfToken.release() }

        model.reconcile()
        #expect(model.isRunning)
        try await waitUntil("the reconcile to finish") { !model.isRunning }

        guard case .failed(_, let reason, _) = model.phase else {
            Issue.record("expected .failed, got \(model.phase)")
            return
        }
        #expect(reason.contains("signed in to Cloudflare"))
    }

    @MainActor
    @Test("runAudit() computes findings against the declared config and resolved zone")
    func runAuditComputesFindings() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let record = DomainConfig.DNSRecord(
            type: "TXT", name: "_atproto", content: "did=did:plc:abc", purpose: "verification:bluesky")
        let declared = DomainConfig(domain: .init(hostname: "example.com"), dns: .init(managedRecords: [record]))
        let (site, cleanup) = try tempSite(declaring: declared)
        defer { cleanup() }
        let reader = StubCloudflareReader(zoneID: "z1", state: StubCloudflareReader.cleanState, records: [])
        let model = DomainConfigAuditModel(reader: reader, writer: StubCloudflareWriter(), keychain: keychain, certificateProbe: StubTLSCertificateProbe(), landingProbe: StubLandingAddressProbe())
        model.configure(site: site)

        model.runAudit()
        try await waitUntil("the audit to finish") { !model.isRunning }

        guard case .results(let findings, let plan, let domain, let zoneID) = model.phase else {
            Issue.record("expected .results, got \(model.phase)")
            return
        }
        #expect(reader.resolvedDomain == "example.com")
        #expect(domain == "example.com")
        #expect(zoneID == "z1")
        #expect(findings.count == 1)
        #expect(plan.items == [.createManagedRecord(record)])
    }

    @MainActor
    @Test("runAudit() folds in a live DNS resolution finding from the probe")
    func runAuditIncludesResolutionFinding() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let declared = DomainConfig(domain: .init(hostname: "example.com"))
        let (site, cleanup) = try tempSite(declaring: declared)
        defer { cleanup() }
        let probe = StubDomainResolutionProbe(resultsByHost: [
            "example.com": .resolved, "www.example.com": .notResolved,
        ])
        let model = DomainConfigAuditModel(
            reader: StubCloudflareReader(zoneID: "z1"), writer: StubCloudflareWriter(),
            keychain: keychain, resolutionProbe: probe,
            certificateProbe: StubTLSCertificateProbe(), landingProbe: StubLandingAddressProbe())
        model.configure(site: site)

        model.runAudit()
        try await waitUntil("the audit to finish") { !model.isRunning }

        guard case .results(let findings, _, _, _) = model.phase else {
            Issue.record("expected .results, got \(model.phase)")
            return
        }
        #expect(findings.contains { $0.category == .dns && $0.title == "www doesn't resolve" })
    }

    /// Acceptance criterion from #2006: the live probe must not be able to break the existing
    /// zone-state audit, whatever it does — here, a slow/indeterminate result.
    @MainActor
    @Test("runAudit() still reaches .results when the resolution probe is indeterminate")
    func runAuditReachesResultsWhenResolutionIsIndeterminate() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let declared = DomainConfig(domain: .init(hostname: "example.com"))
        let (site, cleanup) = try tempSite(declaring: declared)
        defer { cleanup() }
        // No entries: every host resolves to .indeterminate.
        let model = DomainConfigAuditModel(
            reader: StubCloudflareReader(zoneID: "z1"), writer: StubCloudflareWriter(),
            keychain: keychain, resolutionProbe: StubDomainResolutionProbe(),
            certificateProbe: StubTLSCertificateProbe(), landingProbe: StubLandingAddressProbe())
        model.configure(site: site)

        model.runAudit()
        try await waitUntil("the audit to finish") { !model.isRunning }

        guard case .results(let findings, _, _, _) = model.phase else {
            Issue.record("expected .results, got \(model.phase)")
            return
        }
        #expect(!findings.contains { $0.category == .dns && $0.title.contains("resolve") })
    }

    @MainActor
    @Test("runAudit() folds in a certificate finding from the probe")
    func runAuditIncludesCertificateFinding() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let declared = DomainConfig(domain: .init(hostname: "example.com"))
        let (site, cleanup) = try tempSite(declaring: declared)
        defer { cleanup() }
        let model = DomainConfigAuditModel(
            reader: StubCloudflareReader(zoneID: "z1"), writer: StubCloudflareWriter(),
            keychain: keychain, resolutionProbe: StubDomainResolutionProbe(),
            certificateProbe: StubTLSCertificateProbe(result: .problem(.expired)), landingProbe: StubLandingAddressProbe())
        model.configure(site: site)

        model.runAudit()
        try await waitUntil("the audit to finish") { !model.isRunning }

        guard case .results(let findings, let plan, _, _) = model.phase else {
            Issue.record("expected .results, got \(model.phase)")
            return
        }
        #expect(findings.contains { $0.title == "Security certificate has expired" })
        #expect(plan.isEmpty)
    }

    @MainActor
    @Test("reconcile() delegates to DomainConfigReconciler and reports the applied plan")
    func reconcileAppliesPlan() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let record = DomainConfig.DNSRecord(
            type: "TXT", name: "_atproto", content: "did=did:plc:abc", purpose: "verification:bluesky")
        let declared = DomainConfig(domain: .init(hostname: "example.com"), dns: .init(managedRecords: [record]))
        let (site, cleanup) = try tempSite(declaring: declared)
        defer { cleanup() }
        let writer = StubCloudflareWriter()
        let model = DomainConfigAuditModel(reader: StubCloudflareReader(zoneID: "z1"), writer: writer, keychain: keychain, certificateProbe: StubTLSCertificateProbe(), landingProbe: StubLandingAddressProbe())
        model.configure(site: site)

        model.runAudit()
        try await waitUntil("the audit to finish") { !model.isRunning }

        model.reconcile()
        try await waitUntil("the reconcile to finish") { !model.isRunning }

        guard case .succeeded(let result) = model.phase else {
            Issue.record("expected .succeeded, got \(model.phase)")
            return
        }
        #expect(result.appliedCount == 1)
        #expect(writer.addedRecords.first?.content == "did=did:plc:abc")
    }

    @MainActor
    @Test("runAudit() flags a security header the last publish declares but the live site doesn't serve")
    func runAuditFlagsMissingServedHeader() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let declared = DomainConfig(domain: .init(hostname: "example.com"))
        let (site, cleanup) = try tempSite(declaring: declared)
        defer { cleanup() }
        try writeHeadersFile(
            "/*\n  X-Frame-Options: DENY\n  Content-Security-Policy: default-src 'self'\n",
            into: site.configDirectory)
        let probe = StubServedHeadersProbe(headers: ["X-Frame-Options": "DENY"])
        let model = DomainConfigAuditModel(
            reader: StubCloudflareReader(zoneID: "z1"), writer: StubCloudflareWriter(),
            keychain: keychain, servedHeadersProbe: probe,
            certificateProbe: StubTLSCertificateProbe(), landingProbe: StubLandingAddressProbe())
        model.configure(site: site)

        model.runAudit()
        try await waitUntil("the audit to finish") { !model.isRunning }

        guard case .results(let findings, _, _, _) = model.phase else {
            Issue.record("expected .results, got \(model.phase)")
            return
        }
        #expect(probe.requestedDomains == ["example.com"])
        let headerFindings = findings.filter { $0.title.contains("Content-Security-Policy") }
        #expect(headerFindings.count == 1)
        #expect(headerFindings[0].category == .edge)
        #expect(headerFindings[0].remediation == .informational)
    }

    @MainActor
    @Test("runAudit() reports a www address that doesn't lead to the declared domain")
    func runAuditFlagsOtherAddress() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let (site, cleanup) = try tempSite(declaring: DomainConfig(domain: .init(hostname: "example.com")))
        defer { cleanup() }
        try "DOMAIN=example.com\nCF_DOMAIN_ATTACHED=example.com\n".write(
            to: site.sourceDirectory.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        let model = DomainConfigAuditModel(
            reader: StubCloudflareReader(zoneID: "z1"), writer: StubCloudflareWriter(), keychain: keychain,
            resolutionProbe: StubDomainResolutionProbe(resultsByHost: ["example.com": .resolved, "www.example.com": .resolved]),
            servedHeadersProbe: StubServedHeadersProbe(headers: [:]),
            certificateProbe: StubTLSCertificateProbe(),
            landingProbe: StubLandingAddressProbe(
                landings: ["example.com": "example.com", "www.example.com": "www.example.com"]))
        model.configure(site: site)

        model.runAudit()
        try await waitUntil("the audit to finish") { !model.isRunning }

        guard case .results(let findings, let plan, _, _) = model.phase else {
            Issue.record("expected .results, got \(model.phase)")
            return
        }
        #expect(findings.map(\.title) == ["www.example.com doesn't lead to your main address"])
        #expect(plan.isEmpty)
    }

    @MainActor
    @Test("runAudit() reports that another site answers at the domain, and doesn't check that site's page")
    func runAuditFlagsAnotherHost() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let (site, cleanup) = try tempSite(declaring: DomainConfig(domain: .init(hostname: "example.com")))
        defer { cleanup() }
        try PublishedHeaders.record("/*\n  X-Frame-Options: DENY\n", in: site.configDirectory)
        try "DOMAIN=example.com\nCF_DOMAIN_ATTACHED=example.com\nCF_PROJECT_NAME=news\n".write(
            to: site.sourceDirectory.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
        let reader = StubCloudflareReader(zoneID: "z1", state: StubCloudflareReader.defaultState)
        reader.workerNames = ["news", "shop"]
        reader.routes = []
        let writer = StubCloudflareWriter()
        writer.attachedWorkers = ["example.com": "shop"]
        let probe = StubServedHeadersProbe(headers: [:])
        let model = DomainConfigAuditModel(
            reader: reader, writer: writer, keychain: keychain,
            resolutionProbe: StubDomainResolutionProbe(resultsByHost: ["example.com": .resolved]),
            servedHeadersProbe: probe, certificateProbe: StubTLSCertificateProbe(result: .problem(.nameMismatch)),
            landingProbe: StubLandingAddressProbe(landings: ["example.com": "www.example.com"]),
            publicDNS: NoPublicDNS())
        model.configure(site: site)

        model.runAudit()
        try await waitUntil("the audit to finish") { !model.isRunning }

        guard case .results(let findings, let plan, _, _) = model.phase else {
            Issue.record("expected .results, got \(model.phase)")
            return
        }
        #expect(findings.map(\.title) == ["example.com leads to another site"])
        #expect(plan.isEmpty)
        #expect(probe.requestedDomains.isEmpty)
    }

    @MainActor
    @Test("runAudit() skips the served-headers check on GitHub Pages")
    func runAuditSkipsServedHeadersCheckOnGitHubPages() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let declared = DomainConfig(domain: .init(hostname: "example.com"), deployTarget: "githubPages")
        let (site, cleanup) = try tempSite(declaring: declared)
        defer { cleanup() }
        try writeHeadersFile("/*\n  Content-Security-Policy: default-src 'self'\n", into: site.configDirectory)
        let probe = StubServedHeadersProbe(headers: [:])
        let model = DomainConfigAuditModel(
            reader: StubCloudflareReader(zoneID: "z1"), writer: StubCloudflareWriter(),
            keychain: keychain, servedHeadersProbe: probe,
            certificateProbe: StubTLSCertificateProbe(), landingProbe: StubLandingAddressProbe())
        model.configure(site: site)

        model.runAudit()
        try await waitUntil("the audit to finish") { !model.isRunning }

        guard case .results = model.phase else {
            Issue.record("expected .results, got \(model.phase)")
            return
        }
        #expect(probe.requestedDomains.isEmpty)
    }

    /// What a publish to an attached `example.com` leaves behind: the headers copy in `Config/`
    /// (#2601; the build's own `dist/` is only ever in the container) and the confirmed domain in
    /// `.site-config`. `tempSite` uses one directory for both.
    private func writeHeadersFile(_ contents: String, into configDirectory: URL) throws {
        try PublishedHeaders.record(contents, in: configDirectory)
        try "DOMAIN=example.com\nCF_DOMAIN_ATTACHED=example.com\n".write(
            to: configDirectory.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
    }

    @MainActor
    @Test("openSheet() resets phase")
    func openSheetResets() {
        // No CloudflareAPITokenTestEnvironment claim needed: openSheet() never calls apiToken().
        let model = DomainConfigAuditModel(reader: StubCloudflareReader(), writer: StubCloudflareWriter(), keychain: keychain, certificateProbe: StubTLSCertificateProbe(), landingProbe: StubLandingAddressProbe())
        model.openSheet()
        #expect(model.sheetPresented == true)
        #expect(model.phase == .idle)
    }

    @MainActor
    @Test("dismissSheet() clears the presented flag")
    func dismissSheetClearsPresented() {
        // No CloudflareAPITokenTestEnvironment claim needed: neither method calls apiToken().
        let model = DomainConfigAuditModel(reader: StubCloudflareReader(), writer: StubCloudflareWriter(), keychain: keychain, certificateProbe: StubTLSCertificateProbe(), landingProbe: StubLandingAddressProbe())
        model.openSheet()
        model.dismissSheet()
        #expect(model.sheetPresented == false)
    }

    /// Regression coverage for #1506 (mirroring #1479's fix for `HardenModel`/`AISearchModel`):
    /// `dismissSheet()` only sets `inFlight`'s cancellation flag — the abandoned task keeps
    /// running across its network awaits. Without the `Task.isCancelled` guard on every `phase`
    /// write in the async runner, a stale completion after dismissal would clobber the `.idle`
    /// reset with a result the user never asked for in this session.
    @MainActor
    @Test("dismissing the sheet mid-audit does not let a stale completion clobber the reset phase")
    func dismissDuringAuditDoesNotClobberResetState() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let reader = ControllableReader()
        let declared = DomainConfig(domain: .init(hostname: "example.com"))
        let (site, cleanup) = try tempSite(declaring: declared)
        defer { cleanup() }
        let model = DomainConfigAuditModel(reader: reader, writer: StubCloudflareWriter(), keychain: keychain, certificateProbe: StubTLSCertificateProbe(), landingProbe: StubLandingAddressProbe())
        model.configure(site: site)

        model.runAudit()
        // Let the spawned `Task` actually start and suspend inside `reader.resolveZoneID`, so
        // dismissal below races a run that's genuinely still in flight.
        try await waitUntil("the audit to start its zone lookup") { await reader.callCount() > 0 }
        #expect(model.phase == .auditing(domain: "example.com"))

        model.dismissSheet()
        #expect(model.phase == .idle)

        // The in-flight lookup finally resolves *after* dismissal cancelled its `Task` — the
        // result must not land and clobber the `.idle` reset (the bug this test guards).
        await reader.resolve(callIndex: 0, zoneID: "z1")
        for _ in 0..<5 { await Task.yield() }

        #expect(model.phase == .idle)
    }

    /// Regression coverage for #1506's second acceptance criterion: a stale run's completion
    /// must not overwrite a newer run's phase, even when the newer run was started before the
    /// older one finally resolves.
    @MainActor
    @Test("a newer run's phase survives a stale older run resolving after it")
    func newerRunSurvivesStaleOlderRunCompleting() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let reader = ControllableReader()
        let model = DomainConfigAuditModel(reader: reader, writer: StubCloudflareWriter(), keychain: keychain, certificateProbe: StubTLSCertificateProbe(), landingProbe: StubLandingAddressProbe())

        let staleDeclared = DomainConfig(domain: .init(hostname: "stale.example"))
        let (staleSite, staleCleanup) = try tempSite(declaring: staleDeclared)
        defer { staleCleanup() }
        model.configure(site: staleSite)
        model.runAudit()
        try await waitUntil("the audit to start its zone lookup") { await reader.callCount() > 0 }

        model.dismissSheet()

        let freshDeclared = DomainConfig(domain: .init(hostname: "fresh.example"))
        let (freshSite, freshCleanup) = try tempSite(declaring: freshDeclared)
        defer { freshCleanup() }
        model.configure(site: freshSite)
        model.runAudit()
        try await waitUntil("the second audit to start its zone lookup") { await reader.callCount() > 1 }
        #expect(model.phase == .auditing(domain: "fresh.example"))

        // The stale first lookup resolves after the second run has already started — it must not
        // overwrite the second run's phase.
        await reader.resolve(callIndex: 0, zoneID: "stale-zone")
        for _ in 0..<5 { await Task.yield() }
        #expect(model.phase == .auditing(domain: "fresh.example"))

        await reader.resolve(callIndex: 1, zoneID: "fresh-zone")
        try await waitUntil("the fresh audit to finish") { !model.isRunning }

        guard case .results(_, _, let domain, let zoneID) = model.phase else {
            Issue.record("expected .results, got \(model.phase)")
            return
        }
        #expect(domain == "fresh.example")
        #expect(zoneID == "fresh-zone")
    }
}
