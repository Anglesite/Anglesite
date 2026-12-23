import Foundation
import Observation
import AnglesiteCore

/// Drives the Email Setup wizard (#769). It opens on free forwarding (`EmailForwardingModel`); an
/// owner who wants a separate mailbox goes on to the provider steps. Those steps walk the owner through
/// `EmailSetupPlanner`'s Apple-first decision tree, reconciles the resulting DNS plan against
/// any SPF record the zone already has, and applies it via `EmailSetupExecutor`. Fresh-per-open,
/// same lifecycle as `CopyEditReportModel`/`SocialPlanModel` — not a persistent zone-editing
/// model like `DomainModel`.
@Observable @MainActor
final class EmailSetupModel: Identifiable {
    let id = UUID()
    let siteID: String
    let sourceDirectory: URL

    enum Step {
        /// Forward to a mailbox the owner already has, with Cloudflare.
        case forwarding
        case ecosystem
        case appleTier
        /// Recommendation shown, owner fills in domain + DMARC report address and can switch to
        /// an alternative provider before building the plan.
        case details
        case buildingPlan
        case review(plan: EmailSetupPlanner.DNSPlan, spfWasMerged: Bool)
        case applying
        case result(EmailSetupExecutor.Result)
    }

    private(set) var step: Step
    let forwarding: EmailForwardingModel
    private var ecosystem: EmailSetupPlanner.Ecosystem?
    var appleTier: EmailSetupPlanner.AppleTier = .personal
    var domain: String
    var dmarcReportEmail: String = ""
    private(set) var recommendation: EmailSetupPlanner.Recommendation?
    var selectedProvider: EmailSetupPlanner.Provider?

    /// What the owner pasted for each of the plan's `providerValues`, keyed by value `id` (#2311).
    /// Empty means "not yet": the owner can finish that value later.
    var providerInputs: [String: String] = [:]
    /// Whether to stop mail going to the mail servers of another service the zone has now
    /// (#2423). The review step asks only when the plan has some; on by default, because mail
    /// that still goes to the old service is mail the owner doesn't see.
    var removeOldMailServers = true
    /// The DKIM selector, for a provider where the owner chooses it (Zoho).
    var selectorInput: String = ""
    /// The values left blank at apply time: the result step lists them as not finished yet.
    private(set) var unfinishedValues: [EmailProviderValue] = []
    /// Whether the signature records answer on the public internet, after apply.
    private(set) var signatureCheck: DKIMLookup.Answer?
    private(set) var isCheckingSignature = false
    /// The selectors the applied records sign with; empty when the plan has none.
    private(set) var appliedSelectors: [String] = []

    /// The last try to read the domain's records failed, so no plan was built. The details step
    /// says so and the owner can try again.
    private(set) var couldNotReadDomain = false

    /// Getting the Zoho signature key through Zoho's API (#2380).
    enum ZohoKeyStep: Equatable {
        case idle
        case connecting
        /// The owner types `userCode` at Zoho to let Anglesite in.
        case approve(ZohoDeviceAuthorization)
        case fetching
        /// The key and its selector are in the fields.
        case filled
        case failed(ZohoDKIMProvisioner.Failure)
    }

    private(set) var zohoKeyStep: ZohoKeyStep = .idle
    /// After apply, for a key from Zoho: `true` when Zoho signs mail with it, `false` when Zoho
    /// can't see the record yet, a failure when Anglesite couldn't ask, `nil` before it asks.
    private(set) var zohoFinish: Result<Bool, ZohoDKIMProvisioner.Failure>?
    /// The selector of the key that came from Zoho; `nil` when the owner pasted the key.
    private var zohoKeySelector: String?

    private let ops: any DomainOperationsService
    private let dkimLookup: DKIMLookup
    private let zoho: ZohoEmailSetup?
    private var zohoTask: Task<Void, Never>?
    private var inFlight: Task<Void, Never>?
    private var signatureTask: Task<Void, Never>?
    /// The zone's records when the plan was built: pasted values are checked against them too.
    private var existingRecords: [DNSRecord] = []
    /// Selectors whose signature records the zone already has (a second run drops them from the
    /// plan, but the check after apply still asks about them).
    private var existingSelectors: [String] = []

