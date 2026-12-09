import SwiftUI
import AnglesiteCore

/// App-layer glue for the #1171 drift audit: reads the site's declared `Source/anglesite.json`,
/// resolves its declared domain against live Cloudflare state, and offers one-click reconciliation
/// for the unambiguous app-owned drift `DomainConfigAudit` finds — mirroring `HardenModel`'s
/// resolve → plan → apply → re-audit shape (investigation doc §5.5: "remediation reuses the
/// Harden idiom"). Unlike `HardenModel`, the domain comes from the declaration itself, not a
/// text field: there's nothing useful to audit without one.
@MainActor
@Observable
final class DomainConfigAuditModel {
    enum Phase: Equatable {
        case idle
        case auditing(domain: String)
        case results(findings: [DomainConfigAudit.Finding], plan: DomainConfigReconcilePlan, domain: String, zoneID: String)
        case reconciling(domain: String)
        case succeeded(result: ReconcileResult)
        case failed(reason: String)
    }

    struct ReconcileResult: Equatable {
        let appliedCount: Int
        let failedItems: [FailedItem]
        let postAuditFindings: [DomainConfigAudit.Finding]
        let auditError: String?

        struct FailedItem: Equatable {
            let description: String
            let error: String
        }
    }

    private(set) var phase: Phase = .idle

    /// The last owner-facing failure (#2291). Its `detail` shows behind the sheet's Details
    /// disclosure only while `phase` still carries the same summary, so a later phase can never
    /// show a stale detail.
    private var lastFailure: OwnerFacingCopy.Failure?

    /// Technical detail for the failure `phase` is showing, or `nil`.
    var failureDetail: String? {
        guard case .failed(let shown) = phase, let lastFailure, lastFailure.summary == shown else { return nil }
        return lastFailure.detail
    }

    private func fail(_ failure: OwnerFacingCopy.Failure) {
        lastFailure = failure
        setPhase(.failed(reason: failure.summary))
    }
    var sheetPresented: Bool = false

    private let reader: any CloudflareReading
    private let writer: any CloudflareWriting
    private let keychain: any SecretStore
    private let resolutionProbe: any DomainResolutionProbing
    private let servedHeadersProbe: any ServedHeadersProbing
    private var inFlight: Task<Void, Never>?

    private var currentSite: CurrentSite?

    init(
        reader: any CloudflareReading = HTTPCloudflareClient(),
        writer: any CloudflareWriting = HTTPCloudflareClient(),
        keychain: any SecretStore = KeychainStore(),
        resolutionProbe: any DomainResolutionProbing = SystemDomainResolutionProbe(),
        servedHeadersProbe: any ServedHeadersProbing = HTTPServedHeadersProbe()
    ) {
        self.reader = reader
        self.writer = writer
        self.keychain = keychain
        self.resolutionProbe = resolutionProbe
        self.servedHeadersProbe = servedHeadersProbe
    }

    /// Threaded from `SiteWindowModel.loadAndStart`, mirroring `HardenModel.configure(site:)`.
    func configure(site: CurrentSite) {
        currentSite = site
    }

    var isRunning: Bool {
        switch phase {
        case .auditing, .reconciling: return true
        default: return false
        }
    }

    func openSheet() {
        guard !isRunning else { return }
        phase = .idle
        sheetPresented = true
    }

    func retryFromFailed() {
        guard !isRunning else { return }
        phase = .idle
    }

    /// Validates synchronously (site open, declared domain present) and, only once that succeeds,
    /// flips `phase` to `.auditing` *before* spawning the network task — so a caller that
    /// immediately checks `isRunning` (a synchronous poll loop, e.g. in tests) always observes the
    /// running state rather than racing the task's own first `phase` write. Token resolution now
    /// needs an `async` hop (a stored OAuth credential may need refreshing, #1211) — it happens
    /// inside the task, and a missing token surfaces as `.failed` from there instead of blocking
    /// this synchronous prelude.
    func runAudit() {
        guard !isRunning else { return }
        guard let site = currentSite else {
            phase = .failed(reason: "No site is open.")
            return
        }

        let declared: DomainConfig
        do {
            declared = try DomainConfigStore(sourceDirectory: site.sourceDirectory).load()
        } catch {
            phase = .failed(reason: "This site's domain settings couldn't be read: \(error.localizedDescription)")
            return
        }
        guard let domain = declared.domain?.hostname, !domain.isEmpty else {
            phase = .failed(reason: "No domain is set up for this site yet. Attach a domain first.")
            return
        }

        phase = .auditing(domain: domain)

        inFlight?.cancel()
        inFlight = Task { @MainActor [weak self] in
            await self?.performAudit(declared: declared, domain: domain, sourceDirectory: site.sourceDirectory)
        }
    }

