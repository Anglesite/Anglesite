import SwiftUI
import AnglesiteCore

/// Drives the "Buy a Domain" sheet (#1195): search → price → confirm → purchase, reached from
/// `ConnectDomainSheetView`'s "Buy a Domain" button. A successful purchase records the exact same
/// `DOMAIN_CHOICE=transfer` intent "I already own a domain" does (`ConnectDomainCommand
/// .recordTransfer`) — a Cloudflare-registered domain needs identical Workers Custom Domain
/// attach logic to a nameserver-delegated one, so `CustomDomainAttachCommand` needs no changes.
@MainActor
@Observable
final class BuyDomainModel {
    struct DomainCandidate: Equatable, Identifiable {
        var id: String { name }
        let name: String
        let registrable: Bool
        let reason: String?
        let priceDisplay: String?
        /// The yearly price from the second year on, without "/yr": the copy around it says "a year"
        /// (#2778).
        let renewalPriceDisplay: String?
    }

    enum Phase: Equatable {
        case searching(query: String)
        case loadingResults(query: String)
        case results(query: String, candidates: [DomainCandidate])
        case confirming(candidate: DomainCandidate)
        case purchasing(candidate: DomainCandidate)
        /// `renews`: the owner bought the domain with automatic renewal on (#2778).
        case purchased(hostname: String, renews: Bool)
        case needsAccountSetup(hostname: String)
        case stillProcessing(hostname: String)
        /// Owner copy; the Cloudflare error, if any, is the Show Details text (#2292).
        case failed(OwnerFacingCopy.Failure)
    }

    private(set) var phase: Phase = .searching(query: "")
    /// Why the domain the owner just bought isn't connected to the site, in `.purchased`.
    private(set) var connectFailure: OwnerFacingCopy.Failure?
    var sheetPresented: Bool = false
    var queryInput: String = ""
    /// Whether Cloudflare renews the domain by itself: the switch in the confirmation, on each time
    /// a domain is picked (#2778). Cloudflare's own default for this API is off, and
    /// then the site's address stops working when the domain expires.
    var renewsAutomatically: Bool = true

    /// Whether the nested Cloudflare sign-in sheet is up, shown when a search hits `.noToken`.
    /// Presented by `BuyDomainSheetView` itself (a sheet stacked on the already-open purchase
    /// sheet), not by `SiteWindow` — see that view's doc comment. Sign-in replaced the old
    /// pasted-token prompt (#2290): the owner never copies a token between screens.
    var signInPresented: Bool = false
    private(set) var tokenVerification: CloudflareTokenVerification = .idle
    /// The query `submitSearch()` was trying to run when `.noToken` interrupted it — re-run once
    /// sign-in succeeds.
    private var pendingSearchQuery: String?
    /// The in-flight sign-in started by `beginSignIn()`, so `cancelSignIn()` can cancel it — which
    /// tears down the system sign-in window too (see `CloudflareOAuthSignIn.defaultPresenter`).
    /// Exposed read-only so tests can await its completion.
    @ObservationIgnored private(set) var signInTask: Task<Void, Never>?
    /// The sign-in's timeout and stall hint, shared with Publish Site and New Site (#2308).
    let signInAttempt: CloudflareSignInAttempt
    /// Shown under the nested sheet's spinner while a sign-in stays silent (#1951).
    var signInHint: String? { signInAttempt.hint }

    static let cloudflareDomainsURL = ConnectDomainModel.cloudflareDomainsURL
    /// The Cloudflare dashboard root — used specifically by `.needsAccountSetup`'s "finish setting
    /// up billing" link, which needs to land the user in the dashboard rather than on the
    /// `cloudflareDomainsURL` marketing page. No deeper deep-link path is guessed here since one
    /// hasn't been verified against the live product.
    static let cloudflareDashboardURL = URL(string: "https://dash.cloudflare.com/")!

    /// Cloudflare's "Manage domains" page, with the price and the renewal of each registered domain.
    /// `:account` is Cloudflare's own placeholder: the dashboard asks which account, if there are
    /// several. From https://developers.cloudflare.com/registrar/account-options/domain-management/.
    static let cloudflareManageDomainsURL = URL(string: "https://dash.cloudflare.com/?to=/:account/registrar/domains")!