    /// `domain` prefills from the site's declared `anglesite.json` hostname (empty if none yet);
    /// the owner can still edit it before building a plan. `currentProvider` is the declared
    /// `email.provider`: a site that already uses a mailbox service opens on the provider steps.
    init(
        siteID: String, sourceDirectory: URL, configDirectory: URL? = nil, domain: String,
        currentProvider: String? = nil,
        forwarding: EmailForwardingModel? = nil,
        ops: any DomainOperationsService = DomainOperations(),
        dkimLookup: DKIMLookup = DKIMLookup(),
        zoho: ZohoEmailSetup? = ZohoEmailSetup.live()
    ) {
        self.siteID = siteID
        self.sourceDirectory = sourceDirectory
        self.domain = domain
        self.forwarding = forwarding ?? EmailForwardingModel(
            sourceDirectory: sourceDirectory, configDirectory: configDirectory, domain: domain)
        let hasMailbox = currentProvider.flatMap(EmailSetupPlanner.Provider.init(rawValue:)) != nil
        self.step = hasMailbox ? .ecosystem : .forwarding
        self.ops = ops
        self.dkimLookup = dkimLookup
        self.zoho = zoho
    }

    var isRunning: Bool {
        switch step {
        case .buildingPlan, .applying: return true
        default: return false
        }
    }

    var availableProviders: [EmailSetupPlanner.Provider] {
        guard let recommendation else { return [] }
        return [recommendation.provider] + recommendation.alternatives
    }

    /// The owner wants a mailbox of its own for the address, from a provider.
    func chooseMailbox() {
        let typed = forwarding.domain.trimmingCharacters(in: .whitespacesAndNewlines)
        if !typed.isEmpty { domain = typed }
        step = .ecosystem
    }

    func choose(ecosystem: EmailSetupPlanner.Ecosystem) {
        self.ecosystem = ecosystem
        switch ecosystem {
        case .apple:
            step = .appleTier
        case .mixedOrOther:
            recommendation = EmailSetupPlanner.recommend(ecosystem: .mixedOrOther)
            selectedProvider = recommendation?.provider
            step = .details
        }
    }

    func choose(appleTier: EmailSetupPlanner.AppleTier) {
        self.appleTier = appleTier
        recommendation = EmailSetupPlanner.recommend(ecosystem: .apple, appleTier: appleTier)
        selectedProvider = recommendation?.provider
        step = .details
    }

    func selectProvider(_ provider: EmailSetupPlanner.Provider) {
        selectedProvider = provider
    }

    /// Backs up one step from `.details`/`.appleTier`/`.ecosystem` — mirrors a wizard's Back button rather
    /// than dismissing outright.
    func back() {
        switch step {
        case .ecosystem:
            step = .forwarding
        case .appleTier:
            step = .ecosystem
        case .details:
            step = ecosystem == .apple ? .appleTier : .ecosystem
        default:
            break
        }
    }

    func buildPlan() {
        guard let provider = selectedProvider, !isRunning else { return }
        let trimmedDomain = domain.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        let trimmedEmail = dmarcReportEmail.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmedDomain.isEmpty, !trimmedEmail.isEmpty else { return }
        inFlight?.cancel()
        couldNotReadDomain = false
        domain = trimmedDomain
        dmarcReportEmail = trimmedEmail
        inFlight = Task { @MainActor [weak self] in
            await self?.runBuildPlan(provider: provider, domain: trimmedDomain, dmarcReportEmail: trimmedEmail)
        }
    }

    /// The plan under review, or `nil` outside the review step.
    var reviewPlan: EmailSetupPlanner.DNSPlan? {
        if case .review(let plan, _) = step { return plan }
        return nil
    }

    /// Why the owner's paste for `value` can't be used, or `nil` when it is blank or good.
    func problem(for value: EmailProviderValue) -> EmailProviderValue.Problem? {
        guard let input = providerInputs[value.id], !input.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        else { return nil }
        if case .failure(let problem) = value.record(for: input, selector: selectorInput) { return problem }
        return nil
    }

    /// Whether every pasted value can be used. Blank values don't block: they stay unfinished.
    var canApply: Bool {
        guard let plan = reviewPlan else { return false }
        return plan.providerValues.allSatisfy { problem(for: $0) == nil }
    }