    /// Same synchronous-then-async split as ``runAudit()``, for the same reason.
    func reconcile() {
        guard case .results(_, let plan, let domain, let zoneID) = phase, !plan.isEmpty else { return }
        guard let site = currentSite else {
            phase = .failed(reason: "No site is open.")
            return
        }
        let declared = (try? DomainConfigStore(sourceDirectory: site.sourceDirectory).load()) ?? DomainConfig()

        phase = .reconciling(domain: domain)

        inFlight?.cancel()
        inFlight = Task { @MainActor [weak self] in
            await self?.performReconcile(plan: plan, domain: domain, zoneID: zoneID, declared: declared)
        }
    }

    func dismissSheet() {
        inFlight?.cancel()
        inFlight = nil
        sheetPresented = false
        phase = .idle
    }

    // MARK: - Private

    private func apiToken() async -> String? {
        try? await CloudflareAPICredentials.resolve(secretStore: keychain)
    }

    /// See `HardenModel.setPhase(_:)` — same helper, same rationale: `dismissSheet()`/re-entry
    /// cancel `inFlight` but only set the cancellation flag, so the abandoned task keeps
    /// executing across its network awaits. Routing every `phase` write in the async runners
    /// through this guard stops a stale task's completion from clobbering a phase the user
    /// already reset by dismissing/reopening, or a newer run's phase after a re-entrant call
    /// (#1506, following #1479's fix for the mirrored HardenModel/AISearchModel pattern).
    private func setPhase(_ newPhase: Phase) {
        guard !Task.isCancelled else { return }
        phase = newPhase
    }

    private func performAudit(declared: DomainConfig, domain: String, sourceDirectory: URL) async {
        guard let token = await apiToken() else {
            setPhase(.failed(reason: CloudflareTokenMessage.notFoundWithHint))
            return
        }
        do {
            guard let zoneID = try await reader.resolveZoneID(domain: domain, apiToken: token) else {
                fail(OwnerFacingCopy.addressNotOnAccount(domain))
                return
            }

            async let apexResolution = resolutionProbe.resolve(host: domain)
            async let wwwResolution = resolutionProbe.resolve(host: "www.\(domain)")

            let state = try await reader.zoneState(zoneID: zoneID, domain: domain, apiToken: token)
            let records = try await reader.listDNSRecords(zoneID: zoneID, apiToken: token)
            let findings = DomainConfigAudit.evaluate(
                declared: declared, live: state, liveDNSRecords: records, domain: domain)
                + DomainResolutionAudit.evaluate(domain: domain, apex: await apexResolution, www: await wwwResolution)
                + (await servedHeaderFindings(declared: declared, domain: domain, sourceDirectory: sourceDirectory))
            let planItems = findings.compactMap { finding -> DomainConfigReconcileItem? in
                guard case .autoApply(let item) = finding.remediation else { return nil }
                return item
            }
            setPhase(.results(
                findings: findings, plan: DomainConfigReconcilePlan(items: planItems),
                domain: domain, zoneID: zoneID))
        } catch let error as CloudflareError {
            fail(OwnerFacingCopy.cloudflare(error))
        } catch {
            setPhase(.failed(reason: String(localized: "Anglesite couldn't read this address's current settings: \(error.localizedDescription)")))
        }
    }

    /// The #2007 served-headers check: diffs `dist/_headers`' root block against what the live
    /// site actually serves. Never throws and never blocks `.results` — every "can't tell" case
    /// (no build yet, GitHub Pages, an unanswerable probe) resolves to no findings rather than a
    /// failure, per the issue's resolved defaults 2, 6, and 7.
    private func servedHeaderFindings(
        declared: DomainConfig, domain: String, sourceDirectory: URL
    ) async -> [DomainConfigAudit.Finding] {
        guard DeployTargetKind(identifier: declared.deployTarget) != .githubPages else { return [] }
        let headersURL = sourceDirectory.appendingPathComponent("dist").appendingPathComponent("_headers")
        guard let contents = try? String(contentsOf: headersURL, encoding: .utf8) else { return [] }
        guard let expected = HeadersFileParser.headers(forPath: "/*", in: contents), !expected.isEmpty else {
            return []
        }
        guard let served = await servedHeadersProbe.fetchHeaders(domain: domain) else { return [] }
        return ServedHeadersAudit.evaluate(expected: expected, served: served)
    }

    private func performReconcile(
        plan: DomainConfigReconcilePlan, domain: String, zoneID: String, declared: DomainConfig
    ) async {
        guard let token = await apiToken() else {
            setPhase(.failed(reason: CloudflareTokenMessage.notFound))
            return
        }
        let reconciler = DomainConfigReconciler(reader: reader, writer: writer)
        let result = await reconciler.execute(
            plan: plan, zoneID: zoneID, domain: domain, apiToken: token, declared: declared)

        setPhase(.succeeded(result: ReconcileResult(
            appliedCount: result.appliedCount,
            failedItems: result.failedItems.map { .init(description: $0.item.description, error: $0.error) },
            postAuditFindings: result.postAuditFindings,
            auditError: result.auditError
        )))
    }

}