    private let ops: any RegistrarOperationsService
    private let signIn: @MainActor () async -> CloudflareStandaloneSignIn.Outcome
    private let hasOAuthCredential: @MainActor () -> Bool
    private var currentSite: CurrentSite?
    private var inFlight: Task<Void, Never>?

    /// - Parameter signIn: Runs the Cloudflare sign-in and stores the credential. `nil` means the
    ///   production OAuth flow (`CloudflareStandaloneSignIn`); tests inject a fake. Optional rather
    ///   than a closure default per #1990 (scripts/check-async-closure-default-args.sh).
    /// - Parameter signInAttempt: Runs the OAuth flow and owns `signInHint`. `nil` means a
    ///   production attempt; the default `signIn` uses it.
    /// - Parameter hasOAuthCredential: Whether a Cloudflare OAuth sign-in is stored. `nil` means
    ///   read the Keychain. When Cloudflare refuses a search and there is no sign-in, the refused
    ///   credential is an old pasted token (or the env var) — see `parkForSignIn(query:)`.
    init(
        ops: any RegistrarOperationsService = RegistrarOperations(),
        signIn: (@MainActor () async -> CloudflareStandaloneSignIn.Outcome)? = nil,
        signInAttempt: CloudflareSignInAttempt? = nil,
        hasOAuthCredential: (@MainActor () -> Bool)? = nil
    ) {
        self.ops = ops
        let attempt = signInAttempt ?? CloudflareSignInAttempt()
        self.signInAttempt = attempt
        self.signIn = signIn ?? { await CloudflareStandaloneSignIn.signIn(context: "Buy a Domain", attempt: attempt) }
        self.hasOAuthCredential = hasOAuthCredential
            ?? { (try? KeychainStore().readCloudflareOAuthCredential()) != nil }
    }

    func configure(site: CurrentSite) {
        currentSite = site
    }

    var isRunning: Bool {
        switch phase {
        case .loadingResults, .purchasing: return true
        default: return false
        }
    }

    /// Always presents the sheet — never a silent no-op, even while a purchase is still running
    /// in the background after an earlier dismiss (see `dismissSheet()`). Only resets to a fresh
    /// `.searching` state when nothing is running, so reopening during a backgrounded purchase
    /// shows the live `.purchasing` state instead of discarding it.
    func openSheet() {
        sheetPresented = true
        guard !isRunning else { return }
        phase = .searching(query: "")
        queryInput = ""
    }

    /// Closes the sheet. A `.purchasing` task is deliberately **not** cancelled: the
    /// `POST /registrar/registrations` it's awaiting may already be in flight at Cloudflare, and
    /// cancelling the local `Task` doesn't un-send it or refund a charge — it would only make the
    /// app stop tracking a purchase that still completes (or fails) server-side. So a purchase
    /// keeps running in the background after Close; `runPurchase` still writes `recordTransfer`
    /// on a genuine `.succeeded` outcome, and reopening the sheet (`openSheet()`) shows the
    /// in-progress state rather than losing it. Search's `.loadingResults` has no such stakes (a
    /// GET has no side effects to protect) and keeps today's cancel-on-close behavior.
    func dismissSheet() {
        if case .purchasing = phase {
            // Deliberately not cancelled — see doc comment above.
        } else {
            inFlight?.cancel()
            inFlight = nil
        }
        sheetPresented = false
        cancelSignIn()
    }

    func submitSearch() {
        let query = queryInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !query.isEmpty, !isRunning else { return }
        // Set synchronously (not as the first line inside the spawned Task) so `isRunning`
        // flips before this call returns — closing the window where a second activation in the
        // same run-loop turn could pass the `!isRunning` guard above. See `confirmPurchase()`.
        phase = .loadingResults(query: query)
        inFlight?.cancel()
        inFlight = Task { @MainActor [weak self] in
            await self?.runSearch(query: query)
        }
    }

