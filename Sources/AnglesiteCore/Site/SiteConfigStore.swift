import Foundation

/// App-owned, per-site settings persisted inside the package's `Config/` directory (spec §4).
/// Deliberately minimal today — it exists so per-site state attaches to the package rather than
/// app-global `UserDefaults`. Add fields as features need them (YAGNI).
///
/// **Forward-compat rule:** every field MUST stay `Optional` (or carry a default-on-decode). The
/// plist on disk may have been written by an older build that lacked a field; a non-optional field
/// would make `PropertyListDecoder` throw on those files. Optional fields decode missing keys as
/// `nil`, so old and new configs both load. `SiteConfigStore.load()` also falls back to defaults
/// if a decode fails outright, but keeping fields optional is the primary guarantee.
public struct SiteSettings: Sendable, Codable, Equatable {
    /// Owner-facing display name override. `nil` falls back to the package marker's displayName.
    public var displayName: String?

    /// ``displayName`` when it holds a name, trimmed. `nil` when it is missing or blank, and the
    /// package marker's displayName is the site's name.
    public var displayNameOverride: String? {
        guard let name = displayName?.trimmingCharacters(in: .whitespacesAndNewlines), !name.isEmpty else {
            return nil
        }
        return name
    }

    /// Mastodon server origin used for POSSE, for example `https://mastodon.social`.
    /// The access token is stored separately in the platform secret store.
    public var mastodonBaseURL: String?

    /// Bluesky handle or DID used to create a session for POSSE. The app password is secret-store only.
    public var blueskyIdentifier: String?

    /// Bluesky PDS origin. `nil` uses the public `https://bsky.social` service.
    public var blueskyPDSURL: String?

    /// Explicit opt-in/opt-out for `StandardSitePublishCommand`'s post-deploy Atmosphere pass
    /// (#1233). `nil` means "no explicit choice yet" — the app defaults this **on** once a
    /// Bluesky account is connected (the design's "the app advises; connecting the account is
    /// the owner's intent" call), so callers should read this as `publishToAtmosphere ?? true`
    /// rather than treating `nil` as off. An explicit `false` always wins, even with a Bluesky
    /// credential configured.
    public var publishToAtmosphere: Bool?

    /// Git commit SHA of `Source/`'s `HEAD` at the time of the last successful deployed-source
    /// bundle upload to R2 (#799, spec §C.4 — the code side of a future Worker-triggered bake).
    /// `nil` until the first successful upload. Compared against the current `HEAD` (via
    /// `InProcessGit`) by `SourceBundleStatus` to surface "code changes not yet deployed."
    public var deployedSourceBundleCommit: String?

    /// `@dwk/workers` catalog ids the user has manually toggled on. Component-tied workers are
    /// never stored here — their active state is always recomputed live from Site Graph
    /// Explorer / `ImpactAnalysis` (`WorkerActivation`, #709), so it can't drift from site
    /// content.
    public var activeWorkerIDs: [String]?

    /// The `activeWorkerIDs` snapshot that was last successfully written into `Source/anglesite.json`'s
    /// `workers.active` declaration by `DeployCoordinator.setWorkers` (#1172).
    /// `DeployCoordinator.resolveActiveWorkerIDs` compares this against the current `activeWorkerIDs`
    /// above to tell "the declaration is current" apart from "`Config/` has moved on since the last
    /// successful sync" (a failed write-through, or a write that bypassed it) — in the latter case it
    /// falls back to `activeWorkerIDs` rather than trusting a declaration that may be behind.
    public var activeWorkerIDsMigratedToAnglesiteJSON: [String]?

    /// The full effective active worker-id set (component-tied + settings-activated) as of the
    /// last successful deploy — the diff baseline `WorkerActivation.removedIDs` reports removals
    /// against (#709).
    public var lastDeployedWorkerIDs: [String]?

    /// Already-provisioned Cloudflare D1/KV/R2 resource ids for this site's composed Worker,
    /// durable across a worker being deactivated and later reactivated — deactivating a worker
    /// drops its binding block from the Worker config, so this is the source of truth instead of
    /// re-scraping the file (#709).
    public var provisionedWorkerResources: WorkerComposition.ProvisionedResources?

