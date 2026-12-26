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
        /// `title` heads the sheet; `message` is the owner copy (what happened, what is safe,
        /// the next step); `detail` is the raw error, shown only under Show Details (#2292).
        case failed(title: String, message: String, detail: String? = nil)
    }

    struct ReconcileResult: Equatable {
        let appliedCount: Int
        let failedItems: [FailedItem]
        let postAuditFindings: [DomainConfigAudit.Finding]
        /// The re-check after Apply failed (#2292): owner copy, raw reason under Show Details.
        let auditFailure: OwnerFacingCopy.Failure?

        struct FailedItem: Equatable {
            let description: String
            /// Owner copy for this item (#2292); the raw error is its `detail`.
            let failure: OwnerFacingCopy.Failure
        }
    }

    private(set) var phase: Phase = .idle
    var sheetPresented: Bool = false

    private let reader: any CloudflareReading
    private let writer: any CloudflareWriting
    private let keychain: any SecretStore
    private let resolutionProbe: any DomainResolutionProbing
    private let servedHeadersProbe: any ServedHeadersProbing
    private let certificateProbe: any TLSCertificateProbing
    private let landingProbe: any LandingAddressProbing
    private let publicDNS: any PublicDNSLooking
    private var inFlight: Task<Void, Never>?

    private var currentSite: CurrentSite?

    init(
        reader: any CloudflareReading = HTTPCloudflareClient(),
        writer: any CloudflareWriting = HTTPCloudflareClient(),
        keychain: any SecretStore = KeychainStore(),
        resolutionProbe: any DomainResolutionProbing = SystemDomainResolutionProbe(),
        servedHeadersProbe: any ServedHeadersProbing = HTTPServedHeadersProbe(),
        certificateProbe: any TLSCertificateProbing = SystemTLSCertificateProbe(),
        landingProbe: any LandingAddressProbing = HTTPLandingAddressProbe(),
        publicDNS: any PublicDNSLooking = PublicDNSLookup()
    ) {
        self.reader = reader
        self.writer = writer
        self.keychain = keychain
        self.resolutionProbe = resolutionProbe
        self.servedHeadersProbe = servedHeadersProbe
        self.certificateProbe = certificateProbe
        self.landingProbe = landingProbe
        self.publicDNS = publicDNS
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
            phase = Self.noSite(.check)
            return
        }

        let declared: DomainConfig
        do {
            declared = try DomainConfigStore(sourceDirectory: site.sourceDirectory).load()
        } catch {
            phase = Self.unreadableSettings(.check, error: error)
            return
        }
        guard let domain = declared.domain?.hostname, !domain.isEmpty else {
            phase = .failed(
                title: Step.check.title,
                message: OwnerPhrasing.compose(
                    happened: String(localized: "This site doesn't have a domain yet."),
                    safe: Step.check.safe,
                    next: String(localized: "Choose Website ▸ Connect a Domain… first, then try again.")))
            return
        }

        phase = .auditing(domain: domain)

        inFlight?.cancel()
        inFlight = Task { @MainActor [weak self] in
            await self?.performAudit(declared: declared, domain: domain, site: site)
        }
    }

    /// Same synchronous-then-async split as ``runAudit()``, for the same reason.
    func reconcile() {
        guard case .results(_, let plan, let domain, let zoneID) = phase, !plan.isEmpty else { return }
        guard let site = currentSite else {
            phase = Self.noSite(.apply)
            return
        }
        // Stop rather than apply against an empty declaration if the file went bad after Check
        // (#2368 review).
        let declared: DomainConfig
        do {
            declared = try DomainConfigStore(sourceDirectory: site.sourceDirectory).load()
        } catch {
            phase = Self.unreadableSettings(.apply, error: error)
            return
        }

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

    private func performAudit(declared: DomainConfig, domain: String, site: CurrentSite) async {
        guard let token = await apiToken() else {
            setPhase(Self.noToken(.check))
            return
        }
        do {
            guard let zoneID = try await reader.resolveZoneID(domain: domain, apiToken: token) else {
                setPhase(Self.zoneNotFound(domain: domain))
                return
            }

            async let apexResolution = resolutionProbe.resolve(host: domain)
            async let wwwResolution = resolutionProbe.resolve(host: "www.\(domain)")
            async let certificate = certificateProbe.probe(host: domain)

            let state = try await reader.zoneState(zoneID: zoneID, domain: domain, apiToken: token)
            let records = try await reader.listDNSRecords(zoneID: zoneID, apiToken: token)
            let www = await wwwResolution
            let wrongHost = await SiteHostAudit.wrongHost(
                declared: declared, domain: domain, zoneID: zoneID, records: records,
                sourceDirectory: site.sourceDirectory, apiToken: token,
                sources: .init(
                    reader: reader, writer: writer, publicDNS: publicDNS,
                    landingProbe: landingProbe, headersProbe: servedHeadersProbe))
            var livePage: [DomainConfigAudit.Finding] = []
            // While another host answers, its page and its certificate would only add advice that
            // doesn't help.
            if wrongHost == nil {
                async let mainAddress = MainAddressAudit.findings(
                    declared: declared, live: state, domain: domain, www: www,
                    sourceDirectory: site.sourceDirectory, landingProbe: landingProbe, certificateProbe: certificateProbe)
                livePage = await PublishedHeaders.findings(
                    deployTarget: declared.deployTarget, domain: domain,
                    sourceDirectory: site.sourceDirectory, configDirectory: site.configDirectory,
                    probe: servedHeadersProbe)
                livePage += await mainAddress
            }
            let hostFindings: [DomainConfigAudit.Finding] = wrongHost.map { [$0.finding] } ?? []
            let certificateFindings: [DomainConfigAudit.Finding] = wrongHost?.host == domain.lowercased()
                ? [] : TLSCertificateAudit.evaluate(domain: domain, result: await certificate)
            let findings = DomainConfigAudit.evaluate(
                declared: declared, live: state, liveDNSRecords: records, domain: domain)
                + hostFindings
                + DomainResolutionAudit.evaluate(domain: domain, apex: await apexResolution, www: www)
                + certificateFindings
                + livePage
            let planItems = findings.compactMap { finding -> DomainConfigReconcileItem? in
                guard case .autoApply(let item) = finding.remediation else { return nil }
                return item
            }
            setPhase(.results(
                findings: findings, plan: DomainConfigReconcilePlan(items: planItems),
                domain: domain, zoneID: zoneID))
        } catch {
            setPhase(Self.checkFailure(domain: domain, error: error))
        }
    }

    private func performReconcile(
        plan: DomainConfigReconcilePlan, domain: String, zoneID: String, declared: DomainConfig
    ) async {
        guard let token = await apiToken() else {
            setPhase(Self.noToken(.apply))
            return
        }
        let reconciler = DomainConfigReconciler(reader: reader, writer: writer)
        let result = await reconciler.execute(
            plan: plan, zoneID: zoneID, domain: domain, apiToken: token, declared: declared)

        setPhase(.succeeded(result: ReconcileResult(
            appliedCount: result.appliedCount,
            failedItems: result.failedItems.map {
                .init(description: $0.item.description,
                      failure: CloudflareApplyFailure.item(
                          error: $0.error, cause: $0.cloudflareError, oldRecordRemoved: $0.oldRecordRemoved))
            },
            postAuditFindings: result.postAuditFindings,
            auditFailure: result.auditError.map {
                CloudflareApplyFailure.recheck(
                    error: $0, cause: result.auditCloudflareError, appliedCount: result.appliedCount)
            }
        )))
    }

    // MARK: - Owner copy (#2292)

    /// The two things this sheet does, for the failure title and the "what is safe" sentence.
    private enum Step {
        case check, apply

        var title: String {
            switch self {
            case .check: String(localized: "Couldn't Check Domain Settings")
            case .apply: String(localized: "Couldn't Apply Domain Changes")
            }
        }

        /// The check only reads; an apply that fails before it starts changes nothing either.
        var safe: String {
            switch self {
            case .check: String(localized: "Nothing was changed.")
            case .apply: String(localized: "Nothing was changed on Cloudflare.")
            }
        }
    }

    private static func failed(_ step: Step, _ failure: OwnerFacingCopy.Failure) -> Phase {
        .failed(title: step.title, message: failure.summary, detail: failure.detail)
    }

    /// `anglesite.json` didn't decode. A retry reads the same file, so the next step is the
    /// command that rewrites the domain section: Connect a Domain goes through
    /// `DomainConfigStore.update`, which falls back to an empty config when the file doesn't
    /// decode and then saves over it.
    private static func unreadableSettings(_ step: Step, error: any Error) -> Phase {
        failed(step, OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't read this site's domain settings."),
            safe: step.safe,
            next: String(localized: "Choose Website ▸ Connect a Domain… to set up the domain again, then try again."),
            error: error))
    }

    private static func noSite(_ step: Step) -> Phase {
        .failed(
            title: step.title,
            message: OwnerPhrasing.compose(
                happened: String(localized: "No site is open."),
                safe: step.safe,
                next: String(localized: "Open a site, then try again.")))
    }

    /// No Cloudflare sign-in at all, so Anglesite didn't try.
    private static func noToken(_ step: Step) -> Phase {
        .failed(
            title: step.title,
            message: OwnerPhrasing.compose(
                happened: CloudflareTokenMessage.notFound,
                safe: step.safe,
                next: String(localized: "Choose Publish Site to sign in and publish your site, then try again.")))
    }

    /// No Cloudflare zone matched the site's address. Nothing was thrown, so the words and the
    /// technical detail come from `OwnerFacingCopy.addressNotOnAccount` (#2291), with this
    /// step's "what is safe".
    private static func zoneNotFound(domain: String) -> Phase {
        failed(.check, OwnerFacingCopy.addressNotOnAccount(domain, safe: Step.check.safe))
    }

    /// A thrown failure while reading the live zone. The next step depends on the cause
    /// (`CloudflareFailureCopy`); the error itself goes only in `detail`.
    private static func checkFailure(domain: String, error: any Error) -> Phase {
        let next = CloudflareFailureCopy.nextStep(
            for: error,
            tokenStep: CloudflareApplyFailure.readTokenStep)
        return failed(.check, OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't read the settings for \(domain) from Cloudflare."),
            safe: Step.check.safe, next: next, error: error))
    }
}