    /// The reviewed plan with the owner's pastes so far, as apply would send it (before the
    /// owner's answer about old mail servers), and the values still blank. Apple Business mail
    /// servers are pasted, so the review step asks about the old ones from this, not from the
    /// reviewed plan alone (#2423).
    private func planWithPastes(_ plan: EmailSetupPlanner.DNSPlan)
        -> (plan: EmailSetupPlanner.DNSPlan, pasted: [EmailSetupPlanner.RecordTemplate], unfinished: [EmailProviderValue])
    {
        var pasted: [EmailSetupPlanner.RecordTemplate] = []
        var unfinished: [EmailProviderValue] = []
        for value in plan.providerValues {
            let input = providerInputs[value.id] ?? ""
            if case .success(let record) = value.record(for: input, selector: selectorInput) {
                pasted.append(record)
            } else {
                unfinished.append(value)
            }
        }
        // A pasted SPF policy joins the zone's SPF record instead of becoming a second one, and a
        // pasted value whose record the zone already has is not added twice.
        pasted = EmailSetupPlanner.reconcilingPastedSPF(pasted, existing: existingRecords, domain: domain)
        let checked = EmailSetupPlanner.removingExisting(existingRecords, from: plan.adding(pasted), domain: domain)
        return (checked, pasted, unfinished)
    }

    /// The plan under review with the owner's pastes so far. The review step asks about old mail
    /// servers and Email Routing from this, so the question matches what apply removes.
    var reviewPlanWithPastes: EmailSetupPlanner.DNSPlan? {
        reviewPlan.map { planWithPastes($0).plan }
    }

    func apply() {
        guard case .review(let plan, _) = step, !isRunning, canApply else { return }
        let (checked, pasted, unfinished) = planWithPastes(plan)
        let fullPlan = removeOldMailServers ? checked.replacingOldMailServers() : checked
        unfinishedValues = unfinished
        appliedSelectors = Self.unique(existingSelectors + DKIMLookup.selectors(in: plan.records + pasted))
        signatureCheck = nil
        signatureTask?.cancel()
        isCheckingSignature = false
        let domain = self.domain
        let dmarcReportEmail = self.dmarcReportEmail
        inFlight?.cancel()
        inFlight = Task { @MainActor [weak self] in
            await self?.runApply(plan: fullPlan, domain: domain, dmarcReportEmail: dmarcReportEmail)
        }
    }

    /// Whether the owner can get the Zoho signature key from Zoho instead of pasting it: only
    /// while Anglesite's Zoho proxy is deployed, and only while the plan still asks for the key.
    var canGetKeyFromZoho: Bool {
        guard zoho != nil, let plan = reviewPlan, plan.provider == .zohoMail else { return false }
        return plan.providerValues.contains { $0.isSignature }
    }

    /// Signs in to Zoho when needed, then gets the domain's DKIM key (or has Zoho make one) and
    /// fills in the key and its selector.
    func getKeyFromZoho() {
        guard let zoho, canGetKeyFromZoho else { return }
        switch zohoKeyStep {
        case .connecting, .approve, .fetching: return
        default: break
        }
        let domain = self.domain
        zohoTask?.cancel()
        zohoTask = Task { @MainActor [weak self] in
            await self?.runGetKeyFromZoho(zoho, domain: domain)
        }
    }

    /// Stops a Zoho sign-in or key fetch, so the owner can paste the key instead.
    func cancelZoho() {
        zohoTask?.cancel()
        zohoKeyStep = .idle
    }

    /// After apply, when Zoho refused the stored sign-in: signs in again, then asks Zoho to
    /// check the key and sign with it.
    func signInToZohoAndFinish() {
        guard let zoho, zohoFinish == .failure(.signInNeeded) else { return }
        zohoTask?.cancel()
        zohoTask = Task { @MainActor [weak self] in
            guard let self, await self.signIn(zoho) else { return }
            self.zohoKeyStep = .idle
            await self.finishZohoKey(afterFreshSignIn: true)
        }
    }

    /// Asks public DNS whether the signature records answer yet. New records can take a few
    /// hours to reach every resolver, so the result step offers this again.
    func checkSignature() {
        guard case .result = step, !appliedSelectors.isEmpty, !isCheckingSignature else { return }
        isCheckingSignature = true
        let selectors = appliedSelectors
        let domain = self.domain
        let lookup = dkimLookup
        signatureTask = Task { @MainActor [weak self] in
            let answer = await lookup.check(selectors: selectors, domain: domain)
            guard !Task.isCancelled, let self else { return }
            self.signatureCheck = answer
            self.isCheckingSignature = false
            if answer == .found { await self.finishZohoKey() }
        }
    }

    /// Stops work still running when the sheet closes.
    func cancel() {
        inFlight?.cancel()
        signatureTask?.cancel()
        zohoTask?.cancel()
    }

    private static func unique(_ selectors: [String]) -> [String] {
        var seen = Set<String>()
        return selectors.filter { seen.insert($0).inserted }
    }

