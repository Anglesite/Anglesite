import SwiftUI
import AnglesiteCore

/// Drives the "Connect a Domain" sheet (#1180): buy/transfer/later, reachable from the
/// first-publish nudge in `DeployDrawerView` and permanently from `Website ▸ Connect a Domain…`.
/// Every domain-declaration action is a synchronous local file write via `ConnectDomainCommand` —
/// no network calls, unlike `HardenModel`/`DomainModel`. The actual Workers Custom Domain attach
/// stays owned by `CustomDomainAttachCommand`, which already runs on every deploy. There are two
/// exceptions, and neither blocks or gates anything else in this sheet: the registrar/expiration
/// lookup (#1194), a passive, best-effort RDAP query, and automatic renewal (#2778), which is read
/// from the owner's Cloudflare account and changed only when the owner asks.
@MainActor
@Observable
final class ConnectDomainModel {
    enum Phase: Equatable {
        case choosing
        case enteringHostname
        case connected(hostname: String)
    }

    /// Registrar/expiration info for the connected hostname (#1194) — orthogonal to `phase` since
    /// it loads and refreshes on its own schedule instead of gating the sheet's own flow.
    enum RegistrarInfoState: Equatable {
        case idle
        case loading
        case available(RDAPDomainInfo)
        case unavailable
    }

    /// Whether Cloudflare renews the connected domain by itself (#2778). Domains bought in Anglesite
    /// before that issue all have this off.
    struct Renewal: Equatable {
        enum Note: Equatable {
            /// Cloudflare accepted the change and hasn't finished it.
            case stillProcessing
            case failed(OwnerFacingCopy.Failure)
        }

        /// The registered domain, which is `example.com` for a site at `www.example.com`.
        let domain: String
        /// Raw ISO 8601 date, like ``RDAPDomainInfo/expiresAt``.
        let expiresAt: String?
        var isOn: Bool
        var isChanging = false
        /// What to say about the last change, if it didn't simply work.
        var note: Note?
    }

    private(set) var phase: Phase = .choosing
    /// Why the last domain the owner entered isn't saved. The sheet stays on `.enteringHostname`.
    private(set) var saveFailure: OwnerFacingCopy.Failure?
    var sheetPresented: Bool = false
    var hostnameInput: String = ""
    private(set) var registrarInfo: RegistrarInfoState = .idle
    /// `true` while an RDAP lookup is in flight — lets tests deterministically wait for the
    /// background `Task` `loadRegistrarInfo` spawns to finish, the same role `DomainModel.isRunning`
    /// plays for its own async work.
    private(set) var isLookingUpRegistrarInfo: Bool = false

    /// `nil` unless the owner's Cloudflare account has registered the connected domain.
    private(set) var renewal: Renewal?
    /// What Cloudflare said about the connected domain's registration in the owner's account.
    private enum AccountRegistration {
        case checking
        /// Without a sign-in the app doesn't ask.
        case notSignedIn
        case lookupFailed
        case notInAccount
        /// In the account, active or not.
        case inAccount
    }
    private var accountRegistration: AccountRegistration = .checking
    /// Whether to say that the renewal is unknown. Only for a domain whose registrar is Cloudflare:
    /// for another company's domain, Cloudflare's silence says nothing about renewal.
    var isRenewalUnknown: Bool {
        guard accountRegistration == .lookupFailed, case .available(let info) = registrarInfo else { return false }
        return Self.isCloudflare(info.registrar)
    }
    /// Whether to offer the owner Cloudflare's transfer page: the domain is registered at another
    /// company (#2783). That is a move of the registration, which the site doesn't need. It isn't
    /// the change of nameservers that `beginTransfer()` and `DOMAIN_CHOICE=transfer` are about.
    ///
    /// When the public record doesn't name a registrar, which is usual for a subdomain such as
    /// `www.example.com`, only Cloudflare's own answer that the account doesn't have the domain counts.
    var canMoveToCloudflare: Bool {
        guard case .connected = phase, accountRegistration != .checking, accountRegistration != .inAccount
        else { return false }
        switch registrarInfo {
        case .idle, .loading:
            return false
        case .available(let info) where info.registrar != nil:
            return !Self.isCloudflare(info.registrar)
        case .available, .unavailable:
            return accountRegistration == .notInAccount
        }
    }
    /// The lookup and the change behind `renewal`, exposed read-only so tests can await them.
    @ObservationIgnored private(set) var renewalLookupTask: Task<Void, Never>?
    @ObservationIgnored private(set) var renewalChangeTask: Task<Void, Never>?
    /// Same role as `registrarLookupGeneration`: a result for an earlier lookup is dropped.
    @ObservationIgnored private var renewalGeneration = 0

