import Testing
import Foundation
@testable import AnglesiteAppCore
@testable import AnglesiteCore

private actor FakeRDAPLookupService: RDAPLookupService {
    private let result: RDAPDomainInfo?
    init(result: RDAPDomainInfo?) { self.result = result }
    func lookup(hostname: String) async -> RDAPDomainInfo? { result }
}

/// A `RDAPLookupService` whose calls suspend until the test explicitly resolves them, in whatever
/// order the test chooses — used to exercise overlapping/superseded lookups (race-condition
/// coverage for #1194 review round 2) where resolution order doesn't match call order.
private actor ControllableRDAPLookupService: RDAPLookupService {
    private var continuations: [CheckedContinuation<RDAPDomainInfo?, Never>] = []

    func lookup(hostname: String) async -> RDAPDomainInfo? {
        await withCheckedContinuation { continuation in
            continuations.append(continuation)
        }
    }

    /// Number of `lookup` calls received so far (in call order), for tests to poll against.
    func callCount() -> Int { continuations.count }

    /// Resolves the `index`-th call (0-based, in call order) with `result`.
    func resolve(callIndex index: Int, with result: RDAPDomainInfo?) {
        continuations[index].resume(returning: result)
    }
}

/// The account's registrations (#2778). By default it has none, as for a domain that the owner
/// bought from another company. Never the production service: that one reads the Keychain.
private actor FakeRegistrations: RegistrarOperationsService {
    private var registration: RegistrarRegistration?
    private var changeResult: Result<RegistrarRegistrationOutcome, RegistrarOperationError> = .success(.succeeded)
    private var changeGate: AsyncStream<Void>?
    private(set) var changes: [Bool] = []
    private let lookupError: RegistrarOperationError?

    init(_ registration: RegistrarRegistration? = nil, lookupError: RegistrarOperationError? = nil) {
        self.registration = registration
        self.lookupError = lookupError
    }

    func setChangeResult(_ result: Result<RegistrarRegistrationOutcome, RegistrarOperationError>) { changeResult = result }
    /// Holds the next change until the returned continuation finishes.
    func holdChange() -> AsyncStream<Void>.Continuation {
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        changeGate = stream
        return continuation
    }

    func registration(forHostname hostname: String) async -> Result<RegistrarRegistration?, RegistrarOperationError> {
        if let lookupError { return .failure(lookupError) }
        return .success(registration)
    }
    func setAutoRenew(domain: String, enabled: Bool) async -> Result<RegistrarRegistrationOutcome, RegistrarOperationError> {
        changes.append(enabled)
        if let changeGate { for await _ in changeGate {} }
        if case .success(.succeeded) = changeResult, let old = registration {
            registration = RegistrarRegistration(
                domain: old.domain, status: old.status, expiresAt: old.expiresAt, autoRenew: enabled)
        }
        return changeResult
    }
    func searchDomains(query: String) async -> Result<[String], RegistrarOperationError> { .success([]) }
    func checkDomainAvailability(domains: [String]) async -> Result<[RegistrarDomainCheck], RegistrarOperationError> { .success([]) }
    func registerDomain(name: String, autoRenew: Bool) async -> Result<RegistrarRegistrationOutcome, RegistrarOperationError> {
        .failure(.noToken)
    }
}