    /// This site's own hosted-community outbox URL (V-5.2b, #908) — set once #907's provisioning
    /// flow creates a "Community" site kind and its Group actor Worker. `nil` on every other
    /// site: `AnnouncedPostSync` no-ops without it, so this field is inert until #907 ships.
    public var communityOutboxURL: URL?

    /// This site's own hosted-community actor URL (V-5.1b, #907) — set alongside
    /// ``communityOutboxURL`` once a provisioning flow creates this site's Group actor Worker.
    /// `nil` on every other site: `CommunityMembersSync` no-ops without it, so this field is
    /// inert until that provisioning flow ships and sets it.
    public var communityActorURL: URL?

    /// Actor IRIs authorized to moderate this site's Group actor (V-5.1b, #907; design doc §4.1
    /// D3) — ban a member or un-announce a member post, enforced Worker-side. `nil`/`[]` on every
    /// site: this field only has an effect once a provisioning/redeploy flow threads it into the
    /// composed Worker's config (`WorkerComposition.compose`'s `moderators`
    /// parameter), which is inert until that wiring lands.
    public var moderators: [String]?

    /// Whether inbox capture's `/inbox` route should be live in the composed Worker (#764).
    /// Kept separate from `provisionedWorkerResources` (resource existence) so "provisioned but
    /// paused" and "never provisioned" are distinguishable — mirrors how `activeWorkerIDs`
    /// (routing) is kept separate from `provisionedWorkerResources` for the `@dwk/workers`
    /// catalog. `nil`/`false` = off; `provisionedWorkerResources`'s inbox fields are left
    /// populated when paused so re-enabling reuses the same namespace instead of creating a new
    /// one.
    public var inboxCaptureEnabled: Bool?

    /// The ActivityPub handle (`DeployCoordinator.resolveEffectiveActivityPubUsername`'s value —
    /// the resolved `AP_USERNAME` override, or the hostname-derived default) as of the last
    /// successful deploy (#1239, design doc §"Owner-chosen username") — the baseline
    /// `DeployCoordinator.activityPubHandleRenameNeedsConfirmation` compares the *next* deploy's
    /// resolved handle against, so a change made after the actor has already federated surfaces
    /// a consequence-phrased confirmation instead of silently stranding followers. `nil` until
    /// the first successful deploy with ActivityPub active.
    public var lastDeployedAPUsername: String?

    /// The last part of the ActivityPub actor's address (`ActivityPubActor.slug`) as of the last
    /// successful deploy (#2684). `DeployCoordinator.activityPubActorAddressProblem` stops a publish
    /// that would change it while the actor has followers. `nil` until the first successful deploy
    /// with ActivityPub active, and on a site last deployed before the address could be anything
    /// but the default.
    public var lastDeployedAPActorSlug: String?

    /// The specific ActivityPub handle the owner has explicitly confirmed switching to (#1239,
    /// `DeployModel.useNewActivityPubHandleAndRetry`'s "switch to `@new@…`" choice on the
    /// consequence-phrased rename-confirmation sheet). Compared by `DeployCoordinator
    /// .activityPubHandleRenameNeedsConfirmation` against the *current* resolved handle — set to
    /// exactly the handle just acknowledged, so a retried deploy under that handle doesn't
    /// re-prompt, but a *different* subsequent change still does. `nil` outside that flow.
    public var activityPubHandleRenameAcknowledged: String?

    /// Owner opt-out from Markdown for Agents (#1247) — the Cloudflare zone setting that serves
    /// an HTML→Markdown-converted response to requests carrying `Accept: text/markdown`, cutting
    /// AI-agent token usage. `nil`/`false` (the default) means enabled: `DeployCommand` turns the
    /// zone setting on for every site with a confirmed custom domain, matching the issue's
    /// default-on ask. `true` means the owner explicitly opted out in Site Settings.
    public var markdownForAgentsDisabled: Bool?

    /// Set once `MicropubContentImport.importIfNeeded` has run at least once for this site,
    /// successfully or not — the one-time gate that stops a signed-out-then-signed-back-in Mac
    /// from re-attempting a full import every time (`importIfNeeded` is independently idempotent
    /// via the sync-state map, but this flag avoids re-scanning every file on every sign-in).
    public var contentImportCompleted: Bool?