    /// Set by `chooseBuy()` right before it dismisses this sheet; consumed by
    /// `SiteDomainTools.connectDomainSheetDidClose()`, which the sheet's `onDismiss` calls, to open
    /// `BuyDomainSheetView` only *after* this sheet's own dismissal transaction finishes. Two sibling `.sheet` modifiers
    /// dismissing-and-presenting synchronously in the same SwiftUI transaction is a known-risky
    /// pattern (see the presentation-binding race behind #968/#969) — `onDismiss` is the
    /// idiomatic way to sequence "close this sheet, then open that one" instead.
    var pendingBuyDomain: Bool = false

    private let rdap: any RDAPLookupService
    private let registrar: any RegistrarOperationsService
    private var registrarLookupTask: Task<Void, Never>?
    private var currentSite: CurrentSite?
    /// Bumped every time `loadRegistrarInfo` starts a new lookup, and captured locally before the
    /// `Task` spawns. `registrarLookupTask?.cancel()` alone can't stop a stale lookup from
    /// eventually resuming — `RDAPLookupService.lookup(hostname:)` is non-throwing and doesn't
    /// participate in cooperative cancellation — so a superseded task's continuation would
    /// otherwise still be able to overwrite `registrarInfo`/`anglesite.json` or clobber
    /// `isLookingUpRegistrarInfo` after a newer lookup already finished. Comparing the captured
    /// generation against this property before every mutation makes a stale task's completion a
    /// complete no-op once superseded (reopening the sheet before the first lookup resolves, or a
    /// double-tap on submit, both spawn two lookups for the same hostname).
    private var registrarLookupGeneration = 0

    /// The Cloudflare Domains marketing page — surfaced as the escape-hatch link inside
    /// `BuyDomainSheetView` (via `BuyDomainModel.cloudflareDomainsURL`, which aliases this) for
    /// owners who prefer registering directly on Cloudflare.
    static let cloudflareDomainsURL = URL(string: "https://www.cloudflare.com/products/registrar/")!

    /// Cloudflare's "Transfer domains" page, where the owner moves a domain's registration from
    /// another company (#2783). `:account` is Cloudflare's own placeholder, as in
    /// `BuyDomainModel.cloudflareManageDomainsURL`. The page lists only domains that are already
    /// active in the account. From
    /// https://developers.cloudflare.com/registrar/get-started/transfer-domain-to-cloudflare/
    /// (read on 2026-12-28).
    static let cloudflareTransferDomainsURL = URL(string: "https://dash.cloudflare.com/?to=/:account/registrar/transfer")!

    /// Both services are injectable for tests; production callers take the defaults.
    init(
        rdap: any RDAPLookupService = RDAPClient(),
        registrar: any RegistrarOperationsService = RegistrarOperations()
    ) {
        self.rdap = rdap
        self.registrar = registrar
    }

    /// Threaded from `SiteWindowModel.loadAndStart`, mirroring `DomainModel.configure(site:)`.
    func configure(site: CurrentSite) {
        currentSite = site
    }

    /// Resets to `.choosing` unless `anglesite.json` already declares an owned (`transfer`)
    /// hostname, in which case this jumps straight to `.connected` and kicks off a registrar
    /// lookup — the only way to revisit a previously-connected domain's registrar/expiration info
    /// (#1194). A `buy` declaration (no real hostname yet) or no declaration at all still starts
    /// at `.choosing`, unchanged from #1180.
    func openSheet() {
        hostnameInput = ""
        saveFailure = nil
        pendingBuyDomain = false
        registrarLookupTask?.cancel()
        registrarLookupTask = nil
        isLookingUpRegistrarInfo = false
        registrarInfo = .idle
        renewalGeneration += 1
        renewal = nil
        accountRegistration = .checking

        if let site = currentSite,
           let declared = try? DomainConfigStore(sourceDirectory: site.sourceDirectory).load(),
           let hostname = declared.domain?.hostname, !hostname.isEmpty,
           declared.domain?.choice == NewSiteDomainChoice.transfer.rawValue {
            phase = .connected(hostname: hostname)
            loadRegistrarInfo(hostname: hostname, sourceDirectory: site.sourceDirectory)
            loadRenewal(hostname: hostname)
        } else {
            phase = .choosing
        }
        sheetPresented = true
    }

