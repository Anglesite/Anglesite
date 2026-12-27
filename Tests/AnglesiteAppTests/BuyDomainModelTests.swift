import Testing
import Foundation
@testable import AnglesiteAppCore
@testable import AnglesiteCore
import AnglesiteTestSupport

/// `.timeLimit`: see #1349 — the full `AnglesiteAppTests` target has hung indefinitely under
/// local machine contention (many concurrent `swift test` runs oversubscribing the cooperative
/// thread pool), with this suite one of the observed stall points. A wedged test now fails as an
/// unambiguous time-limit violation instead of hanging the whole run forever.
@MainActor
@Suite(.timeLimit(.minutes(1))) struct BuyDomainModelTests {
    private func makeSite() throws -> (site: CurrentSite, dir: URL) {
        let tmp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: tmp, withIntermediateDirectories: true)
        return (CurrentSite(id: "s1", packageURL: tmp, sourceDirectory: tmp), tmp)
    }

    @Test func happyPathSearchThenPurchaseRecordsTransferIntent() async throws {
        let ops = FakeRegistrarOps()
        await ops.setSearchResult(.success(["example.dev"]))
        await ops.setCheckResult(.success([
            RegistrarDomainCheck(name: "example.dev", registrable: true, reason: nil, registrationCost: "10.11", renewalCost: "10.11", currency: "USD"),
        ]))
        await ops.setRegisterResult(.success(.succeeded))

        let model = BuyDomainModel(ops: ops)
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        model.openSheet()

        model.queryInput = "example"
        model.submitSearch()
        repeat { await Task.yield() } while model.isRunning

        guard case .results(_, let candidates) = model.phase else {
            Issue.record("expected .results, got \(model.phase)"); return
        }
        #expect(candidates.count == 1)
        #expect(candidates[0].registrable)
        #expect(candidates[0].priceDisplay == "$10.11/yr")

        model.selectCandidate(candidates[0])
        guard case .confirming(let candidate) = model.phase else {
            Issue.record("expected .confirming, got \(model.phase)"); return
        }

        model.confirmPurchase()
        repeat { await Task.yield() } while model.isRunning

        #expect(model.phase == .purchased(hostname: "example.dev", renews: true))
        let config = try String(contentsOf: dir.appendingPathComponent(".site-config"), encoding: .utf8)
        #expect(config.contains("DOMAIN_CHOICE=transfer"))
        #expect(config.contains("DOMAIN=example.dev"))
        _ = candidate
    }

    @Test func unregistrableCandidateCannotBeSelected() async throws {
        let ops = FakeRegistrarOps()
        await ops.setSearchResult(.success(["taken.dev"]))
        await ops.setCheckResult(.success([
            RegistrarDomainCheck(name: "taken.dev", registrable: false, reason: "domain_unavailable", registrationCost: nil, renewalCost: nil, currency: nil),
        ]))

        let model = BuyDomainModel(ops: ops)
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        model.openSheet()

        model.queryInput = "taken"
        model.submitSearch()
        repeat { await Task.yield() } while model.isRunning

        guard case .results(_, let candidates) = model.phase else {
            Issue.record("expected .results, got \(model.phase)"); return
        }
        model.selectCandidate(candidates[0])
        #expect(model.phase == .results(query: "taken", candidates: candidates))
    }

    @Test func registerOutcomeActionRequiredDoesNotPersist() async throws {
        let ops = FakeRegistrarOps()
        await ops.setSearchResult(.success(["example.dev"]))
        await ops.setCheckResult(.success([
            RegistrarDomainCheck(name: "example.dev", registrable: true, reason: nil, registrationCost: "10.11", renewalCost: "10.11", currency: "USD"),
        ]))
        await ops.setRegisterResult(.success(.actionRequired))

        let model = BuyDomainModel(ops: ops)
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        model.openSheet()
        model.queryInput = "example"
        model.submitSearch()
        repeat { await Task.yield() } while model.isRunning
        guard case .results(_, let candidates) = model.phase else { Issue.record("expected .results"); return }
        model.selectCandidate(candidates[0])
        model.confirmPurchase()
        repeat { await Task.yield() } while model.isRunning

        #expect(model.phase == .needsAccountSetup(hostname: "example.dev"))
        #expect(!FileManager.default.fileExists(atPath: dir.appendingPathComponent(".site-config").path))
    }

    @Test func noTokenPresentsSignInAndRecordsPendingQuery() async throws {
        let ops = FakeRegistrarOps()
        await ops.setSearchResult(.failure(.noToken))

        let model = BuyDomainModel(ops: ops)
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        model.openSheet()
        model.queryInput = "example"
        model.submitSearch()
        repeat { await Task.yield() } while model.isRunning

        #expect(model.signInPresented)
    }

    /// Regression test for the double-submit race (final-review fix wave, #1195): `phase` used to
    /// flip to `.purchasing` only as the first line *inside* the spawned `Task`, not synchronously
    /// in `confirmPurchase()` — leaving a window (until the task's first hop) where a second
    /// `confirmPurchase()` call still saw `.confirming`/`isRunning == false` and passed the guard,
    /// firing a second real-money `POST /registrar/registrations`. Calling `confirmPurchase()`
    /// twice back-to-back with no `await`/yield between them (as a held/double-tapped Return on
    /// the `.keyboardShortcut(.defaultAction)` Buy button could) is exactly that race window —
    /// this would have recorded two `registerDomain` calls before the fix.
    @Test func confirmPurchaseCalledTwiceInImmediateSuccessionOnlyRegistersOnce() async throws {
        let ops = FakeRegistrarOps()
        await ops.setSearchResult(.success(["example.dev"]))
        await ops.setCheckResult(.success([
            RegistrarDomainCheck(name: "example.dev", registrable: true, reason: nil, registrationCost: "10.11", renewalCost: "10.11", currency: "USD"),
        ]))
        await ops.setRegisterResult(.success(.succeeded))

        let model = BuyDomainModel(ops: ops)
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        model.openSheet()
        model.queryInput = "example"
        model.submitSearch()
        repeat { await Task.yield() } while model.isRunning
        guard case .results(_, let candidates) = model.phase else {
            Issue.record("expected .results, got \(model.phase)"); return
        }
        model.selectCandidate(candidates[0])
        guard case .confirming = model.phase else {
            Issue.record("expected .confirming, got \(model.phase)"); return
        }

        // No `await` between these two calls — the synchronous double-call that lived in the race
        // window.
        model.confirmPurchase()
        model.confirmPurchase()

        repeat { await Task.yield() } while model.isRunning

        #expect(await ops.registeredNames == ["example.dev"])
        #expect(model.phase == .purchased(hostname: "example.dev", renews: true))
    }

    /// The owner has paid, so this must neither look like a failed purchase, which offers to buy the
    /// domain again, nor promise that the next publish connects it.
    @Test func boughtDomainThatIsNotSavedSaysSo() async throws {
        let ops = FakeRegistrarOps()
        await ops.setSearchResult(.success(["example.dev"]))
        await ops.setCheckResult(.success([
            RegistrarDomainCheck(name: "example.dev", registrable: true, reason: nil, registrationCost: "10.11", renewalCost: "10.11", currency: "USD"),
        ]))
        await ops.setRegisterResult(.success(.succeeded))
        let model = BuyDomainModel(ops: ops)
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        // Not UTF-8, so the file can't be read.
        try Data([0x53, 0xFF, 0xFE, 0x0A]).write(to: dir.appendingPathComponent(".site-config"))
        model.configure(site: site)
        model.openSheet()
        model.queryInput = "example"
        model.submitSearch()
        repeat { await Task.yield() } while model.isRunning
        guard case .results(_, let candidates) = model.phase else {
            Issue.record("expected .results, got \(model.phase)"); return
        }
        model.selectCandidate(candidates[0])

        model.confirmPurchase()
        repeat { await Task.yield() } while model.isRunning

        #expect(model.phase == .purchased(hostname: "example.dev", renews: true))
        #expect(model.connectFailure?.summary.contains("You bought example.dev") == true)
    }

    /// Covers the Fix 4/5 pairing: closing the sheet mid-purchase doesn't cancel the in-flight
    /// task (a `POST /registrar/registrations` may already be at Cloudflare), and reopening the
    /// sheet before that background purchase finishes shows the live `.purchasing` state rather
    /// than silently refusing to open or discarding it.
    @Test func dismissAndReopenDuringBackgroundedPurchasePreservesInFlightTask() async throws {
        let ops = FakeRegistrarOps()
        await ops.setSearchResult(.success(["example.dev"]))
        await ops.setCheckResult(.success([
            RegistrarDomainCheck(name: "example.dev", registrable: true, reason: nil, registrationCost: "10.11", renewalCost: "10.11", currency: "USD"),
        ]))
        await ops.setRegisterDelay(.milliseconds(150))
        await ops.setRegisterResult(.success(.succeeded))

        let model = BuyDomainModel(ops: ops)
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        model.openSheet()
        model.queryInput = "example"
        model.submitSearch()
        repeat { await Task.yield() } while model.isRunning
        guard case .results(_, let candidates) = model.phase else {
            Issue.record("expected .results, got \(model.phase)"); return
        }
        model.selectCandidate(candidates[0])
        model.confirmPurchase()
        #expect(model.isRunning)

        // Close mid-purchase: must not cancel the in-flight task.
        model.dismissSheet()
        #expect(!model.sheetPresented)
        #expect(model.isRunning)

        // Reopen while it's still running: must present (not silently no-op) and preserve
        // `.purchasing` instead of resetting to `.searching`.
        model.openSheet()
        #expect(model.sheetPresented)
        guard case .purchasing(let candidate) = model.phase else {
            Issue.record("expected .purchasing to survive reopen, got \(model.phase)"); return
        }
        #expect(candidate.name == "example.dev")

        repeat { await Task.yield() } while model.isRunning
        #expect(model.phase == .purchased(hostname: "example.dev", renews: true))
        #expect(await ops.registeredNames == ["example.dev"])
    }

    /// `dismissSheet()` used to leave `pendingSearchQuery`/`signInPresented` surviving a
    /// close, unlike `phase`/`queryInput` on `openSheet()` — a small state-hygiene gap fixed
    /// alongside Fix 4/5.
    @Test func dismissSheetResetsSignInState() async throws {
        let ops = FakeRegistrarOps()
        await ops.setSearchResult(.failure(.noToken))

        let model = BuyDomainModel(ops: ops)
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        model.openSheet()
        model.queryInput = "example"
        model.submitSearch()
        repeat { await Task.yield() } while model.isRunning
        #expect(model.signInPresented)

        model.dismissSheet()
        #expect(!model.signInPresented)
    }

    /// #2290: a search with no Cloudflare credential opens sign-in, and a successful sign-in runs
    /// the parked search again on its own — the owner never pastes a token or re-types the query.
    @Test func signInSuccessRerunsParkedSearch() async throws {
        let ops = FakeRegistrarOps()
        await ops.setSearchResult(.failure(.noToken))
        await ops.setCheckResult(.success([
            RegistrarDomainCheck(name: "example.dev", registrable: true, reason: nil, registrationCost: "10.11", renewalCost: "10.11", currency: "USD"),
        ]))

        let model = BuyDomainModel(ops: ops, signIn: {
            await ops.setSearchResult(.success(["example.dev"]))
            return .signedIn
        })
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        model.openSheet()
        model.queryInput = "example"
        model.submitSearch()
        repeat { await Task.yield() } while model.isRunning
        #expect(model.signInPresented)

        model.beginSignIn()
        await model.signInTask?.value
        repeat { await Task.yield() } while model.isRunning

        #expect(!model.signInPresented)
        #expect(model.tokenVerification == .idle)
        guard case .results(let query, let candidates) = model.phase else {
            Issue.record("expected .results, got \(model.phase)")
            return
        }
        #expect(query == "example")
        #expect(candidates.map(\.name) == ["example.dev"])
    }

    /// #2303 review: an old pasted token without Registrar access makes Cloudflare refuse the
    /// search. With no OAuth sign-in stored, signing in fixes it (OAuth outranks the pasted token),
    /// so the sheet opens instead of a dead-end message.
    @Test func unauthorizedWithoutOAuthSignInOffersSignIn() async throws {
        let ops = FakeRegistrarOps()
        await ops.setSearchResult(.failure(.cloudflare(.unauthorized)))
        let model = BuyDomainModel(ops: ops, signIn: { .cancelled }, hasOAuthCredential: { false })
        model.openSheet()
        model.queryInput = "example"
        model.submitSearch()
        repeat { await Task.yield() } while model.isRunning

        #expect(model.signInPresented)
        #expect(model.phase == .searching(query: "example"))
    }

    /// The same refusal from the availability check also offers sign-in.
    @Test func unauthorizedCheckWithoutOAuthSignInOffersSignIn() async throws {
        let ops = FakeRegistrarOps()
        await ops.setSearchResult(.success(["example.dev"]))
        await ops.setCheckResult(.failure(.cloudflare(.unauthorized)))
        let model = BuyDomainModel(ops: ops, signIn: { .cancelled }, hasOAuthCredential: { false })
        model.openSheet()
        model.queryInput = "example"
        model.submitSearch()
        repeat { await Task.yield() } while model.isRunning

        #expect(model.signInPresented)
    }

    /// With an OAuth sign-in already stored, signing in again can't help, so the owner gets the
    /// message instead of a loop of sign-in sheets.
    @Test func unauthorizedWithOAuthSignInShowsMessage() async throws {
        let ops = FakeRegistrarOps()
        await ops.setSearchResult(.failure(.cloudflare(.unauthorized)))
        let model = BuyDomainModel(ops: ops, signIn: { .cancelled }, hasOAuthCredential: { true })
        model.openSheet()
        model.queryInput = "example"
        model.submitSearch()
        repeat { await Task.yield() } while model.isRunning

        #expect(!model.signInPresented)
        guard case .failed = model.phase else {
            Issue.record("expected .failed, got \(model.phase)")
            return
        }
    }

    /// A connection that fails before it reaches Cloudflare is not a sign-in problem, even with no
    /// OAuth sign-in stored: the owner gets the message, not the sign-in sheet (#2454).
    @Test func connectionFailureShowsMessageNotSignIn() async throws {
        let ops = FakeRegistrarOps()
        let error = RegistrarOperationError.connection(detail: "The Internet connection appears to be offline.")
        await ops.setSearchResult(.failure(error))
        let model = BuyDomainModel(ops: ops, signIn: { .cancelled }, hasOAuthCredential: { false })
        model.openSheet()
        model.queryInput = "example"
        model.submitSearch()
        repeat { await Task.yield() } while model.isRunning

        #expect(!model.signInPresented)
        #expect(model.phase == .failed(DomainFailureCopy.registrar(error, action: .search)))
    }

    /// The other #2454 case, from the availability check: still a message, never the sign-in sheet.
    @Test func unconfirmedWriteFromCheckShowsMessageNotSignIn() async throws {
        let ops = FakeRegistrarOps()
        let error = RegistrarOperationError.writeUnconfirmed(detail: "The request timed out.")
        await ops.setSearchResult(.success(["example.dev"]))
        await ops.setCheckResult(.failure(error))
        let model = BuyDomainModel(ops: ops, signIn: { .cancelled }, hasOAuthCredential: { false })
        model.openSheet()
        model.queryInput = "example"
        model.submitSearch()
        repeat { await Task.yield() } while model.isRunning

        #expect(!model.signInPresented)
        #expect(model.phase == .failed(DomainFailureCopy.registrar(error, action: .search)))
    }

    /// Closing the browser sign-in window is not an error: the sheet stays up, ready to retry.
    @Test func signInCancelledKeepsSheetOpenWithoutError() async throws {
        let ops = FakeRegistrarOps()
        await ops.setSearchResult(.failure(.noToken))
        let model = BuyDomainModel(ops: ops, signIn: { .cancelled })
        model.openSheet()
        model.queryInput = "example"
        model.submitSearch()
        repeat { await Task.yield() } while model.isRunning

        model.beginSignIn()
        await model.signInTask?.value

        #expect(model.signInPresented)
        #expect(model.tokenVerification == .idle)
    }

    @Test func signInFailureShowsPlainMessage() async throws {
        let ops = FakeRegistrarOps()
        await ops.setSearchResult(.failure(.noToken))
        let model = BuyDomainModel(ops: ops, signIn: { .failed(message: "macOS wouldn't open the Cloudflare sign-in window.") })
        model.openSheet()
        model.queryInput = "example"
        model.submitSearch()
        repeat { await Task.yield() } while model.isRunning

        model.beginSignIn()
        await model.signInTask?.value

        #expect(model.signInPresented)
        // The shared attempt's specific reason reaches the sheet, not a generic one (#2308).
        #expect(model.tokenVerification == .failed(message: "macOS wouldn't open the Cloudflare sign-in window."))
    }

    /// #2308: a sign-in that stays silent shows the same hint Publish Site shows, and logs the
    /// likely cause with this flow's name. Cancel clears the hint.
    @Test func silentSignInShowsStallHint() async throws {
        let ops = FakeRegistrarOps()
        await ops.setSearchResult(.failure(.noToken))
        let logCenter = LogCenter()
        let attempt = CloudflareSignInAttempt(
            oauthSignIn: CloudflareOAuthSignIn(client: discoveryOnlyOAuthClient(), present: { _ in
                try await Task.sleep(for: .seconds(60)) // sleep-is-subject: a session that never reports back
                throw CancellationError()
            }),
            logCenter: logCenter, stallHintDelay: .milliseconds(10))
        let model = BuyDomainModel(
            ops: ops,
            signIn: {
                await CloudflareStandaloneSignIn.signIn(
                    context: "Buy a Domain", attempt: attempt, keychain: InMemorySecretStore(), logCenter: logCenter)
            },
            signInAttempt: attempt)
        model.openSheet()
        model.queryInput = "example"
        model.submitSearch()
        repeat { await Task.yield() } while model.isRunning

        model.beginSignIn()
        let task = model.signInTask
        while model.signInHint == nil { await Task.yield() }

        #expect(model.signInHint?.contains("Cancel") == true)
        #expect(model.tokenVerification == .checking)
        let lines = await logCenter.snapshot()
        #expect(lines.contains {
            $0.source == "cloudflare-oauth-sign-in" && $0.text.contains("Buy a Domain")
                && $0.text.contains("Associated Domains")
        })

        model.cancelSignIn()
        await task?.value
        #expect(model.signInHint == nil)
    }

    /// Cancel on the sign-in sheet stops a sign-in still in flight; its late result must not
    /// reopen the sheet or run the parked search.
    @Test func cancelSignInDropsLateOutcome() async throws {
        let ops = FakeRegistrarOps()
        await ops.setSearchResult(.failure(.noToken))
        let (stream, continuation) = AsyncStream<Void>.makeStream()
        let model = BuyDomainModel(ops: ops, signIn: {
            for await _ in stream { break }
            await ops.setSearchResult(.success(["late.dev"]))
            return .signedIn
        })
        model.openSheet()
        model.queryInput = "example"
        model.submitSearch()
        repeat { await Task.yield() } while model.isRunning

        model.beginSignIn()
        let task = model.signInTask
        #expect(model.tokenVerification == .checking)
        model.cancelSignIn()
        continuation.yield()
        continuation.finish()
        await task?.value

        #expect(!model.signInPresented)
        #expect(model.tokenVerification == .idle)
        #expect(model.phase == .searching(query: "example"))
    }

    /// `CFRegistrarCheckResult.pricing` decodes as optional, so a `registrable: true` result can
    /// still have `priceDisplay == nil` — such a candidate must not be selectable (weak consent
    /// for a real charge otherwise: "Buy example.dev for an unknown price?" with an enabled Buy
    /// button).
    @Test func registrableCandidateWithNoPriceCannotBeSelected() async throws {
        let ops = FakeRegistrarOps()
        await ops.setSearchResult(.success(["example.dev"]))
        await ops.setCheckResult(.success([
            RegistrarDomainCheck(name: "example.dev", registrable: true, reason: nil, registrationCost: nil, renewalCost: nil, currency: nil),
        ]))

        let model = BuyDomainModel(ops: ops)
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        model.openSheet()
        model.queryInput = "example"
        model.submitSearch()
        repeat { await Task.yield() } while model.isRunning
        guard case .results(_, let candidates) = model.phase else {
            Issue.record("expected .results, got \(model.phase)"); return
        }
        #expect(candidates[0].registrable)
        #expect(candidates[0].priceDisplay == nil)

        model.selectCandidate(candidates[0])
        #expect(model.phase == .results(query: "example", candidates: candidates))
    }

    /// Spec: results render available-first, unavailable/unsupported rows after — regardless of
    /// the order the API returned them in.
    @Test func searchResultsSortAvailableFirst() async throws {
        let ops = FakeRegistrarOps()
        await ops.setSearchResult(.success(["taken.dev", "example.dev", "also-taken.dev"]))
        await ops.setCheckResult(.success([
            RegistrarDomainCheck(name: "taken.dev", registrable: false, reason: "domain_unavailable", registrationCost: nil, renewalCost: nil, currency: nil),
            RegistrarDomainCheck(name: "example.dev", registrable: true, reason: nil, registrationCost: "10.11", renewalCost: "10.11", currency: "USD"),
            RegistrarDomainCheck(name: "also-taken.dev", registrable: false, reason: "domain_unavailable", registrationCost: nil, renewalCost: nil, currency: nil),
        ]))

        let model = BuyDomainModel(ops: ops)
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        model.configure(site: site)
        model.openSheet()
        model.queryInput = "example"
        model.submitSearch()
        repeat { await Task.yield() } while model.isRunning
        guard case .results(_, let candidates) = model.phase else {
            Issue.record("expected .results, got \(model.phase)"); return
        }

        #expect(candidates.map(\.name) == ["example.dev", "taken.dev", "also-taken.dev"])
    }

    // MARK: Automatic renewal (#2778)

    /// A model with one candidate for sale, whose first year costs less than each later year.
    private func modelWithCandidate(
        _ ops: FakeRegistrarOps, site: CurrentSite, renewalCost: String? = "25.00"
    ) async throws -> (BuyDomainModel, BuyDomainModel.DomainCandidate) {
        await ops.setSearchResult(.success(["example.dev"]))
        await ops.setCheckResult(.success([
            RegistrarDomainCheck(
                name: "example.dev", registrable: true, reason: nil,
                registrationCost: "4.16", renewalCost: renewalCost, currency: "USD"),
        ]))
        let model = BuyDomainModel(ops: ops)
        model.configure(site: site)
        return (model, try await search(model))
    }

    private struct UnexpectedPhase: Error { let phase: String }

    @Test func renewalIsOnByDefaultWithItsOwnPrice() async throws {
        let ops = FakeRegistrarOps()
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (model, candidate) = try await modelWithCandidate(ops, site: site)

        #expect(candidate.priceDisplay == "$4.16 the first year")
        #expect(candidate.renewalPriceDisplay == "$25.00")

        model.selectCandidate(candidate)
        #expect(model.renewsAutomatically)
        model.confirmPurchase()
        repeat { await Task.yield() } while model.isRunning

        #expect(await ops.registeredAutoRenew == [true])
        #expect(model.phase == .purchased(hostname: "example.dev", renews: true))
    }

    /// The owner's "no" reaches Cloudflare, and the next domain starts with renewal on again.
    @Test func turningRenewalOffBuysWithoutItAndDoesNotStick() async throws {
        let ops = FakeRegistrarOps()
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (model, candidate) = try await modelWithCandidate(ops, site: site)

        model.selectCandidate(candidate)
        model.renewsAutomatically = false
        model.confirmPurchase()
        repeat { await Task.yield() } while model.isRunning

        #expect(await ops.registeredAutoRenew == [false])
        #expect(model.phase == .purchased(hostname: "example.dev", renews: false))

        model.selectCandidate(try await search(model))
        #expect(model.renewsAutomatically)
    }

    private func search(_ model: BuyDomainModel) async throws -> BuyDomainModel.DomainCandidate {
        model.openSheet()
        model.queryInput = "example"
        model.submitSearch()
        repeat { await Task.yield() } while model.isRunning
        guard case .results(_, let candidates) = model.phase else {
            throw UnexpectedPhase(phase: "\(model.phase)")
        }
        return try #require(candidates.first)
    }

    /// Without a renewal price the owner can't agree to the yearly charge, so the domain can't be
    /// picked, just like one without a first-year price.
    @Test func candidateWithNoRenewalPriceCannotBeSelected() async throws {
        let ops = FakeRegistrarOps()
        let (site, dir) = try makeSite()
        defer { try? FileManager.default.removeItem(at: dir) }
        let (model, candidate) = try await modelWithCandidate(ops, site: site, renewalCost: nil)

        #expect(!BuyDomainModel.canBuy(candidate))
        model.selectCandidate(candidate)
        #expect(model.phase == .results(query: "example", candidates: [candidate]))
    }
}