    // MARK: - Private

    private func runBuildPlan(provider: EmailSetupPlanner.Provider, domain: String, dmarcReportEmail: String) async {
        step = .buildingPlan
        let basePlan = EmailSetupPlanner.dnsPlan(for: provider, domain: domain, dmarcReportEmail: dmarcReportEmail)
        // The merge and the removal of the old SPF record both depend on this listing. Without it
        // the plan would add a second SPF record (#2422), so stop here and let the owner try again.
        guard case .success(let existing) = await ops.listRecords(domain: domain) else {
            couldNotReadDomain = true
            step = .details
            return
        }
        let reconciled = EmailSetupPlanner.reconcilingExistingSPF(in: basePlan, existing: existing, domain: domain)
        // A second run (to paste a value the owner didn't have the first time) adds only what's new.
        // This also names the old SPF record the merged one replaces (#2422).
        let plan = EmailSetupPlanner.removingExisting(existing, from: reconciled, domain: domain)
        existingRecords = existing
        let present = reconciled.records.filter { !plan.records.contains($0) }
        let setValues = reconciled.providerValues.filter { !plan.providerValues.contains($0) }
        existingSelectors = DKIMLookup.selectors(in: present) + setValues.compactMap(\.selector)
        removeOldMailServers = true
        step = .review(plan: plan, spfWasMerged: reconciled != basePlan)
    }

    private func runGetKeyFromZoho(_ zoho: ZohoEmailSetup, domain: String) async {
        var signedInNow = false
        if !zoho.isSignedIn {
            guard await signIn(zoho) else { return }
            signedInNow = true
        }
        zohoKeyStep = .fetching
        var result = await zoho.provisioner.signatureKey(domain: domain)
        guard !Task.isCancelled else { return }
        if case .failure(.signInNeeded) = result, !signedInNow {
            // Zoho refused the stored sign-in (now cleared): sign in once more. A fresh sign-in
            // that Zoho refuses is not retried, so the owner never approves twice for nothing.
            guard await signIn(zoho) else { return }
            signedInNow = true
            zohoKeyStep = .fetching
            result = await zoho.provisioner.signatureKey(domain: domain)
            guard !Task.isCancelled else { return }
        }
        switch result {
        case .success(let key):
            if let value = reviewPlan?.providerValues.first(where: \.isSignature) {
                providerInputs[value.id] = key.publicKey
            }
            selectorInput = key.selector
            zohoKeySelector = key.selector
            zohoKeyStep = .filled
        case .failure(.signInNeeded):
            zohoKeyStep = .failed(.notAllowed)
        case .failure(let failure):
            zohoKeyStep = .failed(failure)
        }
    }

    /// Runs the device sign-in, showing the code while Zoho waits. `false` when it failed (the
    /// step says why) or was cancelled.
    private func signIn(_ zoho: ZohoEmailSetup) async -> Bool {
        zohoKeyStep = .connecting
        let code = await zoho.requestCode()
        guard !Task.isCancelled else { return false }
        guard case .success(let authorization) = code else {
            if case .failure(let failure) = code { zohoKeyStep = .failed(failure) }
            return false
        }
        zohoKeyStep = .approve(authorization)
        let signedIn = await zoho.completeSignIn(authorization)
        guard !Task.isCancelled else { return false }
        if case .failure(let failure) = signedIn {
            zohoKeyStep = .failed(failure)
            return false
        }
        return true
    }

    /// For a key from Zoho, once its record answers: asks Zoho to check it and sign with it.
    private func finishZohoKey(afterFreshSignIn: Bool = false) async {
        guard let zoho, let selector = zohoKeySelector, zohoFinish != .success(true),
              appliedSelectors.contains(where: { $0.caseInsensitiveCompare(selector) == .orderedSame })
        else { return }
        let result = await zoho.provisioner.finish(domain: domain, selector: selector)
        guard !Task.isCancelled else { return }
        zohoFinish = afterFreshSignIn && result == .failure(.signInNeeded) ? .failure(.notAllowed) : result
    }

    private func runApply(plan: EmailSetupPlanner.DNSPlan, domain: String, dmarcReportEmail: String) async {
        step = .applying
        let executor = EmailSetupExecutor(ops: ops)
        let result = await executor.apply(
            plan: plan, domain: domain, dmarcReportEmail: dmarcReportEmail, sourceDirectory: sourceDirectory)
        step = .result(result)
        checkSignature()
    }
}