    /// Whether this site has completed at least one successful deploy (#740; formerly
    /// `.site-config`'s `CF_WORKER_DEPLOYED`, relocated here by #1960/decision D6 — deploy history
    /// is app-owned state, not site content). `CloudflareDeployTarget.persistWorkerDeployed` sets
    /// it after `cf deploy` succeeds; `checkWorkerNameConflict` skips the collision check
    /// once it is set, and `UntitledSitePropagation` stops propagating renames.
    public var workerDeployed: Bool?

    /// Whether this site's own provisioning has already confirmed its candidate Worker name as
    /// ours (#1075; formerly `CF_WORKER_PROVISIONED`). Set by `SocialWorkerProvisionTarget
    /// .authorize` once the collision check passes and before any `cf` call that could
    /// auto-vivify the Worker, so a retried attempt never misreports its own script as a foreign
    /// conflict. Same relocation rationale as ``workerDeployed``.
    public var workerProvisioned: Bool?

    /// The R2 bucket the deployed-source bundle uploads to (#799, spec §C.4; formerly
    /// `CF_SOURCE_BUCKET`). `nil` — every site today, since no provisioning flow writes it yet —
    /// means the feature is inactive: `DeployCommand` skips the `.bundleUpload` step and
    /// `SourceBundleStatus` reports `.notConfigured`. An R2 bucket name is provisioned
    /// infrastructure, hence `Config/` (#1960).
    public var sourceBundleBucket: String?

    /// The EmDash admin for an EmDash site (#2050) — where writers and editors work, and what
    /// "Open EmDash" opens (via ``SiteEditingSurfaces/emdashAdminURL(settings:)``, which accepts
    /// only `https`). Written when Anglesite provisions EmDash or connects an existing install
    /// (decision 7 in `docs/specs/2026-09-28-external-cms-content-source-decision.md`); `nil`
    /// until then, and always on an Anglesite site. Provisioned infrastructure, hence `Config/`.
    public var emdashAdminURL: URL?

    /// The id of an EmDash site's D1 database (EmDash's `DB` binding, #2050). The app reads the
    /// render backstop's `anglesite_withheld_pages` table from it to tell the owner when a page
    /// isn't showing to readers (#2097). Written alongside ``emdashAdminURL`` when Anglesite
    /// provisions EmDash or connects an existing install; `nil` until then, and always on an
    /// Anglesite site. Provisioned infrastructure, hence `Config/`.
    public var emdashD1DatabaseID: String?

    /// The Cloudflare resources a provisioned EmDash site's Worker is bound to (#2103): its D1
    /// database, R2 media bucket and session KV namespace. Recorded as each is created, so a
    /// failed publish resumes instead of creating them again; ``emdashD1DatabaseID`` is set from
    /// it. `nil` until the first publish, and always on an Anglesite site.
    public var emdashResources: EmDashWorkerConfig.Resources?

    /// The owner's answer to whether this EmDash site's Cloudflare account is on the Workers Paid
    /// plan (#2116), asked once at Publish Site. `true` turns on Workers Caching for the site's
    /// Worker, which bills every request (static files included) but serves articles without
    /// rendering them each time; on the Free plan that would only spend its daily request limit
    /// faster, so `false` and `nil` (not asked yet, e.g. a background publish) leave it off. A
    /// connected install that already has a Worker Loader, a Paid-plan feature, records `true`
    /// without asking. `nil` on an Anglesite site.
    public var emdashWorkersPaidPlan: Bool?

    /// Owner opt-in to checking off-site links during audits (#2001). `nil`/`false` (the default)
    /// means off: `BrokenLinkAuditRunner` only counts external links, never fetches them — probing
    /// needs the network, is slow, and trips bot challenges, so network-dependent findings stay
    /// out of every audit the owner didn't ask for. `true` means the owner turned it on in Site
    /// Settings.
    public var externalLinkCheckEnabled: Bool?

    /// Owner opt-in to keeping links to other sites working (#2807): the Internet Archive is asked to
    /// save the pages that the site links to, and visitors get its copy of a page that is gone. See
    /// ``LinkArchiveKeeper``. `nil`/`false` (the default) means off, because it sends the links'
    /// addresses to another organization, which keeps public copies.
    public var linkArchiveEnabled: Bool?

