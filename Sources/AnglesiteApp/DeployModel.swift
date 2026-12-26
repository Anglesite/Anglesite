import SwiftUI
import AnglesiteCore

/// SwiftUI-facing wrapper around `DeployCommand`. Drives one deploy at a time and exposes the
/// live log stream, the terminal `Phase`, and the two presentation flags the views consume.
///
/// Subscribes to `LogCenter` for the deploy's lifetime, filtering by source so the drawer only
/// shows deploy / build output (not unrelated Astro or MCP traffic). Subscription is dropped
/// once the deploy resolves — the drawer keeps the captured `logLines` so the user can read and
/// copy them after dismissal becomes available.
@MainActor
@Observable
final class DeployModel {
    /// Resolves the local-container capability at the moment a deploy actually runs — including
    /// a token-prompt/rename retry — rather than once at dispatch time, so a retry queries the
    /// runtime's current state (via `SiteRuntime.containerCapability`, #823) instead of replaying
    /// a snapshot that may be stale by the time the user finishes the token/rename prompt. Mirrors
    /// `ACPAssistant.ContainerControlProvider` / `SiteAssistantSessionFactory.ContainerControlProvider`.
    typealias ContainerControlProvider = @Sendable () async -> (siteID: String, control: any LocalContainerControl)?

    enum Phase: Equatable {
        case idle
        case running(siteID: String, since: Date)
        case succeeded(url: URL, duration: TimeInterval)
        case failed(reason: String, exitCode: Int32?)
        case blocked(failures: [PreDeployCheck.ScanFailure], warnings: [PreDeployCheck.ScanWarning])
        case workerNameConflict(name: String)
        case domainConfigDrift(findings: [DomainConfigAudit.Finding])
        /// The owner stopped the publish while the site was being built or checked (#2315).
        /// Nothing went public; the drawer says so, and no completion notice is posted.
        case canceled
    }

    private(set) var phase: Phase = .idle
    /// True while the running publish is one the owner started and can still stop (#2315): bound
    /// to a `PublishCancellation` gate that hasn't committed to the upload yet. Cleared the moment
    /// the gate commits (its `onCommit`), not when the upload milestone arrives, which can follow
    /// a network round trip (#2322 review). Background publishes are never cancellable.
    private(set) var runIsCancellable = false
    /// True when the owner pressed Stop Publishing just after the upload started, so the press
    /// couldn't take effect. The drawer says so instead of silently ignoring the press.
    private(set) var stopCameTooLate = false
    /// True once the owner has pressed Cancel and it took effect, until the run ends — drives the
    /// drawer's "Stopping…" state.
    private(set) var cancelRequested = false
    /// The gate of the running publish, if the owner asked for it. `DeployCommand` opens it when the build starts and
    /// commits it just before the upload; `cancelPublish()` succeeds only in between.
    @ObservationIgnored private var publishGate: PublishCancellation?
    /// Captured deploy + build log lines for the current/most-recent run.
    private(set) var logLines: [LogCenter.LogLine] = []
    /// The latest milestone label from the running deploy (drives `DeployDrawerView`'s header
    /// caption, below the title).
    private(set) var currentMilestone: String?
    /// The stable milestone-phase id (`OperationProgress.phase`, e.g. `"deploying"`) behind
    /// `currentMilestone`'s human-readable label — set alongside it at every milestone.
    /// Deliberately NOT cleared at every site `currentMilestone` is: two mid-`.running` resets
    /// (after the build/deploy phase, and after the last post-deploy milestone) clear only the
    /// label, not the phase, so `DeployPanelProgress.filledCount(...)` — which `DeployDrawerView`
    /// feeds this to — never regresses the phase-progress strip while a deploy is still running.
    private(set) var currentMilestonePhase: String?
    /// On-device summary of the most recent *failed* deploy, or nil if none/unavailable.
    private(set) var failureSummary: DeployFailureSummary?
    /// "Code changes not yet deployed" status for the deployed-source bundle (#799). Refreshed
    /// after every successful deploy; `nil` before any deploy has completed this session or when
    /// the check couldn't be performed. `.notConfigured` (no `sourceBundleBucket`) is the expected
    /// value for every site today — the drawer only renders a line for `.dirty`.
    private(set) var sourceBundleStatus: SourceBundleStatus?
    /// Outcome of attempting to attach this site's configured "Transfer an existing domain" host
    /// as a Workers Custom Domain (#1077), captured from the deploy's `onDomainAttach` observer.
    /// `nil` before any deploy has completed this session; only ever set on a `.succeeded` deploy.
    private(set) var domainAttachStatus: CustomDomainAttachCommand.Result?
    /// Outcome of applying the Markdown for Agents zone setting (#1247), captured from the
    /// deploy's `onMarkdownForAgents` observer. `nil` before any deploy has completed this
    /// session, or when the deploy never confirmed a custom domain (no zone to apply it to).
    private(set) var markdownForAgentsStatus: MarkdownForAgentsCommand.Result?
    /// Whether the most recent successful publish left Bluesky out because the owner must sign in
    /// there again (#1485). Bluesky ends each sign-in after about two weeks, and the site itself
    /// publishes normally, so without this only the Debug pane would say it.
    private(set) var skippedBluesky = false
    /// Whether the deploy currently in flight (or most recently completed) is this site's first
    /// successful publish — captured from `SiteSettings.workerDeployed` *before* the
    /// deploy pipeline runs (#1180), so it reflects the site's history going into this attempt,
    /// not the flag `DeployCommand` writes as a side effect of this same deploy succeeding.
    /// `DeployDrawerView` reads this on `.succeeded` to show the one-time "connect a domain?"
    /// nudge — it can structurally never be true again for a site after its first successful
    /// deploy, since that deploy is what sets `workerDeployed`.
    ///
    /// A background/automatic publish (`deployAutomatically`, `presentation: .background`) can
    /// also be a site's first successful deploy, and this flag flips correctly for it. But
    /// `drawerPresented` stays `false` for a background run, so the nudge never gets a chance to
    /// render — and since `wasFirstDeploy` can't be true again afterward, it's silently skipped
    /// forever for that site. Accepted, documented behavior: the permanent
    /// `Website ▸ Connect a Domain…` menu item remains the fallback.
    private(set) var wasFirstDeploy: Bool = false
    /// True while the failure summary is being generated (drives a spinner in the drawer).
    private(set) var summarizing: Bool = false
    /// This site's last successful publish, foreground or background (#2212). Loaded when the
    /// site opens (``loadLastPublished(configDirectory:)``) and updated by every successful
    /// deploy; the toolbar's publish status shows it.
    private(set) var lastPublished: SiteSettings.LastPublished?
    /// Whether this site has ever published (`SiteSettings.workerDeployed`), so a site published
    /// before ``lastPublished`` was recorded still shows as live (#2212).
    private(set) var hasPublishedBefore = false
    /// The last publish the safety check stopped, as recorded in the site's settings (#2490).
    /// Loaded when the site opens and updated by every block and success, so a window opened
    /// after the block (the owner closed the one that saw it) can still show the findings.
    private(set) var storedBlocked: SiteSettings.LastBlockedPublish?

    /// Bound to a custom slide-up drawer in `SiteWindow`. The view sets this back to false
    /// when the user clicks "Dismiss" (we never auto-close — users want to read the URL).
    var drawerPresented: Bool = false
    /// Bound to a `.sheet` in `SiteWindow` for the `.blocked` outcome. The sheet has no
    /// override button — per CLAUDE.md, the app cannot bypass plugin security hooks.
    var blockedPresented: Bool = false
    /// Bound to a `.sheet` in `SiteWindow` for the first-deploy "paste your Cloudflare token"
    /// flow. Set when `deploy(...)` is invoked without a token in either the env or the
    /// Keychain; cleared when the user saves a token (which then retries the deploy) or cancels.
    var tokenPromptPresented: Bool = false
    /// Bound to a `.sheet` in `SiteWindow` for the first-publish license gate (#999). Set when
    /// `deploy(...)` is invoked and the site's `licensing.json` has never recorded an explicit
    /// license choice. Reuses `pendingDeploy` to park and retry, same as the token-prompt flow.
    /// Wired with `.interactiveDismissDisabled()` in `SiteWindow`: the design is a hard block, so
    /// Esc or a swipe must not bypass it. Backing out is a deliberate button press —
    /// `cancelLicenseGate()` — which abandons this deploy attempt without recording a choice, so
    /// the gate simply fires again next time.
    var licenseGatePresented: Bool = false
    /// Set when saving the chosen policy fails (e.g. an unsafe custom license URL). Cleared on
    /// every fresh presentation and on a successful `confirmLicenseChoice(_:)`.
    private(set) var licenseGateError: OwnerFacingCopy.Failure?
    /// Bound to a `.sheet` in `SiteWindow`: the one-time question, the first time an EmDash site
    /// publishes, of whether the owner's Cloudflare account is on the Workers Paid plan (#2116),
    /// which decides whether the site's Worker caches its articles. Raised before the deploy
    /// starts, when `EmDashDeployTarget.needsWorkersPlanAnswer` says the site hasn't answered;
    /// parks in `pendingDeploy` and resumes on an answer, like the license gate. A background
    /// publish never asks: the cache stays off until the owner answers here.
    var workersPlanQuestionPresented: Bool = false
    /// Set when saving the answer fails. Cleared on every fresh presentation and on a saved answer.
    private(set) var workersPlanQuestionError: OwnerFacingCopy.Failure?
    /// Bound to a `.sheet` in `SiteWindow` for the `.workerNameConflict` outcome — the Worker
    /// name is already taken on the connected Cloudflare account and this is the site's first
    /// deploy. Reuses `pendingDeploy` (below) to park and retry, same as the token-prompt flow.
    var workerNameConflictPresented: Bool = false
    /// Set when a rename attempt itself fails (invalid name, or no parked deploy). Cleared on
    /// every fresh presentation and on a successful rename-and-retry.
    private(set) var workerNameConflictError: OwnerFacingCopy.Failure?
    /// Bound to a `.sheet` in `SiteWindow` that asks whether the Worker with the site's name is this
    /// site (#2685). Raised for the `.workerNameConflict` outcome in place of the automatic rename,
    /// when it can be. Reuses `pendingDeploy` to park and retry.
    var workerTakeoverPresented: Bool = false
    /// What ``workerTakeoverPresented`` asks. `nil` outside that flow.
    private(set) var workerTakeover: WorkerTakeoverQuestion?
    /// Set when an answer can't be used. Cleared on every fresh presentation.
    private(set) var workerTakeoverError: OwnerFacingCopy.Failure?

    enum WorkerTakeoverQuestion: Equatable {
        case offer(WorkerTakeoverOffer)
        /// The Worker `name` couldn't be read, so another name could leave this site's data behind.
        case unreadable(name: String)

        var workerName: String {
            switch self {
            case .offer(let offer): offer.worker.name
            case .unreadable(let name): name
            }
        }
    }
    /// The name Anglesite picked for the owner after a first-publish name clash (#2291), shown
    /// with the published result so a changed address isn't a surprise. Cleared when the next
    /// owner-started publish begins, or when the rename chain ends without publishing.
    private(set) var automaticallyRenamedTo: String?
    /// The automatic-rename chain's original (taken) name and every name that clashed so far.
    private var automaticRenameBase: String?
    private var automaticRenameTried: Set<String> = []
    /// Clashes after which the app stops picking names and asks with the sheet.
    private static let maxAutomaticRenames = 5
    /// Whether a foreground name clash picks a free name by itself (#2291). Always on in the app;
    /// tests of the fallback sheet turn it off.
    private let automaticWorkerRename: Bool
    /// Bound to a `.sheet` in `SiteWindow` for the ActivityPub handle-rename confirmation (#1239)
    /// — the resolved handle differs from the last-deployed baseline and the actor has already
    /// federated. Reuses `pendingDeploy` to park and retry, same as the other confirmation
    /// flows; unlike them, `runDeploy` reuses the generic `.failed` `Phase` rather than a
    /// dedicated one (see `runDeploy`'s own comment on this check for why).
    var activityPubHandleRenameConfirmationPresented: Bool = false
    /// The handle change awaiting confirmation on ``activityPubHandleRenameConfirmationPresented``
    /// — `nil` outside that flow.
    private(set) var activityPubHandleRenameChange: (from: String, to: String)?
    /// Bound to a `.sheet` in `SiteWindow` for a `.conflict` domain-attach outcome (#1077) — the
    /// transfer domain is already attached to a *different* Worker. Dismiss-only; doesn't block
    /// the drawer or further deploys, since the upload already succeeded by the time this runs.
    var domainConflictPresented: Bool = false
    /// Bound to a `.sheet` in `SiteWindow` for the `.domainConfigDrift` outcome (#1173) — the
    /// site's declared `anglesite.json` domain has drifted from its live Cloudflare state.
    /// Dismiss-only, like `blockedPresented`: remediation happens in the Domain Config Audit
    /// sheet (#1171), not here, so there's no `pendingDeploy` retry to park.
    var domainConfigDriftPresented: Bool = false

