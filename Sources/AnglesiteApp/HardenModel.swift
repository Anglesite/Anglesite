import SwiftUI
import AnglesiteCore

@MainActor
@Observable
final class HardenModel {
    enum Phase: Equatable {
        case idle
        case resolvingZone(domain: String)
        case preview(plan: HardenPlan, domain: String, zoneID: String)
        case applying(plan: HardenPlan, domain: String)
        case succeeded(result: HardenResult)
        /// `title` heads the sheet; `message` is the owner copy (what happened, what is safe,
        /// the next step); `detail` is the raw error, shown only under Show Details (#2292).
        case failed(title: String, message: String, detail: String? = nil)
    }

    struct HardenResult: Equatable {
        let appliedCount: Int
        let failedItems: [FailedItem]
        let postAuditFindings: [AuditReport.Finding]
        let auditError: String?

        struct FailedItem: Equatable {
            let description: String
            let error: String
        }
    }

    private(set) var phase: Phase = .idle
    var sheetPresented: Bool = false
    var domainInput: String = ""

    private let reader: any CloudflareReading
    private let writer: any CloudflareWriting
    private let keychain: any SecretStore
    private var inFlight: Task<Void, Never>?

    private var currentSite: CurrentSite?

    init(
        reader: any CloudflareReading = HTTPCloudflareClient(),
        writer: any CloudflareWriting = HTTPCloudflareClient(),
        keychain: any SecretStore = KeychainStore()
    ) {
        self.reader = reader
        self.writer = writer
        self.keychain = keychain
    }

    /// Threaded from `SiteWindowModel.loadAndStart` (#822 pattern), mirroring `DomainModel.configure(site:)`.
    func configure(site: CurrentSite) {
        currentSite = site
    }

    var isRunning: Bool {
        switch phase {
        case .resolvingZone, .applying: return true
        default: return false
        }
    }

    func openSheet() {
        guard !isRunning else { return }
        phase = .idle
        domainInput = ""
        sheetPresented = true
    }

    func retryFromFailed() {
        guard !isRunning else { return }
        phase = .idle
        sheetPresented = true
    }

    func resolveAndPlan() {
        let domain = domainInput.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !domain.isEmpty else { return }
        guard !isRunning else { return }

        // Flip out of .idle/.preview synchronously, before the Task (and its `await apiToken()`
        // hop, which can now do a real OAuth-refresh network round trip) even starts — matching
        // DomainConfigAuditModel's runAudit()/reconcile(), so isRunning can't under-report while a
        // token resolves (#1211 review).
        phase = .resolvingZone(domain: domain)

        inFlight?.cancel()
        inFlight = Task { @MainActor [weak self] in
            await self?.runResolveAndPlan(domain: domain)
        }
    }