    /// Sites whose pages ``linkArchiveEnabled`` leaves out, as lowercase names such as
    /// `example.com`, which also covers `www.example.com`. `nil` when the owner named none.
    public var linkArchiveExcludedSites: [String]?

    /// Owner opt-out from drop-time image optimisation (#2019). `nil`/`false` (the default) means
    /// on: `WYSIWYGImageAssetIngestor` converts HEIC/TIFF/BMP to JPEG or PNG, downscales anything
    /// past `ImageOptimizer.defaultMaxPixelSize`, and removes location data before writing a
    /// dropped image — so existing sites get it without a migration, matching the
    /// `markdownForAgentsDisabled` precedent. `true` writes dropped images byte-for-byte.
    public var imageOptimisationDisabled: Bool?

    /// The site's Workers Issues relay registration (#2095 slice 3), refreshed after every publish
    /// by `WorkerIssuesReconciler`. `nil` when the feature is off or the site never registered.
    /// Provisioned infrastructure state, hence `Config/`; the webhook secret is secret-store only.
    public var workerIssuesRelay: WorkerIssuesRelayState?

    /// Cloudflare objects Anglesite made for Worker error reports but couldn't remove when the
    /// owner turned reports off (no sign-in, or Cloudflare refused). The next publish tries again,
    /// so nothing is left in the owner's account and a later re-enable doesn't make a second
    /// automation beside it. `nil` when there's nothing left to remove.
    public var workerIssuesCloudflareCleanup: WorkerIssuesCloudflareAutomation?

    /// Email forwarding that waits for the owner to confirm the mailbox, so Set Up Business Email
    /// can go on with it later. App-owned and never in `Source/`: it names the owner's private
    /// mailbox. `nil` when nothing waits.
    public var pendingEmailForwarding: EmailForwardingSetup.Request?

    /// The steps of the setup wizard that the owner answered with "keep it as it is" or "go on
    /// without" (``SetupWizardStep`` raw values), so the wizard doesn't ask again. Strings, so a step
    /// from a newer Anglesite doesn't make the file unreadable. `nil` until the first such answer.
    public var answeredSetupSteps: Set<String>?

    /// Where and when the site last went live (#2212), from any successful publish, foreground or
    /// background. The site window's publish status shows it. `nil` until the first publish
    /// after this field existed.
    public var lastPublished: LastPublished?

    /// One successful publish: the address visitors use and when it went live.
    public struct LastPublished: Sendable, Codable, Equatable {
        /// The site's public address: the custom domain once it's confirmed, else the deployed URL.
        public var url: URL
        /// When the publish finished.
        public var date: Date

        public init(url: URL, date: Date) {
            self.url = url
            self.date = date
        }
    }

    /// What the safety check found the last time it stopped a publish (#2490), foreground or
    /// background. A click on the "Not published" notification opens these findings even in a
    /// window opened after the block, when nothing is left in memory. Holds only what the scan
    /// reported (its excerpts are already masked, #2323), never a matched value. Cleared by the
    /// next successful publish, so an old block never shows after the site went live.
    public var lastBlockedPublish: LastBlockedPublish?

    /// One publish the safety check stopped: its findings and when it happened.
    public struct LastBlockedPublish: Sendable, Codable, Equatable {
        /// The blockers, as the scan reported them.
        public var failures: [PreDeployCheck.ScanFailure]
        /// The advisories reported with them.
        public var warnings: [PreDeployCheck.ScanWarning]
        /// When the publish was stopped.
        public var date: Date

        public init(failures: [PreDeployCheck.ScanFailure], warnings: [PreDeployCheck.ScanWarning], date: Date) {
            self.failures = failures
            self.warnings = warnings
            self.date = date
        }
    }

    /// The website that this site was copied from, page by page (#1615), and whether the owner showed that it is
    /// theirs, which every publish needs (``WebsiteProof``). `nil` for every other site, also for one that came
    /// from an export file, which only the owner can get.
    public var copiedWebsite: CopiedWebsite?