    /// Progress of the Cloudflare sign-in, consumed by `CloudflareOAuthSignInView`'s status line
    /// and button-enabled logic. The credential is only persisted once verification reaches
    /// `.connected`; a `.failed` state keeps the sheet open and leaves storage untouched. Shared
    /// with `BuyDomainModel` (`CloudflareTokenVerification.swift`) since the case shape is identical.
    private(set) var tokenVerification: CloudflareTokenVerification = .idle
    /// Advisory shown under the sign-in spinner once a pending Cloudflare sign-in has been silent
    /// too long (#1951). `nil` whenever no sign-in is pending or it reported back in time.
    /// Consumed by `CloudflareOAuthSignInView`; owned by the shared `CloudflareSignInAttempt` (#2308).
    var signInHint: String? { signInAttempt.hint }
    /// The owner line when Cloudflare sign-in can't open (#2292); shared with every sign-in flow.
    nonisolated static var signInDidNotOpenMessage: String { CloudflareSignInAttempt.signInDidNotOpenMessage }
    /// The owner line when Cloudflare answers the sign-in with an OAuth error (#2292).
    nonisolated static var signInRefusedMessage: String { CloudflareSignInAttempt.signInRefusedMessage }
    /// The owner line for any other sign-in failure (#2292).
    nonisolated static var signInFailedMessage: String { CloudflareSignInAttempt.signInFailedMessage }
    /// The in-flight `signInWithCloudflare()` started by `beginSignInWithCloudflare()`, so
    /// `cancelTokenPrompt()` can cancel it — which cancels the presenter and, through it, the
    /// `ASWebAuthenticationSession` (#1951). Exposed read-only so tests can await its completion.
    @ObservationIgnored private(set) var signInTask: Task<Void, Never>?

    /// Fires every time the deploy pipeline's preflight step resolves, with the
    /// `PreDeployCheck.Outcome` that was used to decide whether to continue.
    /// `SiteWindow` wires this to `HealthModel.ingestDeployOutcome` so the health
    /// badge updates whenever a deploy runs — including the .passed and warnings-only
    /// cases that don't surface through `phase`.
    var onScanComplete: ((PreDeployCheck.Outcome) -> Void)?

    /// Fires after a successful publish with every page's weight, for the toolbar's page-weight
    /// chip (#2170), when the site could be measured. The site id is delivered per run, like
    /// `onPhaseTransition`'s. Nothing is measured while this is `nil`.
    @ObservationIgnored var onPageWeights: ((_ siteID: String, _ weights: PageWeights) -> Void)?

    /// Fires after a successful publish with the site's links to other sites, for
    /// ``LinkArchiveModel`` (#2807), when the owner turned that option on. The site id is delivered
    /// per run, like `onPhaseTransition`'s.
    @ObservationIgnored var onOutboundLinks: ((_ siteID: String, _ links: OutboundLinks) -> Void)?

    /// Fires on every phase change — start and terminal alike — with the site id of the run the
    /// transition belongs to. The id is delivered per-run (not captured at wiring time) so a
    /// window replayed onto a different site can't mis-attribute a still-in-flight deploy's
    /// outcome. `SiteWindowModel` wires this to the completion notifier and Dock progress
    /// (#526); the model stays UserNotifications- and AppKit-free.
    @ObservationIgnored var onPhaseTransition: ((_ siteID: String, _ phase: Phase) -> Void)?
    /// Fires when the owner starts a publish (Publish Site, or a test that publishes) and it begins
    /// to run, not when it parks behind a sign-in or license sheet. The site window resumes
    /// background publishing here, after a Stop Publishing paused it (#2315).
    @ObservationIgnored var onOwnerStartedPublish: (() -> Void)?
    /// Fires (on the main actor) for each structured milestone of the identified run, after
    /// `currentMilestone` updates. Drives the determinate Dock-tile progress bar (#526).
    @ObservationIgnored var onMilestone: ((_ siteID: String, _ progress: OperationProgress) -> Void)?

    private let command: DeployCommand
    private let webmentionCommand: WebmentionSendCommand
    private let standardSitePublishCommand: StandardSitePublishCommand
    private let standardSiteGraphPublishCommand: StandardSiteGraphPublishCommand
    private let posseCommand: POSSESyndicationCommand
    private let websubPing: WebSubPublishPing
    private let activityPubOutboxBackfill: ActivityPubOutboxBackfill
    private let logCenter: LogCenter
    private let keychain: any SecretStore
    private let onboarding: TokenOnboarding
    /// The Cloudflare sign-in, with its timeout and stall hint — shared with every other flow
    /// that signs in (#2308).
    private let signInAttempt: CloudflareSignInAttempt
    private let summarizer: any DeployFailureSummarizing
    private let contentGraph: SiteContentGraph
    /// Returns the current `@dwk/workers` catalog. Defaults to `{ [] }` (no network, no active
    /// settings-activated workers ever computed) so existing tests that don't inject one keep
    /// deploying exactly as before — production wiring (`SiteWindowModel`) passes a real
    /// `WorkerCatalogFetcher.production().catalog` (pinned + digest-verified, #1961).
    private let workerCatalog: @Sendable () async -> [WorkerDescriptor]
    /// Bumped at the start of every `runDeploy`. The async failure-summarization captures the
    /// value at dispatch and only writes its result back if it still matches — so a summary from
    /// a superseded deploy can't stomp the current deploy's state, even though
    /// `generateStructured` doesn't honour cooperative cancellation.
    private var summarizationGeneration: UInt = 0
    private let suddenTerminationController: SuddenTerminationController
    private let tokenAvailabilityOverride: (() -> Bool)?
    /// Site to retry once the user takes the action a parked deploy is waiting on — either
    /// signing in to Cloudflare via OAuth (`signInWithCloudflare`) or renaming a taken Worker name
    /// (`renameWorkerAndRetry`). `nil` outside both prompt flows. Carries the container control
    /// (if any) so the parked-then-retried deploy uses the same executor as the original dispatch.
    private var pendingDeploy: (
        siteID: String,
        siteDirectory: URL,
        configDirectory: URL,
        currentRoutes: [String],
        containerControlProvider: ContainerControlProvider,
        siteName: String?
    )?

    private enum Presentation: Equatable {
        case foreground
        case background
    }

    init(
        command: DeployCommand = DeployCommand(),
        webmentionCommand: WebmentionSendCommand = WebmentionSendCommand(),
        standardSitePublishCommand: StandardSitePublishCommand = StandardSitePublishCommand(),
        standardSiteGraphPublishCommand: StandardSiteGraphPublishCommand = StandardSiteGraphPublishCommand(),
        posseCommand: POSSESyndicationCommand = POSSESyndicationCommand(),
        websubPing: WebSubPublishPing = WebSubPublishPing(),
        activityPubOutboxBackfill: ActivityPubOutboxBackfill = ActivityPubOutboxBackfill(),
        logCenter: LogCenter = .shared,
        keychain: any SecretStore = KeychainStore(),
        verifier: TokenVerifying = CloudflareAPITokenVerifier(),
        oauthSignIn: CloudflareOAuthSignIn = CloudflareOAuthSignIn(
            client: CloudflareOAuthClient(scope: AnglesiteTokenTemplate.oauthScope),
            present: CloudflareOAuthSignIn.defaultPresenter),
        signInTimeout: Duration = .seconds(600),
        signInStallHintDelay: Duration = .seconds(20),
        summarizer: any DeployFailureSummarizing = DeploySummarizerFactory.makeDefault(),
        suddenTerminationController: SuddenTerminationController = .shared,
        tokenAvailabilityOverride: (() -> Bool)? = nil,
        contentGraph: SiteContentGraph = SiteContentGraph(),
        workerCatalog: @escaping @Sendable () async -> [WorkerDescriptor] = { [] },
        automaticWorkerRename: Bool = true
    ) {
        self.command = command
        self.webmentionCommand = webmentionCommand
        self.standardSitePublishCommand = standardSitePublishCommand
        self.standardSiteGraphPublishCommand = standardSiteGraphPublishCommand
        self.posseCommand = posseCommand
        self.websubPing = websubPing
        self.activityPubOutboxBackfill = activityPubOutboxBackfill
        self.logCenter = logCenter
        self.keychain = keychain
        self.onboarding = TokenOnboarding(verifier: verifier)
        self.signInAttempt = CloudflareSignInAttempt(
            oauthSignIn: oauthSignIn, logCenter: logCenter,
            timeout: signInTimeout, stallHintDelay: signInStallHintDelay)
        self.summarizer = summarizer
        self.suddenTerminationController = suddenTerminationController
        self.tokenAvailabilityOverride = tokenAvailabilityOverride
        self.contentGraph = contentGraph
        self.workerCatalog = workerCatalog
        self.automaticWorkerRename = automaticWorkerRename
    }

    var isRunning: Bool { isPublishRunning || isGoingBack || isSharingDraft }

    private var isPublishRunning: Bool {
        if case .running = phase { return true }
        return false
    }

    /// True while a publish or a go-back changes what visitors see. Sharing a draft doesn't, so the
    /// publish status doesn't show it.
    var isChangingLiveSite: Bool { isRunning && !isSharingDraft }

    /// True while the site goes back to an earlier published version (#2213). Counts as running,
    /// so a background or manual publish waits rather than racing it.
    private(set) var isGoingBack = false

    /// True while a draft of the site is built and uploaded (#2781). Counts as running, because it
    /// builds in the container that a publish uses.
    private(set) var isSharingDraft = false

    /// True while a foreground sheet is presented and awaiting the user's response to a prior
    /// deploy's outcome — a worker-name-conflict rename or the no-override security-block modal.
    /// `phase` leaves `.running` as soon as one of these is presented, so `isRunning` alone doesn't
    /// guard against a second deploy starting concurrently: `runDeploy` unconditionally resets
    /// `blockedPresented` to `false` at the very start of every run (foreground or background), and
    /// every terminal case in its result switch unconditionally writes
    /// `workerNameConflictPresented` for *its own* outcome — so a second run's start or resolution
    /// would silently clobber a foreground sheet the user is still looking at (#1076). Most
    /// visibly, `deployAutomatically`'s invisible publish queue (#357) firing moments after a
    /// manual deploy parks on one of these dismisses it before the user can act, since the
    /// background run's own reset/outcome always presents as `false`.
    private var awaitingUserAction: Bool {
        workerNameConflictPresented || workerTakeoverPresented || blockedPresented || domainConfigDriftPresented
            || activityPubHandleRenameConfirmationPresented
            // #2291: an automatic Worker rename answers the name clash for the owner. Between the
            // clash and the retried publish no sheet is up and `phase` isn't `.running`, so without
            // this a go-back or background publish could start, and the retry would then replace it.
            || automaticRenameBase != nil
    }

    /// True while the owner's answer on a sheet would start a publish. `isRunning` is `false` then,
    /// so a site check from outside the window asks this too (#2616). Reads the sheets rather than
    /// `pendingDeploy`, which a background publish can leave set with nothing on screen.
    var isWaitingForAnswerToPublish: Bool {
        tokenPromptPresented || licenseGatePresented || workersPlanQuestionPresented
            || workerNameConflictPresented || workerTakeoverPresented
            || activityPubHandleRenameConfirmationPresented
            || automaticRenameBase != nil
    }

    /// Why calling `deploy(...)` right now would *not* run a deploy through to a terminal phase —
    /// `nil` when it would. Each case below is one of `deploy(...)`'s own silent early returns (or,
    /// for `awaitingUserAction`, a prompt already on screen that a second run would clobber): the
    /// call no-ops or parks in `pendingDeploy` behind a sheet, leaving `phase` where it was.
    ///
    /// Most callers don't need this — Deploy is a button in the window, so parking behind the
    /// token/license sheet *is* the flow. It exists for callers that show their own "starting…"
    /// state keyed off `phase` and would otherwise wait forever for a transition that never comes,
    /// and whose own sheet is what blocks the parked prompt from presenting (`ExperimentStatsModel`,
    /// #1518). The returned text is owner-facing.
    func deployUnavailableReason(siteDirectory: URL) -> String? {
        if isRunning || awaitingUserAction {
            return "Your site is already publishing. Wait for that to finish, then try again."
        }
        if !hasUsableToken() {
            return "Anglesite needs your Cloudflare sign-in before it can publish. Close this and choose Publish to sign in, then start your test."
        }
        if !hasChosenLicense(siteDirectory: siteDirectory) {
            return "Choose how visitors may reuse your content first. Close this and choose Publish to pick a license, then start your test."
        }
        let configDirectory = AnglesitePackage(url: siteDirectory.deletingLastPathComponent()).configURL
        if EmDashDeployTarget.needsWorkersPlanAnswer(sourceDirectory: siteDirectory, configDirectory: configDirectory) {
            return "Tell Anglesite which Cloudflare plan your account is on first. Close this and choose Publish to answer, then start your test."
        }
        return nil
    }

    /// Renders the captured log lines as plain text for the "Copy Log" affordance on failure.
    var logText: String {
        logLines.map(\.text).joined(separator: "\n")
    }