    func selectCandidate(_ candidate: DomainCandidate) {
        // `priceDisplay` can be nil for a `registrable: true` result (`CFRegistrarCheckResult
        // .pricing` decodes as optional) — require both so the confirm step never reads "Buy
        // example.dev for an unknown price?" with an enabled Buy button on a real charge. The same
        // goes for the renewal price: automatic renewal starts on, and it permits a yearly charge.
        guard Self.canBuy(candidate), case .results = phase else { return }
        renewsAutomatically = true
        phase = .confirming(candidate: candidate)
    }

    /// Whether `candidate` can be bought: it is available, and both of its prices are known.
    static func canBuy(_ candidate: DomainCandidate) -> Bool {
        candidate.registrable && candidate.priceDisplay != nil && candidate.renewalPriceDisplay != nil
    }

    func cancelConfirm() {
        guard case .confirming = phase else { return }
        phase = .searching(query: queryInput)
    }

    func confirmPurchase() {
        guard case .confirming(let candidate) = phase, !isRunning else { return }
        // Set synchronously, not inside the spawned Task — `Task { @MainActor ... }` is
        // scheduled, not run inline, so a `phase` write on its first line leaves a window (until
        // the task's first hop) where `phase` is still `.confirming` and `isRunning` is still
        // `false`. A second activation in that window (e.g. a held/double-tapped Return, since
        // the Buy button carries `.keyboardShortcut(.defaultAction)`) would pass the guard above
        // and could fire a second `POST /registrar/registrations` for a real charge.
        phase = .purchasing(candidate: candidate)
        connectFailure = nil
        // Read here for the same reason: this is what the switch said when the owner clicked Buy.
        let autoRenew = renewsAutomatically
        inFlight?.cancel()
        inFlight = Task { @MainActor [weak self] in
            await self?.runPurchase(candidate: candidate, autoRenew: autoRenew)
        }
    }