    /// Memberwise creation. Every parameter defaults to `nil`, matching the type-level
    /// forward-compat rule that all fields stay optional — `SiteSettings()` is the canonical
    /// "no settings yet" value ``SiteConfigStore/load()`` falls back to.
    public init(
        displayName: String? = nil,
        mastodonBaseURL: String? = nil,
        blueskyIdentifier: String? = nil,
        blueskyPDSURL: String? = nil,
        publishToAtmosphere: Bool? = nil,
        deployedSourceBundleCommit: String? = nil,
        activeWorkerIDs: [String]? = nil,
        activeWorkerIDsMigratedToAnglesiteJSON: [String]? = nil,
        lastDeployedWorkerIDs: [String]? = nil,
        provisionedWorkerResources: WorkerComposition.ProvisionedResources? = nil,
        communityOutboxURL: URL? = nil,
        communityActorURL: URL? = nil,
        moderators: [String]? = nil,
        inboxCaptureEnabled: Bool? = nil,
        lastDeployedAPUsername: String? = nil,
        lastDeployedAPActorSlug: String? = nil,
        activityPubHandleRenameAcknowledged: String? = nil,
        markdownForAgentsDisabled: Bool? = nil,
        contentImportCompleted: Bool? = nil,
        workerDeployed: Bool? = nil,
        workerProvisioned: Bool? = nil,
        sourceBundleBucket: String? = nil,
        emdashAdminURL: URL? = nil,
        emdashD1DatabaseID: String? = nil,
        emdashResources: EmDashWorkerConfig.Resources? = nil,
        emdashWorkersPaidPlan: Bool? = nil,
        externalLinkCheckEnabled: Bool? = nil,
        linkArchiveEnabled: Bool? = nil,
        linkArchiveExcludedSites: [String]? = nil,
        imageOptimisationDisabled: Bool? = nil,
        workerIssuesRelay: WorkerIssuesRelayState? = nil,
        workerIssuesCloudflareCleanup: WorkerIssuesCloudflareAutomation? = nil,
        pendingEmailForwarding: EmailForwardingSetup.Request? = nil,
        answeredSetupSteps: Set<String>? = nil,
        lastPublished: LastPublished? = nil,
        lastBlockedPublish: LastBlockedPublish? = nil,
        copiedWebsite: CopiedWebsite? = nil
    ) {
        self.displayName = displayName
        self.mastodonBaseURL = mastodonBaseURL
        self.blueskyIdentifier = blueskyIdentifier
        self.blueskyPDSURL = blueskyPDSURL
        self.publishToAtmosphere = publishToAtmosphere
        self.deployedSourceBundleCommit = deployedSourceBundleCommit
        self.activeWorkerIDs = activeWorkerIDs
        self.activeWorkerIDsMigratedToAnglesiteJSON = activeWorkerIDsMigratedToAnglesiteJSON
        self.lastDeployedWorkerIDs = lastDeployedWorkerIDs
        self.provisionedWorkerResources = provisionedWorkerResources
        self.communityOutboxURL = communityOutboxURL
        self.communityActorURL = communityActorURL
        self.moderators = moderators
        self.inboxCaptureEnabled = inboxCaptureEnabled
        self.lastDeployedAPUsername = lastDeployedAPUsername
        self.lastDeployedAPActorSlug = lastDeployedAPActorSlug
        self.activityPubHandleRenameAcknowledged = activityPubHandleRenameAcknowledged
        self.markdownForAgentsDisabled = markdownForAgentsDisabled
        self.contentImportCompleted = contentImportCompleted
        self.workerDeployed = workerDeployed
        self.workerProvisioned = workerProvisioned
        self.sourceBundleBucket = sourceBundleBucket
        self.emdashAdminURL = emdashAdminURL
        self.emdashD1DatabaseID = emdashD1DatabaseID
        self.emdashResources = emdashResources
        self.emdashWorkersPaidPlan = emdashWorkersPaidPlan
        self.externalLinkCheckEnabled = externalLinkCheckEnabled
        self.linkArchiveEnabled = linkArchiveEnabled
        self.linkArchiveExcludedSites = linkArchiveExcludedSites
        self.imageOptimisationDisabled = imageOptimisationDisabled
        self.workerIssuesRelay = workerIssuesRelay
        self.workerIssuesCloudflareCleanup = workerIssuesCloudflareCleanup
        self.pendingEmailForwarding = pendingEmailForwarding
        self.answeredSetupSteps = answeredSetupSteps
        self.lastPublished = lastPublished
        self.lastBlockedPublish = lastBlockedPublish
        self.copiedWebsite = copiedWebsite
    }
}