    /// Kicks off a deploy. No-op if one is already running.
    ///
    /// `containerControlProvider` is invoked inside `runDeploy` at the moment the deploy actually
    /// runs (#823): when it resolves non-nil the deploy runs inside the already-started container
    /// via `ContainerDeployExecutor`; otherwise the default executor reports that the container
    /// runtime is required. The provider itself — not a resolved snapshot — is threaded through
    /// the pending-deploy flow, so a token-prompt retry re-resolves against the runtime's current
    /// state instead of an executor built from a possibly-stale earlier snapshot.
    ///
    /// First checks whether a Cloudflare token is available (env > OAuth > legacy Keychain). If
    /// none has one, the token-prompt sheet is presented and the deploy is parked until the user
    /// signs in via `signInWithCloudflare()` — at which point the parked site is dispatched
    /// without the user having to click Deploy again.
    func deploy(
        siteID: String,
        siteDirectory: URL,
        configDirectory: URL,
        currentRoutes: [String],
        containerControlProvider: @escaping ContainerControlProvider = { nil },
        siteName: String? = nil
    ) {
        guard !isRunning else { return }
        if automaticRenameBase == nil { automaticallyRenamedTo = nil }
        if !hasUsableToken() {
            pendingDeploy = (siteID, siteDirectory, configDirectory, currentRoutes, containerControlProvider, siteName)
            tokenVerification = .idle
            tokenPromptPresented = true
            return
        }
        if !hasChosenLicense(siteDirectory: siteDirectory) {
            pendingDeploy = (siteID, siteDirectory, configDirectory, currentRoutes, containerControlProvider, siteName)
            licenseGateError = nil
            licenseGatePresented = true
            return
        }
        if EmDashDeployTarget.needsWorkersPlanAnswer(sourceDirectory: siteDirectory, configDirectory: configDirectory) {
            pendingDeploy = (siteID, siteDirectory, configDirectory, currentRoutes, containerControlProvider, siteName)
            workersPlanQuestionError = nil
            workersPlanQuestionPresented = true
            return
        }
        // Flip `phase` synchronously, before scheduling the Task, so a second `deploy()` call
        // on the same actor hop (e.g. a rapid re-invocation before this Task starts running)
        // sees `isRunning == true` and bails via the guard above instead of racing runDeploy.
        phase = .running(siteID: siteID, since: Date())
        onOwnerStartedPublish?()
        let suddenTerminationLease = suddenTerminationController.acquire()
        // #2315: the owner can stop a publish they started, between the build starting and the
        // upload starting. The gate travels to `DeployCommand` as a task-local.
        let gate = makePublishGate()
        publishGate = gate
        let run = Task { @MainActor [weak self, suddenTerminationLease] in
            await PublishCancellation.$current.withValue(gate) {
                _ = await self?.runDeploy(
                    siteID: siteID, siteDirectory: siteDirectory,
                    configDirectory: configDirectory, currentRoutes: currentRoutes,
                    containerControlProvider: containerControlProvider,
                    suddenTerminationLease: suddenTerminationLease,
                    presentation: .foreground,
                    siteName: siteName)
            }
        }
        gate.onCancel { run.cancel() }
    }

    /// Runs the same ordered publish pipeline without presenting foreground drawers, token sheets,
    /// or the security-block modal. The durable invisible-publish queue uses the returned result to
    /// decide whether its pending marker may be cleared. Terminal transitions still fire, so
    /// completion and security-block notifications use the normal app notification path.
    ///
    /// `isOtherWorkRunning` says whether something else builds in the same container. It's asked
    /// again right before the publish starts.
    ///
    /// Also never raises the Keychain's own authorization dialog: the credential presence check
    /// runs through the store's `withoutUserInteraction` face, deferring instead when a stored
    /// credential would need the user's OK to read (#1717).
    func deployAutomatically(
        siteID: String,
        siteDirectory: URL,
        configDirectory: URL,
        currentRoutes: [String],
        containerControlProvider: @escaping ContainerControlProvider,
        isOtherWorkRunning: @escaping @MainActor () -> Bool = { false },
        siteName: String? = nil
    ) async -> InvisiblePublishQueue.Result {
        // No gate: Cancel is for a publish the owner asked for. Bound to `nil` because a task that
        // starts as another publish ends inherits that publish's gate.
        let outcome = await PublishCancellation.$current.withValue(nil) {
            await self.deployUnattended(
                siteID: siteID, siteDirectory: siteDirectory, configDirectory: configDirectory,
                currentRoutes: currentRoutes, containerControlProvider: containerControlProvider,
                isOtherWorkRunning: isOtherWorkRunning,
                siteName: siteName, publishOrigin: .edit, onProgress: nil)
        }
        let result: DeployCommand.Result
        switch outcome {
        case .notReady(let why):
            return .deferred(reason: why.queueReason)
        case .finished(let finished):
            result = finished
        }
        switch result {
        case .succeeded(let url, _):
            return .succeeded(url: url)
        case .blocked(let failures, _):
            return .blocked(failureCount: failures.count)
        case .workerNameConflict(let name):
            return .failed(reason: String(localized: "A site on your Cloudflare account already uses the name “\(name)”. Publish this site from Anglesite: it asks you when that can be this same site, and otherwise chooses a free name."))
        case .domainConfigDrift(let findings):
            return .failed(reason: String(localized: "Some of your address's settings on Cloudflare don't match what this site expects. Open the site in Anglesite to review them, then publish again."))
        case .failed(let reason, _):
            return .failed(reason: reason)
        }
    }

    /// Publishes because the owner asked outside the window: Siri, Shortcuts or AppleScript
    /// (#2616). Like ``deployAutomatically(siteID:siteDirectory:configDirectory:currentRoutes:containerControlProvider:siteName:)``
    /// it shows no sheet and no Keychain dialog, since no one may be at the window. It answers with
    /// the full result, in words for the owner, instead of trying again later.
    func deployOnRequest(
        siteID: String,
        siteDirectory: URL,
        configDirectory: URL,
        currentRoutes: [String],
        containerControlProvider: @escaping ContainerControlProvider,
        isOtherWorkRunning: @escaping @MainActor () -> Bool = { false },
        siteName: String? = nil,
        onProgress: ProgressHandler? = nil
    ) async -> DeployCommand.Result {
        // Publish Site asks this before the first publish of an EmDash site, so it can't be skipped.
        guard !EmDashDeployTarget.needsWorkersPlanAnswer(sourceDirectory: siteDirectory, configDirectory: configDirectory)
        else { return .failed(reason: NotReady.workersPlanUnanswered.ownerReason, exitCode: nil) }
        // Siri and Shortcuts cancel the task that waits here. The publish runs in its own task, so
        // that a Cancel stops it only where the drawer's Cancel would (#2315): never while hosting
        // is being set up, nor once the upload has started.
        let gate = makePublishGate()
        let publish = Task { @MainActor in
            await PublishCancellation.$current.withValue(gate) {
                let outcome = await self.deployUnattended(
                    siteID: siteID, siteDirectory: siteDirectory, configDirectory: configDirectory,
                    currentRoutes: currentRoutes, containerControlProvider: containerControlProvider,
                    isOtherWorkRunning: isOtherWorkRunning,
                    siteName: siteName, publishOrigin: .manual, onProgress: onProgress)
                return self.ownerAnswer(to: outcome, gate: gate)
            }
        }
        gate.onCancel { publish.cancel() }
        return await withTaskCancellationHandler {
            await publish.value
        } onCancel: {
            gate.requestCancelOnceAllowed()
        }
    }

    /// What ``deployOnRequest(siteID:siteDirectory:configDirectory:currentRoutes:containerControlProvider:siteName:onProgress:)``
    /// answers. Reads the run's own state, so call it before another run can start.
    private func ownerAnswer(to outcome: UnattendedOutcome, gate: PublishCancellation) -> DeployCommand.Result {
        switch outcome {
        case .notReady(let why):
            return .failed(reason: why.ownerReason, exitCode: nil)
        case .finished(let result):
            if gate.isCanceled { return .failed(reason: PublishCancellation.canceledReason, exitCode: nil) }
            // Publish Site asks this on a sheet. The next Publish Site asks it again.
            if activityPubHandleRenameChange != nil {
                return .failed(reason: Self.handleChangeQuestionReason, exitCode: nil)
            }
            // The address the drawer shows: the site's own domain once it's connected (#1077).
            if case .succeeded = result, case .succeeded(let url, let duration) = phase {
                return .succeeded(url: url, duration: duration)
            }
            return result
        }
    }

    nonisolated static let handleChangeQuestionReason =
        "Your Fediverse handle changed, and that disconnects the people who already follow you. Choose Publish Site in Anglesite to pick the handle to use."

    /// Why a publish that may not ask anything can't start now.
    enum NotReady {
        case operationRunning, promptWaiting, signInMissing, keychainNeedsPermission
        case licenseNotChosen, workersPlanUnanswered, runtimeNotReady

        /// For the invisible-publish queue, which tries again later.
        var queueReason: String {
            switch self {
            case .operationRunning: "another site operation is running"
            case .promptWaiting: "a deploy prompt is waiting for a response"
            case .signInMissing: "Cloudflare credentials are not configured"
            case .keychainNeedsPermission: "Anglesite needs your permission to read the Cloudflare sign-in from the keychain — choose Publish to grant it"
            case .licenseNotChosen: "a content license hasn't been chosen yet"
            case .workersPlanUnanswered: "the Cloudflare plan question hasn't been answered yet"
            case .runtimeNotReady: "the site runtime is not ready"
            }
        }

        /// For the owner, as Siri, Shortcuts and AppleScript say it (#2616). Not localized, like
        /// the rest of their text (`SiteOperations.dialog(forDeploy:)`).
        var ownerReason: String {
            switch self {
            case .operationRunning:
                "Anglesite is already working on this site. Wait for that to finish, then publish again."
            case .promptWaiting:
                "Anglesite is waiting for your answer about the last publish. Answer it in the site's window, then publish again."
            case .signInMissing:
                "Anglesite needs your Cloudflare sign-in. Choose Publish Site in Anglesite to sign in."
            case .keychainNeedsPermission:
                "Anglesite needs your permission to use your Cloudflare sign-in. Choose Publish Site in Anglesite to give it."
            case .licenseNotChosen:
                "Choose how visitors may reuse your content first. Choose Publish Site in Anglesite to do that."
            case .workersPlanUnanswered:
                "Tell Anglesite which Cloudflare plan your account is on first. Choose Publish Site in Anglesite to do that."
            case .runtimeNotReady:
                "The site's preview isn't running yet. Wait for it to appear in Anglesite, then publish again."
            }
        }
    }

    private enum UnattendedOutcome {
        case notReady(NotReady)
        case finished(DeployCommand.Result)
    }

    /// The publish behind ``deployAutomatically(siteID:siteDirectory:configDirectory:currentRoutes:containerControlProvider:siteName:)``
    /// and ``deployOnRequest(siteID:siteDirectory:configDirectory:currentRoutes:containerControlProvider:siteName:onProgress:)``:
    /// checks everything Publish Site would otherwise ask about, then runs without presenting anything.
    private func deployUnattended(
        siteID: String,
        siteDirectory: URL,
        configDirectory: URL,
        currentRoutes: [String],
        containerControlProvider: @escaping ContainerControlProvider,
        isOtherWorkRunning: @MainActor () -> Bool,
        siteName: String?,
        publishOrigin: PublishHistoryEntry.Origin,
        onProgress: ProgressHandler?
    ) async -> UnattendedOutcome {
        guard !isRunning else { return .notReady(.operationRunning) }
        guard !awaitingUserAction else { return .notReady(.promptWaiting) }
        // Non-interactive on purpose: the invisible-publish queue (#357) runs this after every
        // `Source/` edit, and a Keychain read that can raise the login-keychain authorization
        // dialog would turn each Duplicate/Delete/New Post into a system password prompt (#1717).
        // A credential the app isn't authorized to read silently is left for the user's next
        // Publish click, which reads interactively and may prompt — once, with "Always Allow".
        switch credentialAvailability(allowingUserInteraction: false) {
        case .available:
            break
        case .missing:
            return .notReady(.signInMissing)
        case .needsUserInteraction:
            await logCenter.append(
                source: "deploy:\(siteID)", stream: .stderr,
                text: "Background publish skipped: reading the Cloudflare sign-in from the keychain would need your permission. Choose Publish to grant it once.")
            return .notReady(.keychainNeedsPermission)
        }
        guard hasChosenLicense(siteDirectory: siteDirectory) else { return .notReady(.licenseNotChosen) }
        // Resolved once (there's no user-facing prompt gap on this background path to make a
        // second resolution meaningfully fresher) and reused both for the readiness guard and the
        // actual run, so the two can't disagree about whether a container is available.
        let resolvedContainerControl = await containerControlProvider()
        guard resolvedContainerControl != nil else { return .notReady(.runtimeNotReady) }
        // Again, since a publish, a backup or a site check may have started during the `await`s
        // since the caller looked. They all build in this container (#2616).
        guard !isRunning, !isOtherWorkRunning() else { return .notReady(.operationRunning) }

        phase = .running(siteID: siteID, since: Date.now)
        publishGate = PublishCancellation.current
        let lease = suddenTerminationController.acquire()
        return .finished(await runDeploy(
            siteID: siteID,
            siteDirectory: siteDirectory,
            configDirectory: configDirectory,
            currentRoutes: currentRoutes,
            containerControlProvider: { resolvedContainerControl },
            suddenTerminationLease: lease,
            presentation: .background,
            siteName: siteName,
            publishOrigin: publishOrigin,
            onProgress: onProgress
        ))
    }

