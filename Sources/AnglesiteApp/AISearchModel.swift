import SwiftUI
import AnglesiteCore

/// Drives the AI Search onboarding sheet: policy preflight → zone resolution → cost
/// confirmation → provisioning. Mirrors `HardenModel` exactly — same `@MainActor @Observable`
/// shape, same `apiToken()` helper, same
/// `inFlight: Task<Void, Never>?` cancellation pattern, and the same #1289-review fix of
/// flipping `phase` out of its resting state synchronously (before the `Task` — and its
/// `await apiToken()` hop — starts) so `isRunning` can never under-report while a token
/// resolves or a second call races the first.
@MainActor
@Observable
final class AISearchModel {
    enum Phase: Equatable {
        case idle
        case resolvingZone(domain: String)
        case blockedByPolicy(reason: String)
        case awaitingCostConfirmation(domain: String, zoneID: String)
        case provisioning(domain: String)
        case succeeded(AISearchExecutor.ProvisionedResult)
        /// `reason` is the owner sentence; `detail` is the technical text for Show Details
        /// (#2292), `nil` when the reason already says everything.
        case failed(reason: String, detail: String? = nil)
    }

    private(set) var phase: Phase = .idle
    var sheetPresented: Bool = false
    var domainInput: String = ""

    private let reader: any CloudflareReading
    private let writer: any CloudflareWriting
    private let provisioner: any AISearchProvisioning
    private let preflight: any SitemapPreflighting
    private let keychain: any SecretStore
    private var inFlight: Task<Void, Never>?

    /// The owner-facing fix for a sitemap that isn't live at the domain — shared by the
    /// preflight short-circuit (#1494) and the create-time 7028 mapping (#1486) so the two
    /// paths can't drift apart.
    static var missingSitemapGuidance: String {
        OwnerPhrasing.compose(
            happened: String(localized: "AI Search reads your published site, and Anglesite couldn't find your site's sitemap online yet."),
            safe: String(localized: "Nothing was set up."),
            next: String(localized: "Publish your site, then set up AI Search again."))
    }

    /// The token step for a Cloudflare 401 on the zone lookup, which needs Zone Read (#2473
    /// review).
    static var lookupTokenStep: String {
        String(localized: "Check your Cloudflare API token in Settings ▸ Advanced ▸ Credentials. It needs Zone Read permission. Then try again.")
    }

    /// The token step for a Cloudflare 401 while provisioning, which needs AI Search Edit (#2292).
    static var provisionTokenStep: String {
        String(localized: "Check your Cloudflare API token in Settings ▸ Advanced ▸ Credentials. It needs AI Search Edit permission. Then try again.")
    }

    init(
        reader: any CloudflareReading = HTTPCloudflareClient(),
        writer: any CloudflareWriting = HTTPCloudflareClient(),
        provisioner: any AISearchProvisioning = HTTPCloudflareClient(),
        preflight: any SitemapPreflighting = HTTPSitemapPreflight(),
        keychain: any SecretStore = KeychainStore()
    ) {
        self.reader = reader
        self.writer = writer
        self.provisioner = provisioner
        self.preflight = preflight
        self.keychain = keychain
    }

    var isRunning: Bool {
        switch phase {
        case .resolvingZone, .provisioning: return true
        default: return false
        }
    }

    func openSheet() {
        guard !isRunning else { return }
        phase = .idle
        domainInput = ""
        sheetPresented = true
    }

    func checkPolicyAndResolveZone(sourceDirectory: URL) {
        let domain = domainInput.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !domain.isEmpty, !isRunning else { return }

        // Flip out of `.idle` synchronously, before the Task (and its `await apiToken()` hop,
        // which can now do a real OAuth-refresh network round trip) even starts — matching
        // HardenModel.resolveAndPlan()'s #1289-review fix, so `isRunning` can't under-report
        // while a token resolves.
        phase = .resolvingZone(domain: domain)

        inFlight?.cancel()
        inFlight = Task { @MainActor [weak self] in
            await self?.runCheckPolicyAndResolveZone(domain: domain, sourceDirectory: sourceDirectory)
        }
    }