// MARK: - Fakes

private actor FakeRegistrarOps: RegistrarOperationsService {
    private var searchResult: Result<[String], RegistrarOperationError> = .success([])
    private var checkResult: Result<[RegistrarDomainCheck], RegistrarOperationError> = .success([])
    private var registerResult: Result<RegistrarRegistrationOutcome, RegistrarOperationError> = .success(.succeeded)
    /// Every `name` passed to `registerDomain`, in call order — lets tests assert exactly how many
    /// times a real-money `POST /registrar/registrations` would have fired (see the double-submit
    /// regression test).
    private(set) var registeredNames: [String] = []
    /// The `autoRenew` of each `registerDomain` call, in call order.
    private(set) var registeredAutoRenew: [Bool] = []
    /// An optional delay `registerDomain` awaits before resolving, so a test can hold two
    /// concurrent calls open at once to observe how many were actually made.
    private var registerDelay: Duration?

    func setSearchResult(_ r: Result<[String], RegistrarOperationError>) { searchResult = r }
    func setCheckResult(_ r: Result<[RegistrarDomainCheck], RegistrarOperationError>) { checkResult = r }
    func setRegisterResult(_ r: Result<RegistrarRegistrationOutcome, RegistrarOperationError>) { registerResult = r }
    func setRegisterDelay(_ d: Duration) { registerDelay = d }

    func searchDomains(query: String) async -> Result<[String], RegistrarOperationError> { searchResult }
    func checkDomainAvailability(domains: [String]) async -> Result<[RegistrarDomainCheck], RegistrarOperationError> { checkResult }
    func registerDomain(
        name: String, autoRenew: Bool
    ) async -> Result<RegistrarRegistrationOutcome, RegistrarOperationError> {
        registeredNames.append(name)
        registeredAutoRenew.append(autoRenew)
        if let registerDelay {
            try? await Task.sleep(for: registerDelay)  // sleep-is-subject: fake's simulated registrar latency, not a wait-then-assert
        }
        return registerResult
    }
    // The purchase sheet neither reads nor changes the renewal of a domain it already bought.
    func registration(forHostname hostname: String) async -> Result<RegistrarRegistration?, RegistrarOperationError> {
        .success(nil)
    }
    func setAutoRenew(domain: String, enabled: Bool) async -> Result<RegistrarRegistrationOutcome, RegistrarOperationError> {
        .failure(.noToken)
    }
}