    /// Puts the live site back to `entry` (#2213, design doc §3): a new version made from it,
    /// with today's secrets. Waits for a publish that's already running, since publishes are
    /// serialized. The live site changes; `Source/` doesn't. Pausing around it is the caller's
    /// job (§4).
    ///
    /// When Cloudflare no longer has that version, builds the site again from the commit it was
    /// published from (#2483), after `onRebuild`. That needs the site's container and nothing else
    /// building in it, as ``deployUnattended`` does. Returns `nil` once the version is live.
    func goBack(
        to entry: PublishHistoryEntry, siteID: String, siteDirectory: URL, configDirectory: URL, message: String,
        containerControlProvider: ContainerControlProvider, isOtherWorkRunning: @MainActor () -> Bool,
        onRebuild: @MainActor () -> Void
    ) async -> PublishGoBack.Failure? {
        let source = "deploy:\(siteID)"
        guard !isGoingBack else { return .failed }
        // A deploy parked on a prompt (a Worker rename, a handle change, domain drift)
        // would run when the owner answers it and replace the version gone back to (#1076).
        guard !awaitingUserAction else {
            await logCenter.append(source: source, stream: .stderr, text: "couldn't go back: a publish is waiting for an answer to its question")
            return .failed
        }
        isGoingBack = true
        defer { isGoingBack = false }
        // A background publish has no task to await (it runs inside the queue's own), so wait on
        // the phase, bounded well past any real publish.
        let deadline = ContinuousClock.now + .seconds(15 * 60)
        while isPublishRunning || isSharingDraft {
            guard ContinuousClock.now < deadline, !Task.isCancelled else {
                await logCenter.append(source: source, stream: .stderr, text: "couldn't go back: the publish already running didn't finish")
                return .failed
            }
            try? await Task.sleep(for: .milliseconds(500))
        }
        guard !awaitingUserAction else {
            await logCenter.append(source: source, stream: .stderr, text: "couldn't go back: a publish is waiting for an answer to its question")
            return .failed
        }
        guard let target = command.target(for: siteDirectory) as? CloudflareDeployTarget else {
            await logCenter.append(source: source, stream: .stderr, text: "couldn't go back: this site doesn't publish to Cloudflare")
            return .notRestorable
        }
        let token: String?
        do {
            token = try await target.tokenSource()
        } catch {
            await logCenter.append(source: source, stream: .stderr, text: "couldn't go back: reading the Cloudflare sign-in failed: \(error)")
            token = nil
        }
        guard let token else { return .signInNeeded }
        let accountID = await target.accountIDSource(token)
        let result = await PublishGoBack(logCenter: logCenter).goBack(.init(
            configDirectory: configDirectory, siteDirectory: siteDirectory, accountID: accountID, apiToken: token,
            entry: entry, message: message, logSource: source))
        guard case .failure(let failure) = result else { return nil }

        let rebuild = EarlierVersionRebuild(target: target, logCenter: logCenter)
        guard failure.isMissingFromCloudflare, let checkout = rebuild.checkout(for: entry, siteDirectory: siteDirectory)
        else { return failure }
        guard let container = await containerControlProvider(), !isOtherWorkRunning() else { return .rebuildNotReady }
        onRebuild()
        guard let wellKnownClaims = await publishedWellKnownClaims(configDirectory: configDirectory, source: source)
        else { return .rebuildFailed }
        let lease = suddenTerminationController.acquire()
        defer { lease.release() }
        let executor = ContainerDeployExecutor(
            control: container.control, siteID: container.siteID, configDirectory: configDirectory,
            logCenter: logCenter, workTree: .earlier(checkout))
        return await rebuild.run(
            .init(siteID: siteID, siteDirectory: siteDirectory, configDirectory: configDirectory, apiToken: token,
                  entry: entry, message: message, wellKnownClaims: wellKnownClaims),
            executor: executor)
    }

    /// The `/.well-known/` routes that the live Worker serves, or `nil`, with the reason in the log,
    /// when they can't be read.
    private func publishedWellKnownClaims(
        configDirectory: URL, source: String
    ) async -> [WorkerRouteClaims.OwnedClaim]? {
        do {
            return try DeployCoordinator.publishedWellKnownClaims(
                settings: try await SiteConfigStore(configDirectory: configDirectory).load(),
                catalog: await workerCatalog(), issuesEnabled: AppSettings.shared.tracksWorkerIssues)
        } catch {
            await logCenter.append(source: source, stream: .stderr, text: "couldn't read which routes the site's Worker serves: \(error)")
            return nil
        }
    }

    // MARK: - Share a Draft (#2781)

    /// Lists and deletes the drafts of the site at `siteDirectory`. A site that publishes somewhere
    /// else now can still have drafts from when it published to Cloudflare, and their links work until
    /// the owner deletes them.
    func draftSharing(for siteDirectory: URL) -> DraftSharing {
        let target = command.target(for: siteDirectory) as? CloudflareDeployTarget
        return DraftSharing(
            tokenSource: target?.tokenSource ?? CloudflareDeployTarget.keychainTokenSource, logCenter: logCenter)
    }

    /// Why the site at `siteDirectory` can't have a new draft, or `nil` when it can.
    func newDraftRefusal(for siteDirectory: URL) -> DraftSharing.Failure? {
        command.target(for: siteDirectory) is CloudflareDeployTarget ? nil : .notOnCloudflare
    }

    /// Builds the site and uploads it as a draft. The live site, its history and its settings stay as
    /// they are.
    ///
    /// It needs the site's container and nothing else building in it, as ``deployUnattended`` does.
    /// A publish that waits for the owner's answer comes first: the answer would start it while the
    /// draft builds.
    ///
    /// - Parameters:
    ///   - site: The site to share.
    ///   - containerControlProvider: The site's running container.
    ///   - isOtherWorkRunning: Whether something else builds in the same container.
    func shareDraft(
        of site: DraftSharing.Site, containerControlProvider: ContainerControlProvider,
        isOtherWorkRunning: @MainActor () -> Bool
    ) async -> Result<SharedDraft, DraftSharing.Failure> {
        if let refusal = newDraftRefusal(for: site.sourceDirectory) { return .failure(refusal) }
        guard let container = await containerControlProvider(),
              !isRunning, !awaitingUserAction, !isWaitingForAnswerToPublish, !isOtherWorkRunning()
        else { return .failure(.notReady) }
        isSharingDraft = true
        defer { isSharingDraft = false }
        guard let wellKnownClaims = await publishedWellKnownClaims(
            configDirectory: site.configDirectory, source: "deploy:\(site.id)")
        else { return .failure(.failed(detail: "couldn't read which routes the site's Worker serves")) }
        let lease = suddenTerminationController.acquire()
        defer { lease.release() }
        return await draftSharing(for: site.sourceDirectory).share(
            site, wellKnownClaims: wellKnownClaims,
            executor: ContainerDeployExecutor(
                control: container.control, siteID: container.siteID, configDirectory: site.configDirectory,
                logCenter: logCenter, workTree: .committed))
    }

    /// The drawer's Cancel (#2315). Takes effect only while the site is being built or checked:
    /// the gate refuses it before the build and once the upload has started, and then this is a
    /// no-op. On success the build or check process is stopped, and the run ends as `.canceled`.
    ///
    /// Returns whether the stop took effect. A press that loses the race with the upload hides
    /// the button at once and sets `stopCameTooLate`, so the drawer can say why nothing stopped.
    @discardableResult
    func cancelPublish() -> Bool {
        guard isRunning, let gate = publishGate else { return false }
        guard gate.requestCancel() else {
            // Lost the race with the upload: hide the button now and say why. (Before the build,
            // the drawer doesn't show the button, so a refusal there changes nothing.)
            if gate.state == .committed {
                runIsCancellable = false
                stopCameTooLate = true
            }
            return false
        }
        cancelRequested = true
        return true
    }

    /// The gate for one publish the owner asked for. `onCommit` fires inside `DeployCommand` as
    /// the upload begins; it hops to the main actor and stops offering Cancel for this run (a
    /// later run has its own gate).
    private func makePublishGate() -> PublishCancellation {
        PublishCancellation(onCommit: { [weak self] in
            Task { @MainActor [weak self] in self?.gateDidCommit() }
        })
    }

    /// The running publish's gate committed to the upload: Cancel no longer applies.
    private func gateDidCommit() {
        guard publishGate?.state == .committed else { return }
        runIsCancellable = false
    }

    /// Called by the sign-in sheet's "Sign in with Cloudflare" button: runs
    /// `signInWithCloudflare()` in a task the model owns, so the sheet's Cancel button
    /// (`cancelTokenPrompt()`) can cancel a sign-in that is still waiting on the system session
    /// (#1951). No-op while one is already in flight.
    func beginSignInWithCloudflare() {
        guard signInTask == nil else { return }
        signInTask = Task { @MainActor [weak self] in
            await self?.signInWithCloudflare()
            self?.signInTask = nil
        }
    }

    /// Runs the OAuth flow, verifies the resulting access token against Cloudflare exactly as a
    /// pasted token was verified — `TokenOnboarding` can't tell the two apart, since both are just
    /// Cloudflare API bearer tokens — then persists the full credential (access + refresh +
    /// expiry) and dispatches the parked deploy. The sheet's button goes through
    /// `beginSignInWithCloudflare()` so the attempt is cancellable; calling this directly (tests)
    /// still bounds the wait (`CloudflareSignInAttempt`).
    func signInWithCloudflare() async {
        guard let pending = pendingDeploy else {
            tokenVerification = .failed(message: "Nothing is waiting to publish — close this and click Publish Site again.")
            return
        }

        tokenVerification = .checking
        let signInResult: CloudflareOAuthSignIn.Result
        switch await signInAttempt.run(context: "Publish Site") {
        case .signedIn(let result):
            signInResult = result
        case .cancelled:
            // The sheet's Cancel button (`cancelTokenPrompt()`) has already reset the sheet; a
            // closed window or a decline on Cloudflare's page gets no error banner either.
            tokenVerification = .idle
            return
        case .failed(let message, let detail):
            tokenVerification = .failed(message: message, detail: detail)
            return
        }

        let outcome = await onboarding.run(
            token: signInResult.token.accessToken,
            siteDirectory: pending.siteDirectory,
            persist: { _ in
                try keychain.writeCloudflareOAuthCredential(CloudflareOAuthCredential(
                    accessToken: signInResult.token.accessToken,
                    refreshToken: signInResult.token.refreshToken,
                    expiresAt: signInResult.token.expiresIn.map { Date().addingTimeInterval(TimeInterval($0)) },
                    tokenEndpoint: signInResult.tokenEndpoint))
            },
            onConnected: { tokenVerification = .connected(accountName: $0.name) },
            delay: { try? await Task.sleep(for: .milliseconds(700)) },
            isCancelled: { Task.isCancelled || !tokenPromptPresented }
        )

        switch outcome {
        case .proceed:
            pendingDeploy = nil
            tokenPromptPresented = false
            tokenVerification = .idle
            deploy(
                siteID: pending.siteID, siteDirectory: pending.siteDirectory,
                configDirectory: pending.configDirectory, currentRoutes: pending.currentRoutes,
                containerControlProvider: pending.containerControlProvider, siteName: pending.siteName)
        case .stay(let message, let detail):
            tokenVerification = .failed(message: message, detail: detail)
        case .abort:
            tokenVerification = .idle
        }
    }

    func cancelTokenPrompt() {
        signInTask?.cancel()
        pendingDeploy = nil
        tokenPromptPresented = false
        tokenVerification = .idle
    }

    /// The licensing policy of the deploy currently parked on the license gate — `nil` when no
    /// deploy is parked. `LicenseGateSheetView` reads it on appear to seed its selection, so a
    /// license the site already records is re-affirmed by Continue rather than replaced by the
    /// sheet's own default. A missing or malformed `licensing.json` degrades to the empty policy,
    /// the same fail-safe `hasChosenLicense(siteDirectory:)` relies on.
    var pendingLicensingPolicy: LicensingPolicy? {
        guard let pending = pendingDeploy else { return nil }
        return (try? LicensingStore(sourceDirectory: pending.siteDirectory).load()) ?? LicensingPolicy()
    }