    func dismissSheet() {
        registrarLookupTask?.cancel()
        registrarLookupTask = nil
        isLookingUpRegistrarInfo = false
        sheetPresented = false
    }

    /// "Not Now" — dismisses without writing anything. `DOMAIN_CHOICE` stays whatever it already
    /// was (`later` by default), so this is a true no-op.
    func notNow() {
        dismissSheet()
    }

    /// "Buy a Domain" — records the buy intent, flags the handoff for `SiteWindow`'s
    /// `onDismiss`, then dismisses. See `pendingBuyDomain`'s doc comment for why the actual
    /// `BuyDomainSheetView` presentation happens on dismiss rather than synchronously here.
    func chooseBuy() {
        guard let site = currentSite else { return }
        // Only a note of the choice, so a failure doesn't stop the owner: the domain itself is saved
        // once it's bought (`BuyDomainModel`).
        try? ConnectDomainCommand.recordBuy(siteDirectory: site.sourceDirectory)
        pendingBuyDomain = true
        dismissSheet()
    }

    /// "I already own a domain" — reveals the hostname field.
    func beginTransfer() {
        phase = .enteringHostname
    }

    /// "Use a Different Domain" — from `.connected`, lets the owner correct a previously-declared
    /// hostname (a typo, or switching domains entirely) instead of being stuck with only "Done"
    /// (#1194 review round 3: the sheet had become a dead end once a transfer was declared). Seeds
    /// `hostnameInput` with the currently-connected hostname so `submitTransfer()` reaches it
    /// exactly the same way `beginTransfer()` does — it doesn't care how `.enteringHostname` was
    /// reached.
    func beginChangeDomain() {
        guard case .connected(let hostname) = phase else { return }
        hostnameInput = hostname
        phase = .enteringHostname
    }

    /// Submits the typed hostname. No format validation beyond non-empty/trim, matching
    /// `DomainModel.resolveAndLoad` — a malformed hostname simply won't resolve a Cloudflare zone
    /// on the next deploy, surfaced there exactly like today's `.notConnected` outcome.
    func submitTransfer() {
        guard case .enteringHostname = phase, let site = currentSite else { return }
        let hostname = hostnameInput.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !hostname.isEmpty else { return }
        do {
            try ConnectDomainCommand.recordTransfer(hostname: hostname, siteDirectory: site.sourceDirectory)
        } catch {
            saveFailure = DomainFailureCopy.addressNotSaved(error, hostname: hostname)
            return
        }
        saveFailure = nil
        phase = .connected(hostname: hostname)
        loadRegistrarInfo(hostname: hostname, sourceDirectory: site.sourceDirectory)
        loadRenewal(hostname: hostname)
    }

    /// Turns automatic renewal of the connected domain on or off (#2778). Turning it on permits
    /// Cloudflare to charge the owner's account each year, so the view calls this only after the
    /// owner agreed to that; nothing else in the app calls it.
    ///
    /// Closing the sheet doesn't cancel the change, because Cloudflare may already have it. If the
    /// sheet opens again meanwhile, `loadRenewal` waits for the change before it reads the state.
    func setAutomaticRenewal(_ on: Bool) {
        guard var changing = renewal, !changing.isChanging, changing.isOn != on else { return }
        changing.isChanging = true
        changing.note = nil
        renewal = changing
        let domain = changing.domain
        let generation = renewalGeneration
        renewalChangeTask = Task { @MainActor [weak self, registrar = self.registrar] in
            let result = await registrar.setAutoRenew(domain: domain, enabled: on)
            guard let self, generation == self.renewalGeneration, var changed = self.renewal else { return }
            changed.isChanging = false
            switch result {
            case .success(.succeeded):
                changed.isOn = on
            case .success(.stillProcessing), .success(.blocked):
                // "Blocked" waits for the registry and can still finish, so it isn't a refusal.
                changed.note = .stillProcessing
            case .success(.failed(let reason)):
                changed.note = .failed(DomainFailureCopy.renewalNotChanged(domain: domain, turningOn: on, reason: reason))
            case .success(.actionRequired):
                changed.note = .failed(DomainFailureCopy.renewalNotChanged(domain: domain, turningOn: on, reason: nil))
            case .failure(let error):
                changed.note = .failed(DomainFailureCopy.renewal(error, turningOn: on, domain: domain))
            }
            self.renewal = changed
        }
    }