/// Reads and changes `Config/settings.plist` for one package.
///
/// Many parts of the app change this file, often at the same time: a publish records what it
/// deployed while the owner flips a switch in Settings. Each of them makes its own store, so actor
/// isolation alone doesn't keep them apart. ``update(_:)`` does: it holds one lock per file, shared
/// by every store in the process, from the read to the write. It is the only way to change the file
/// from outside this module.
///
/// A write never loses what this version of the app can't read. A field that a newer version added,
/// or stores in another form, stays in the file. A file that isn't a settings file at all is moved
/// aside under another name before a new one takes its place.
///
/// The lock covers this process only. A change that iCloud Drive brings in from another Mac still
/// lands as a whole file.
public actor SiteConfigStore {
    /// One lock per `settings.plist` path, shared by every store in the process. `NSLock` rather
    /// than an actor for the reason `DomainConfigStore` gives: the critical section is one small
    /// read and one small write, and synchronous callers need it too.
    private static let fileLocks = SharedInstanceCache<NSLock>()

    /// Top-level keys that earlier builds wrote and this one has replaced. Every other key that
    /// ``SiteSettings`` doesn't know is kept on a write, so these must be named to go away.
    private static let retiredKeys: Set<String> = [
        "inboxCaptureAccountID", "inboxCaptureKVNamespaceID", "webmentionReceivePaidPlanAcknowledged",
    ]

    private let configDirectory: URL
    private let fileManager: FileManager

    /// Points the store at `<configDirectory>/settings.plist` — the package's app-owned
    /// `Config/` directory, never the git-tracked `Source/`. `fileManager` is injectable for
    /// tests.
    public init(configDirectory: URL, fileManager: FileManager = .default) {
        self.configDirectory = configDirectory
        self.fileManager = fileManager
    }

    /// Load settings, or a default (empty) `SiteSettings` when the file is absent or damaged.
    ///
    /// Every field is optional with a sensible default, so a file from a newer build, or a damaged
    /// one, must never block opening a site. A field that doesn't decode reads as `nil`, and the
    /// others keep their values. I/O errors reading an existing file still throw.
    public func load() throws -> SiteSettings {
        try Self.read(from: configDirectory, fileManager: fileManager)
    }

    /// Synchronous, actor-independent read of a package's `settings.plist`. Same contract as
    /// `load()` — absent or damaged file → default `SiteSettings`; an I/O error reading an
    /// existing file throws. Exists so synchronous call sites (e.g. `SiteStore.Site.make`, which
    /// resolves the `displayName` override at construction, #266) can read settings without
    /// hopping onto the actor.
    ///
    /// - Important: Performs synchronous, blocking file I/O on the calling executor. Today's only
    ///   callers reach it via `Site.make` from `SiteStore` actor methods (off the main thread).
    ///   Do not call it — or `Site.make` — from a `@MainActor` context, or it will block the main
    ///   thread on disk.
    public nonisolated static func read(
        from configDirectory: URL,
        fileManager: FileManager = .default
    ) throws -> SiteSettings {
        let store = makeStore(configDirectory: configDirectory, fileManager: fileManager)
        guard store.exists() else { return SiteSettings() }
        return decodeSettings(from: try Data(contentsOf: store.url)) ?? SiteSettings()
    }

    /// Changes the settings in one step: reads the file, applies `body` and writes the result,
    /// with no other write in between.
    ///
    /// Always change the value that `body` receives, never a copy loaded earlier. A copy misses
    /// what other parts of the app wrote since (#1960).
    ///
    /// - Parameter body: Changes the settings as they are on disk now. It runs while the file's
    ///   lock is held, so it must not call back into a `SiteConfigStore` for the same site.
    /// - Returns: The settings as saved.
    /// - Throws: A read or write error, or whatever `body` throws. The settings are then unchanged.
    @discardableResult
    public func update(_ body: @Sendable (inout SiteSettings) throws -> Void) throws -> SiteSettings {
        try Self.update(in: configDirectory, fileManager: fileManager, body)
    }

    /// ``update(_:)`` for synchronous call sites (`DeployStateRelocation`, which runs inside the
    /// synchronous existing-site migration pass). Same blocking-I/O caveat as
    /// ``read(from:fileManager:)``.
    ///
    /// - Parameters:
    ///   - configDirectory: The package's `Config/` directory.
    ///   - fileManager: Injectable for tests.
    ///   - body: Changes the settings as they are on disk now. See ``update(_:)``.
    /// - Returns: The settings as saved.
    /// - Throws: As ``update(_:)`` does.
    @discardableResult
    public nonisolated static func update(
        in configDirectory: URL,
        fileManager: FileManager = .default,
        _ body: (inout SiteSettings) throws -> Void
    ) throws -> SiteSettings {
        let store = makeStore(configDirectory: configDirectory, fileManager: fileManager)
        let lock = fileLocks.instance(forKey: store.url.standardizedFileURL.path) { NSLock() }
        lock.lock()
        defer { lock.unlock() }

        var isDamaged = false
        var settings = SiteSettings()
        if store.exists() {
            let decoded = decodeSettings(from: try Data(contentsOf: store.url))
            isDamaged = decoded == nil
            settings = decoded ?? settings
        }
        try body(&settings)
        if isDamaged { try keepDamagedFile(store.url, fileManager: fileManager) }
        try store.save(settings)
        return settings
    }

    /// Replaces every field. Only for setting up a test: a caller in the app that has a whole
    /// `SiteSettings` to write has a stale one, and must use ``update(_:)``.
    func save(_ settings: SiteSettings) throws {
        try update { $0 = settings }
    }

    /// The synchronous counterpart to `save(_:)`, for the same use.
    nonisolated static func write(
        _ settings: SiteSettings,
        to configDirectory: URL,
        fileManager: FileManager = .default
    ) throws {
        try update(in: configDirectory, fileManager: fileManager) { $0 = settings }
    }

    private static func makeStore(configDirectory: URL, fileManager: FileManager) -> CodableFileStore<SiteSettings> {
        .plist(
            fileURL: configDirectory.appendingPathComponent("settings.plist"),
            fileManager: fileManager,
            merge: keepUnknownFields)
    }

    /// Moves a file that can't be read as settings to `settings.damaged-<time>.plist` beside it, so
    /// that starting again doesn't destroy what may still be recovered from it.
    private static func keepDamagedFile(_ url: URL, fileManager: FileManager) throws {
        let time = ISO8601Timestamp.string(from: Date()).replacingOccurrences(of: ":", with: "-")
        try fileManager.moveItem(
            at: url, to: url.deletingLastPathComponent().appendingPathComponent("settings.damaged-\(time).plist"))
    }

    /// The settings in `data`, or `nil` when it isn't a property list with fields in it.
    private static func decodeSettings(from data: Data) -> SiteSettings? {
        guard var settings = decodeReadableFields(of: data) else { return nil }
        migrateLegacyInboxCaptureFields(into: &settings, from: data)
        return settings
    }

    /// Decodes every field that this version can read. A field that a newer version stores in
    /// another form is left out, and with it nothing else: without that, one such field would make
    /// a published site look like one that was never published.
    private static func decodeReadableFields(of data: Data) -> SiteSettings? {
        let decoder = PropertyListDecoder()
        if let settings = try? decoder.decode(SiteSettings.self, from: data) { return settings }
        guard var fields = try? propertyList(data) else { return nil }
        while true {
            do {
                return try decoder.decode(
                    SiteSettings.self,
                    from: PropertyListSerialization.data(fromPropertyList: fields, format: .xml, options: 0))
            } catch let error as DecodingError {
                // Each pass takes one field out, so this ends.
                guard let path = error.path, removeField(at: path[...], from: &fields) else { return nil }
            } catch {
                return nil
            }
        }
    }

    /// Removes the innermost record's field on `path`; a path into an array removes the whole array.
    /// Returns whether there was one.
    private static func removeField(at path: ArraySlice<any CodingKey>, from fields: inout [String: Any]) -> Bool {
        guard let key = path.first?.stringValue, let value = fields[key] else { return false }
        if var record = value as? [String: Any], removeField(at: path.dropFirst(), from: &record) {
            fields[key] = record
        } else {
            fields[key] = nil
        }
        return true
    }

    /// The `CodableFileStore.Merge` hook that carries fields this version doesn't know over to the
    /// new file, at the top level and inside nested records. A field it does know is never carried
    /// over, so setting one to `nil` clears it.
    ///
    /// Known and unknown are told apart by decoding the existing file and encoding it again: what
    /// doesn't come back is unknown. Arrays are replaced whole.
    @Sendable
    private static func keepUnknownFields(new: Data, existing: Data?) throws -> Data {
        guard let existing,
              let settings = decodeReadableFields(of: existing),
              let old = try propertyList(existing),
              let known = try propertyList(PropertyListEncoder().encode(settings)),
              var merged = try propertyList(new),
              carryUnknownFields(of: old.filter { !retiredKeys.contains($0.key) }, known: known, into: &merged)
        else { return new }
        return try PropertyListSerialization.data(fromPropertyList: merged, format: .xml, options: 0)
    }

    private static func propertyList(_ data: Data) throws -> [String: Any]? {
        try PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any]
    }

    /// Returns whether there was anything to carry.
    private static func carryUnknownFields(
        of old: [String: Any], known: [String: Any], into new: inout [String: Any]
    ) -> Bool {
        var carried = false
        for (key, value) in old {
            if known[key] == nil {
                // A field this version stores in another form gives way to a value it sets itself.
                guard new[key] == nil else { continue }
                new[key] = value
                carried = true
            } else if let value = value as? [String: Any], let known = known[key] as? [String: Any],
                      // A nested record that is gone from `new` was cleared, with everything in it.
                      var record = new[key] as? [String: Any],
                      carryUnknownFields(of: value, known: known, into: &record) {
                new[key] = record
                carried = true
            }
        }
        return carried
    }

    /// One-time, read-only migration for `inboxCaptureAccountID`/`inboxCaptureKVNamespaceID`
    /// (#587) — top-level `SiteSettings` fields that `Resources/Template/integrations/docs/
    /// inbox-setup.md` shipped instructions to hand-set before #764 folded inbox-capture ids into
    /// `provisionedWorkerResources` instead. `PropertyListDecoder` silently drops unknown keys, so
    /// without this, a `settings.plist` written by that old manual-setup step would lose its ids
    /// on the next load. Only fills `provisionedWorkerResources` when it doesn't already carry
    /// inbox ids of its own — a value the new Settings UI wrote always wins over a stale legacy
    /// one. Not persisted here; the next ``update(_:)`` rewrites the file in the new shape and drops
    /// the old keys (`retiredKeys`).
    private static func migrateLegacyInboxCaptureFields(into settings: inout SiteSettings, from data: Data) {
        guard settings.provisionedWorkerResources?.inboxAccountID == nil,
              settings.provisionedWorkerResources?.inboxKVNamespaceID == nil,
              let legacy = try? PropertyListDecoder().decode(LegacyInboxCaptureFields.self, from: data),
              legacy.inboxCaptureAccountID != nil || legacy.inboxCaptureKVNamespaceID != nil
        else { return }
        var resources = settings.provisionedWorkerResources ?? .init()
        resources.inboxAccountID = legacy.inboxCaptureAccountID
        resources.inboxKVNamespaceID = legacy.inboxCaptureKVNamespaceID
        settings.provisionedWorkerResources = resources
    }

    private struct LegacyInboxCaptureFields: Decodable {
        var inboxCaptureAccountID: String?
        var inboxCaptureKVNamespaceID: String?
    }
}

private extension DecodingError {
    /// Where decoding stopped. For a missing field that is the record it belongs to.
    var path: [any CodingKey]? {
        switch self {
        case .typeMismatch(_, let context), .valueNotFound(_, let context), .keyNotFound(_, let context),
             .dataCorrupted(let context):
            return context.codingPath
        @unknown default:
            return nil
        }
    }
}