    /// Starts the Cloudflare sign-in from the nested sheet's button, in a task the model owns so
    /// `cancelSignIn()` can stop a sign-in still waiting on the system window. No-op while one is
    /// already running. On success the parked search runs again on its own — the owner never
    /// re-types the query or copies anything between screens.
    func beginSignIn() {
        guard signInTask == nil else { return }
        guard pendingSearchQuery != nil else {
            tokenVerification = .failed(message: String(localized: "No search is waiting — close this and search again."))
            return
        }
        tokenVerification = .checking
        signInTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let outcome = await signIn()
            // `cancelSignIn()` already reset the sheet (and cleared `signInTask`, which may now
            // name a newer attempt); a late outcome must not touch either.
            guard !Task.isCancelled else { return }
            signInTask = nil
            guard signInPresented else { return }
            switch outcome {
            case .signedIn:
                tokenVerification = .idle
                signInPresented = false
                if let query = pendingSearchQuery {
                    pendingSearchQuery = nil
                    queryInput = query
                    submitSearch()
                }
            case .cancelled:
                tokenVerification = .idle
            case .failed(let message, let detail):
                tokenVerification = .failed(message: message, detail: detail)
            }
        }
    }

    /// The nested sheet's Cancel button, and part of `dismissSheet()`.
    func cancelSignIn() {
        signInTask?.cancel()
        signInTask = nil
        pendingSearchQuery = nil
        signInPresented = false
        tokenVerification = .idle
    }

    // MARK: - Private

    private func runSearch(query: String) async {
        // `phase` is already `.loadingResults(query:)` — set synchronously by `submitSearch()`.
        switch await ops.searchDomains(query: query) {
        case .failure(let error) where shouldOfferSignIn(for: error):
            parkForSignIn(query: query)
        case .failure(let error):
            phase = .failed(DomainFailureCopy.registrar(error, action: .search))
        case .success(let names):
            guard !names.isEmpty else {
                phase = .results(query: query, candidates: [])
                return
            }
            switch await ops.checkDomainAvailability(domains: names) {
            case .failure(let error) where shouldOfferSignIn(for: error):
                parkForSignIn(query: query)
            case .failure(let error):
                phase = .failed(DomainFailureCopy.registrar(error, action: .search))
            case .success(let checks):
                let unsorted = checks.map {
                    DomainCandidate(
                        name: $0.name, registrable: $0.registrable, reason: $0.reason,
                        priceDisplay: Self.firstYearDisplay($0),
                        renewalPriceDisplay: Self.priceDisplay(cost: $0.renewalCost, currency: $0.currency))
                }
                // Available-first per the spec, with the row order within each group otherwise
                // matching the API's response — `sorted(by:)` alone isn't a guaranteed-stable
                // sort, so tiebreak explicitly on original index rather than relying on that.
                let candidates = unsorted.enumerated()
                    .sorted { a, b in
                        if a.element.registrable != b.element.registrable {
                            return a.element.registrable && !b.element.registrable
                        }
                        return a.offset < b.offset
                    }
                    .map(\.element)
                phase = .results(query: query, candidates: candidates)
            }
        }
    }

    /// Whether a search failure is one that signing in fixes: no credential at all, or Cloudflare
    /// refused a credential that isn't an OAuth sign-in. The second case is an owner with an old
    /// pasted token that lacks Registrar access (#2303 review). The OAuth scope includes
    /// `registrar`, and `CloudflareAPICredentials` ranks a sign-in above the pasted token, so
    /// signing in fixes it without asking the owner to find and clear the old token.
    private func shouldOfferSignIn(for error: RegistrarOperationError) -> Bool {
        switch error {
        case .noToken: return true
        case .cloudflare(.unauthorized): return !hasOAuthCredential()
        case .cloudflare: return false
        // Offline, or a write Cloudflare didn't confirm: signing in changes neither.
        case .connection, .writeUnconfirmed: return false
        }
    }

    /// Parks `query` and opens the sign-in sheet; a successful sign-in runs it again.
    private func parkForSignIn(query: String) {
        pendingSearchQuery = query
        tokenVerification = .idle
        signInPresented = true
        phase = .searching(query: query)
    }

    private func runPurchase(candidate: DomainCandidate, autoRenew: Bool) async {
        // `phase` is already `.purchasing(candidate:)` — set synchronously by `confirmPurchase()`.
        guard let site = currentSite else {
            phase = .failed(OwnerFacingCopy.Failure(summary: String(localized: "No site is open."), detail: nil))
            return
        }
        switch await ops.registerDomain(name: candidate.name, autoRenew: autoRenew) {
        case .failure(let error):
            phase = .failed(DomainFailureCopy.registrar(error, action: .purchase, hostname: candidate.name))
        case .success(.succeeded):
            // The owner has paid, so this is never `.failed`: that would offer to buy it again.
            do {
                try ConnectDomainCommand.recordTransfer(hostname: candidate.name, siteDirectory: site.sourceDirectory)
            } catch {
                connectFailure = DomainFailureCopy.boughtAddressNotSaved(error, hostname: candidate.name)
            }
            phase = .purchased(hostname: candidate.name, renews: autoRenew)
        case .success(.failed(let reason)):
            phase = .failed(DomainFailureCopy.registrationFailed(hostname: candidate.name, reason: reason))
        case .success(.actionRequired), .success(.blocked):
            phase = .needsAccountSetup(hostname: candidate.name)
        case .success(.stillProcessing):
            phase = .stillProcessing(hostname: candidate.name)
        }
    }

    /// The first-year price. It says "/yr" only when every later year costs the same (#2778).
    private static func firstYearDisplay(_ check: RegistrarDomainCheck) -> String? {
        guard let price = priceDisplay(cost: check.registrationCost, currency: check.currency) else { return nil }
        if let renewalCost = check.renewalCost, renewalCost != check.registrationCost {
            return String(localized: "\(price) the first year")
        }
        return "\(price)/yr"
    }

    private static func priceDisplay(cost: String?, currency: String?) -> String? {
        guard let cost else { return nil }
        if currency == "USD" { return "$\(cost)" }
        if let currency { return "\(currency) \(cost)" }
        return cost
    }
}
