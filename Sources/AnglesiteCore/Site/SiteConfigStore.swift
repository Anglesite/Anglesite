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
    /// `workers.active` declaration by `DeployCoordinator.syncWorkerActivationToAnglesiteJSON` (#1172).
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
        lastPublished: LastPublished? = nil,
        lastBlockedPublish: LastBlockedPublish? = nil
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
        self.lastPublished = lastPublished
        self.lastBlockedPublish = lastBlockedPublish
    }
}

/// Reads/writes `Config/settings.plist` for one package. Per-window; owned by the site window.
///
/// Forward infrastructure established by #242 P4 alongside the chat-history relocation into
/// `Config/`. Its first consumer — applying `SiteSettings.displayName` to the displayed site name —
/// is tracked in #266; until then `Config/` holds chat history and this settings file.
public actor SiteConfigStore {
    private let store: CodableFileStore<SiteSettings>

    /// Points the store at `<configDirectory>/settings.plist` — the package's app-owned
    /// `Config/` directory, never the git-tracked `Source/`. `fileManager` is injectable for
    /// tests.
    public init(configDirectory: URL, fileManager: FileManager = .default) {
        self.store = Self.makeStore(configDirectory: configDirectory, fileManager: fileManager)
    }

    /// Load settings, or a default (empty) `SiteSettings` when the file is absent or undecodable.
    ///
    /// A decode failure falls back to defaults rather than throwing: settings are non-critical
    /// (every field is optional with a sensible default), so a config written by a newer build, or
    /// a corrupt one, must never block opening a site — the next `save` rewrites it cleanly. I/O
    /// errors reading an existing file still throw.
    public func load() throws -> SiteSettings {
        try Self.loadSettings(using: store)
    }

    /// Synchronous, actor-independent read of a package's `settings.plist`. Same contract as
    /// `load()` — absent or undecodable file → default `SiteSettings`; an I/O error reading an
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
        try Self.loadSettings(using: makeStore(configDirectory: configDirectory, fileManager: fileManager))
    }

    /// Synchronous, actor-independent write of a package's `settings.plist` — the counterpart to
    /// ``read(from:fileManager:)`` for synchronous call sites (`DeployStateRelocation`, which runs
    /// inside the synchronous existing-site migration pass). Same blocking-I/O caveat as `read`.
    public nonisolated static func write(
        _ settings: SiteSettings,
        to configDirectory: URL,
        fileManager: FileManager = .default
    ) throws {
        try makeStore(configDirectory: configDirectory, fileManager: fileManager).save(settings)
    }

    private static func makeStore(configDirectory: URL, fileManager: FileManager) -> CodableFileStore<SiteSettings> {
        .plist(fileURL: configDirectory.appendingPathComponent("settings.plist"), fileManager: fileManager)
    }

    /// Shared `load()`/`read(from:)` body. Deliberately reads the file once and reuses those same
    /// bytes for both the primary decode and the legacy-field migration below, rather than going
    /// through ``CodableFileStore/loadOrDefault(_:)`` (which would swallow the `Data(contentsOf:)`
    /// I/O error this method must still propagate — #1917 review).
    private static func loadSettings(using store: CodableFileStore<SiteSettings>) throws -> SiteSettings {
        guard store.exists() else { return SiteSettings() }
        let data = try Data(contentsOf: store.url)
        guard var settings = try? PropertyListDecoder().decode(SiteSettings.self, from: data) else {
            return SiteSettings()
        }
        migrateLegacyInboxCaptureFields(into: &settings, from: data)
        return settings
    }

    /// One-time, read-only migration for `inboxCaptureAccountID`/`inboxCaptureKVNamespaceID`
    /// (#587) — top-level `SiteSettings` fields that `Resources/Template/integrations/docs/
    /// inbox-setup.md` shipped instructions to hand-set before #764 folded inbox-capture ids into
    /// `provisionedWorkerResources` instead. `PropertyListDecoder` silently drops unknown keys, so
    /// without this, a `settings.plist` written by that old manual-setup step would lose its ids
    /// on the next load. Only fills `provisionedWorkerResources` when it doesn't already carry
    /// inbox ids of its own — a value the new Settings UI wrote always wins over a stale legacy
    /// one. Not persisted here; the next `save()` naturally rewrites the file in the new shape.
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

    /// Persist settings to `settings.plist` (XML plist, atomic), creating `Config/` if needed.
    public func save(_ settings: SiteSettings) throws {
        try store.save(settings)
    }

    /// Load, mutate, save — the read-modify-write every marker write should use (#1960). Several
    /// independent writers touch `settings.plist` during one deploy (the deploy target's
    /// `workerDeployed`/`workerProvisioned` markers and `deployedSourceBundleCommit`, then
    /// `DeployCoordinator.persistProvisionedResources`); each must start from the file's current
    /// contents rather than a snapshot loaded at deploy start, or the last writer silently drops
    /// the earlier ones' fields. Returns the settings as saved.
    @discardableResult
    public func update(_ body: (inout SiteSettings) throws -> Void) throws -> SiteSettings {
        var settings = try load()
        try body(&settings)
        try save(settings)
        return settings
    }
}