    /// Reads the renewal state again, after a new Cloudflare sign-in.
    func reloadRenewal() {
        guard case .connected(let hostname) = phase else { return }
        loadRenewal(hostname: hostname)
    }

    // MARK: - Private

    /// Reads whether the connected domain renews by itself. Sets nothing until the answer is
    /// there, and nothing at all for a domain that is no longer active: after a domain expires, the
    /// owner has to renew it on Cloudflare, and this switch doesn't do that.
    private func loadRenewal(hostname: String) {
        renewalGeneration += 1
        let generation = renewalGeneration
        renewal = nil
        accountRegistration = .checking
        renewalLookupTask?.cancel()
        renewalLookupTask = Task { @MainActor [weak self, registrar = self.registrar, change = renewalChangeTask] in
            await change?.value
            let result = await registrar.registration(forHostname: hostname)
            guard let self, generation == self.renewalGeneration else { return }
            switch result {
            case .success(let found?):
                self.accountRegistration = .inAccount
                if found.status == "active" {
                    self.renewal = Renewal(domain: found.domain, expiresAt: found.expiresAt, isOn: found.autoRenew)
                }
            case .success(nil):
                self.accountRegistration = .notInAccount
            case .failure(.noToken):
                self.accountRegistration = .notSignedIn
            case .failure:
                self.accountRegistration = .lookupFailed
            }
        }
    }

    private static func isCloudflare(_ registrar: String?) -> Bool {
        registrar?.localizedCaseInsensitiveContains("cloudflare") == true
    }

    /// Seeds `registrarInfo` from whatever's already cached in `anglesite.json` (instant, no
    /// spinner) and kicks off a fresh RDAP lookup in the background. A successful lookup updates
    /// `registrarInfo` and persists into `anglesite.json`; a failed one only clears a `.loading`
    /// placeholder to `.unavailable` — it never regresses an already-good cached value back to
    /// nothing.
    private func loadRegistrarInfo(hostname: String, sourceDirectory: URL) {
        let store = DomainConfigStore(sourceDirectory: sourceDirectory)
        let declared = try? store.load()
        if let cached = declared?.domain, cached.hostname == hostname {
            let registrar = Self.nonBlank(cached.registrar)
            let expiresAt = Self.nonBlank(cached.expiresAt)
            if registrar != nil || expiresAt != nil {
                registrarInfo = .available(RDAPDomainInfo(registrar: registrar, expiresAt: expiresAt))
            } else {
                registrarInfo = .loading
            }
        } else {
            registrarInfo = .loading
        }

        isLookingUpRegistrarInfo = true
        registrarLookupTask?.cancel()
        registrarLookupGeneration += 1
        let generation = registrarLookupGeneration
        registrarLookupTask = Task { @MainActor [weak self] in
            guard let self else { return }
            let result = await self.rdap.lookup(hostname: hostname)
            // A newer lookup superseded this one (reopen-before-resolve, or a double submit) —
            // this task's completion is a no-op, including the `isLookingUpRegistrarInfo` write,
            // so it can't clear a flag the newer task already set.
            guard generation == self.registrarLookupGeneration else { return }
            self.isLookingUpRegistrarInfo = false
            guard case .connected(let current) = self.phase, current == hostname else { return }
            if let result, result.registrar != nil || result.expiresAt != nil {
                self.registrarInfo = .available(result)
                self.persistRegistrarInfo(result, hostname: hostname, sourceDirectory: sourceDirectory)
            } else if case .loading = self.registrarInfo {
                self.registrarInfo = .unavailable
            }
        }
    }

    /// Normalizes `DomainIntentRecorder`'s explicit-`""` "clear the stale value" marker (#1194
    /// review round 3) back to `nil` — a freshly-cleared registrar/expiration reads the same as
    /// "no cached value yet" (`.loading`), not as a blank display line.
    private static func nonBlank(_ value: String?) -> String? {
        guard let value, !value.isEmpty else { return nil }
        return value
    }

    private func persistRegistrarInfo(_ info: RDAPDomainInfo, hostname: String, sourceDirectory: URL) {
        DomainConfigStore.update(sourceDirectory: sourceDirectory) { config in
            guard config.domain?.hostname == hostname else { return }
            config.domain?.registrar = info.registrar
            config.domain?.expiresAt = info.expiresAt
        }
    }
}