/// `.timeLimit`: see #1349 — the full `AnglesiteAppTests` target has hung indefinitely under
/// local machine contention (many concurrent `swift test` runs oversubscribing the cooperative
/// thread pool), with this suite one of the observed stall points. A wedged test now fails as an
/// unambiguous time-limit violation instead of hanging the whole run forever.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct ConnectDomainModelTests {
    private func makeSite() throws -> (site: CurrentSite, dir: URL) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        return (CurrentSite(id: "s1", packageURL: tmp, sourceDirectory: tmp), tmp)
    }

    @Test func openSheetResetsToChoosingPhase() throws {
        let model = ConnectDomainModel(rdap: FakeRDAPLookupService(result: nil), registrar: FakeRegistrations())
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)

        model.hostnameInput = "stale.example.com"
        model.openSheet()

        #expect(model.phase == .choosing)
        #expect(model.hostnameInput.isEmpty)
        #expect(model.sheetPresented)
    }

    @Test func notNowDismissesWithoutWritingSiteConfig() throws {
        let model = ConnectDomainModel(rdap: FakeRDAPLookupService(result: nil), registrar: FakeRegistrations())
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        model.openSheet()

        model.notNow()

        #expect(!model.sheetPresented)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(".site-config").path))
    }

    @Test func chooseBuyRecordsIntentAndDismisses() throws {
        let model = ConnectDomainModel(rdap: FakeRDAPLookupService(result: nil), registrar: FakeRegistrations())
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        model.openSheet()

        model.chooseBuy()

        #expect(!model.sheetPresented)
        let config = try String(contentsOf: dir.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(config.contains("DOMAIN_CHOICE=buy"))
    }

    /// `chooseBuy()` flags the sheet-to-sheet handoff so `SiteWindow`'s `onDismiss` can open
    /// `BuyDomainSheetView` after this sheet's dismissal completes, instead of both sheets'
    /// `sheetPresented` bindings flipping synchronously in one button action (#1195 fix wave).
    @Test func chooseBuySetsPendingBuyDomainFlag() throws {
        let model = ConnectDomainModel()
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        model.openSheet()

        #expect(!model.pendingBuyDomain)
        model.chooseBuy()

        #expect(model.pendingBuyDomain)
    }

    @Test func notNowDoesNotSetPendingBuyDomainFlag() throws {
        let model = ConnectDomainModel()
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        model.openSheet()

        model.notNow()

        #expect(!model.pendingBuyDomain)
    }

    @Test func beginTransferThenSubmitRecordsHostnameAndTransitionsToConnected() throws {
        let model = ConnectDomainModel(rdap: FakeRDAPLookupService(result: nil), registrar: FakeRegistrations())
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        model.openSheet()

        model.beginTransfer()
        #expect(model.phase == .enteringHostname)

        model.hostnameInput = "  Example.com  "
        model.submitTransfer()

        #expect(model.phase == .connected(hostname: "example.com"))
        let config = try String(contentsOf: dir.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(config.contains("DOMAIN_CHOICE=transfer"))
        #expect(config.contains("DOMAIN=example.com"))
    }

    @Test func submitTransferWithEmptyHostnameIsANoOp() throws {
        let model = ConnectDomainModel(rdap: FakeRDAPLookupService(result: nil), registrar: FakeRegistrations())
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        model.openSheet()
        model.beginTransfer()

        model.hostnameInput = "   "
        model.submitTransfer()

        #expect(model.phase == .enteringHostname)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(".site-config").path))
    }

    /// The file isn't UTF-8, so it can't be read, and must not be replaced either.
    @Test func submitTransferSaysWhenTheDomainIsNotSaved() throws {
        let model = ConnectDomainModel(rdap: FakeRDAPLookupService(result: nil), registrar: FakeRegistrations())
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        let config = dir.appendingPathComponent(".site-config")
        let unreadable = Data([0x53, 0xFF, 0xFE, 0x0A])
        try unreadable.write(to: config)
        model.configure(site: site)
        model.openSheet()
        model.beginTransfer()
        model.hostnameInput = "example.com"

        model.submitTransfer()

        #expect(model.phase == .enteringHostname)
        #expect(model.hostnameInput == "example.com")
        #expect(model.saveFailure?.summary.contains("example.com") == true)
        #expect(try Data(contentsOf: config) == unreadable)
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent("anglesite.json").path))

        // The same button works once the file does.
        try FileManager.default.removeItem(at: config)
        model.submitTransfer()
        #expect(model.phase == .connected(hostname: "example.com"))
        #expect(model.saveFailure == nil)
    }

    @Test func openSheetJumpsToConnectedWhenTransferAlreadyDeclared() throws {
        let model = ConnectDomainModel(rdap: FakeRDAPLookupService(result: nil), registrar: FakeRegistrations())
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        try DomainConfigStore(sourceDirectory: dir).save(
            DomainConfig(domain: .init(hostname: "example.com", choice: "transfer", attach: true)))

        model.openSheet()

        #expect(model.phase == .connected(hostname: "example.com"))
        #expect(model.sheetPresented)
    }

    @Test func openSheetStaysAtChoosingWhenChoiceIsBuy() throws {
        let model = ConnectDomainModel(rdap: FakeRDAPLookupService(result: nil), registrar: FakeRegistrations())
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        try DomainConfigStore(sourceDirectory: dir).save(
            DomainConfig(domain: .init(hostname: "", choice: "buy", attach: false)))

        model.openSheet()

        #expect(model.phase == .choosing)
    }

    @Test func openSheetSeedsRegistrarInfoFromCachedAnglesiteJSON() throws {
        let model = ConnectDomainModel(rdap: FakeRDAPLookupService(result: nil), registrar: FakeRegistrations())
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        try DomainConfigStore(sourceDirectory: dir).save(DomainConfig(domain: .init(
            hostname: "example.com", choice: "transfer", attach: true,
            registrar: "Example Registrar, LLC", expiresAt: "2027-08-13T04:00:00Z")))

        model.openSheet()

        #expect(model.registrarInfo == .available(
            RDAPDomainInfo(registrar: "Example Registrar, LLC", expiresAt: "2027-08-13T04:00:00Z")))
    }

    @Test func submitTransferPersistsFreshRegistrarLookup() async throws {
        let fake = FakeRDAPLookupService(result: RDAPDomainInfo(registrar: "Namecheap", expiresAt: "2028-01-01T00:00:00Z"))
        let model = ConnectDomainModel(rdap: fake, registrar: FakeRegistrations())
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        model.openSheet()
        model.beginTransfer()
        model.hostnameInput = "example.com"
        model.submitTransfer()

        repeat { await Task.yield() } while model.isLookingUpRegistrarInfo

        #expect(model.registrarInfo == .available(RDAPDomainInfo(registrar: "Namecheap", expiresAt: "2028-01-01T00:00:00Z")))
        let saved = try DomainConfigStore(sourceDirectory: dir).load()
        #expect(saved.domain?.registrar == "Namecheap")
        #expect(saved.domain?.expiresAt == "2028-01-01T00:00:00Z")
    }

    @Test func failedLookupDoesNotClobberCachedRegistrarInfo() async throws {
        let model = ConnectDomainModel(rdap: FakeRDAPLookupService(result: nil), registrar: FakeRegistrations())
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        try DomainConfigStore(sourceDirectory: dir).save(DomainConfig(domain: .init(
            hostname: "example.com", choice: "transfer", attach: true,
            registrar: "Example Registrar, LLC", expiresAt: "2027-08-13T04:00:00Z")))

        model.openSheet()
        repeat { await Task.yield() } while model.isLookingUpRegistrarInfo

        #expect(model.registrarInfo == .available(
            RDAPDomainInfo(registrar: "Example Registrar, LLC", expiresAt: "2027-08-13T04:00:00Z")))
    }

    /// Reopening the sheet before the first RDAP lookup resolves spawns a second, overlapping
    /// lookup for the same hostname (review round 2 finding on #1194). The stale first lookup must
    /// not win the race for `registrarInfo`/the persisted `anglesite.json` write, and it must not
    /// clobber `isLookingUpRegistrarInfo` after the newer lookup already cleared it.
    @Test func reopeningBeforeFirstLookupResolvesKeepsNewerResult() async throws {
        let fake = ControllableRDAPLookupService()
        let model = ConnectDomainModel(rdap: fake, registrar: FakeRegistrations())
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)

        // First lookup: opened via the hostname-entry flow, kicks off call #0.
        model.openSheet()
        model.beginTransfer()
        model.hostnameInput = "example.com"
        model.submitTransfer()
        while await fake.callCount() < 1 { await Task.yield() }

        // Dismiss and reopen before call #0 resolves — the still-declared "transfer" hostname
        // takes the sheet straight back to `.connected` and kicks off a second, overlapping
        // lookup (call #1) for the same hostname.
        model.dismissSheet()
        model.openSheet()
        #expect(model.phase == .connected(hostname: "example.com"))
        while await fake.callCount() < 2 { await Task.yield() }

        // Resolve the newer call first, then the stale one — the stale completion must be a
        // complete no-op once superseded.
        let newer = RDAPDomainInfo(registrar: "Newer Registrar", expiresAt: "2029-01-01T00:00:00Z")
        let stale = RDAPDomainInfo(registrar: "Stale Registrar", expiresAt: "2020-01-01T00:00:00Z")
        await fake.resolve(callIndex: 1, with: newer)
        repeat { await Task.yield() } while model.isLookingUpRegistrarInfo
        await fake.resolve(callIndex: 0, with: stale)
        for _ in 0..<10 { await Task.yield() }

        #expect(model.registrarInfo == .available(newer))
        #expect(!model.isLookingUpRegistrarInfo)
        let saved = try DomainConfigStore(sourceDirectory: dir).load()
        #expect(saved.domain?.registrar == "Newer Registrar")
        #expect(saved.domain?.expiresAt == "2029-01-01T00:00:00Z")
    }

    /// #1194 review round 3, finding 1: once `.connected`, the sheet had no way back to
    /// `.enteringHostname` — an owner who typo'd a hostname was stuck. `beginChangeDomain()` is the
    /// fix; it must seed `hostnameInput` with the current hostname so re-submitting a corrected
    /// value doesn't require retyping from scratch.
    @Test func beginChangeDomainSeedsHostnameAndTransitionsToEnteringHostname() throws {
        let model = ConnectDomainModel(rdap: FakeRDAPLookupService(result: nil), registrar: FakeRegistrations())
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        try DomainConfigStore(sourceDirectory: dir).save(
            DomainConfig(domain: .init(hostname: "example.com", choice: "transfer", attach: true)))
        model.openSheet()
        #expect(model.phase == .connected(hostname: "example.com"))

        model.beginChangeDomain()

        #expect(model.phase == .enteringHostname)
        #expect(model.hostnameInput == "example.com")
    }

    @Test func beginChangeDomainIsANoOpOutsideConnectedPhase() throws {
        let model = ConnectDomainModel(rdap: FakeRDAPLookupService(result: nil), registrar: FakeRegistrations())
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        model.openSheet()
        #expect(model.phase == .choosing)

        model.beginChangeDomain()

        #expect(model.phase == .choosing)
        #expect(model.hostnameInput.isEmpty)
    }

    /// #1194 review round 3, finding 2: `recordTransferIntent` used to leave a previous hostname's
    /// cached registrar/expiration sitting on disk, un-cleared, under the freshly-declared
    /// hostname — so reopening (or the fresh submit itself, before any new lookup resolves) could
    /// display the *old* domain's registrar as if it belonged to the *new* one.
    @Test func changingDomainClearsStaleRegistrarInfoForNewHostname() async throws {
        let model = ConnectDomainModel(rdap: FakeRDAPLookupService(result: nil), registrar: FakeRegistrations())
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        try DomainConfigStore(sourceDirectory: dir).save(DomainConfig(domain: .init(
            hostname: "old.example.com", choice: "transfer", attach: true,
            registrar: "Old Registrar, LLC", expiresAt: "2020-01-01T00:00:00Z")))

        model.openSheet()
        repeat { await Task.yield() } while model.isLookingUpRegistrarInfo
        #expect(model.registrarInfo == .available(
            RDAPDomainInfo(registrar: "Old Registrar, LLC", expiresAt: "2020-01-01T00:00:00Z")))

        model.beginChangeDomain()
        #expect(model.hostnameInput == "old.example.com")
        model.hostnameInput = "new.example.com"
        model.submitTransfer()
        repeat { await Task.yield() } while model.isLookingUpRegistrarInfo

        #expect(model.phase == .connected(hostname: "new.example.com"))
        #expect(model.registrarInfo == .unavailable)

        // Reopening the sheet must not resurrect the old registrar under the new hostname either.
        model.dismissSheet()
        model.openSheet()
        repeat { await Task.yield() } while model.isLookingUpRegistrarInfo
        #expect(model.registrarInfo == .unavailable)

        let saved = try DomainConfigStore(sourceDirectory: dir).load()
        #expect(saved.domain?.hostname == "new.example.com")
        #expect(saved.domain?.registrar != "Old Registrar, LLC")
        #expect(saved.domain?.expiresAt != "2020-01-01T00:00:00Z")
    }

    /// `persistRegistrarInfo`'s guard (`config.domain?.hostname == hostname`) protects against a
    /// concurrent producer (e.g. `DomainIntentRecorder`) declaring a different hostname on disk
    /// between when a lookup starts and when it resolves — reachable even though the model's own
    /// generation tracking (`reopeningBeforeFirstLookupResolvesKeepsNewerResult`) doesn't catch it,
    /// since that write happens outside the model entirely. The on-disk hostname declared by the
    /// concurrent producer must survive untouched, with no registrar attached to it.
    @Test func persistRegistrarInfoSkipsWhenOnDiskHostnameNoLongerMatches() async throws {
        let fake = ControllableRDAPLookupService()
        let model = ConnectDomainModel(rdap: fake, registrar: FakeRegistrations())
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        try DomainConfigStore(sourceDirectory: dir).save(
            DomainConfig(domain: .init(hostname: "example.com", choice: "transfer", attach: true)))

        model.openSheet()
        while await fake.callCount() < 1 { await Task.yield() }

        try DomainConfigStore(sourceDirectory: dir).save(
            DomainConfig(domain: .init(hostname: "other.example.com", choice: "transfer", attach: true)))

        await fake.resolve(
            callIndex: 0,
            with: RDAPDomainInfo(registrar: "Namecheap", expiresAt: "2028-01-01T00:00:00Z"))
        repeat { await Task.yield() } while model.isLookingUpRegistrarInfo

        let saved = try DomainConfigStore(sourceDirectory: dir).load()
        #expect(saved.domain?.hostname == "other.example.com")
        #expect(saved.domain?.registrar == nil)
        #expect(saved.domain?.expiresAt == nil)
    }

    // MARK: Automatic renewal (#2778)

    private func openConnected(_ registrar: FakeRegistrations, dir: URL, site: CurrentSite) async throws -> ConnectDomainModel {
        let model = ConnectDomainModel(rdap: FakeRDAPLookupService(result: nil), registrar: registrar)
        model.configure(site: site)
        try DomainConfigStore(sourceDirectory: dir).save(
            DomainConfig(domain: .init(hostname: "example.com", choice: "transfer", attach: true)))
        model.openSheet()
        await model.renewalLookupTask?.value
        return model
    }

    private func registration(status: String = "active", autoRenew: Bool = false) -> RegistrarRegistration {
        RegistrarRegistration(
            domain: "example.com", status: status, expiresAt: "2027-08-13T04:00:00Z", autoRenew: autoRenew)
    }

    @Test func domainBoughtEarlierShowsRenewalOffAndTurnsOnOnlyWhenAsked() async throws {
        let registrar = FakeRegistrations(registration())
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = try await openConnected(registrar, dir: dir, site: site)

        #expect(model.renewal == .init(domain: "example.com", expiresAt: "2027-08-13T04:00:00Z", isOn: false))
        #expect(await registrar.changes.isEmpty)

        model.setAutomaticRenewal(true)
        #expect(model.renewal?.isChanging == true)
        // A second click while the first is under way sends nothing.
        model.setAutomaticRenewal(true)
        await model.renewalChangeTask?.value

        #expect(model.renewal == .init(domain: "example.com", expiresAt: "2027-08-13T04:00:00Z", isOn: true))
        #expect(await registrar.changes == [true])
    }

    @Test func renewalCanBeTurnedOff() async throws {
        let registrar = FakeRegistrations(registration(autoRenew: true))
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = try await openConnected(registrar, dir: dir, site: site)

        model.setAutomaticRenewal(false)
        await model.renewalChangeTask?.value

        #expect(model.renewal?.isOn == false)
        #expect(await registrar.changes == [false])
    }

    /// Another company's domain, and one that has expired: the switch does nothing for either.
    @Test func renewalIsHiddenForOtherRegistrarsAndExpiredDomains() async throws {
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        #expect(try await openConnected(FakeRegistrations(), dir: dir, site: site).renewal == nil)
        let expired = FakeRegistrations(registration(status: "expired"))
        #expect(try await openConnected(expired, dir: dir, site: site).renewal == nil)
    }

    /// The owner of a Cloudflare domain hears that the check failed. For another company's domain, or
    /// with no sign-in, the sheet stays silent.
    @Test func failedRenewalLookupIsSaidOnlyForCloudflareDomains() async throws {
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        let refused = RegistrarOperationError.cloudflare(.unauthorized)
        let cases: [(String, RegistrarOperationError?, Bool)] = [
            ("Cloudflare, Inc.", refused, true),
            ("CloudFlare, Inc.", .connection(detail: "offline"), true),
            ("Cloudflare, Inc.", .noToken, false),
            ("Cloudflare, Inc.", nil, false),
            ("Namecheap", refused, false),
        ]
        for (company, error, isSaid) in cases {
            let model = ConnectDomainModel(
                rdap: FakeRDAPLookupService(result: RDAPDomainInfo(registrar: company, expiresAt: nil)),
                registrar: FakeRegistrations(lookupError: error))
            model.configure(site: site)
            try DomainConfigStore(sourceDirectory: dir).save(
                DomainConfig(domain: .init(hostname: "example.com", choice: "transfer", attach: true)))
            model.openSheet()
            #expect(!model.isRenewalUnknown)
            await model.renewalLookupTask?.value
            repeat { await Task.yield() } while model.isLookingUpRegistrarInfo

            #expect(model.renewal == nil)
            #expect(model.isRenewalUnknown == isSaid, "\(company), \(String(describing: error))")
        }
    }

    @Test func aChangeThatDidNotWorkKeepsTheOldStateAndSaysSo() async throws {
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        let refused = RegistrarOperationError.cloudflare(.unauthorized)
        let cases: [(Result<RegistrarRegistrationOutcome, RegistrarOperationError>, ConnectDomainModel.Renewal.Note)] = [
            (.success(.stillProcessing), .stillProcessing),
            (.success(.blocked), .stillProcessing),
            (.success(.failed(reason: "No.")),
             .failed(DomainFailureCopy.renewalNotChanged(domain: "example.com", turningOn: true, reason: "No."))),
            (.success(.actionRequired),
             .failed(DomainFailureCopy.renewalNotChanged(domain: "example.com", turningOn: true, reason: nil))),
            (.failure(refused), .failed(DomainFailureCopy.renewal(refused, turningOn: true, domain: "example.com"))),
        ]
        for (result, note) in cases {
            let registrar = FakeRegistrations(registration())
            await registrar.setChangeResult(result)
            let model = try await openConnected(registrar, dir: dir, site: site)
            model.setAutomaticRenewal(true)
            await model.renewalChangeTask?.value
            #expect(model.renewal?.isOn == false)
            #expect(model.renewal?.isChanging == false)
            #expect(model.renewal?.note == note)
        }
    }

    /// Closing the sheet during a change doesn't stop it, and a sheet that opens again meanwhile
    /// reads the state after the change, not before it.
    @Test func reopeningDuringAChangeShowsTheResult() async throws {
        let registrar = FakeRegistrations(registration())
        let gate = await registrar.holdChange()
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        let model = try await openConnected(registrar, dir: dir, site: site)

        model.setAutomaticRenewal(true)
        model.dismissSheet()
        model.openSheet()
        #expect(model.renewal == nil)

        gate.finish()
        await model.renewalLookupTask?.value
        #expect(model.renewal?.isOn == true)
        #expect(model.renewal?.isChanging == false)
    }

    // MARK: The link to Cloudflare's transfer page (#2783)

    @Test func transferPageIsOfferedOnlyForADomainAtAnotherCompany() async throws {
        let refused = RegistrarOperationError.cloudflare(.unauthorized)
        // Registrar in the public record, the account's registration, the lookup error, offered?
        let cases: [(String?, RegistrarRegistration?, RegistrarOperationError?, Bool)] = [
            ("Namecheap", nil, nil, true),
            ("Namecheap", nil, .noToken, true),
            ("Namecheap", nil, refused, true),
            // The public record can be older than a move that has finished.
            ("Namecheap", registration(), nil, false),
            ("CloudFlare, Inc.", registration(), nil, false),
            // In another Cloudflare account.
            ("CloudFlare, Inc.", nil, nil, false),
            ("CloudFlare, Inc.", nil, .noToken, false),
            // No registrar in the public record: only Cloudflare's own answer counts.
            (nil, nil, nil, true),
            (nil, nil, .noToken, false),
            (nil, nil, refused, false),
            (nil, registration(status: "expired"), nil, false),
        ]
        for (company, found, error, isOffered) in cases {
            for expiresAt in [nil, "2027-08-13T04:00:00Z"] {
                // A site of its own, because the sheet keeps the registrar it found in the site's files.
                let (site, dir) = try makeSite()
                defer { try? FileManager.default.removeItem(at: dir) }
                let info: RDAPDomainInfo? = company == nil && expiresAt == nil
                    ? nil : RDAPDomainInfo(registrar: company, expiresAt: expiresAt)
                let model = ConnectDomainModel(
                    rdap: FakeRDAPLookupService(result: info),
                    registrar: FakeRegistrations(found, lookupError: error))
                model.configure(site: site)
                try DomainConfigStore(sourceDirectory: dir).save(
                    DomainConfig(domain: .init(hostname: "example.com", choice: "transfer", attach: true)))
                model.openSheet()
                #expect(!model.canMoveToCloudflare)
                await model.renewalLookupTask?.value
                repeat { await Task.yield() } while model.isLookingUpRegistrarInfo

                #expect(
                    model.canMoveToCloudflare == isOffered,
                    "\(String(describing: info)), \(String(describing: found)), \(String(describing: error))")

                model.beginChangeDomain()
                #expect(!model.canMoveToCloudflare)
            }
        }
    }

    /// The address in Cloudflare's own transfer guide, read on 2026-12-28.
    @Test func transferPageAddress() {
        #expect(ConnectDomainModel.cloudflareTransferDomainsURL.absoluteString
            == "https://dash.cloudflare.com/?to=/:account/registrar/transfer")
    }
}