    func confirmCost() {
        guard case .awaitingCostConfirmation(let domain, let zoneID) = phase else { return }

        // Flip to `.provisioning` synchronously before the Task starts (see
        // checkPolicyAndResolveZone()'s comment) — this also closes the double-click hole
        // HardenModel.apply() used to have: a second confirmCost() call while the token was
        // still resolving now sees phase already out of `.awaitingCostConfirmation` and no-ops.
        phase = .provisioning(domain: domain)

        inFlight?.cancel()
        inFlight = Task { @MainActor [weak self] in
            await self?.runProvision(domain: domain, zoneID: zoneID)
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

    /// See `HardenModel.setPhase(_:)` — same helper, same rationale, kept in sync since the two
    /// models deliberately mirror each other (#1479).
    private func setPhase(_ newPhase: Phase) {
        guard !Task.isCancelled else { return }
        phase = newPhase
    }

    private func runCheckPolicyAndResolveZone(domain: String, sourceDirectory: URL) async {
        guard let token = await apiToken() else {
            setPhase(.failed(reason: CloudflareTokenMessage.notFoundWithHint))
            return
        }

        let policy: LicensingPolicy
        do {
            policy = try LicensingStore(sourceDirectory: sourceDirectory).load()
        } catch {
            setPhase(Self.failedPhase(
                String(localized: "Anglesite couldn't read this site's AI usage settings."),
                safe: String(localized: "Nothing was set up."),
                next: String(localized: "Check the AI usage settings in the Website inspector, then try again."),
                error: error))
            return
        }
        if let reason = AISearchExecutor.policyBlockReason(for: policy) {
            setPhase(.blockedByPolicy(reason: reason))
            return
        }

        // Advisory sitemap probe (#1494): a definitive "not there" surfaces the deploy-first
        // fix *before* the owner is asked to confirm cost, instead of after a failed create.
        // Only `.unreachable` (404/410) blocks — ambiguous answers and transport failures
        // proceed and let the create itself decide, with the 7028 mapping (#1486) as the
        // backstop, so a flaky probe can never wedge the wizard. `async let`, not a
        // sequential await: the probe only needs `domain`, so it overlaps zone resolution
        // instead of stacking its (up to 5s) round trip on top.
        async let sitemapReachability = preflight.checkSitemap(domain: domain)
        do {
            guard let zoneID = try await reader.resolveZoneID(domain: domain, apiToken: token) else {
                setPhase(.failed(
                    reason: OwnerPhrasing.compose(
                        happened: String(localized: "Anglesite couldn't find \(domain) in your Cloudflare account."),
                        safe: String(localized: "Nothing was set up."),
                        next: String(localized: "Check the spelling of the domain, and check that it is in the Cloudflare account connected in Settings ▸ Advanced ▸ Credentials. Then try again.")),
                    detail: "No Cloudflare zone matched \"\(domain)\". The API token needs Zone Read permission for it."))
                return
            }
            let reachability = await sitemapReachability
            // Cancellation can surface as a *value*, not a thrown error: the preflight's
            // catch-all folds a cancelled request into `.indeterminate`, and a stub reader
            // may not throw at all. `setPhase(_:)` (the same guard used everywhere else in
            // this runner) catches that case too, so a superseded task can't write a stale
            // phase over the current task's — the classic wrong-domain footgun.
            if reachability == .unreachable {
                setPhase(.failed(reason: Self.missingSitemapGuidance))
                return
            }
            setPhase(.awaitingCostConfirmation(domain: domain, zoneID: zoneID))
        } catch let error as CloudflareError {
            setPhase(Self.cloudflareFailure(
                String(localized: "Anglesite couldn't look up \(domain) on Cloudflare."),
                safe: String(localized: "Nothing was set up."),
                tokenStep: Self.lookupTokenStep, error: error))
        } catch {
            setPhase(Self.failedPhase(
                String(localized: "Anglesite couldn't look up \(domain) on Cloudflare."),
                safe: String(localized: "Nothing was set up."),
                next: String(localized: "Check your connection, then try again."),
                error: error))
        }
    }

    private func runProvision(domain: String, zoneID: String) async {
        guard let token = await apiToken() else {
            setPhase(.failed(reason: CloudflareTokenMessage.notFound))
            return
        }

        let executor = AISearchExecutor(reader: reader, writer: writer, provisioner: provisioner)
        do {
            let result = try await executor.provision(zoneID: zoneID, domain: domain, apiToken: token)
            setPhase(.succeeded(result))
        } catch AISearchProvisionError.missingSitemap {
            // Cloudflare 7028: the crawler can't find a sitemap at the domain. The app knows
            // the fix (the sitemap ships in every build but isn't live until the first
            // deploy), so say that — not the API code (#1486).
            setPhase(.failed(reason: Self.missingSitemapGuidance))
        } catch AISearchProvisionError.instanceIDCollision {
            // An existing AI Search instance already owns this domain's derived id but was
            // created for a different domain (#1478) — rare, but must not be reported as
            // success against someone else's instance.
            setPhase(.failed(
                reason: OwnerPhrasing.compose(
                    happened: String(localized: "Your Cloudflare account already has an AI Search setup for another site under the name Anglesite uses for \(domain)."),
                    safe: String(localized: "Nothing was set up, and the other setup is unchanged."),
                    next: String(localized: "If you no longer use the other setup, delete it in your Cloudflare dashboard under AI Search. Show Details has its name. Then try again.")),
                detail: "The AI Search instance \"\(AISearchExecutor.namespaceID(for: domain))\" already exists "
                    + "and indexes a different site (AISearchProvisionError.instanceIDCollision)."))
        } catch let error as CloudflareError {
            setPhase(Self.cloudflareFailure(
                String(localized: "Anglesite couldn't set up AI Search."),
                safe: Self.provisionSafe(after: error),
                tokenStep: Self.provisionTokenStep, error: error))
        } catch {
            setPhase(Self.failedPhase(
                String(localized: "Anglesite couldn't set up AI Search."),
                safe: String(localized: "Your site is unchanged."),
                next: String(localized: "Try again in a few minutes."),
                error: error))
        }
    }

    /// A `.failed` phase in the three-part owner shape, with the thrown error kept for Show
    /// Details rather than in the sentence (#2292).
    private static func failedPhase(_ happened: String, safe: String?, next: String?, error: any Error) -> Phase {
        let failure = OwnerFacingCopy.failure(happened, safe: safe, next: next, error: error)
        return .failed(reason: failure.summary, detail: failure.detail)
    }

    /// A `CloudflareError` from either step. The next step comes from `CloudflareFailureCopy`
    /// with the permission that step needs, and the error goes behind Show Details (#2292).
    private static func cloudflareFailure(
        _ happened: String, safe: String, tokenStep: String, error: CloudflareError
    ) -> Phase {
        .failed(
            reason: OwnerPhrasing.compose(
                happened: happened,
                safe: safe,
                next: CloudflareFailureCopy.nextStep(forCloudflare: error, tokenStep: tokenStep)),
            detail: OwnerPhrasing.technicalDetail(for: error))
    }

    /// What is safe after a `CloudflareError` while provisioning (#2473 review). A refusal (401,
    /// an API error, another 4xx) means Cloudflare created nothing. After a 429, a 5xx or an
    /// unreadable reply, the create may have gone through; a retry recovers it through the
    /// fetch-or-create path (#1478), so the copy says only that a retry is safe.
    static func provisionSafe(after error: CloudflareError) -> String {
        switch error {
        case .http(let status) where status == 429 || status >= 500:
            return String(localized: "Setup didn't finish, and trying again is safe.")
        case .malformedResponse:
            return String(localized: "Setup didn't finish, and trying again is safe.")
        case .unauthorized, .api, .http:
            return String(localized: "Nothing was set up.")
        }
    }
}