    /// Called by `LicenseGateSheetView`'s Continue button. Builds the policy from `license`
    /// (`nil` means "All rights reserved"), fills only unset AI-usage purposes via
    /// `LicenseCatalog.prefilled` (matching `ContentLicensingTab`'s own picker behavior, so this
    /// never clobbers a manual override made later), marks the choice made, and saves — then
    /// resumes the parked deploy. Owns its own `LicensingStore` directly rather than going
    /// through `PlistEditorModel`, so the gate works with no Settings window open.
    ///
    /// `async` only for the failure path's log write: the raw error is developer-facing (it can
    /// carry an unusable-URL payload), so the plain-language message goes to the sheet and the
    /// real error goes to the log — awaited before returning, exactly as the Cloudflare sign-in
    /// failure path does, so it can't be dropped by app termination.
    func confirmLicenseChoice(_ license: LicenseRef?) async {
        guard let pending = pendingDeploy else {
            licenseGateError = OwnerFacingCopy.failure(String(localized: "Nothing is waiting to publish — close this and click Publish Site again."))
            return
        }
        let store = LicensingStore(sourceDirectory: pending.siteDirectory)
        var policy = (try? store.load()) ?? LicensingPolicy()
        policy.defaultLicense = license
        policy.usage = LicenseCatalog.prefilled(policy.usage, for: license)
        policy.licenseChosen = true
        do {
            try store.save(policy)
        } catch let error as LicensingStore.ValidationError {
            // Mirrors `PlistEditorModel.saveLicensing()`'s treatment of the same error, so the
            // two paths that can write this policy say the same thing about a bad address.
            switch error {
            case .unsafeLicenseURL(let url):
                await logCenter.append(
                    source: "license-gate:\(pending.siteID)", stream: .stderr,
                    text: "Refused to save an unsafe license URL: \(error)")
                licenseGateError = OwnerFacingCopy.failure(String(localized: "\"\(url)\" isn't a usable license address. Use an https:// URL or a path on this site starting with /."))
            }
            return
        } catch {
            await logCenter.append(
                source: "license-gate:\(pending.siteID)", stream: .stderr,
                text: "Saving the content license failed: \(error)")
            licenseGateError = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save your license choice."),
                safe: String(localized: "Nothing was published."),
                next: String(localized: "Try again."),
                error: error)
            return
        }
        pendingDeploy = nil
        licenseGateError = nil
        licenseGatePresented = false
        deploy(
            siteID: pending.siteID, siteDirectory: pending.siteDirectory,
            configDirectory: pending.configDirectory, currentRoutes: pending.currentRoutes,
            containerControlProvider: pending.containerControlProvider, siteName: pending.siteName)
    }

    /// Called by the Workers plan question's answer buttons (#2116). Saves the answer, then
    /// resumes the parked deploy, which now writes the Worker's cache setting from it. The raw
    /// save error goes to the log and a plain sentence to the sheet, as `confirmLicenseChoice`
    /// does.
    func answerWorkersPlan(paid: Bool) async {
        guard let pending = pendingDeploy else {
            workersPlanQuestionError = OwnerFacingCopy.failure(String(localized: "Nothing is waiting to publish — close this and click Publish Site again."))
            return
        }
        do {
            try await EmDashDeployTarget.recordWorkersPlan(paid: paid, configDirectory: pending.configDirectory)
        } catch {
            await logCenter.append(
                source: "deploy:\(pending.siteID)", stream: .stderr,
                text: "Saving the Cloudflare plan answer failed: \(error)")
            workersPlanQuestionError = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save your answer."),
                safe: String(localized: "Nothing was published."),
                next: String(localized: "Try again."),
                error: error)
            return
        }
        pendingDeploy = nil
        workersPlanQuestionError = nil
        workersPlanQuestionPresented = false
        deploy(
            siteID: pending.siteID, siteDirectory: pending.siteDirectory,
            configDirectory: pending.configDirectory, currentRoutes: pending.currentRoutes,
            containerControlProvider: pending.containerControlProvider, siteName: pending.siteName)
    }

    /// The Workers plan question's Cancel button: abandons this publish without saving an answer,
    /// so the question comes back on the next Publish Site.
    func cancelWorkersPlanQuestion() {
        pendingDeploy = nil
        workersPlanQuestionPresented = false
        workersPlanQuestionError = nil
    }

    /// Applies a new Worker name to `.site-config` via `WorkerNameRename.apply` (#2291), then retries the parked deploy — which
    /// re-runs the collision check against the new name.
    ///
    /// Two callers: `runDeploy`'s `.workerNameConflict` case with `automatic: true`, which picks a
    /// free name for the owner without asking (#2291), and the fallback sheet's "Rename & Publish"
    /// button. The retry goes through `deploy`, so every target (static, social, EmDash) is built
    /// with the new name — renaming inside `authorize` instead would leave the social and EmDash
    /// targets holding the old, taken name they were created with.
    func renameWorkerAndRetry(_ newName: String, automatic: Bool = false) async {
        guard let pending = pendingDeploy else {
            // An automatic rename with nothing parked (cancelled in between) just ends the chain,
            // so `awaitingUserAction` doesn't stay true with no sheet to answer.
            if automatic { resetAutomaticRename(); return }
            workerNameConflictError = OwnerFacingCopy.failure(String(localized: "Nothing is waiting to publish — close this and click Publish Site again."))
            return
        }
        do {
            try WorkerNameRename.apply(newName: newName, siteDirectory: pending.siteDirectory)
        } catch WorkerNameRename.RenameError.invalidName {
            workerNameConflictError = OwnerFacingCopy.failure(String(localized: "Use only lowercase letters, numbers, hyphens, and underscores."))
            showConflictSheetAfterAutomaticRenameFailed(automatic)
            return
        } catch {
            workerNameConflictError = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't rename your site."),
                safe: String(localized: "Nothing was published."),
                next: String(localized: "Try again."),
                error: error)
            showConflictSheetAfterAutomaticRenameFailed(automatic)
            return
        }
        if automatic { automaticallyRenamedTo = newName }
        pendingDeploy = nil
        workerNameConflictError = nil
        // Deliberately NOT clearing `workerNameConflictPresented` here — the sheet stays open
        // (showing its current content) while the retried deploy runs. `runDeploy`'s `.succeeded`/
        // `.failed`/`.blocked` cases dismiss it once the outcome is known; its `.workerNameConflict`
        // case leaves it presented with the new taken name. Clearing it eagerly here, before the
        // retry even starts, would dismiss-then-re-present the sheet on a loop-back (the new name
        // is also taken) — a visible flash instead of the taken-name text updating in place.
        deploy(
            siteID: pending.siteID, siteDirectory: pending.siteDirectory,
            configDirectory: pending.configDirectory, currentRoutes: pending.currentRoutes,
            containerControlProvider: pending.containerControlProvider, siteName: pending.siteName)
    }

    /// Abandons *this* deploy attempt without recording a license choice — the gate's Cancel
    /// button, for a Deploy pressed by mistake. Nothing is saved, so the gate fires again on the
    /// next Deploy: publishing still can't happen without an explicit choice, exactly as the
    /// token-prompt and worker-name-conflict sheets have Cancel without weakening what they gate.
    func cancelLicenseGate() {
        pendingDeploy = nil
        licenseGatePresented = false
        licenseGateError = nil
    }

    /// An automatic rename that couldn't be written falls back to asking the owner, with the
    /// error already in `workerNameConflictError`.
    private func showConflictSheetAfterAutomaticRenameFailed(_ automatic: Bool) {
        guard automatic else { return }
        resetAutomaticRename()
        workerNameConflictPresented = true
    }

    /// The next name to try for the owner after `takenName` clashed, or `nil` once
    /// `maxAutomaticRenames` names have clashed (then the sheet asks). Each try re-runs only the
    /// pre-build collision check, so a clash costs one Cloudflare request, not a build.
    private func nextAutomaticWorkerName(after takenName: String) -> String? {
        let base = automaticRenameBase ?? takenName
        automaticRenameBase = base
        automaticRenameTried.insert(takenName)
        guard automaticRenameTried.count <= Self.maxAutomaticRenames else { return nil }
        return WorkerSiteName.firstFreeName(after: base, taken: automaticRenameTried)
    }

    private func resetAutomaticRename() {
        automaticRenameBase = nil
        automaticRenameTried = []
    }

    /// What to ask about the Worker that has the site's name (#2685), or `nil` when nothing suggests
    /// that it is this site. Only for the first name that clashes: the ones after it are the app's own
    /// tries. An EmDash site has its own way to take over an install (#2106), and a background publish
    /// can't ask.
    private func checkTakeover(
        name: String, target: CloudflareDeployTarget?, siteID: String, siteDirectory: URL,
        catalog: [WorkerDescriptor], activeIDs: Set<String>
    ) async -> WorkerTakeoverQuestion? {
        guard automaticRenameBase == nil, let target,
              !SiteEditingSurfaces.forSourceDirectory(siteDirectory).serverRenderedDeploy
        else { return nil }
        do {
            guard let token = try await target.tokenSource(),
                  let worker = try await target.existingWorkerSource(name, token),
                  let offer = await WorkerTakeoverOffer.offer(
                    for: worker, siteDirectory: siteDirectory, catalog: catalog, activeIDs: activeIDs)
            else { return nil }
            return .offer(offer)
        } catch {
            await logCenter.append(
                source: "deploy:\(siteID)", stream: .stderr, text: "Reading the Worker \(name) failed: \(error)")
            return .unreadable(name: name)
        }
    }

    /// The takeover sheet's yes (#2685): the site uses the Worker and what it stores from now on.
    /// Saves that, then retries the parked publish, which finds the name to be the site's own.
    func publishToExistingWorker() async {
        guard let pending = pendingDeploy, case .offer(let offer) = workerTakeover, offer.worker.problem == nil
        else { return }
        do {
            try await offer.record(siteDirectory: pending.siteDirectory, configDirectory: pending.configDirectory)
        } catch {
            workerTakeoverError = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save your answer."),
                safe: String(localized: "Nothing was published."),
                next: String(localized: "Try again."),
                error: error)
            return
        }
        // Canceled while it was being saved. The next publish goes to the Worker, as the owner said.
        guard workerTakeover == .offer(offer) else { return }
        retryAfterWorkerTakeover()
    }

    /// Looks for the Worker's Fediverse account at the address or handle that the owner typed, so that
    /// a yes keeps its followers.
    func findFediverseAccount(_ text: String) async {
        guard case .offer(let offer) = workerTakeover else { return }
        let found = await offer.findingAccount(text)
        guard workerTakeover == .offer(offer) else { return }
        workerTakeoverError = nil
        if let found {
            workerTakeover = .offer(found)
        } else {
            workerTakeoverError = OwnerFacingCopy.failure(
                String(localized: "Anglesite didn't find that account on this site."),
                next: String(localized: "Check the address, then try again."))
        }
    }

    /// The takeover sheet's Try Again, for a Worker that couldn't be read: publishes again, which
    /// reads it again.
    func retryAfterWorkerTakeover() {
        guard let pending = pendingDeploy else { return }
        endWorkerTakeover()
        pendingDeploy = nil
        deploy(
            siteID: pending.siteID, siteDirectory: pending.siteDirectory,
            configDirectory: pending.configDirectory, currentRoutes: pending.currentRoutes,
            containerControlProvider: pending.containerControlProvider, siteName: pending.siteName)
    }

    /// The takeover sheet's no: the site gets a free name, as any new site whose name is taken (#2291).
    func publishUnderNewNameInstead() async {
        guard let taken = workerTakeover?.workerName, let next = nextAutomaticWorkerName(after: taken) else { return }
        endWorkerTakeover()
        await renameWorkerAndRetry(next, automatic: true)
    }

    /// The takeover sheet's Cancel: abandons this publish, so the next one asks again.
    func cancelWorkerTakeover() {
        endWorkerTakeover()
        pendingDeploy = nil
    }

    private func endWorkerTakeover() {
        workerTakeoverPresented = false
        workerTakeover = nil
        workerTakeoverError = nil
    }

    func cancelWorkerNameConflictPrompt() {
        resetAutomaticRename()
        pendingDeploy = nil
        workerNameConflictPresented = false
        workerNameConflictError = nil
    }

    /// Dismisses the domain-conflict sheet (#1077). The deploy already succeeded — this only
    /// clears the informational sheet, it doesn't retry or change anything.
    func dismissDomainConflict() {
        domainConflictPresented = false
    }

    /// Dismisses the domain-config-drift sheet (#1173). Like `dismissDomainConflict`, this only
    /// clears the informational sheet — reconciling the drift happens in the Domain Config Audit
    /// sheet, which the sheet's "Review" button opens directly (wired in `SiteWindow`).
    func dismissDomainConfigDrift() {
        domainConfigDriftPresented = false
    }

    /// Called by the handle-rename confirmation sheet's "Keep `@old@…`" button (#1239). Reverts
    /// `.site-config`'s `AP_USERNAME` to the pre-change handle (removing the key entirely when
    /// that handle is just the hostname default, matching `PlistEditorModel.saveActivityPubUsername`'s
    /// own dedup), then retries the parked deploy — which re-resolves to the reverted handle, so
    /// `runDeploy`'s check passes without needing an acknowledgment.
    func keepCurrentActivityPubHandleAndRetry() async {
        guard let pending = pendingDeploy, let change = activityPubHandleRenameChange else { return }
        let defaultUsername = DeployCoordinator.defaultActivityPubUsername(siteDirectory: pending.siteDirectory)
        let configURL = pending.siteDirectory.appendingPathComponent(".site-config")
        let existing = (try? String(contentsOf: configURL, encoding: .utf8)) ?? ""
        let updated = change.from == defaultUsername
            ? SiteConfigFile.remove(["AP_USERNAME"], from: existing)
            : SiteConfigFile.upsert([("AP_USERNAME", change.from)], into: existing)
        if updated != existing {
            try? updated.write(to: configURL, atomically: true, encoding: .utf8)
        }
        pendingDeploy = nil
        activityPubHandleRenameChange = nil
        // Deliberately NOT clearing activityPubHandleRenameConfirmationPresented here — mirrors
        // renameWorkerAndRetry's identical reasoning: the sheet stays open while the retried
        // deploy runs, and runDeploy's terminal cases dismiss it once the outcome is known.
        deploy(
            siteID: pending.siteID, siteDirectory: pending.siteDirectory,
            configDirectory: pending.configDirectory, currentRoutes: pending.currentRoutes,
            containerControlProvider: pending.containerControlProvider, siteName: pending.siteName)
    }

    /// Called by the handle-rename confirmation sheet's "Switch to `@new@…`" button (#1239).
    /// Persists the acknowledgment into `SiteSettings` (keyed to this exact handle — a
    /// *different* future rename still prompts) and retries the parked deploy.
    func useNewActivityPubHandleAndRetry() async {
        guard let pending = pendingDeploy, let change = activityPubHandleRenameChange else { return }
        let configStore = SiteConfigStore(configDirectory: pending.configDirectory)
        var settings = (try? await configStore.load()) ?? SiteSettings()
        settings.activityPubHandleRenameAcknowledged = change.to
        try? await configStore.save(settings)
        pendingDeploy = nil
        activityPubHandleRenameChange = nil
        // Deliberately NOT clearing activityPubHandleRenameConfirmationPresented here — same
        // reasoning as keepCurrentActivityPubHandleAndRetry above.
        deploy(
            siteID: pending.siteID, siteDirectory: pending.siteDirectory,
            configDirectory: pending.configDirectory, currentRoutes: pending.currentRoutes,
            containerControlProvider: pending.containerControlProvider, siteName: pending.siteName)
    }

    func cancelActivityPubHandleRenameConfirmation() {
        pendingDeploy = nil
        activityPubHandleRenameChange = nil
        activityPubHandleRenameConfirmationPresented = false
    }

    func dismissDrawer() {
        drawerPresented = false
    }

    func dismissBlocked() {
        blockedPresented = false
    }

    /// Reopens the blocked-publish sheet for the most recent blocked publish, foreground or
    /// background (a background block records the findings without presenting them). From the
    /// toolbar's "Not published" status (#2212). No-op unless the last outcome was a block.
    func presentBlocked() {
        guard hasBlockedDetails else { return }
        blockedPresented = true
    }

    /// ``presentBlocked()`` for a click on a "Not published" notification (#2490). A window
    /// opened by that click has no outcome in memory yet, and may not have read the site's
    /// settings yet either, so this reads the stored findings first when it has none.
    func presentBlocked(configDirectory: URL) async {
        if !hasBlockedDetails { await loadLastPublished(configDirectory: configDirectory) }
        presentBlocked()
    }

    /// Whether there are findings to show: this window's own block, or a stored one before this
    /// window has published (#2490). Also what the toolbar's `canShowBlockedDetails` receives.
    var hasBlockedDetails: Bool { blockedFindings != nil }

    /// The findings the blocked-publish sheet shows: the block this window saw, or else, before
    /// this window has published at all, the block stored in the site's settings (#2490). Once a
    /// publish runs here, only its own outcome counts: a stored block is older than it.
    var blockedFindings: (failures: [PreDeployCheck.ScanFailure], warnings: [PreDeployCheck.ScanWarning])? {
        switch phase {
        case .blocked(let failures, let warnings):
            return (failures, warnings)
        case .idle:
            return storedBlocked.map { ($0.failures, $0.warnings) }
        default:
            return nil
        }
    }

    /// Reads this site's last successful publish, and the last blocked one (#2490), from its
    /// settings (#2212). Called when the site opens; a missing or unreadable settings file just
    /// means "not published yet".
    func loadLastPublished(configDirectory: URL) async {
        let settings = try? await SiteConfigStore(configDirectory: configDirectory).load()
        lastPublished = settings?.lastPublished
        hasPublishedBefore = settings?.workerDeployed == true
        storedBlocked = settings?.lastBlockedPublish
    }

    /// What `credentialAvailability(allowingUserInteraction:)` found. Split out from the plain
    /// `hasUsableToken()` Bool for the one caller that has to tell "nothing stored" apart from "a
    /// credential the app may not read without asking" (#1717).
    enum CredentialAvailability: Equatable {
        /// A usable credential is reachable right now.
        case available
        /// Nothing usable is stored or configured in the environment.
        case missing
        /// A credential slot exists but reading it would need the user's authorization (the
        /// login-keychain ACL dialog), which the caller didn't allow. Only produced with
        /// `allowingUserInteraction: false`.
        case needsUserInteraction
    }

    /// True if the env var, a stored OAuth credential, or the legacy pasted-token slot currently
    /// holds a usable Cloudflare credential. Keychain errors are treated as "no token" — the
    /// user can recover by signing in again. A stored OAuth credential counts as usable unless
    /// it's *definitely* unrefreshable (expired with no refresh token, e.g. because Cloudflare's
    /// OAuth doesn't issue one for this client) — in that dead-end case this falls through to the
    /// next check instead, so the sign-in sheet re-presents rather than deploys failing forever
    /// with a generic "no token" error. An expired credential that still has a refresh token is
    /// left to `CloudflareDeployTarget.keychainTokenSource` to actually refresh (this is a presence check
    /// only — no refresh attempted here, since it's synchronous).
    ///
    /// Interactive: the Keychain may raise its authorization dialog. That is right for the
    /// foreground callers (`deploy()`, `deployUnavailableReason`) — the user just clicked — and
    /// wrong for `deployAutomatically`, which uses `credentialAvailability(allowingUserInteraction:
    /// false)` instead.
    private func hasUsableToken() -> Bool {
        credentialAvailability(allowingUserInteraction: true) == .available
    }

    /// The presence check behind `hasUsableToken()`, with control over whether the Keychain may
    /// prompt. With `allowingUserInteraction: false` every read goes through the store's
    /// `withoutUserInteraction` face, and a read the user would have to authorize reports
    /// ``CredentialAvailability/needsUserInteraction`` rather than being mistaken for "nothing
    /// stored" (#1717). Any other Keychain failure still reads as `.missing`, as it always has.
    private func credentialAvailability(allowingUserInteraction: Bool) -> CredentialAvailability {
        if let tokenAvailabilityOverride {
            return tokenAvailabilityOverride() ? .available : .missing
        }
        if let env = ProcessInfo.processInfo.environment["CLOUDFLARE_API_TOKEN"], !env.isEmpty {
            return .available
        }
        let store = allowingUserInteraction ? keychain : keychain.withoutUserInteraction
        var needsUserInteraction = false
        do {
            if let credential = try store.readCloudflareOAuthCredential() {
                let isDefinitelyUnrefreshable = credential.refreshToken == nil
                    && (credential.expiresAt.map { $0 <= Date() } ?? false)
                if !isDefinitelyUnrefreshable {
                    return .available
                }
            }
        } catch let error as KeychainStore.Error where error.requiresUserInteraction {
            needsUserInteraction = true
        } catch {
            // Every other Keychain failure reads as "no credential" — the user recovers by
            // signing in again.
        }
        do {
            if let stored = try store.readCloudflareToken(), !stored.isEmpty {
                return .available
            }
        } catch let error as KeychainStore.Error where error.requiresUserInteraction {
            needsUserInteraction = true
        } catch {
            // As above.
        }
        return needsUserInteraction ? .needsUserInteraction : .missing
    }

    /// Whether `siteDirectory`'s `licensing.json` records an explicit license choice (#999). A
    /// missing file or an unreadable/malformed document both read as "not chosen" —
    /// `LicensingStore.load()` already degrades every malformed shape to the empty policy, whose
    /// `licenseChosen` is `false`, so this mirrors that same fail-safe default rather than adding
    /// a second one.
    private func hasChosenLicense(siteDirectory: URL) -> Bool {
        (try? LicensingStore(sourceDirectory: siteDirectory).load())?.licenseChosen ?? false
    }

    /// Reads without a Keychain prompt: this only decides what to show.
    private func blueskyNeedsSignIn(siteID: String) -> Bool {
        keychain.withoutUserInteraction.needsBlueskySignIn(siteID: siteID)
    }

    /// Set `phase` and notify the transition hook. All of `runDeploy`'s phase changes route
    /// through here; the synchronous pre-Task `.running` set in `deploy(...)` intentionally does
    /// not (it exists only to close a re-entrancy race and is immediately superseded by
    /// `runDeploy`'s own `.running`), so consumers see exactly one start transition per run.
    private func transition(siteID: String, to newPhase: Phase) {
        phase = newPhase
        onPhaseTransition?(siteID, newPhase)
    }

    private func runDeploy(
        siteID: String,
        siteDirectory: URL,
        configDirectory: URL,
        currentRoutes: [String],
        containerControlProvider: @escaping ContainerControlProvider = { nil },
        suddenTerminationLease: SuddenTerminationController.Lease,
        presentation: Presentation,
        siteName: String? = nil,
        publishOrigin: PublishHistoryEntry.Origin = .manual,
        onProgress: ProgressHandler? = nil
    ) async -> DeployCommand.Result {
        defer { suddenTerminationLease.release() }
        // #2315: only a run bound to a gate (a publish the owner asked for) offers Cancel.
        let gate = PublishCancellation.current
        runIsCancellable = gate != nil
        cancelRequested = false
        stopCameTooLate = false
        activityPubHandleRenameChange = nil   // this run asks again if the question still stands
        defer {
            if publishGate === gate { publishGate = nil }
            runIsCancellable = false
            cancelRequested = false
            stopCameTooLate = false
        }
        transition(siteID: siteID, to: .running(siteID: siteID, since: Date()))
        wasFirstDeploy = await !CloudflareDeployTarget.hasDeployedBefore(configDirectory: configDirectory)
        logLines = []
        currentMilestone = nil
        currentMilestonePhase = nil
        failureSummary = nil
        summarizing = false
        summarizationGeneration &+= 1   // invalidate any still-in-flight summary from a prior deploy
        // Captured immediately after the bump — the authoritative "my generation" value for
        // this call's summarization branch. Must NOT be re-read later via the live field, which
        // may have moved on if a second `runDeploy` call started concurrently (see guard below).
        let myGeneration = summarizationGeneration
        drawerPresented = presentation == .foreground
        skippedBluesky = false
        let blueskyNeededSignIn = blueskyNeedsSignIn(siteID: siteID)
        blockedPresented = false
        domainConflictPresented = false
        domainConfigDriftPresented = false

        let sources = DeployCoordinator.deployLogSources(siteID: siteID)

        // Subscribe BEFORE the deploy starts so we can't miss early build lines.
        let subscription = await logCenter.subscribe()
        let logTask = Task { @MainActor [weak self] in
            for await line in subscription.stream where sources.contains(line.source) {
                self?.logLines.append(line)
            }
        }

        // Resolved here, at the moment this deploy attempt actually runs, rather than threaded in
        // as a pre-resolved value (#823) — a token-prompt/rename retry re-invokes the same
        // provider, so it sees the runtime's current container state instead of a snapshot taken
        // back when the sheet was first presented.
        let containerControl = await containerControlProvider()

        // Where this site publishes (#1682) — resolved exactly once per deploy attempt, right
        // here, so the `SocialWorkerProvisionCommand` closures built from the Cloudflare downcast
        // below provably see the same conformer `provision()`'s own internal `DeployCommand`
        // publishes through. The production resolver re-reads `anglesite.json` on every call and
        // several `await`s separate those consumers, so two independent reads could genuinely
        // disagree if the owner flipped Website Settings ▸ Publishing mid-deploy. Resolved at
        // attempt time rather than threaded in from `deploy(…)`, for the same reason
        // `containerControl` is (#823): a token-prompt/rename retry re-enters here and picks up
        // the current declaration.
        let resolvedTarget = command.target(for: siteDirectory)

        // Select the executor: in-container when the runtime is a started container; whatever
        // `command` (the injected `DeployCommand`) was itself built with otherwise, via its
        // exposed `executor` — so the test-injection path (a fully pre-built `DeployCommand` with
        // a fake executor) continues to work unmodified. Shared with `socialCommand` below rather
        // than each seam building its own, separately-configured executor, so a container-backed
        // deploy's provisioning runs through the exact same in-guest executor
        // the deploy steps themselves do (#1821 task 15).
        let containerExecutor: any DeployExecutor
        if let cc = containerControl {
            // `.committed` (#2255): Publish builds, scans and deploys the site's committed work,
            // not outside edits that are only in the preview. One executor per attempt, so the
            // checkout it prepares is pinned for the whole attempt.
            containerExecutor = ContainerDeployExecutor(
                control: cc.control,
                siteID: cc.siteID,
                configDirectory: configDirectory,
                logCenter: logCenter,
                workTree: .committed
            )
        } else {
            containerExecutor = command.executor
        }

        // Effective active worker set (#709 design §4-5, #825): the content-graph snapshot build
        // and the `WorkerActivation` computation now live in `DeployCoordinator.planWorkerActivation`
        // (AnglesiteCore) so this orchestration is unit-tested outside a hosted app-target test.
        let configStore = SiteConfigStore(configDirectory: configDirectory)
        let settings = (try? await configStore.load()) ?? SiteSettings()
        let catalog = await workerCatalog()
        let activationPlan = await DeployCoordinator.planWorkerActivation(
            siteID: siteID, siteDirectory: siteDirectory, settings: settings, catalog: catalog, contentGraph: contentGraph
        )
        let effectiveActiveIDs = activationPlan.effectiveActiveIDs
        if !activationPlan.removedIDs.isEmpty {
            await logCenter.append(
                source: "deploy:\(siteID)",
                stream: .stdout,
                text: "Deactivating workers: \(activationPlan.removedIDs.sorted().joined(separator: ", "))"
            )
        }
        if let notice = DeployCoordinator.activeWorkerIDsFallbackNotice(source: activationPlan.activeWorkerIDsSource) {
            // Mirrors SiteOperations.deployWithWorkerComposition's identical notice — shared text
            // via DeployCoordinator so the two paths can't drift (#708 review feedback's idiom).
            await logCenter.append(source: "deploy:\(siteID)", stream: .stdout, text: notice)
        }
        let workers = activationPlan.workers
        if let warning = WorkerActivation.missingDescriptorWarning(unresolvedIDs: activationPlan.unresolvedIDs) {
            // Mirrors SiteOperations.deployWithWorkerComposition's identical warning — shared
            // text via WorkerActivation so the two paths can't drift (#708 review feedback).
            await logCenter.append(source: "deploy:\(siteID)", stream: .stderr, text: warning)
        }

        // Advisory-only (#359): surfaces @dwk/workers conformance status for the active set's
        // gated phase, if any. Never blocks — a fetch failure degrades to an empty status inside
        // WorkersConformanceFetcher, and conformanceAdvisory returning nil just skips the log.
        let conformanceStatus = await WorkersConformanceFetcher.productionBounded().status()
        if let advisory = WorkerActivation.conformanceAdvisory(
            activeIDs: effectiveActiveIDs, conformance: conformanceStatus
        ) {
            await logCenter.append(source: "deploy:\(siteID)", stream: .stdout, text: advisory)
        }

        // Dynamic-route claims of the effective active set (#746). Validation failures (a
        // malformed path, two active workers claiming overlapping routes) refuse the deploy
        // before any Cloudflare call — never silently drop a claim and deploy a Worker whose
        // routes don't match its catalog contract.
        let routeClaims: [WorkerRouteClaims.OwnedClaim]
        do {
            routeClaims = try WorkerRouteClaims.activeClaims(catalog: catalog, activeIDs: effectiveActiveIDs)
        } catch {
            let reason = "worker route claims are invalid: \(error)"
            await logCenter.append(source: "deploy:\(siteID)", stream: .stderr, text: reason)
            subscription.cancel()
            _ = await logTask.value
            currentMilestone = nil
            currentMilestonePhase = nil
            workerNameConflictPresented = false
            activityPubHandleRenameConfirmationPresented = false
            transition(siteID: siteID, to: .failed(reason: reason, exitCode: nil))
            return .failed(reason: reason, exitCode: nil)
        }
        // #1659, #1661: adds the app-owned catalog claims whenever the social layer is
        // composed at all, before either downstream use below — see `withCatalogClaims`.
        // #2095 slice 5: the Workers Issues domain-proof route rides the same owner-attributed
        // claim list, so the `.well-known` collision check sees it.
        let tracksWorkerIssues = AppSettings.shared.tracksWorkerIssues
        let effectiveRouteClaims = WorkerComposition.withIssuesProofClaim(
            WorkerComposition.withCatalogClaims(routeClaims, workers: workers),
            workers: workers, enabled: tracksWorkerIssues)

        let hasActivityPub = workers.contains(where: { $0.id == WorkerComposition.activitypubWorkerID })
        // A changed actor address loses every follower (#2684), so there is nothing to confirm: the
        // publish stops, like the routeClaims-invalid early return above.
        if hasActivityPub, let reason = await DeployCoordinator.activityPubActorAddressProblem(
            settings: settings, siteDirectory: siteDirectory
        ) {
            await logCenter.append(source: "deploy:\(siteID)", stream: .stderr, text: reason)
            subscription.cancel()
            _ = await logTask.value
            currentMilestone = nil
            currentMilestonePhase = nil
            workerNameConflictPresented = false
            activityPubHandleRenameConfirmationPresented = false
            transition(siteID: siteID, to: .failed(reason: reason, exitCode: nil))
            return .failed(reason: reason, exitCode: nil)
        }

        // ActivityPub handle-rename confirmation (#1239, design doc §"Owner-chosen username"):
        // once an actor has federated, a resolved-handle change from the last-deployed baseline
        // is asked about — phrased in consequences to the owner's followers — rather than
        // silently deployed. Placed here (after `workers`/`settings` are known, before any
        // Cloudflare call) so it never provisions or publishes anything under a handle the owner
        // hasn't confirmed. Mirrors the routeClaims-invalid early return above: reuses the
        // generic `.failed` phase/result rather than a dedicated `Phase` case, since several
        // views (`DeployDrawerView` et al.) match `Phase` exhaustively and a new case would need
        // updating all of them — this flow's shape (park + a park-and-retry sheet) doesn't need
        // one to work correctly.
        if hasActivityPub, let change = await DeployCoordinator.unconfirmedActivityPubHandleRename(
            settings: settings, siteDirectory: siteDirectory, configDirectory: configDirectory
        ) {
            let reason = "Changing your Fediverse handle from @\(change.from) to @\(change.to) disconnects the people who already follow you — confirm to continue"
            subscription.cancel()
            _ = await logTask.value
            currentMilestone = nil
            currentMilestonePhase = nil
            workerNameConflictPresented = false
            pendingDeploy = (siteID, siteDirectory, configDirectory, currentRoutes, containerControlProvider, siteName)
            activityPubHandleRenameChange = change
            drawerPresented = false
            activityPubHandleRenameConfirmationPresented = presentation == .foreground
            transition(siteID: siteID, to: .failed(reason: reason, exitCode: nil))
            return .failed(reason: reason, exitCode: nil)
        }

        // Both closures below only make sense against a Cloudflare target — `SocialWorkerProvisionCommand`
        // is itself entirely a Cloudflare Workers concept (out of scope to generalize in #1015
        // slice 1). Since #1682 the target is resolved per site from `anglesite.json`, so
        // `cloudflareTarget` really is `nil` for a site that publishes to GitHub Pages: both
        // closures then return `nil`/`[]` and `provision()` reports a missing Cloudflare token
        // rather than trapping. Making that degrade *legible* to the owner (and unreachable
        // through the Workers UI in the first place) is #1683's capability gating, deliberately
        // not this slice.
        //
        // `resolvedTarget`, not a fresh `target(for:)` read: `provision()` builds its own internal
        // `CloudflareDeployTarget` forwarding every seam below from this same conformer, so what
        // these closures authorize against and what `deploy(…)` publishes through carry equivalent
        // behavior — the same seams, not literally the same object — rather than two reads of a
        // file the owner can edit between them.
        let cloudflareTarget = resolvedTarget as? CloudflareDeployTarget
        let socialCommand = SocialWorkerProvisionCommand(
            tokenSource: {
                guard let cloudflareTarget else { return nil }
                return try await cloudflareTarget.tokenSource()
            },
            executor: containerExecutor,
            signInSecretStore: presentation == .foreground ? keychain : keychain.withoutUserInteraction,
            // Forwards the same seam `provision()`'s internal `DeployCommand.deploy` uses for its
            // own end-of-pipeline check (both are built from `cloudflareTarget.workerScriptNamesSource`
            // above), so `provision()`'s pre-provisioning check (#1075) agrees with `deploy`'s —
            // and so a test's injected fake `DeployCommand`/`CloudflareDeployTarget` governs both
            // instead of this defaulting to the real network implementation.
            workerScriptNamesSource: { token in
                guard let cloudflareTarget else { return [] }
                return try await cloudflareTarget.workerScriptNamesSource(token)
            },
            // Forwards the same seam `cloudflareTarget.publish` uses for its own account-id
            // resolution (#1853), so a test's injected fake `CloudflareDeployTarget` governs
            // `provision()`'s inbox-capture account-id lookup too, instead of this defaulting to
            // `SocialWorkerProvisionCommand.defaultAccountIDSource`'s real network call.
            accountIDSource: { token in
                guard let cloudflareTarget else { return nil }
                return await cloudflareTarget.accountIDSource(token)
            },
            durableObjectClassesSource: { accountID, workerName, apiToken in
                guard let cloudflareTarget else { return [] }
                return try await cloudflareTarget.durableObjectClassesSource(accountID, workerName, apiToken)
            },
            // #1821 final review finding 2: `provision()` builds its own `CloudflareDeployTarget`
            // internally and used to only receive `tokenSource`/`workerScriptNamesSource`/
            // `accountIDSource`, silently defaulting the remaining three seams to production —
            // defeating a test's injected fake `customDomainAttachCommand`/
            // `markdownForAgentsCommand`/`domainConfigDriftSource` and, worse, bypassing the very
            // "authorize checks domain-drift before provisioning" behavior this seam exists for.
            // Forwarded from `cloudflareTarget` the same way `tokenSource`/`workerScriptNamesSource`
            // are above, falling back to the production default when there's no resolved
            // Cloudflare target (a GitHub Pages site — see the comment block above).
            customDomainAttachCommand: cloudflareTarget?.customDomainAttachCommand ?? CustomDomainAttachCommand(),
            markdownForAgentsCommand: cloudflareTarget?.markdownForAgentsCommand ?? MarkdownForAgentsCommand(),
            domainConfigDriftSource: { declared, hostname, apiToken in
                guard let cloudflareTarget else { return [] }
                return try await cloudflareTarget.domainConfigDriftSource(declared, hostname, apiToken)
            },
            // #2213: the same recorder the resolved target publishes with (none for a test's fake).
            publishHistoryRecorder: cloudflareTarget?.publishHistoryRecorder,
            oldAddressPublisher: cloudflareTarget?.oldAddressPublisher
        )

        // Worker-name resolution precedence (#740, #825): moved to
        // `DeployCoordinator.resolveWorkerSiteName` — prefers the site's already-established
        // Worker name (`.site-config`'s `CF_PROJECT_NAME`) over re-deriving one from the site's
        // display name, so a rename-and-retry isn't silently reverted on the next deploy.
        let workerSiteName = DeployCoordinator.resolveWorkerSiteName(
            siteDirectory: siteDirectory, siteID: siteID, siteName: siteName
        )
        // Every per-site setting the Worker is composed with (#2606), read the same way for a
        // publish from Shortcuts, Siri or AppleScript.
        let details = SitePublishDetails(settings: settings, siteDirectory: siteDirectory)
        // The handle this deploy will actually serve (override-or-hostname-default, #1239) — used
        // below to advance the `lastDeployedAPUsername` baseline, distinct from
        // `details.apUsername` (the raw `.site-config` override, `nil` unless the owner set one).
        let resolvedApUsername = DeployCoordinator.resolveEffectiveActivityPubUsername(siteDirectory: siteDirectory)
        let resolvedApActorSlug = ActivityPubActor.slug(siteDirectory: siteDirectory)
        // Before the build, so a first publish already carries the Standard.site verification
        // links. The records themselves are written after the deploy (`publishStandardSite`).
        await standardSitePublishCommand.prepareIdentity(
            siteID: siteID, siteDirectory: siteDirectory, configDirectory: configDirectory)
        let provisionResult = await socialCommand.provision(
            siteID: siteID,
            siteDirectory: siteDirectory,
            configDirectory: configDirectory,
            siteName: workerSiteName,
            workers: workers,
            routeClaims: effectiveRouteClaims.map(\.claim),
            knownResources: settings.provisionedWorkerResources ?? .init(),
            details: details,
            // #744: feeds the same already-validated active route claims (#746, computed above)
            // into DeployCommand's pre-build /.well-known/ collision check.
            wellKnownDynamicClaims: WorkerRouteClaims.wellKnownClaims(effectiveRouteClaims),
            // #2095: Settings ▸ Advanced ▸ Developer Tools opt-in. Threaded on every deploy —
            // `cf` turns Issues back off whenever the config omits the key.
            issuesEnabled: tracksWorkerIssues,
            issuesProof: WorkerIssuesProof.valueForPublish(
                siteID: siteID, enabled: tracksWorkerIssues && !workers.isEmpty,
                secrets: presentation == .foreground ? keychain : keychain.withoutUserInteraction),
            currentRoutes: currentRoutes,
            onPreflight: { [weak self] outcome in
                Task { @MainActor in self?.onScanComplete?(outcome) }
            },
            // Unlike `onPreflight`/`onProgress` (fire-and-forget display state), this value is
            // read back synchronously in the `.succeeded` case below to decide the URL swap and
            // the conflict sheet — so the MainActor hop here has an implicit happens-before
            // dependency, not just a display one. It holds today only because MainActor drains
            // equal-priority jobs FIFO and several real `await`s (`uploadSourceBundleIfConfigured`,
            // `runPostDeploySequencing`, the `SiteConfigStore` load) sit between this closure
            // firing and that read — there is no structural guarantee. If those intervening
            // `await`s are ever shortened or removed, this needs an explicit wait instead of
            // relying on scheduling.
            onDomainAttach: { [weak self] outcome in
                Task { @MainActor in self?.domainAttachStatus = outcome }
            },
            onMarkdownForAgents: { [weak self] outcome in
                Task { @MainActor in self?.markdownForAgentsStatus = outcome }
            },
            onProgress: { [weak self] progress in
                onProgress?(progress)
                Task { @MainActor in
                    self?.currentMilestone = progress.label
                    self?.currentMilestonePhase = progress.phase
                    self?.onMilestone?(siteID, progress)
                }
            },
            // #2213: the site's publish history records whether background publishing made each
            // version, or the owner did.
            publishOrigin: publishOrigin
        )

        // #1821 final review finding 1: persist the resources provisioned so far on EVERY
        // outcome, not just `.succeeded` — every `SocialWorkerProvisionCommand.Result` case
        // carries them (see that type's own doc comment), and
        // `provisionedWorkerResources` is the ONLY source of truth for "what's already been
        // created" — leaving this gated on `.succeeded` meant a failure partway through (e.g. a
        // KV create failing after D1 succeeded) lost those ids entirely, and the next attempt
        // would re-issue `d1 create`/`kv namespace create` against names that already exist on
        // the account. `persistProvisionedResources` further down
        // bundles `.succeeded`-only side effects (`lastDeployedWorkerIDs`, `apUsername`,
        // `communityActorURL`) that assume a deployed URL exists, so it can't just be called
        // unconditionally here — this narrower write covers every other outcome, and
        // `persistProvisionedResources` harmlessly re-writes the same `resources` value again
        // when `.succeeded` does run it.
        if case .succeeded = provisionResult {
            // Handled below by `persistProvisionedResources`, which also writes
            // `provisionedWorkerResources` alongside its `.succeeded`-only fields.
        } else {
            // Read-modify-write (#1960): `SocialWorkerProvisionTarget.authorize` wrote
            // `workerProvisioned` into this same plist during the attempt — saving the
            // deploy-start `settings` snapshot would drop it.
            let resources = provisionResult.resources
            do {
                try await configStore.update { @Sendable in $0.provisionedWorkerResources = resources }
            } catch {
                // Best-effort: the next publish finds the resources by name.
            }
        }

        // Whether the WebSub hub is actually live after this provision (worker active AND its
        // Queue exists) — the gate for the post-deploy publish pings below. Computed from the
        // provision result's resources, not settings, so a hub provisioned in this very run
        // pings on its first deploy.
        let websubProvisioned: Bool
        // Gate for the ActivityPub outbox backfill below (#926) — mirrors `websubProvisioned`'s
        // shape, but only needs the worker to be active (unlike WebSub, backfill doesn't depend
        // on a specific provisioned resource). Computed before the persist call below too: it
        // also gates whether this deploy advances the `lastDeployedAPUsername` baseline (#1239).
        let activitypubProvisioned = workers.contains(where: { $0.id == WorkerComposition.activitypubWorkerID })
        if case .succeeded(let deployedURL, let resources, _) = provisionResult {
            // The actor IRI must be derived the same way `ModerationModel.ownActorURL` derives
            // "this site's own actor" (`DeployCoordinator.resolveSiteURL`), not from the
            // workers.dev URL this particular deploy happened to print — `resolveSiteURL`
            // deliberately prefers a confirmed-attached custom domain, and `persistSiteURL`
            // (called above, before `provision()` ran) has already recorded whatever domain state
            // is current by this point. Falls back to `deployedURL` only for the very first
            // deploy, before any URL has ever been recorded (#1263 final review finding 3).
            let communityActorSiteURL =
                DeployCoordinator.resolveSiteURL(siteDirectory: siteDirectory).flatMap { URL(string: $0) } ?? deployedURL
            await DeployCoordinator.persistProvisionedResources(
                configStore: configStore,
                // #2165: an EmDash site's Worker doesn't serve Micropub, so it isn't recorded as deployed.
                effectiveActiveIDs: EmDashSocialComposition.deployedIDs(
                    effectiveActiveIDs: effectiveActiveIDs,
                    serverRenderedDeploy: SiteEditingSurfaces.forSourceDirectory(siteDirectory).serverRenderedDeploy),
                resources: resources,
                apUsername: activitypubProvisioned ? resolvedApUsername : nil,
                apActorSlug: activitypubProvisioned ? resolvedApActorSlug : nil,
                communityActorURL: (details.isHostedCommunity && activitypubProvisioned)
                    ? ActivityPubActor.actorURL(siteURL: communityActorSiteURL, siteDirectory: siteDirectory) : nil
            )
            websubProvisioned = workers.contains(where: { $0.id == WorkerComposition.websubWorkerID })
                && resources.websubQueueName != nil
            // #2095 slice 3: register/renew (or revoke) the site with the Workers Issues relay to
            // match what this publish deployed. Best-effort — its outcome goes to the Debug pane
            // and `Config/settings.plist`, never into the publish result.
            let issuesSecrets: any SecretStore = presentation == .foreground ? keychain : keychain.withoutUserInteraction
            await WorkerIssuesReconciler.reconcileAfterPublish(
                siteID: siteID, configDirectory: configDirectory, siteURL: communityActorSiteURL,
                configStore: configStore,
                secrets: issuesSecrets,
                logCenter: logCenter,
                automation: .live(secrets: issuesSecrets))
        } else {
            websubProvisioned = false
        }

        let result = provisionResult.asDeployCommandResult
        // Before the publish counts as finished, because it reads the Worker from Cloudflare.
        var takeover: WorkerTakeoverQuestion?
        if case .workerNameConflict(let name) = result, presentation == .foreground {
            takeover = await checkTakeover(
                name: name, target: cloudflareTarget, siteID: siteID, siteDirectory: siteDirectory,
                catalog: catalog, activeIDs: effectiveActiveIDs)
        }

        subscription.cancel()
        _ = await logTask.value

        currentMilestone = nil
        // #2315: the owner stopped this publish before the upload. Whatever the stopped build or
        // check reported is not an outcome: no failure summary, no blocked sheet, no notice.
        if gate?.isCanceled == true {
            currentMilestonePhase = nil
            workerNameConflictPresented = false
            activityPubHandleRenameConfirmationPresented = false
            // A stopped publish also ends any automatic-rename chain (#2291).
            automaticallyRenamedTo = nil
            resetAutomaticRename()
            transition(siteID: siteID, to: .canceled)
            return result
        }
        // The automatic-rename chain (#2291) lives only across consecutive name clashes.
        // The note about a picked name survives only a successful publish.
        if case .workerNameConflict = result {} else {
            if case .succeeded = result {} else { automaticallyRenamedTo = nil }
            resetAutomaticRename()
        }
        switch result {
        case .succeeded(let url, let duration):
            // What goes out about the site's posts names its own domain, not the workers.dev
            // address that the upload printed (#2680).
            let socialAddress = details.socialAddress(deployedAt: url)
            let otherAddresses = [url] + [DeployCoordinator.resolveSiteURL(siteDirectory: siteDirectory)]
                .compactMap { $0.flatMap(URL.init(string:)) }
            // Astro's build above regenerates RSS/Atom/JSON feeds. Social delivery is ordered
            // after the deployed canonical pages exist, and completion is notified only after
            // both best-effort passes finish. The ordering itself is
            // `DeployCoordinator.runPostDeploySequencing` (#825); this closure-composes it with
            // the concrete webmention/POSSE commands and the milestone hook.
            await DeployCoordinator.runPostDeploySequencing(
                onMilestone: { [weak self] progress in self?.emitPostDeployMilestone(progress, siteID: siteID) },
                sendWebmentions: { [weak self] in
                    guard let self else { return }
                    await self.webmentionCommand.send(
                        siteID: siteID, siteDirectory: siteDirectory, configDirectory: configDirectory,
                        siteBase: socialAddress, otherAddresses: otherAddresses
                    )
                },
                publishStandardSite: { [weak self] in
                    guard let self else { return }
                    await self.standardSitePublishCommand.publish(
                        siteID: siteID, siteDirectory: siteDirectory, configDirectory: configDirectory
                    )
                },
                publishStandardSiteGraph: { [weak self] in
                    guard let self else { return }
                    await self.standardSiteGraphPublishCommand.publish(
                        siteID: siteID, siteDirectory: siteDirectory, configDirectory: configDirectory
                    )
                },
                syndicate: { [weak self] in
                    guard let self else { return }
                    await self.posseCommand.syndicate(
                        siteID: siteID, siteDirectory: siteDirectory, configDirectory: configDirectory,
                        siteBase: socialAddress, keyBase: url
                    )
                },
                notifySubscribers: { [weak self] in
                    // WebSub publish pings (#361): only when the hub is live for this site. The
                    // canonical site URL is preferred — the hub's allowed topics derive from the
                    // Worker's SITE_URL var, which resolveSiteURL also sourced — falling back to
                    // the deployed URL (whose request origin the un-var'd hub falls back to).
                    guard let self, websubProvisioned else { return }
                    _ = await self.websubPing.notify(
                        siteURL: details.siteURL ?? url.absoluteString,
                        source: "websub:\(siteID)"
                    )
                },
                backfillActivityPubOutbox: { [weak self] in
                    guard let self else { return }
                    guard activitypubProvisioned else {
                        ActivityPubOutboxLedger.recordPublishWithoutOutbox(in: configDirectory)
                        return
                    }
                    _ = await self.activityPubOutboxBackfill.backfill(
                        siteID: siteID,
                        siteDirectory: siteDirectory,
                        configDirectory: configDirectory,
                        siteBase: socialAddress,
                        secretStore: self.keychain,
                        confirmAddress: {
                            // `cf` has just printed the other address. The domain comes from a
                            // file, and the owner may have lost it since.
                            guard socialAddress != url else { return true }
                            guard let cloudflareTarget, let token = try? await cloudflareTarget.tokenSource()
                            else { return false }
                            return await cloudflareTarget.customDomainAttachCommand.leadsToSite(
                                socialAddress, siteDirectory: siteDirectory, apiToken: token,
                                source: "activitypub-backfill:\(siteID)")
                        }
                    )
                },
                pushContactsAllowlist: { [weak self] in
                    guard let self else { return }
                    await ContactsAllowlistSync.pushIfConfigured(
                        configDirectory: configDirectory, secretStore: self.keychain
                    )
                },
                pushVouchTrustList: { [weak self] in
                    guard let self else { return }
                    await BlogrollTrustSync.pushIfConfigured(
                        siteDirectory: siteDirectory, configDirectory: configDirectory, secretStore: self.keychain
                    )
                }
            )
            currentMilestone = nil
            workerNameConflictPresented = false
            activityPubHandleRenameConfirmationPresented = false
            if let settings = try? await SiteConfigStore(configDirectory: configDirectory).load() {
                sourceBundleStatus = await SourceBundleStatus.check(siteDirectory: siteDirectory, settings: settings)
            }
            // #1077: once the custom domain is actually attached, the deployed workers.dev URL is
            // no longer the "real" address — swap what the drawer shows/shares/opens to the domain
            // instead. `resolveSiteURL` already prefers `.site-config`'s DOMAIN unconditionally
            // (it's written at scaffold time regardless of attach status), so this must stay gated
            // on `domainAttachStatus == .confirmed` — otherwise a not-yet-connected domain would be
            // presented as if it were already live. This read relies on the `onDomainAttach`
            // ordering note above (its MainActor hop having already landed by the time execution
            // reaches here).
            var displayURL = url
            if case .confirmed = domainAttachStatus,
               let customHost = DeployCoordinator.resolveSiteURL(siteDirectory: siteDirectory),
               let customURL = URL(string: customHost) {
                displayURL = customURL
            }
            // `domainConflictPresented` only drives the one-time sheet, gated to foreground
            // deploys like `workerNameConflictPresented`. A background/automatic deploy's conflict
            // still needs to reach the user, though — `DeployDrawerView`'s `.conflict` caption
            // (mirroring the `.notConnected` one) reads `domainAttachStatus` directly and isn't
            // gated on `presentation`, so the outcome survives even when this sheet never fires.
            if case .conflict = domainAttachStatus {
                domainConflictPresented = presentation == .foreground
            }
            lastPublished = await PublishStatus.recordPublished(url: displayURL, configDirectory: configDirectory)
            hasPublishedBefore = true
            storedBlocked = nil
            // Set before the transition, which posts the completion notice.
            skippedBluesky = blueskyNeedsSignIn(siteID: siteID)
            // A background publish shows no drawer. When this is the one that found out that the
            // sign-in has ended, show it once; the ones after it would only repeat the news.
            if skippedBluesky, !blueskyNeededSignIn { drawerPresented = true }
            transition(siteID: siteID, to: .succeeded(url: displayURL, duration: duration))
            // An EmDash site renders its pages on request, so it has no built pages to weigh.
            if !resolvedTarget.rendersOnServer, let executor = containerExecutor as? ContainerDeployExecutor {
                Task { @MainActor [weak self] in
                    if self?.onPageWeights != nil,
                       let weights = await executor.pageWeights(source: "page-weight:\(siteID)") {
                        self?.onPageWeights?(siteID, weights)
                    }
                    if self?.onOutboundLinks != nil,
                       (try? await SiteConfigStore(configDirectory: configDirectory).load())?.linkArchiveEnabled == true,
                       let links = await executor.outboundLinks(source: "archive:\(siteID)") {
                        self?.onOutboundLinks?(siteID, links)
                    }
                }
            }
        case .failed(let reason, let exit):
            workerNameConflictPresented = false
            activityPubHandleRenameConfirmationPresented = false
            transition(siteID: siteID, to: .failed(reason: reason, exitCode: exit))
            guard presentation == .foreground else { return result }
            let capturedLog = logText   // snapshot before the suspension; a later deploy clears logLines
            summarizing = true
            let summary = await DeployFailureSummaryRequest.run(
                logText: capturedLog,
                siteID: siteID,
                siteDirectory: siteDirectory,
                using: summarizer
            )
            // Drop the result if another deploy started while we were summarizing — it has already
            // reset failureSummary/summarizing and we must not clobber its state.
            guard summarizationGeneration == myGeneration else { return result }
            failureSummary = summary
            summarizing = false
        case .blocked(let failures, let warnings):
            // Saved before the transition posts the "Not published" notice (#2490): the notice
            // can be clicked after the owner closed this window, and the window that click opens
            // reads the findings from the site's settings.
            storedBlocked = await PublishStatus.recordBlocked(
                failures: failures, warnings: warnings, configDirectory: configDirectory)
            transition(siteID: siteID, to: .blocked(failures: failures, warnings: warnings))
            // For the blocked outcome the modal sheet carries the actionable info; the
            // streaming-log drawer would just be noise.
            drawerPresented = false
            workerNameConflictPresented = false
            activityPubHandleRenameConfirmationPresented = false
            blockedPresented = presentation == .foreground
        case .workerNameConflict(let name):
            // Parks the provider, not the resolved `containerControl` snapshot above — the
            // rename-and-retry re-invokes it, so it sees the runtime's state at retry time.
            pendingDeploy = (siteID, siteDirectory, configDirectory, currentRoutes, containerControlProvider, siteName)
            transition(siteID: siteID, to: .workerNameConflict(name: name))
            drawerPresented = false
            workerNameConflictError = nil
            activityPubHandleRenameConfirmationPresented = false
            if let takeover {
                workerNameConflictPresented = false
                workerTakeoverError = nil
                workerTakeover = takeover
                workerTakeoverPresented = true
                return result
            }
            // #2291: decide for the owner. Never publish over the existing Worker (#740), and
            // don't ask the owner to name machinery either — pick a free name and publish again.
            // The sheet appears only if that fails or keeps clashing. A background publish never
            // renames; the next owner-started publish does.
            if presentation == .foreground, automaticWorkerRename, let next = nextAutomaticWorkerName(after: name) {
                workerNameConflictPresented = false
                Task { @MainActor [weak self] in await self?.renameWorkerAndRetry(next, automatic: true) }
            } else {
                if presentation == .foreground {
                    resetAutomaticRename()
                    automaticallyRenamedTo = nil
                }
                workerNameConflictPresented = presentation == .foreground
            }
        case .domainConfigDrift(let findings):
            transition(siteID: siteID, to: .domainConfigDrift(findings: findings))
            // Same reasoning as `.blocked`: the modal sheet carries the actionable info, and
            // reconciling happens in the Domain Config Audit sheet, not by retrying this deploy
            // directly — no `pendingDeploy` park.
            drawerPresented = false
            workerNameConflictPresented = false
            activityPubHandleRenameConfirmationPresented = false
            domainConfigDriftPresented = presentation == .foreground
        }
        return result
    }

    private func emitPostDeployMilestone(_ progress: OperationProgress, siteID: String) {
        currentMilestone = progress.label
        currentMilestonePhase = progress.phase
        onMilestone?(siteID, progress)
    }
}