    func apply() {
        guard case .preview(let plan, let domain, let zoneID) = phase else { return }
        guard !plan.isEmpty else { return }

        // Flip to .applying synchronously before the Task starts (see resolveAndPlan()'s comment)
        // — this also closes a double-click hole: apply()'s only guard was `case .preview = phase`
        // with no isRunning check, so a second click while the token was still resolving used to
        // pass the same guard, cancel `inFlight`, and silently restart (#1211 review).
        phase = .applying(plan: plan, domain: domain)

        inFlight?.cancel()
        inFlight = Task { @MainActor [weak self] in
            await self?.runApply(plan: plan, domain: domain, zoneID: zoneID)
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

    /// `dismissSheet()`/re-entry cancel `inFlight` but only set the cancellation flag — the
    /// abandoned task keeps executing across its network awaits. Routing every `phase` write in
    /// the async runners through this guard (mirroring `DomainModel.runVerifyBlueskyHandle`'s
    /// idiom) stops a stale task's completion from clobbering a phase the user already reset by
    /// dismissing/reopening, or a newer run's phase after a re-entrant call (#1479).
    private func setPhase(_ newPhase: Phase) {
        guard !Task.isCancelled else { return }
        phase = newPhase
    }

    private func runResolveAndPlan(domain: String) async {
        guard let token = await apiToken() else {
            setPhase(Self.noToken(.check))
            return
        }

        do {
            guard let zoneID = try await reader.resolveZoneID(domain: domain, apiToken: token) else {
                setPhase(Self.zoneNotFound(domain: domain))
                return
            }

            let state = try await reader.zoneState(zoneID: zoneID, domain: domain, apiToken: token)
            let plan = HardenPlanner.plan(from: state, domain: domain)
            setPhase(.preview(plan: plan, domain: domain, zoneID: zoneID))
        } catch {
            setPhase(Self.checkFailure(domain: domain, error: error))
        }
    }

    private func runApply(plan: HardenPlan, domain: String, zoneID: String) async {
        guard let token = await apiToken() else {
            setPhase(Self.noToken(.apply))
            return
        }

        let executor = HardenExecutor(reader: reader, writer: writer)
        let result = await executor.execute(
            plan: plan, zoneID: zoneID, domain: domain, apiToken: token,
            sourceDirectory: currentSite?.sourceDirectory)

        setPhase(.succeeded(result: HardenResult(
            appliedCount: result.appliedCount,
            failedItems: result.failedItems.map { .init(description: $0.item.description, error: $0.error) },
            postAuditFindings: result.postAuditFindings,
            auditError: result.auditError
        )))
    }

    // MARK: - Owner copy (#2292)

    /// The two things this sheet does, for the failure title and the "what is safe" sentence.
    private enum Step {
        case check, apply

        var title: String {
            switch self {
            case .check: String(localized: "Couldn't Check Security Settings")
            case .apply: String(localized: "Couldn't Apply Security Settings")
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

    /// No Cloudflare credential at all, so Anglesite didn't try.
    private static func noToken(_ step: Step) -> Phase {
        .failed(
            title: step.title,
            message: OwnerPhrasing.compose(
                happened: CloudflareTokenMessage.notFound,
                safe: step.safe,
                next: String(localized: "Add one in Settings → Credentials, then try again.")))
    }

    /// No Cloudflare zone matched the typed domain. Nothing was thrown, so the technical hint
    /// (the token's Zone Read permission) goes in `detail` by hand.
    private static func zoneNotFound(domain: String) -> Phase {
        .failed(
            title: Step.check.title,
            message: OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't find \(domain) in your Cloudflare account."),
                safe: Step.check.safe,
                next: String(localized: "Check the spelling of the domain, then try again.")),
            detail: "No Cloudflare zone matched \"\(domain)\". The API token needs Zone Read permission for it.")
    }

    /// A thrown failure while reading the live zone. The next step depends on the cause, as in
    /// `OnionRoutingModel`/`DomainConfigAuditModel`; the error itself goes only in `detail`:
    /// - a rejected token is fixed in Settings;
    /// - a Cloudflare refusal (`.api`) fails the same way on retry, so point at its reason;
    /// - other Cloudflare failures (5xx, 429, an unreadable reply) are worth another try;
    /// - anything else is a connection problem.
    private static func checkFailure(domain: String, error: any Error) -> Phase {
        let next: String
        switch error as? CloudflareError {
        case .unauthorized:
            next = String(localized: "Check your Cloudflare API token in Settings → Credentials. It needs permission to read zone settings and DNS. Then try again.")
        case .api:
            next = String(localized: "Cloudflare refused the request. Show Details has Cloudflare's reason.")
        case .http, .malformedResponse:
            next = String(localized: "Try again in a few minutes.")
        case nil:
            next = String(localized: "Check your internet connection, then try again.")
        }
        let failure = OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't read the settings for \(domain) from Cloudflare."),
            safe: Step.check.safe, next: next, error: error)
        return .failed(title: Step.check.title, message: failure.summary, detail: failure.detail)
    }
}
