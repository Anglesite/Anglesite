import Foundation
import Observation
import AnglesiteCore

@MainActor
@Observable
final class PlistEditorModel {
    let file: FileRef
    let sourceDirectory: URL
    /// Set by `SiteWindowModel.openWebsiteSettings(landOn:)` (#975 follow-up: the security-reports
    /// toolbar badge's "View all in Security Reports" button) to request a tab switch from outside
    /// `PlistEditorView`. The view applies it and clears it back to `nil` — see its
    /// `onChange(of: model.requestedTab)`.
    var requestedTab: SettingsTab?
    /// The site's name, as the Title field shows it after a load. ``siteWasRenamed(to:)`` keeps it
    /// current when the owner renames the site elsewhere while Settings is open.
    private var initialWebsiteTitle: String
    private let analyticsProvider: any CloudflareWebAnalyticsProviding
    private let rumAnalyticsProvider: any CloudflareRUMAnalyticsProviding
    private let customAnalyticsValidator: any CustomAnalyticsHTMLValidating
    private let keychain: KeychainStore
    private let capabilityProber: CloudflareCapabilityProber
    private let reader: any CloudflareReading
    private let appSettings: AppSettings
    var entries: [PlistDocumentIO.PlistEntry] = []
    private(set) var savedEntries: [PlistDocumentIO.PlistEntry] = []
    private var allEntries: [PlistDocumentIO.PlistEntry] = []
    private(set) var lastModified: Date?
    private(set) var loadFailure: OwnerFacingCopy.Failure?
    /// The owner summary of `loadFailure`; `loadErrorDetail` holds its Show Details text (#2292).
    var loadError: String? { loadFailure?.summary }
    var loadErrorDetail: String? { loadFailure?.detail }
    /// Set when the title saved but renaming the site in the Sites list didn't (#2430).
    private(set) var titleRenameFailure: OwnerFacingCopy.Failure?
    /// The owner summary of `titleRenameFailure`; `titleRenameErrorDetail` holds its Show Details text.
    var titleRenameError: String? { titleRenameFailure?.summary }
    var titleRenameErrorDetail: String? { titleRenameFailure?.detail }
    /// Set when the owner edits the title; cleared once a rename in the Sites list works (#2430).
    private(set) var titleAwaitingRename = false
    private(set) var iconFailure: OwnerFacingCopy.Failure?
    /// The owner summary of `iconFailure`; `iconErrorDetail` holds its Show Details text (#2292).
    var iconError: String? { iconFailure?.summary }
    var iconErrorDetail: String? { iconFailure?.detail }
    private(set) var analyticsFailure: OwnerFacingCopy.Failure?
    /// The owner summary of `analyticsFailure`; `analyticsErrorDetail` holds its Show Details text (#2292).
    var analyticsError: String? { analyticsFailure?.summary }
    var analyticsErrorDetail: String? { analyticsFailure?.detail }
    private(set) var isLoading = false
    private(set) var isInstallingIcons = false
    private(set) var isSavingAnalytics = false
    private(set) var isConfiguringCloudflareAnalytics = false
    private(set) var isLoadingRUMSummary = false
    private(set) var rumSummary: RUMAnalyticsSummary?
    private(set) var rumSummaryFailure: OwnerFacingCopy.Failure?
    /// The owner summary of `rumSummaryFailure`; `rumSummaryErrorDetail` holds its Show Details text (#2292).
    var rumSummaryError: String? { rumSummaryFailure?.summary }
    var rumSummaryErrorDetail: String? { rumSummaryFailure?.detail }
    private(set) var hasWebsiteIcons = false
    /// Where this site publishes — `anglesite.json`'s `deployTarget` (#1682), as one of
    /// `DeployTargetSelection.selectableIDs`. Always a value the deploy path would actually act
    /// on: a `nil` or unrecognized declaration loads as `CloudflareDeployTarget.id`, the same
    /// resolution `DeployTargetSelection` applies, so the picker can never show a host the site
    /// wouldn't really deploy to. Persisted immediately by `setDeployTarget(_:)` rather than
    /// through the tab's dirty-tracked save aggregation — it's a single declared choice with no
    /// partially-typed intermediate state to protect, matching the Workers tab's toggles.
    private(set) var deployTargetID = CloudflareDeployTarget.id
    /// The site's automatic typography settings (#2557) — `anglesite.json`'s `typography`, as
    /// loaded. `nil` means the file doesn't say, which the build reads as on with every default
    /// rule. Persisted immediately by `setTypographyEnabled(_:)` / `setTypographyRule(_:enabled:)`,
    /// like `deployTargetID`.
    private(set) var typography: DomainConfig.Typography?
    private(set) var typographyFailure: OwnerFacingCopy.Failure?
    /// The owner summary of `typographyFailure`; `typographyErrorDetail` holds its Show Details text (#2292).
    var typographyError: String? { typographyFailure?.summary }
    var typographyErrorDetail: String? { typographyFailure?.detail }
    /// Set when `anglesite.json` exists but doesn't load (for example, another section has a
    /// value of the wrong type). `typography` then reads `nil`, which would show the switch on
    /// whatever the file says, so the group is disabled and nothing is written until the pane
    /// is reopened over a file that loads.
    private(set) var typographyLoadFailed = false
    var analyticsSettings = WebsiteAnalyticsAsset.Settings() {
        didSet {
            if oldValue.customHeadTag != analyticsSettings.customHeadTag {
                analyticsFailure = nil
            }
        }
    }
    private(set) var savedAnalyticsSettings = WebsiteAnalyticsAsset.Settings()
    var langSettings = SiteLanguageAsset.Settings()
    private(set) var savedLangSettings = SiteLanguageAsset.Settings()
    private(set) var langFailure: OwnerFacingCopy.Failure?
    /// The owner summary of `langFailure`; `langErrorDetail` holds its Show Details text (#2292).
    var langError: String? { langFailure?.summary }
    var langErrorDetail: String? { langFailure?.detail }
    private(set) var isSavingLang = false
    /// How visitors reach the business (`src/data/profile.json`).
    var businessDetails = BusinessDetails()
    private(set) var savedBusinessDetails = BusinessDetails()
    private(set) var businessDetailsFailure: OwnerFacingCopy.Failure?
    /// The owner summary of `businessDetailsFailure`; `businessDetailsErrorDetail` holds its Show Details text.
    var businessDetailsError: String? { businessDetailsFailure?.summary }
    var businessDetailsErrorDetail: String? { businessDetailsFailure?.detail }
    private(set) var isSavingBusinessDetails = false
    /// Set when the profile exists but can't be read. The fields are then empty and disabled, so
    /// a save can't replace what is in the file.
    private(set) var businessDetailsLoadFailed = false
    /// The fields whose value in the file has a form that the app can't show, so they can't be edited.
    private(set) var unsupportedBusinessFields: Set<BusinessDetails.Field> = []
    /// The opening hours as one text, a line for each group of days.
    var businessHoursText: String {
        get { businessDetails.hours.joined(separator: "\n") }
        set { businessDetails.hours = newValue.components(separatedBy: "\n") }
    }
    var redirectEntries: [RedirectsStore.RedirectEntry] = []
    private(set) var savedRedirectEntries: [RedirectsStore.RedirectEntry] = []
    private(set) var redirectsFailure: OwnerFacingCopy.Failure?
    /// The owner summary of `redirectsFailure`; `redirectsErrorDetail` holds its Show Details text (#2292).
    var redirectsError: String? { redirectsFailure?.summary }
    var redirectsErrorDetail: String? { redirectsFailure?.detail }
    private(set) var isSavingRedirects = false
    private(set) var redirectsLoadFailed = false
    /// The Menu tab's own model (#2945).
    let siteMenu: SiteMenuModel
    var utmCampaigns: [UTMCodesStore.Campaign] = []
    private(set) var savedUTMCampaigns: [UTMCodesStore.Campaign] = []
    private(set) var utmCodesFailure: OwnerFacingCopy.Failure?
    /// The owner summary of `utmCodesFailure`; `utmCodesErrorDetail` holds its Show Details text (#2292).
    var utmCodesError: String? { utmCodesFailure?.summary }
    var utmCodesErrorDetail: String? { utmCodesFailure?.detail }
    private(set) var isSavingUTMCodes = false
    private(set) var utmCodesLoadFailed = false
    var conflictDiskContents: String?
    var licensingPolicy = LicensingPolicy() {
        didSet {
            // The clamp lives here rather than in each picker's binding so there is exactly one
            // place a permit-and-block contradiction can be introduced, and it cannot survive.
            // Unlike a plain stored property, `@Observable`'s macro-generated setter for
            // `licensingPolicy` routes *any* write to one of its fields — including this one to
            // `.usage` — back through the whole property's own setter, re-entering `didSet`.
            // `.clamped` is idempotent, so the guard here is what actually stops the recursion:
            // without it, the reentrant `didSet` reassigns unconditionally, re-enters itself
            // again, and blows the stack (confirmed with a real SIGSEGV/stack-overflow crash).
            let clamped = licensingPolicy.usage.clamped
            if clamped != licensingPolicy.usage {
                licensingPolicy.usage = clamped
            }
        }
    }
    private(set) var savedLicensingPolicy = LicensingPolicy()
    private(set) var licensingFailure: OwnerFacingCopy.Failure?
    /// The owner summary of `licensingFailure`; `licensingErrorDetail` holds its Show Details text (#2292).
    var licensingError: String? { licensingFailure?.summary }
    var licensingErrorDetail: String? { licensingFailure?.detail }
    private(set) var isSavingLicensing = false
    private(set) var licensingLoadFailed = false
    /// The site's Cloudflare zone ID, resolved lazily by `resolveBotPreferenceSyncZoneIfNeeded()`
    /// the first time `ContentLicensingTab` appears — not in `load()` (#1631), so opening
    /// Website Settings never blocks on a Cloudflare round trip for owners who never visit
    /// Licensing. `nil` until resolved, and permanently `nil` when `AppSettings
    /// .botPreferenceSyncUIEnabled` is off, no domain is configured, no Cloudflare token is
    /// available, or the domain doesn't resolve to a zone. `ContentLicensingTab` uses this both
    /// to decide whether to show the "Bot blocklist managed by" control at all, and to build the
    /// dashboard deep link once it does.
    private(set) var botPreferenceSyncZoneID: String?
    /// Guards `resolveBotPreferenceSyncZoneIfNeeded()` against re-entrancy — `ContentLicensingTab`
    /// calls it from `.task`, which SwiftUI restarts whenever the tab view re-mounts (e.g.
    /// switching to another tab and back), not just on first appearance.
    private var botPreferenceSyncZoneResolutionStarted = false
    /// Whether Markdown for Agents (#1247) is enabled for this site's deploys — `Config/`-backed
    /// (`SiteSettings.markdownForAgentsDisabled`), not part of `licensingPolicy`'s git-tracked
    /// `licensing.json`: it's a Cloudflare zone setting applied at deploy time, not generated
    /// content. Defaults to `true` (enabled), matching the feature's default-on ask.
    private(set) var markdownForAgentsEnabled = true
    private(set) var markdownForAgentsFailure: OwnerFacingCopy.Failure?
    /// The owner summary of `markdownForAgentsFailure`; `markdownForAgentsErrorDetail` holds its Show Details text (#2292).
    var markdownForAgentsError: String? { markdownForAgentsFailure?.summary }
    var markdownForAgentsErrorDetail: String? { markdownForAgentsFailure?.detail }
    /// Whether site audits also check links to other sites (#2001) — `Config/`-backed
    /// (`SiteSettings.externalLinkCheckEnabled`), read by `BrokenLinkAuditRunner` at audit time.
    /// Defaults to `false`: network-dependent findings stay opt-in.
    private(set) var externalLinkCheckEnabled = false
    private(set) var externalLinkCheckFailure: OwnerFacingCopy.Failure?
    /// The owner summary of `externalLinkCheckFailure`; `externalLinkCheckErrorDetail` holds its Show Details text (#2292).
    var externalLinkCheckError: String? { externalLinkCheckFailure?.summary }
    var externalLinkCheckErrorDetail: String? { externalLinkCheckFailure?.detail }
    /// Whether links to other sites are kept working with the Internet Archive's copies (#2807) —
    /// `Config/`-backed (`SiteSettings.linkArchiveEnabled`), read by `LinkArchiveKeeper`. Off until
    /// the owner turns it on, because it sends the links' addresses to another organization.
    private(set) var linkArchiveEnabled = false
    /// Whether this kind of site can have it: the copies go in when the site is built, and an EmDash
    /// site renders its pages on request.
    private(set) var isLinkArchiveAvailable = false
    /// The sites it leaves out, as the owner types them, with commas between them.
    var linkArchiveExcludedSites = ""
    private(set) var savedLinkArchiveExcludedSites = ""
    private(set) var isSavingLinkArchive = false
    private(set) var linkArchiveFailure: OwnerFacingCopy.Failure?
    /// The owner summary of `linkArchiveFailure`; `linkArchiveErrorDetail` holds its Show Details text (#2292).
    var linkArchiveError: String? { linkArchiveFailure?.summary }
    var linkArchiveErrorDetail: String? { linkArchiveFailure?.detail }
    var mtaStsSettings = MTAStsPolicyAsset.Settings()
    private(set) var savedMtaStsSettings = MTAStsPolicyAsset.Settings()
    private(set) var mtaStsFailure: OwnerFacingCopy.Failure?
    /// The owner summary of `mtaStsFailure`; `mtaStsErrorDetail` holds its Show Details text (#2292).
    var mtaStsError: String? { mtaStsFailure?.summary }
    var mtaStsErrorDetail: String? { mtaStsFailure?.detail }
    private(set) var isSavingMtaSts = false
    private(set) var isPublishingMtaStsDNS = false
    /// The result of connecting `mta-sts.<domain>` to the site after the records are published
    /// (#2313). `nil` until a publish gets that far; cleared when a new publish starts.
    private(set) var mtaStsHostOutcome: MTAStsPolicyHostCommand.Outcome?
    /// A record plan that would remove something other than an older mail security setting,
    /// held until the owner answers the confirmation (#2313). `nil` when nothing is waiting.
    private(set) var pendingMtaStsChanges: [MTAStsDNSChange]?
    /// The host result checked before `pendingMtaStsChanges` was planned, shown once it applies.
    private var pendingMtaStsHostOutcome: MTAStsPolicyHostCommand.Outcome?
    /// Bound to the replace-confirmation alert. A plain stored flag, not derived from
    /// `pendingMtaStsChanges`: the alert clears its binding as it closes, and that must not drop
    /// the plan before the Replace button's action reads it.
    var mtaStsReplaceConfirmationPresented = false
    private let domainOperations: any DomainOperationsService
    private let mtaStsHost: MTAStsPolicyHostCommand
    var securityReportingSettings = SecurityReportingAsset.Settings()
    private(set) var savedSecurityReportingSettings = SecurityReportingAsset.Settings()
    private(set) var securityReportingFailure: OwnerFacingCopy.Failure?
    /// The owner summary of `securityReportingFailure`; `securityReportingErrorDetail` holds its Show Details text (#2292).
    var securityReportingError: String? { securityReportingFailure?.summary }
    var securityReportingErrorDetail: String? { securityReportingFailure?.detail }
    private(set) var isSavingSecurityReporting = false
    private(set) var isCheckingRepoSecurity = false
    private(set) var isAdoptingAdvisoryForm = false
    private(set) var securityReportingReadiness: SecurityReportingReadiness = .unknown
    private(set) var securityReportingRepo: RemoteRepo?
    /// Last known repo visibility. `.alreadyConfigured` doesn't distinguish public from private
    /// (deliberately — the setup is done either way), so the view needs this to warn an owner who
    /// published the advisory form and *then* made the repository private.
    private(set) var securityReportingRepoIsPrivate = false
    /// Last known private-vulnerability-reporting state. `.alreadyConfigured` doesn't distinguish
    /// PVR on from off either (same reason as `securityReportingRepoIsPrivate`), so the view needs
    /// this to warn an owner whose published contact routes to a form the repo can't receive —
    /// e.g. PVR was never turned on, or was switched off on github.com after the contact was set.
    private(set) var securityReportingPVREnabled = false
    /// True once `securityReportingRepoIsPrivate`/`securityReportingPVREnabled` have actually been
    /// populated by a successful check of the *current* repo. `recordCheckFailure(...)` can put
    /// readiness at `.alreadyConfigured` from the local contacts list alone, with no network call
    /// — so on a first-ever failed check (or after the remote changes), those two flags are still
    /// their unpopulated `false` defaults. The view must not render either sub-warning from that
    /// unpopulated data, which would assert PVR/visibility state nobody actually observed.
    private(set) var securityReportingStateIsKnown = false
    /// Open GitHub security advisories + Dependabot alerts for this site (#975, the inbound
    /// half of #843) — the same instance `SiteWindowModel` owns and the toolbar badge reads, so
    /// a check kicked off from either place is visible in both.
    let securityReports: SecurityReportsModel
    /// The package updates applied when the site opened, threaded in from `SiteWindowModel`
    /// so a Dependabot-alert row can offer the same fix without a second `package.json` read.
    private let dependencySyncOffers: DependencySyncOffers
    /// Opens the dependency-update sheet for a single matched offer — forwards to
    /// `SiteWindowModel.presentDependencyFixSheet(_:)`; a closure (not a direct dependency) so
    /// this model doesn't need to know about `SiteWindowModel` or sheet presentation at all.
    private let onOpenDependencyFix: (DependencyUpdateOffer) -> Void
    /// Called once after each typography change is saved to `anglesite.json` (#2557), never
    /// after a refused or failed write. `SiteWindowModel` wires it to
    /// `PreviewModel.requestDevServerRestart()`: the dev server reads `typography` only when it
    /// starts, so the app restarts the preview itself instead of asking the owner to.
    private let onTypographyChanged: () -> Void
    private let repoSecurity: any RepoSecurityReading & RepoSecurityWriting
    private let gitRunner: BackupCommand.GitRunner
    private let githubToken: @Sendable () throws -> String?
    /// Commits each setting the build reads right after its files are written (#1874, #2630),
    /// because a publish leaves out what isn't committed. Injectable through `init`'s
    /// `commitSettings` so tests observe (or fail) the commit without a real repo.
    private let commitSettings: SettingsCommitter

    // MARK: - Workers tab (#710)

    /// One catalog `group` section of the Workers tab, sorted by group key.
    struct WorkerGroup: Identifiable {
        let id: String
        let name: String
        var rows: [WorkerRow]
    }

    /// One catalog worker row. Component-tied rows are read-only status (design doc §8 — their
    /// active state is always recomputed from the site graph, never toggled); settings-activated
    /// rows carry the toggle state mirrored from `SiteSettings.activeWorkerIDs`.
    struct WorkerRow: Identifiable {
        let descriptor: WorkerDescriptor
        var status: Status
        var id: String { descriptor.id }

        enum Status: Equatable {
            case componentTied(affectedPages: [SiteGraphNode])
            case settingsActivated(isOn: Bool)
        }
    }

    private(set) var workerGroups: [WorkerGroup] = []
    private(set) var workersFailure: OwnerFacingCopy.Failure?
    /// The owner summary of `workersFailure`; `workersErrorDetail` holds its Show Details text (#2292).
    var workersError: String? { workersFailure?.summary }
    var workersErrorDetail: String? { workersFailure?.detail }
    private(set) var isLoadingWorkers = false
    private(set) var inboxCaptureEnabled = false
    private(set) var inboxCaptureNamespaceID: String?
    private(set) var inboxCaptureFailure: OwnerFacingCopy.Failure?
    /// The owner summary of `inboxCaptureFailure`; `inboxCaptureErrorDetail` holds its Show Details text (#2292).
    var inboxCaptureError: String? { inboxCaptureFailure?.summary }
    var inboxCaptureErrorDetail: String? { inboxCaptureFailure?.detail }
    private(set) var workerLastDeployedIDs: [String] = []
    /// The site's Workers Issues relay registration (#2095 slice 3), as the last publish left it.
    private(set) var workerIssuesRelay: WorkerIssuesRelayState?
    /// The most recently loaded `SiteSettings`, the base for toggle read-modify-write saves.
    private var workerSettings = SiteSettings()

    /// A switch in the Workers tab, for a feature that runs in the site's Worker.
    enum ServerFeature: Equatable {
        case worker(id: String)
        case inboxCapture
    }

    /// The question whether to add Anglesite's server code to a site that has none (#2773).
    struct ServerCodeOffer: Equatable {
        /// What a yes also turns on; `nil` when the owner asked for the code alone.
        let feature: ServerFeature?
        /// The site's own files that the code replaces, by path in the site.
        let replacing: [String]
    }

    /// Whether the site has no server code yet, so that no feature in the tab can run.
    private(set) var needsServerCode = false
    /// The open question, `nil` when there is none.
    private(set) var serverCodeOffer: ServerCodeOffer?
    private(set) var isAddingServerCode = false
    private let templateDirectory: URL?
    /// Called once the server code is in the site's history, to bring it to the running preview.
    /// ``onActiveWorkersChanged`` then starts it there.
    private let onServerCodeAdded: () async -> Void

    /// The Inbox Capture section's "forward to email" text field (#1570) — pre-filled by
    /// `loadWorkers()` from `DeployCoordinator.resolveInboxForwardEmail` (`anglesite.json`'s
    /// `email.inboxForwardAddress`). Mutable, like `activityPubUsername`, so the Workers tab can
    /// bind a `TextField` directly for live typing; `saveInboxForwardEmail(_:)` is the explicit
    /// commit step. A dedicated field rather than reusing `email.dmarcReportEmail` — see that
    /// field's doc comment (`DomainConfig.Email`) for why forwarding must be an explicit,
    /// separate opt-in.
    var inboxForwardEmail = ""
    private(set) var inboxForwardEmailError: String?

    /// The ActivityPub handle text field's current value (#1239) — pre-filled with
    /// `DeployCoordinator.resolveEffectiveActivityPubUsername` (the `.site-config` `AP_USERNAME`
    /// override, or the hostname-derived default) by `loadWorkers()`. Mutable (like
    /// `websiteTitle`) so the Workers tab can bind a `TextField` to it directly for live typing;
    /// `saveActivityPubUsername(_:)` is the explicit commit step, called on blur/submit.
    var activityPubUsername = ""
    /// The advisory lock (design doc §"Owner-chosen username"): once the actor has federated
    /// (`DeployCoordinator.isActivityPubHandleLocked`), the field goes read-only in the UI.
    /// `Source/` stays a plain, hand-editable git repo regardless (CLAUDE.md "Git is the source
    /// of truth") — deploy-time rename detection (`saveActivityPubUsername`'s sibling concern on
    /// the deploy path) is the real backstop, not this flag.
    private(set) var activityPubUsernameLocked = false
    private(set) var activityPubUsernameError: String?

    /// The owner's old Fediverse accounts ("Moved From", #2568), as the actor IRIs stored in
    /// `.site-config` — see `MovedFromAccounts`. Loaded by `loadWorkers()`.
    private(set) var movedFromAccounts: [String] = []
    /// The Moved From section's text field: a handle or a profile address, not yet looked up.
    var newMovedFromAccount = ""
    private(set) var isCheckingMovedFromAccount = false
    private(set) var movedFromFailure: OwnerFacingCopy.Failure?
    var movedFromError: String? { movedFromFailure?.summary }
    var movedFromErrorDetail: String? { movedFromFailure?.detail }
    private let accountResolverTransport: CommunityActorResolver.Transport

    /// Whether posting apps that can't bind their sign-in to one device are let in (#2686), from
    /// `.site-config` — see `PostingAppAccess`. Loaded by `loadWorkers()`.
    private(set) var allowsMorePostingApps = false
    private(set) var postingAppsFailure: OwnerFacingCopy.Failure?
    /// Whether Mastodon apps may also post, follow and change the profile, from `.site-config` — see
    /// `MastodonAppAccess`. Loaded by `loadWorkers()`.
    private(set) var allowsMastodonAppChanges = false
    private(set) var mastodonAppsFailure: OwnerFacingCopy.Failure?
    /// The Workers tab's box with the password for signing in to the site (#2707).
    let ownerPassword: OwnerPasswordModel

    private let configDirectory: URL?
    private let workerCatalogProvider: @Sendable () async -> [WorkerDescriptor]
    private let graphSnapshotProvider: @MainActor () -> SiteGraphExplorerSnapshot?
    private let onActiveWorkersChanged: (SiteSettings) async -> Void

    // MARK: - Social tab (#1233)

    /// The Social tab's Bluesky box: the site's account and signing in to it (#1485).
    let bluesky: BlueskyAccountModel
    /// Whether this site has a Bluesky account configured — the same
    /// `POSSECredentialResolver` check that gates `POSSESyndicationCommand` and
    /// `StandardSitePublishCommand` themselves, so the Settings toggle's default-on state can
    /// never read "connected" when the actual publish pass would no-op.
    var blueskyConnected: Bool { bluesky.isConnected }
    private(set) var socialFailure: OwnerFacingCopy.Failure?
    /// The owner summary of `socialFailure`; `socialErrorDetail` holds its Show Details text (#2292).
    var socialError: String? { socialFailure?.summary }
    var socialErrorDetail: String? { socialFailure?.detail }
    /// The most recently loaded `SiteSettings`, the base for the Atmosphere toggle's
    /// read-modify-write saves — mirrors `workerSettings`'s role for the Workers tab.
    private var socialSettings = SiteSettings()
    /// The site's own address, for the owner to copy into other profiles (#2667); `nil` before the
    /// first publish. Loaded by `loadSocial()`.
    private(set) var siteHomePage: String?
    /// The owner's profiles on other services, with what each still needs (#2695), and whether the
    /// home page links to them. Loaded by `loadProfileLinks()`.
    private(set) var profileLinks: [ProfileLinkCheck.Row] = []
    private(set) var profileLinksLayout = ProfileLinksLayoutMigration.Layout.linksProfiles
    private let redirectProbe: any RedirectProbing
    private let siteID: String?

    /// "Publish posts to the Atmosphere" toggle state: an explicit choice always wins, and an
    /// unset choice defaults **on** once a Bluesky account is connected (design doc §6 — "the
    /// app advises; connecting the account is the owner's intent to be on that network").
    var publishToAtmosphere: Bool { socialSettings.publishToAtmosphere ?? true }

    var isDirty: Bool { entries != savedEntries && loadError == nil && !isLoading }
    var isAnalyticsDirty: Bool { analyticsSettings != savedAnalyticsSettings && loadError == nil && !isLoading }
    var isLangDirty: Bool { langSettings != savedLangSettings && loadError == nil && !isLoading }
    var isBusinessDetailsDirty: Bool {
        businessDetails.trimmed != savedBusinessDetails && loadError == nil && !isLoading && !businessDetailsLoadFailed
    }
    var isLinkArchiveDirty: Bool {
        linkArchiveExcludedSites != savedLinkArchiveExcludedSites && loadError == nil && !isLoading
    }
    var isRedirectsDirty: Bool { redirectEntries != savedRedirectEntries && loadError == nil && !isLoading }
    /// A blank entry is nothing to save, so it doesn't count.
    var isUTMCodesDirty: Bool {
        utmCampaigns.filter { !$0.isBlank } != savedUTMCampaigns && loadError == nil && !isLoading
    }
    var isLicensingDirty: Bool { licensingPolicy != savedLicensingPolicy && loadError == nil && !isLoading }
    var isMtaStsDirty: Bool { mtaStsSettings != savedMtaStsSettings && loadError == nil && !isLoading }
    var isSecurityReportingDirty: Bool {
        securityReportingSettings != savedSecurityReportingSettings && loadError == nil && !isLoading
    }
    var cloudflareAnalyticsEnabled: Bool { !analyticsSettings.cloudflareToken.isEmpty }
    var customAnalyticsValidationMessage: String? {
        WebsiteAnalyticsAsset.customHeadTagValidationMessage(analyticsSettings.customHeadTag)
    }

    var validationMessage: String? {
        for entry in entries {
            if case .unsupported(let description) = entry.value {
                return "\(entry.key) is a \(description.lowercased()) value, which this editor can't save yet."
            }
        }
        return nil
    }

    var websiteTitle: String {
        get {
            guard let entry = entries.first, case .string(let title) = entry.value else { return "" }
            return title
        }
        set {
            guard let index = entries.firstIndex(where: Self.isWebsiteTitleEntry) else { return }
            // Nothing is owed when the owner types the site's present name again.
            if entries[index].value != .string(newValue) { titleAwaitingRename = newValue != initialWebsiteTitle }
            entries[index].value = .string(newValue)
        }
    }

    /// Shows a name that the site got elsewhere (the Website inspector, the Sites list), so that Title
    /// is the same value in each place. A title that the owner is changing here stays.
    func siteWasRenamed(to name: String) {
        initialWebsiteTitle = name
        guard let index = entries.firstIndex(where: Self.isWebsiteTitleEntry),
              let savedIndex = savedEntries.firstIndex(where: Self.isWebsiteTitleEntry) else { return }
        if entries[index] == savedEntries[savedIndex] { entries[index].value = .string(name) }
        savedEntries[savedIndex].value = .string(name)
        if websiteTitle == name { titleAwaitingRename = false }
    }

    init(file: FileRef, websiteTitle: String, sourceDirectory: URL,
         configDirectory: URL? = nil,
         siteID: String? = nil,
         workerCatalogProvider: (@Sendable () async -> [WorkerDescriptor])? = nil,
         graphSnapshotProvider: @escaping @MainActor () -> SiteGraphExplorerSnapshot? = { nil },
         onActiveWorkersChanged: @escaping (SiteSettings) async -> Void = { _ in },
         templateDirectory: URL? = TemplateRuntime.resolve().url,
         onServerCodeAdded: @escaping () async -> Void = {},
         analyticsProvider: any CloudflareWebAnalyticsProviding = CloudflareWebAnalyticsClient(),
         rumAnalyticsProvider: any CloudflareRUMAnalyticsProviding = CloudflareRUMAnalyticsClient(),
         customAnalyticsValidator: (any CustomAnalyticsHTMLValidating)? = nil,
         containerControlProvider: @escaping AstroHTMLValidator.ContainerControlProvider = { nil },
         keychain: KeychainStore = KeychainStore(),
         capabilityProber: CloudflareCapabilityProber = CloudflareCapabilityProber(),
         reader: any CloudflareReading = HTTPCloudflareClient(),
         appSettings: AppSettings = .shared,
         bluesky: BlueskyAccountModel? = nil,
         ownerPassword: OwnerPasswordModel? = nil,
         domainOperations: any DomainOperationsService = DomainOperations(),
         mtaStsHost: MTAStsPolicyHostCommand = MTAStsPolicyHostCommand(),
         repoSecurity: any RepoSecurityReading & RepoSecurityWriting = HTTPGitHubClient(),
         gitRunner: @escaping BackupCommand.GitRunner = BackupCommand.defaultRunner,
         githubToken: @escaping @Sendable () throws -> String? = { try KeychainStore().readGitHubToken() },
         securityReports: SecurityReportsModel? = nil,
         dependencySyncOffers: DependencySyncOffers = DependencySyncOffers(),
         onOpenDependencyFix: @escaping (DependencyUpdateOffer) -> Void = { _ in },
         onTypographyChanged: @escaping () -> Void = {},
         accountResolverTransport: @escaping CommunityActorResolver.Transport
             = CommunityActorResolver.defaultTransport,
         redirectProbe: any RedirectProbing = HTTPRedirectProbe(),
         commitSettings: SettingsCommitter.Commit? = nil) {
        self.file = file
        self.initialWebsiteTitle = websiteTitle
        self.sourceDirectory = sourceDirectory
        self.configDirectory = configDirectory
        self.siteID = siteID
        // Resolved here for the same reason as `workerCatalogProvider` below.
        self.bluesky = bluesky ?? BlueskyAccountModel(siteID: siteID, configDirectory: configDirectory)
        self.ownerPassword = ownerPassword ?? OwnerPasswordModel(siteID: siteID, store: keychain)
        // Resolved here rather than as a default argument: a closure creating and awaiting an
        // actor can't be a default value in this @MainActor initializer under strict concurrency.
        self.workerCatalogProvider = workerCatalogProvider ?? {
            await WorkerCatalogFetcher.production().catalog()
        }
        self.graphSnapshotProvider = graphSnapshotProvider
        self.onActiveWorkersChanged = onActiveWorkersChanged
        self.templateDirectory = templateDirectory
        self.onServerCodeAdded = onServerCodeAdded
        self.analyticsProvider = analyticsProvider
        self.rumAnalyticsProvider = rumAnalyticsProvider
        // `customAnalyticsValidator` lets tests inject a fake directly; production leaves it nil
        // and instead wires `containerControlProvider` through to the real `AstroHTMLValidator`,
        // resolved lazily at validation time (#961).
        self.customAnalyticsValidator = customAnalyticsValidator
            ?? AstroHTMLValidator(containerControlProvider: containerControlProvider)
        self.keychain = keychain
        self.capabilityProber = capabilityProber
        self.reader = reader
        self.appSettings = appSettings
        self.domainOperations = domainOperations
        self.mtaStsHost = mtaStsHost
        self.repoSecurity = repoSecurity
        self.gitRunner = gitRunner
        self.githubToken = githubToken
        // Resolved here rather than as a default argument: constructing a `@MainActor` class
        // (`SecurityReportsModel`) can't be a default value in this initializer under strict
        // concurrency — same reasoning as `workerCatalogProvider` above.
        self.securityReports = securityReports ?? SecurityReportsModel()
        self.dependencySyncOffers = dependencySyncOffers
        self.onOpenDependencyFix = onOpenDependencyFix
        self.onTypographyChanged = onTypographyChanged
        self.redirectProbe = redirectProbe
        self.accountResolverTransport = accountResolverTransport
        self.commitSettings = SettingsCommitter(sourceDirectory: sourceDirectory, commit: commitSettings)
        self.siteMenu = SiteMenuModel(
            sourceDirectory: sourceDirectory, templateDirectory: templateDirectory,
            commitSettings: SettingsCommitter(sourceDirectory: sourceDirectory, commit: commitSettings))
        self.hasWebsiteIcons = WebsiteIconInstaller.hasInstalledIcons(in: sourceDirectory)
    }

    func load() async {
        isLoading = true
        defer { isLoading = false }
        let url = file.url
        do {
            let loaded = try await Task.detached(priority: .userInitiated) {
                try PlistDocumentIO.load(url)
            }.value
            var visibleEntries = loaded.entries.filter(Self.isWebsiteTitleEntry)
            if let index = visibleEntries.firstIndex(where: Self.isWebsiteTitleEntry) {
                visibleEntries[index].value = .string(initialWebsiteTitle)
            }
            allEntries = loaded.entries
            entries = visibleEntries
            savedEntries = visibleEntries
            lastModified = loaded.modificationDate
            loadFailure = nil
            hasWebsiteIcons = WebsiteIconInstaller.hasInstalledIcons(in: sourceDirectory)
            deployTargetID = Self.loadDeployTargetID(sourceDirectory: sourceDirectory)
            do {
                typography = try DomainConfigStore(sourceDirectory: sourceDirectory).load().typography
                typographyFailure = nil
                typographyLoadFailed = false
            } catch {
                typography = nil
                markTypographyUnreadable(error)
            }
            let (analytics, config) = try Self.loadAnalyticsSettings(sourceDirectory: sourceDirectory)
            analyticsSettings = analytics
            savedAnalyticsSettings = analytics
            analyticsFailure = nil
            do {
                let redirects = try RedirectsStore(sourceDirectory: sourceDirectory).load()
                redirectEntries = redirects
                savedRedirectEntries = redirects
                redirectsFailure = nil
                redirectsLoadFailed = false
            } catch {
                redirectEntries = []
                savedRedirectEntries = []
                redirectsFailure = OwnerFacingCopy.failure(String(localized: "Couldn't read this site's saved redirects — they may be damaged. Saving now would replace them."))
                logLoadFailure(file: "redirects.json", error: error)
                redirectsLoadFailed = true
            }
            if let error = siteMenu.load() { logLoadFailure(file: SiteMenuStore.path, error: error) }
            do {
                let campaigns = try UTMCodesStore(sourceDirectory: sourceDirectory).load()
                utmCampaigns = campaigns
                savedUTMCampaigns = campaigns
                utmCodesFailure = nil
                utmCodesLoadFailed = false
            } catch {
                utmCampaigns = []
                savedUTMCampaigns = []
                utmCodesFailure = OwnerFacingCopy.failure(String(localized: "Couldn't read this site's saved UTM campaigns — they may be damaged. Saving now would replace them."))
                logLoadFailure(file: "utm-codes.json", error: error)
                utmCodesLoadFailed = true
            }
            do {
                let policy = try LicensingStore(sourceDirectory: sourceDirectory).load()
                licensingPolicy = policy
                savedLicensingPolicy = policy
                licensingFailure = nil
                licensingLoadFailed = false
                // Zone resolution (a Keychain/OAuth lookup plus a Cloudflare API round trip) is
                // deliberately not kicked off here — see `resolveBotPreferenceSyncZoneIfNeeded()`
                // and #1631. `load()` runs on every Website Settings open regardless of which tab
                // the owner visits; the network call is deferred until `ContentLicensingTab`
                // actually appears.
            } catch {
                licensingPolicy = LicensingPolicy()
                savedLicensingPolicy = LicensingPolicy()
                licensingFailure = OwnerFacingCopy.failure(String(localized: "Couldn't read this site's saved licensing rules — they may be damaged. Saving now would replace them."))
                logLoadFailure(file: "licensing.json", error: error)
                licensingLoadFailed = true
            }
            do {
                let (details, unsupported) = try BusinessDetailsStore(sourceDirectory: sourceDirectory).read()
                businessDetails = details.trimmed
                savedBusinessDetails = details.trimmed
                unsupportedBusinessFields = unsupported
                businessDetailsFailure = nil
                businessDetailsLoadFailed = false
            } catch {
                businessDetails = BusinessDetails()
                savedBusinessDetails = BusinessDetails()
                unsupportedBusinessFields = []
                businessDetailsFailure = OwnerFacingCopy.failure(String(localized: "Couldn't read this site's business details. The file that holds them may be damaged."))
                logLoadFailure(file: "profile.json", error: error)
                businessDetailsLoadFailed = true
            }
            if let configDirectory {
                let settings = (try? await SiteConfigStore(configDirectory: configDirectory).load()) ?? SiteSettings()
                markdownForAgentsEnabled = !(settings.markdownForAgentsDisabled ?? false)
                externalLinkCheckEnabled = settings.externalLinkCheckEnabled ?? false
                linkArchiveEnabled = settings.linkArchiveEnabled ?? false
                linkArchiveExcludedSites = (settings.linkArchiveExcludedSites ?? []).joined(separator: ", ")
            } else {
                markdownForAgentsEnabled = true
                externalLinkCheckEnabled = false
                linkArchiveEnabled = false
                linkArchiveExcludedSites = ""
            }
            savedLinkArchiveExcludedSites = linkArchiveExcludedSites
            isLinkArchiveAvailable = SiteEditingSurfaces.forSourceDirectory(sourceDirectory).staticDeploy
            linkArchiveFailure = nil
            markdownForAgentsFailure = nil
            externalLinkCheckFailure = nil
            let lang = SiteLanguageAsset.parseSettings(from: config)
            langSettings = lang
            savedLangSettings = lang
            langFailure = nil
            let mtaSts = MTAStsPolicyAsset.parseSettings(from: config)
            mtaStsSettings = mtaSts
            savedMtaStsSettings = mtaSts
            mtaStsFailure = nil
            let securityReporting = SecurityReportingAsset.parseSettings(from: config)
            securityReportingSettings = securityReporting
            savedSecurityReportingSettings = securityReporting
            securityReportingFailure = nil
        } catch {
            loadFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't read this site's settings."),
                safe: String(localized: "Nothing was changed."),
                error: error)
        }
    }

    /// True while `save()`'s off-main write is in flight — same contract as
    /// `FileEditorModel.isSaving` (analytics writes have their own `isSavingAnalytics`).
    private(set) var isSaving = false

    @discardableResult
    func save() async -> Bool {
        guard isDirty, !isSaving else { return true }
        guard validationMessage == nil else { return false }
        isSaving = true
        defer { isSaving = false }
        let url = file.url
        let entries = entriesForSaving()
        do {
            let mtime = try await Task.detached(priority: .userInitiated) {
                try PlistDocumentIO.save(entries, to: url)
            }.value
            lastModified = mtime
            allEntries = entries
            savedEntries = self.entries
            return true
        } catch {
            loadFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save these settings."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Try again."),
                error: error)
            return false
        }
    }

    func flushBeforeLeaving() async -> Bool {
        await commitSettings.settled()
        if isDirty {
            let url = file.url
            let known = lastModified
            let change = try? await Task.detached(priority: .userInitiated) {
                try PlistDocumentIO.externalChange(at: url, lastKnownModificationDate: known, bufferIsDirty: true)
            }.value
            if case .conflict(let disk)? = change {
                conflictDiskContents = disk
                return false
            }
            guard await save() else { return false }
        }
        if isAnalyticsDirty {
            guard await saveAnalytics() else { return false }
        }
        if isLangDirty {
            guard await saveLang() else { return false }
        }
        if isBusinessDetailsDirty {
            guard await saveBusinessDetails() else { return false }
        }
        if isLinkArchiveDirty {
            guard await saveLinkArchiveExcludedSites() else { return false }
        }
        if siteMenu.isDirty {
            guard await siteMenu.save() else { return false }
        }
        if isRedirectsDirty {
            guard await saveRedirects() else { return false }
        }
        if isUTMCodesDirty {
            guard await saveUTMCodes() else { return false }
        }
        if isLicensingDirty {
            guard await saveLicensing() else { return false }
        }
        if isMtaStsDirty {
            guard await saveMtaSts() else { return false }
        }
        if isSecurityReportingDirty { return await saveSecurityReporting() }
        return true
    }

    func checkExternalChange() async {
        await refreshBusinessDetails()
        guard loadError == nil else { return }
        let url = file.url
        let known = lastModified
        let dirty = isDirty
        let change = try? await Task.detached(priority: .userInitiated) {
            try PlistDocumentIO.externalChange(at: url, lastKnownModificationDate: known, bufferIsDirty: dirty)
        }.value
        guard let change else { return }
        switch change {
        case .none:
            break
        case .reloadable:
            await load()
        case .conflict(let disk):
            conflictDiskContents = disk
        }
    }

    func keepMyChanges() { conflictDiskContents = nil }

    func reloadFromDisk() async {
        conflictDiskContents = nil
        await load()
    }

    func installWebsiteIcons(from imageURL: URL) async {
        guard !isInstallingIcons else { return }
        isInstallingIcons = true
        iconFailure = nil
        defer { isInstallingIcons = false }

        let siteName = websiteTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            ? initialWebsiteTitle
            : websiteTitle
        let sourceDirectory = sourceDirectory
        do {
            _ = try await Task.detached(priority: .userInitiated) {
                try WebsiteIconInstaller.install(from: imageURL, siteName: siteName, siteDirectory: sourceDirectory)
            }.value
            hasWebsiteIcons = true
            await commitSettings(WebsiteIconAsset.installedRelativePaths, "anglesite: update website icons").value
        } catch {
            iconFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't make website icons from that image."),
                safe: String(localized: "Your current icons are unchanged."),
                next: String(localized: "Try a different image."),
                error: error)
        }
    }

    /// Records how renaming the site in the Sites list went after the title saved (#2430):
    /// `nil` clears an earlier note.
    func recordTitleRename(error: (any Error)?) {
        titleRenameFailure = error.map(Self.makeTitleRenameFailure(for:))
        if error == nil { titleAwaitingRename = false }
    }

    /// Renames the site in the Sites list before the owner leaves Settings, after
    /// ``flushBeforeLeaving()`` saved an edited title (#2430). Leaving with Done or a sidebar
    /// click doesn't wait for the Title field's own rename, so its note could land on an editor
    /// that is gone. Returns whether the owner may leave: not when the rename fails the first
    /// time, so the Title field can say so; yes once that note is showing, because the title is
    /// saved on the site and a second try changes nothing for them.
    func finishTitleRenameBeforeLeaving(rename: @MainActor (String) async -> (any Error)?) async -> Bool {
        guard titleAwaitingRename,
              !websiteTitle.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return true }
        let noteShowing = titleRenameFailure != nil
        let error = await rename(websiteTitle)
        recordTitleRename(error: error)
        return error == nil || noteShowing
    }

    /// The note for a rename that failed after the title itself saved (#2430).
    static func makeTitleRenameFailure(for error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't rename your site in the Sites list."),
            safe: String(localized: "The new title is saved on the site itself."),
            next: String(localized: "To try again, click in the Title field and press Return."),
            error: error)
    }

    @discardableResult
    func saveAnalytics() async -> Bool {
        guard isAnalyticsDirty else {
            // Nothing is lost, so what is left is about the Cloudflare switch, on this tab only.
            analyticsFailure = nil
            return true
        }
        guard !isSavingAnalytics else { return false }
        let sourceDirectory = sourceDirectory
        let settings = analyticsSettings
        if let validationMessage = await customAnalyticsValidator.validationMessage(
            for: settings.customHeadTag,
            siteDirectory: sourceDirectory
        ) ?? customAnalyticsValidationMessage {
            analyticsFailure = OwnerFacingCopy.failure(validationMessage)
            return false
        }
        isSavingAnalytics = true
        analyticsFailure = nil
        defer { isSavingAnalytics = false }

        do {
            try await Task.detached(priority: .userInitiated) {
                try WebsiteAnalyticsAsset.install(settings, siteDirectory: sourceDirectory)
            }.value
            savedAnalyticsSettings = settings
            await commitSettings(
                [WebsiteAnalyticsAsset.layoutRelativePath, WebsiteAnalyticsAsset.configRelativePath],
                "anglesite: update analytics").value
            return true
        } catch {
            analyticsFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save your analytics settings."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Try again."),
                error: error)
            return false
        }
    }

    /// The owner sees an owner-phrased sentence (#1963, D1); the file name and the decoding
    /// error it needs for a support conversation go to the Debug pane instead.
    private func logLoadFailure(file: String, error: any Error) {
        Task {
            await LogCenter.shared.append(
                source: "settings", stream: .stderr,
                text: "\(file) failed to load: \(error)")
        }
    }

    /// Adds a list of redirects that the owner pasted, such as the URL mappings of Squarespace (#1615).
    /// They go to disk with the next save, as a redirect from the table does.
    ///
    /// - Returns: How many came in, the lines that didn't because the site uses their address already or
    ///   they lead back to it, and the lines that can't be read.
    func addRedirects(fromList text: String) -> (added: Int, leftOut: [String], unreadLines: [String]) {
        let list = RedirectList(text)
        let result = list.adding(to: redirectEntries, sourceDirectory: sourceDirectory)
        let added = result.entries.count - redirectEntries.count
        redirectEntries = result.entries
        return (added, result.leftOut, list.unreadLines)
    }

    @discardableResult
    func saveRedirects() async -> Bool {
        guard isRedirectsDirty else { return true }
        guard !isSavingRedirects else { return false }
        guard !redirectsLoadFailed else {
            redirectsFailure = OwnerFacingCopy.failure(String(localized: "Can't save redirects: the ones already saved for this site couldn't be read, and saving would replace them. Reopen this site's settings to try again."))
            return false
        }
        isSavingRedirects = true
        redirectsFailure = nil
        defer { isSavingRedirects = false }
        let sourceDirectory = sourceDirectory
        let entries = redirectEntries
        do {
            try await Task.detached(priority: .userInitiated) {
                try RedirectsStore(sourceDirectory: sourceDirectory).save(entries)
            }.value
            savedRedirectEntries = entries
            await commitSettings(["redirects.json"], "anglesite: update redirects.json").value
            return true
        } catch let error as RedirectsStore.ValidationError {
            // The owner can fix this one, so "Try again" would be the wrong step (#2321 review).
            redirectsFailure = OwnerFacingCopy.failure(
                String(localized: "One of your redirects isn't valid, so none were saved."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Show Details names the redirect. Fix it, then save again."),
                error: error)
            return false
        } catch {
            redirectsFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save your redirects."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Try again."),
                error: error)
            return false
        }
    }

    /// Saves the UTM codes. An entry that was added and never filled in leaves the list first.
    @discardableResult
    func saveUTMCodes() async -> Bool {
        if !isSavingUTMCodes { utmCampaigns.removeAll(where: \.isBlank) }
        guard isUTMCodesDirty else {
            utmCodesFailure = nil
            return true
        }
        guard !isSavingUTMCodes else { return false }
        guard !utmCodesLoadFailed else {
            utmCodesFailure = OwnerFacingCopy.failure(String(localized: "Can't save UTM campaigns: the ones already saved for this site couldn't be read, and saving would replace them. Reopen this site's settings to try again."))
            return false
        }
        isSavingUTMCodes = true
        utmCodesFailure = nil
        defer { isSavingUTMCodes = false }
        let sourceDirectory = sourceDirectory
        let campaigns = utmCampaigns
        do {
            try await Task.detached(priority: .userInitiated) {
                try UTMCodesStore(sourceDirectory: sourceDirectory).save(campaigns)
            }.value
            savedUTMCampaigns = campaigns
            await commitSettings(["utm-codes.json"], "anglesite: update utm-codes.json").value
            return true
        } catch let error as UTMCodesStore.ValidationError {
            utmCodesFailure = OwnerFacingCopy.failure(
                String(localized: "One of your UTM campaigns isn't valid, so none were saved."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Show Details names the campaign. Fix it, then save again."),
                error: error)
            return false
        } catch {
            utmCodesFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save your UTM campaigns."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Try again."),
                error: error)
            return false
        }
    }

    @discardableResult
    func saveLicensing() async -> Bool {
        guard isLicensingDirty else { return true }
        guard !isSavingLicensing else { return false }
        guard !licensingLoadFailed else {
            licensingFailure = OwnerFacingCopy.failure(String(localized: "Can't save licensing rules: the ones already saved for this site couldn't be read, and saving would replace them. Reopen this site's settings to try again."))
            return false
        }
        isSavingLicensing = true
        licensingFailure = nil
        defer { isSavingLicensing = false }
        let sourceDirectory = sourceDirectory
        // Canonicalize before persisting: an empty-URL default license (the transient "Custom…
        // selected, nothing typed yet" state `ContentLicensingTab` can otherwise leave behind) is
        // "no license", the same as nil (#991 review finding 1). Writing the canonical value back
        // into both `licensingPolicy` and `savedLicensingPolicy` keeps the in-memory model
        // matching what's actually on disk, the same way `saveMtaSts` writes back its normalized
        // settings above.
        var policy = LicensingStore.normalized(licensingPolicy)
        // Saving this facet *is* an explicit license choice, even when the result is "All rights
        // reserved" — the owner navigated here and pressed Save. Recording it means the
        // first-publish license gate (#999) doesn't re-ask and, worse, doesn't overwrite this
        // choice with its own default when the owner presses Continue.
        policy.licenseChosen = true
        do {
            try await Task.detached(priority: .userInitiated) {
                try LicensingStore(sourceDirectory: sourceDirectory).save(policy)
            }.value
            licensingPolicy = policy
            savedLicensingPolicy = policy
            await commitSettings([LicensingStore.relativePath], "anglesite: update licensing.json").value
            return true
        } catch LicensingStore.ValidationError.unsafeLicenseURL(let url) {
            licensingFailure = OwnerFacingCopy.failure(String(localized: "\"\(url)\" isn't a usable license address. Use an https:// URL or a path on this site starting with /."))
            return false
        } catch {
            licensingFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save your content licensing."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Try again."),
                error: error)
            return false
        }
    }

    @discardableResult
    func saveLang() async -> Bool {
        guard isLangDirty else { return true }
        guard !isSavingLang else { return false }
        isSavingLang = true
        langFailure = nil
        defer { isSavingLang = false }
        let sourceDirectory = sourceDirectory
        let settings = SiteLanguageAsset.Settings(lang: langSettings.lang)
        do {
            try await Task.detached(priority: .userInitiated) {
                try SiteLanguageAsset.install(settings, siteDirectory: sourceDirectory)
            }.value
            langSettings = settings
            savedLangSettings = settings
            await commitSettings([WebsiteAnalyticsAsset.configRelativePath], "anglesite: update website language").value
            return true
        } catch {
            langFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save your website's language."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Try again."),
                error: error)
            return false
        }
    }

    @discardableResult
    func saveBusinessDetails() async -> Bool {
        guard isBusinessDetailsDirty else { return true }
        guard !isSavingBusinessDetails else { return false }
        isSavingBusinessDetails = true
        businessDetailsFailure = nil
        defer { isSavingBusinessDetails = false }
        let sourceDirectory = sourceDirectory
        let details = businessDetails.trimmed
        let loaded = savedBusinessDetails
        guard details.unpublishableFields.isDisjoint(with: details.fields(changedFrom: loaded)) else {
            // The box says beside the field what to enter. This one also shows on the other tabs.
            businessDetailsFailure = OwnerFacingCopy.failure(String(localized: "Anglesite didn't save your business details. Correct the phone number or the email address first."))
            return false
        }
        do {
            let onDisk = try await Task.detached(priority: .userInitiated) {
                let store = BusinessDetailsStore(sourceDirectory: sourceDirectory)
                try store.save(details, changedFrom: loaded)
                return try store.read()
            }.value
            savedBusinessDetails = details
            takeBusinessDetails(onDisk)
            await commitSettings([BusinessDetailsStore.relativePath], "anglesite: update business details").value
            return true
        } catch {
            businessDetailsFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save your business details."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Try again."),
                error: error)
            return false
        }
    }

    /// Shows what a sync or another editor changed in the profile while Settings is open. A field that
    /// the owner has edited keeps the owner's text.
    private func refreshBusinessDetails() async {
        guard loadError == nil, !isLoading, !isSavingBusinessDetails else { return }
        let sourceDirectory = sourceDirectory
        let onDisk = try? await Task.detached(priority: .userInitiated) {
            try BusinessDetailsStore(sourceDirectory: sourceDirectory).read()
        }.value
        // A file that can't be read stays the business of `load()` and of the next save.
        guard let onDisk, !isLoading, !isSavingBusinessDetails else { return }
        if businessDetailsLoadFailed {
            businessDetailsLoadFailed = false
            businessDetailsFailure = nil
        }
        takeBusinessDetails(onDisk)
    }

    private func takeBusinessDetails(_ onDisk: (details: BusinessDetails, unsupported: Set<BusinessDetails.Field>)) {
        let details = onDisk.details.trimmed
        let edited = businessDetails.trimmed.fields(changedFrom: savedBusinessDetails)
        businessDetails = businessDetails.taking(
            details.fields(changedFrom: savedBusinessDetails).subtracting(edited), from: details)
        savedBusinessDetails = details
        unsupportedBusinessFields = onDisk.unsupported
    }

    @discardableResult
    func saveMtaSts() async -> Bool {
        guard isMtaStsDirty else { return true }
        guard !isSavingMtaSts else { return false }
        isSavingMtaSts = true
        mtaStsFailure = nil
        defer { isSavingMtaSts = false }
        let sourceDirectory = sourceDirectory
        let settings = mtaStsSettings
        do {
            try await Task.detached(priority: .userInitiated) {
                try MTAStsPolicyAsset.install(settings, siteDirectory: sourceDirectory)
            }.value
            let canonical = MTAStsPolicyAsset.Settings(
                mode: settings.mode,
                domain: MTAStsPolicyAsset.normalizedDomain(settings.domain),
                mxHosts: MTAStsPolicyAsset.normalizedMXList(settings.mxHosts).joined(separator: "\n"),
                reportMailbox: MTAStsPolicyAsset.normalizedReportMailbox(settings.reportMailbox) ?? ""
            )
            mtaStsSettings = canonical
            savedMtaStsSettings = canonical
            await commitSettings([WebsiteAnalyticsAsset.configRelativePath], "anglesite: update email protection").value
            return true
        } catch {
            mtaStsFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save your email protection settings."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Try again."),
                error: error)
            return false
        }
    }

    @discardableResult
    func saveSecurityReporting() async -> Bool {
        guard isSecurityReportingDirty else { return true }
        guard !isSavingSecurityReporting else { return false }
        isSavingSecurityReporting = true
        securityReportingFailure = nil
        defer { isSavingSecurityReporting = false }
        let sourceDirectory = sourceDirectory
        let settings = securityReportingSettings
        do {
            try await Task.detached(priority: .userInitiated) {
                try SecurityReportingAsset.install(settings, siteDirectory: sourceDirectory)
            }.value
            let canonical = SecurityReportingAsset.Settings(
                contacts: SecurityReportingAsset.normalizedContacts(settings.contacts).joined(separator: "\n"),
                mode: settings.mode)
            securityReportingSettings = canonical
            savedSecurityReportingSettings = canonical
            await commitSettings([WebsiteAnalyticsAsset.configRelativePath], "anglesite: update security contact").value
            return true
        } catch {
            securityReportingFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save your security contact settings."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Try again."),
                error: error)
            return false
        }
    }

    /// Re-reads the site's GitHub remote and the repo settings that decide whether its private
    /// advisory form is usable. Called when the tab loads and after a successful enable — never
    /// on a timer, and never as a side effect of saving.
    func refreshRepoSecurityState() async {
        guard !isCheckingRepoSecurity else { return }
        isCheckingRepoSecurity = true
        defer { isCheckingRepoSecurity = false }
        securityReportingFailure = nil

        let repo = await currentRemoteRepo()
        if repo != securityReportingRepo {
            securityReportingStateIsKnown = false
        }
        securityReportingRepo = repo
        guard let repo else {
            securityReportingReadiness = .notGitHub
            return
        }

        let token: String?
        do {
            token = try githubToken()
        } catch {
            securityReportingFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't read your GitHub sign-in."),
                safe: String(localized: "Nothing was changed."),
                next: String(localized: "Connect your GitHub account again in Settings."),
                error: error)
            recordCheckFailure(for: repo)
            return
        }
        guard let token, !token.isEmpty else {
            securityReportingFailure = OwnerFacingCopy.failure(String(localized: "Connect a GitHub account in Settings to check this repository's reporting setup."))
            recordCheckFailure(for: repo)
            return
        }

        do {
            // A failure here must not fall through to `.notGitHub` — that would falsely claim the
            // site has no GitHub remote when the truth is "we couldn't check".
            let isPrivate = try await repoSecurity.isPrivate(owner: repo.owner, name: repo.name, token: token)
            let pvrEnabled = try await repoSecurity.privateVulnerabilityReporting(
                owner: repo.owner, name: repo.name, token: token)
            securityReportingRepoIsPrivate = isPrivate
            securityReportingPVREnabled = pvrEnabled
            securityReportingStateIsKnown = true
            securityReportingReadiness = .evaluate(
                repo: repo, isPrivate: isPrivate, pvrEnabled: pvrEnabled,
                contacts: securityReportingSettings.contacts)
        } catch {
            securityReportingFailure = OwnerFacingCopy.Failure(summary: repoSecurityMessage(for: error), detail: OwnerPhrasing.technicalDetail(for: error))
            recordCheckFailure(for: repo)
        }
    }

    /// Applies what a failed check can still determine without the network call that just
    /// failed: whether `contacts` already lists this repo's advisory form is a local string
    /// comparison, so a failure doesn't have to erase that fact. Otherwise this leaves
    /// `securityReportingReadiness` alone — the previous value if one was ever successfully
    /// determined, or the `.unknown` default if this is the first check and it never got there.
    /// Either way, it must never collapse to `.notGitHub`, which would falsely claim the site has
    /// no GitHub remote when the truth is "we couldn't check".
    private func recordCheckFailure(for repo: RemoteRepo) {
        if SecurityReportingAsset.usesAdvisoryForm(securityReportingSettings.contacts, repo: repo) {
            securityReportingReadiness = .alreadyConfigured
        }
    }

    /// Re-checks `securityReports` against this site's GitHub remote. Called when the Security
    /// Reports tab loads and from its manual "Check for reports" action — never on a timer.
    /// Reuses `currentRemoteRepo()`/`githubToken()`, the same lookups the outbound-configuration
    /// half of this tab already performs, rather than depending on `SiteWindowModel` for either.
    func refreshSecurityReports() async {
        let repo = await currentRemoteRepo()
        let token = (try? githubToken()) ?? nil
        await securityReports.recheck(repo: repo, token: token).value
    }

    /// The dependency-sync offer that would fix `alert`, if the bundled template already offers
    /// a range that reaches its patched version. `nil` renders as "View on GitHub" instead of an
    /// "Update available" action.
    func fixOffer(for alert: DependabotAlert) -> DependencyUpdateOffer? {
        DependencySync.fixOffer(for: alert, in: dependencySyncOffers)
    }

    /// Opens the dependency-update sheet for `alert`'s matched fix, if any. A no-op when
    /// `fixOffer(for:)` finds nothing — the view only shows this action when a fix exists, but
    /// this guard keeps the model's own contract self-consistent regardless of caller.
    func requestDependencyFix(for alert: DependabotAlert) {
        guard let offer = fixOffer(for: alert) else { return }
        onOpenDependencyFix(offer)
    }

    /// What "Forward to Anglesite" needs in order to hand an advisory to `Anglesite/Anglesite`'s
    /// own advisory form: the clipboard text and the form's URL. `nil` when this site's GitHub
    /// repo isn't known yet — advisories can be on screen from the site-open check before the
    /// Security Reports tab's own `refreshRepoSecurityState()` has resolved the remote, and the
    /// clipboard text names that repo. The view does the pasteboard/browser work; composing it
    /// lives here so it's testable without AppKit.
    func forwardingPayload(for advisory: SecurityAdvisory) -> (text: String, formURL: URL)? {
        guard let repo = securityReportingRepo else { return nil }
        return (AdvisoryForwarding.clipboardText(for: advisory, siteRepo: repo),
                AdvisoryForwarding.anglesiteAdvisoryFormURL)
    }

    /// Publishes the repo's advisory form as the most-preferred contact, enabling private
    /// vulnerability reporting first when it's off. The view confirms before calling this —
    /// enabling PVR changes a GitHub repository setting.
    func adoptAdvisoryForm() async {
        guard !isAdoptingAdvisoryForm else { return }
        guard let repo = securityReportingRepo else { return }
        // Manual mode: `planSecurityTxt` never generates security.txt for this site (the owner
        // hand-maintains it), so publishing a contact — and enabling PVR to back it — would claim
        // a routing that doesn't exist. The view already refuses to offer this action in manual
        // mode; this guard is defense in depth so the write can't happen even if it's called
        // directly.
        guard securityReportingSettings.mode != .manual else { return }
        isAdoptingAdvisoryForm = true
        defer { isAdoptingAdvisoryForm = false }
        securityReportingFailure = nil

        if securityReportingReadiness == .needsPVR {
            guard await enablePVR(owner: repo.owner, name: repo.name) else { return }
            // PVR is now genuinely enabled on GitHub even if the save below fails — leaving
            // readiness at `.needsPVR` here would lie to the view about the repo's real state.
            securityReportingReadiness = .ready
        }

        securityReportingSettings.contacts = SecurityReportingAsset.prependingAdvisoryForm(
            securityReportingSettings.contacts, repo: repo)
        if securityReportingSettings.mode == .disabled { securityReportingSettings.mode = .generated }
        guard await saveSecurityReporting() else { return }
        securityReportingReadiness = .alreadyConfigured
    }

    /// Enables private vulnerability reporting for a repo whose advisory form is *already*
    /// published as a contact (`.alreadyConfigured` with PVR off — e.g. it was never turned on,
    /// or was switched off on github.com after the contact was set). The contact list needs no
    /// change here, only the GitHub setting the tab is warning about. The view confirms before
    /// calling this, same as the `.needsPVR` enable step inside `adoptAdvisoryForm()`.
    @discardableResult
    func enablePrivateVulnerabilityReportingForConfiguredRepo() async -> Bool {
        guard !isAdoptingAdvisoryForm, let repo = securityReportingRepo else { return false }
        isAdoptingAdvisoryForm = true
        defer { isAdoptingAdvisoryForm = false }
        securityReportingFailure = nil
        return await enablePVR(owner: repo.owner, name: repo.name)
    }

    /// Shared PVR-enable request behind `adoptAdvisoryForm()`'s `.needsPVR` step and
    /// `enablePrivateVulnerabilityReportingForConfiguredRepo()`. Updates
    /// `securityReportingPVREnabled` on success so an `.alreadyConfigured` warning clears without
    /// a full `refreshRepoSecurityState()` round-trip.
    private func enablePVR(owner: String, name: String) async -> Bool {
        let token: String?
        do { token = try githubToken() } catch {
            securityReportingFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't read your GitHub sign-in."),
                safe: String(localized: "Nothing was changed."),
                next: String(localized: "Connect your GitHub account again in Settings."),
                error: error)
            return false
        }
        guard let token, !token.isEmpty else {
            securityReportingFailure = OwnerFacingCopy.failure(String(localized: "Connect a GitHub account in Settings to enable private vulnerability reporting."))
            return false
        }
        do {
            try await repoSecurity.enablePrivateVulnerabilityReporting(owner: owner, name: name, token: token)
        } catch {
            securityReportingFailure = OwnerFacingCopy.Failure(summary: repoSecurityMessage(for: error), detail: OwnerPhrasing.technicalDetail(for: error))
            return false
        }
        securityReportingPVREnabled = true
        return true
    }

    /// Coalesces concurrent `currentRemoteRepo()` callers onto a single `git remote get-url
    /// origin` spawn. `refreshRepoSecurityState()` and `refreshSecurityReports()` both call it
    /// from `.task` modifiers that start together when the Security Reports tab loads; without
    /// this, that's two subprocess spawns for the same answer on every site open. Cleared once
    /// the in-flight resolution completes, so a later explicit recheck (e.g. the "Check for
    /// Reports" button) still re-resolves rather than reusing a possibly-stale answer.
    private var pendingRemoteRepoResolution: Task<RemoteRepo?, Never>?

    private func currentRemoteRepo() async -> RemoteRepo? {
        if let pending = pendingRemoteRepoResolution {
            return await pending.value
        }
        let task = Task<RemoteRepo?, Never> { [gitRunner, sourceDirectory] in
            // Everything here is about GitHub's reporting settings, so a site kept on Cloudflare
            // reads as having no repository (#1266): its account ID must not go to GitHub, and
            // there is no advisory form to show.
            let repo = await GitRemoteResolver.origin(in: sourceDirectory, runner: gitRunner)
            return repo?.host == .github ? repo : nil
        }
        pendingRemoteRepoResolution = task
        let repo = await task.value
        pendingRemoteRepoResolution = nil
        return repo
    }

    private func repoSecurityMessage(for error: any Error) -> String {
        guard let apiError = error as? GitHubRepoAPIError else {
            return String(localized: "Anglesite couldn't check this site's security contact setup on GitHub. Try again.")
        }
        switch apiError {
        case .unauthorized:
            return "Your GitHub token doesn't have admin access to this repository. Enable private vulnerability reporting in the repository's Settings ▸ Advanced Security, or use a token with Administration: Read and write."
        case .network:
            return "Couldn't reach GitHub. Check your connection and try again."
        case .http(let status):
            return "GitHub returned an unexpected response (HTTP \(status))."
        case .api(let message):
            return "GitHub rejected the request: \(message)"
        case .malformedResponse, .nameAlreadyExists:
            return "GitHub returned an unexpected response."
        }
    }

    /// Reads the zone's existing MX records into the editable policy. This is intentionally an
    /// explicit action: MTA-STS is a promise about mail delivery, so automatically changing a
    /// saved policy just because DNS changed would be surprising and potentially disruptive.
    func detectMtaStsMXHosts() async {
        let domain = MTAStsPolicyAsset.normalizedDomain(mtaStsSettings.domain)
        guard !domain.isEmpty, !isPublishingMtaStsDNS else { return }
        isPublishingMtaStsDNS = true
        mtaStsFailure = nil
        defer { isPublishingMtaStsDNS = false }
        switch await domainOperations.listRecords(domain: domain) {
        case .success(let records):
            let hosts = records
                .filter { $0.type.caseInsensitiveCompare("MX") == .orderedSame }
                .map(\.content)
            let normalized = MTAStsPolicyAsset.normalizedMXList(hosts.joined(separator: "\n"))
            guard !normalized.isEmpty else {
                mtaStsFailure = OwnerFacingCopy.failure(String(localized: "No usable MX records were found for \(domain). Enter the receiving mail hosts manually."))
                return
            }
            mtaStsSettings.mxHosts = normalized.joined(separator: "\n")
        case .failure(let error):
            mtaStsFailure = OwnerFacingCopy.Failure(summary: mtaStsDNSMessage(for: error), detail: OwnerPhrasing.technicalDetail(for: error))
        }
    }

    /// Connects `mta-sts.<domain>` to the site and checks that it serves the policy, then
    /// publishes the MTA-STS and optional TLS-RPT TXT records through the existing Cloudflare DNS
    /// integration (#2313). The owner never edits DNS by hand.
    ///
    /// The host comes first (#2320 review): if it can't be connected, the records stay as they
    /// are, because a new `_mta-sts` id would send mail servers to a host that can't answer.
    ///
    /// Records already at those names are planned by `MTAStsPolicyAsset.plan`: more than one TXT
    /// record at a name makes the policy invalid, so the others are removed. Anglesite's own
    /// earlier value is replaced without asking; anything else (a hand-made record, one from a
    /// reporting service) waits for the owner's answer to one question (`pendingMtaStsChanges`,
    /// then `confirmMtaStsReplacement()` / `cancelMtaStsReplacement()`).
    func publishMtaStsDNSRecords() async {
        // Read before `saveMtaSts()` overwrites it: a TLS-RPT record with this mailbox is this
        // site's own earlier value, safe to replace without asking.
        let previousReportMailbox = MTAStsPolicyAsset.normalizedReportMailbox(savedMtaStsSettings.reportMailbox)
        guard await saveMtaSts() else { return }
        let settings = mtaStsSettings
        let domain = MTAStsPolicyAsset.normalizedDomain(settings.domain)
        let desired = MTAStsPolicyAsset.dnsRecords(for: domain, settings: settings)
        guard !domain.isEmpty, !desired.isEmpty, !isPublishingMtaStsDNS else { return }
        isPublishingMtaStsDNS = true
        mtaStsFailure = nil
        mtaStsHostOutcome = nil
        pendingMtaStsChanges = nil
        pendingMtaStsHostOutcome = nil
        mtaStsReplaceConfirmationPresented = false
        defer { isPublishingMtaStsDNS = false }

        let hostOutcome = await mtaStsHost.run(settings: settings, siteDirectory: sourceDirectory)
        guard hostOutcome.allowsPublishingRecords else {
            mtaStsHostOutcome = hostOutcome
            return
        }
        switch await domainOperations.listRecords(domain: domain) {
        case .failure(let error):
            mtaStsFailure = OwnerFacingCopy.Failure(summary: mtaStsDNSMessage(for: error), detail: OwnerPhrasing.technicalDetail(for: error))
        case .success(let existing):
            let changes = MTAStsPolicyAsset.plan(
                desired: desired, existing: existing, previousReportMailbox: previousReportMailbox)
            if changes.contains(where: \.needsConfirmation) {
                pendingMtaStsChanges = changes
                pendingMtaStsHostOutcome = hostOutcome
                mtaStsReplaceConfirmationPresented = true
                return
            }
            await applyMtaSts(changes, domain: domain, hostOutcome: hostOutcome)
        }
    }

    /// The owner approved replacing the records `pendingMtaStsChanges` would remove.
    func confirmMtaStsReplacement() async {
        guard let changes = pendingMtaStsChanges, let hostOutcome = pendingMtaStsHostOutcome,
              !isPublishingMtaStsDNS else { return }
        pendingMtaStsChanges = nil
        pendingMtaStsHostOutcome = nil
        mtaStsReplaceConfirmationPresented = false
        let domain = MTAStsPolicyAsset.normalizedDomain(mtaStsSettings.domain)
        guard !domain.isEmpty else { return }
        isPublishingMtaStsDNS = true
        defer { isPublishingMtaStsDNS = false }
        await applyMtaSts(changes, domain: domain, hostOutcome: hostOutcome)
    }

    /// The owner declined: nothing changes, and the tab says so.
    func cancelMtaStsReplacement() {
        pendingMtaStsChanges = nil
        pendingMtaStsHostOutcome = nil
        mtaStsReplaceConfirmationPresented = false
        mtaStsFailure = OwnerFacingCopy.failure(String(localized: "Anglesite didn't change your mail security settings. The policy only works after these records are published."))
    }

    /// Names whose existing records `pendingMtaStsChanges` would replace, for the confirmation.
    var mtaStsReplacementNames: [String] {
        (pendingMtaStsChanges ?? []).filter(\.needsConfirmation).map(\.record.name)
    }

    /// One plain sentence per connect-and-check result, its SF Symbol, and whether it is a
    /// problem the owner should act on (shown in orange) or good news / a wait (secondary text).
    static func mtaStsHostMessage(_ outcome: MTAStsPolicyHostCommand.Outcome) -> (text: String, symbol: String, isProblem: Bool) {
        switch outcome {
        case .ready(let host):
            return (String(localized: "Done. Mail servers can now read your mail security policy at \(host)."), "checkmark.circle", false)
        case .connectedNotServingYet(let host):
            return (String(localized: "Anglesite connected \(host) to your site. It can take a few minutes to start working. If it still doesn't work later, publish your site, then click Publish DNS Records again."), "clock", false)
        case .siteNotPublished:
            return (String(localized: "Publish your site first, then click Publish DNS Records again. Mail servers read the policy from your published site."), "exclamationmark.triangle.fill", true)
        case .notConnected(let host):
            return (String(localized: "Anglesite can't connect \(host) because the mail domain isn't in your Cloudflare account. Check the mail domain above."), "exclamationmark.triangle.fill", true)
        case .inUseElsewhere(let host, _):
            return (String(localized: "Another website in your Cloudflare account already uses \(host). Anglesite didn't change it, so mail servers can't read this site's policy yet."), "exclamationmark.triangle.fill", true)
        case .noToken:
            return (CloudflareTokenMessage.notFoundWithHint, "exclamationmark.triangle.fill", true)
        case .failed(let host):
            return (String(localized: "Anglesite couldn't connect \(host). Try again in a moment."), "exclamationmark.triangle.fill", true)
        }
    }

    /// Adds, then removes, per change (#2320 review): if a step fails, the name keeps a record
    /// instead of none. Stops at the first failure and says what state the name is in. On
    /// success, shows the host result checked before the records changed.
    private func applyMtaSts(
        _ changes: [MTAStsDNSChange], domain: String, hostOutcome: MTAStsPolicyHostCommand.Outcome
    ) async {
        for change in changes where !change.isNoChange {
            if change.add, case .failure(let error) = await domainOperations.addRecord(
                domain: domain, type: "TXT", name: change.record.name, content: change.record.content, ttl: 1,
                priority: nil, purpose: DomainRecordPurpose.Email.mtaSTS, sourceDirectory: sourceDirectory) {
                mtaStsFailure = OwnerFacingCopy.Failure(summary: mtaStsDNSMessage(for: error), detail: OwnerPhrasing.technicalDetail(for: error))
                return
            }
            for old in change.remove {
                if case .failure(let error) = await domainOperations.deleteRecord(
                    domain: domain, recordID: old.id, type: old.type, name: old.name, content: old.content,
                    sourceDirectory: sourceDirectory) {
                    await LogCenter.shared.append(
                        source: "mta-sts", stream: .stderr,
                        text: "added \(change.record.name) but couldn't remove record \(old.id) (\(old.content)): \(error)")
                    mtaStsFailure = OwnerFacingCopy.failure(String(localized: "Anglesite added the new setting at \(change.record.name) but couldn't remove the old one. Mail servers ignore this setting while both are there. Click Publish DNS Records to try again."))
                    return
                }
            }
        }
        mtaStsHostOutcome = hostOutcome
    }

    /// The owner sentence for the email-security error line. The caller keeps the technical
    /// detail for Show Details (#2292).
    private func mtaStsDNSMessage(for error: DomainOperationError) -> String {
        switch error {
        case .noToken:
            return CloudflareTokenMessage.notFoundWithHint
        case .zoneNotFound(let domain):
            return OwnerFacingCopy.addressNotOnAccount(domain).summary
        case .cloudflare:
            // The caller keeps the Cloudflare error for Show Details (#2292).
            return String(localized: "Anglesite couldn't update your email protection records on Cloudflare. Try again.")
        case .connection:
            return String(localized: "Anglesite couldn't reach Cloudflare. Your email protection records are unchanged. Check your internet connection, then try again.")
        case .writeUnconfirmed:
            // A retry is safe: publishing skips a record that is already there.
            return String(localized: "Anglesite couldn't confirm that Cloudflare saved your email protection records. Try again: Anglesite skips any record that is already there.")
        }
    }

    func setCloudflareAnalyticsEnabled(_ enabled: Bool) async {
        if !enabled {
            analyticsSettings.cloudflareToken = ""
            _ = await saveAnalytics()
            return
        }
        guard !isConfiguringCloudflareAnalytics else { return }
        isConfiguringCloudflareAnalytics = true
        analyticsFailure = nil
        defer { isConfiguringCloudflareAnalytics = false }

        do {
            guard let token = try await cloudflareToken(), !token.isEmpty else {
                analyticsFailure = OwnerFacingCopy.failure(CloudflareTokenMessage.notFoundWithHint)
                return
            }
            let config = try WebsiteAnalyticsAsset.loadConfig(siteDirectory: sourceDirectory)
            let fallbackHost = "\(SiteSlug.derive(from: initialWebsiteTitle)).workers.dev"
            let host = WebsiteAnalyticsAsset.bestHost(from: config, fallback: fallbackHost)
            let siteTag = try await analyticsProvider.siteTag(for: host, apiToken: token)
            analyticsSettings.cloudflareToken = siteTag
            _ = await saveAnalytics()
        } catch let error as CloudflareWebAnalyticsError where error.needsSignIn {
            analyticsFailure = OwnerFacingCopy.failure(CloudflareFailureCopy.signInAgainStep, error: error)
        } catch CloudflareWebAnalyticsError.noMatchingSite(let host) {
            analyticsFailure = OwnerFacingCopy.failure(
                String(localized: "Web Analytics isn't set up in your Cloudflare account for \(host)."),
                next: String(localized: "Click Open Dashboard and add this address there, then turn on the switch again."))
        } catch {
            // The token read, `loadConfig` or the site-tag lookup threw; `saveAnalytics()` reports
            // its own failures. `cloudflareToken` is only set after the lookup succeeds.
            analyticsFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't turn on Cloudflare Web Analytics."),
                safe: String(localized: "Nothing was changed."),
                next: String(localized: "Try again."),
                error: error)
        }
    }

    /// Fetches the last 7 days' pageviews/visits summary for the Analytics tab (#1114). A no-op
    /// when Cloudflare Analytics isn't enabled for this site — there's no siteTag to query. A
    /// thrown error clears any prior summary rather than leaving a stale one on screen.
    func loadRUMSummary() async {
        guard cloudflareAnalyticsEnabled else { return }
        guard !isLoadingRUMSummary else { return }
        isLoadingRUMSummary = true
        rumSummaryFailure = nil
        defer { isLoadingRUMSummary = false }
        do {
            guard let token = try await cloudflareToken(), !token.isEmpty else {
                rumSummary = nil
                rumSummaryFailure = OwnerFacingCopy.failure(CloudflareTokenMessage.notFoundWithHint)
                return
            }
            rumSummary = try await rumAnalyticsProvider.summary(
                siteTag: analyticsSettings.cloudflareToken, apiToken: token, days: 7)
        } catch let error as CloudflareWebAnalyticsError where error.needsSignIn {
            rumSummary = nil
            rumSummaryFailure = OwnerFacingCopy.failure(CloudflareFailureCopy.signInAgainStep, error: error)
        } catch {
            rumSummary = nil
            rumSummaryFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't load your visitor numbers from Cloudflare."),
                next: String(localized: "Try again later."),
                error: error)
        }
    }

    /// Also returns the raw `.site-config` contents alongside the parsed analytics settings, so
    /// `load()` can reuse them for `MTAStsPolicyAsset.parseSettings`/`SecurityReportingAsset.parseSettings`
    /// instead of reading the file from disk a second time.
    private static func loadAnalyticsSettings(
        sourceDirectory: URL
    ) throws -> (settings: WebsiteAnalyticsAsset.Settings, config: String) {
        let layoutURL = sourceDirectory.appendingPathComponent(WebsiteAnalyticsAsset.layoutRelativePath)
        let config = try WebsiteAnalyticsAsset.loadConfig(siteDirectory: sourceDirectory)
        guard FileManager.default.fileExists(atPath: layoutURL.path) else {
            return (WebsiteAnalyticsAsset.parseMigratingLegacySettings(layoutSource: "", config: config), config)
        }
        let source = try String(contentsOf: layoutURL, encoding: .utf8)
        return (WebsiteAnalyticsAsset.parseMigratingLegacySettings(layoutSource: source, config: config), config)
    }

    /// Env → OAuth (refresh-aware) → legacy-token, via the shared resolver (#1211) — the same
    /// order every other production Cloudflare call site now uses. `diagnosticSource: "analytics"`
    /// restores the debug-pane breadcrumb this call site logged before sharing the resolver (a
    /// fallback source in use is worth a log line; a normal OAuth resolution isn't).
    private func cloudflareToken() async throws -> String? {
        try await CloudflareAPICredentials.resolve(secretStore: keychain, diagnosticSource: "analytics")
    }

    /// Same resolution order as `cloudflareToken()` (env → OAuth → legacy token) but with its own
    /// `diagnosticSource` breadcrumb, since this call site is unrelated to Analytics.
    private func cloudflareTokenForBotPreferenceSync() async throws -> String? {
        try await CloudflareAPICredentials.resolve(secretStore: keychain, diagnosticSource: "botPreferenceSync")
    }

    /// Resolves the site's Cloudflare zone for the Bot Preference Sync gate — `nil` for any
    /// reason (no configured domain, no token, a thrown error, or a domain that isn't a Cloudflare
    /// zone at all) rather than surfacing an error, since an unresolved zone just means "don't
    /// show the Cloudflare-managed option," never a failure state worth reporting in this tab.
    private func resolvedBotPreferenceSyncZoneID() async -> String? {
        guard let siteURLString = DeployCoordinator.resolveSiteURL(siteDirectory: sourceDirectory),
              let domain = URL(string: siteURLString)?.host else { return nil }
        guard let token = try? await cloudflareTokenForBotPreferenceSync(), !token.isEmpty else { return nil }
        return try? await reader.resolveZoneID(domain: domain, apiToken: token)
    }

    /// Kicks off `botPreferenceSyncZoneID` resolution the first time `ContentLicensingTab`
    /// appears, rather than eagerly in `load()` (#1631) — every other Cloudflare-backed control
    /// in this model is triggered by explicit user action, not by opening the settings sheet.
    /// A no-op when the feature flag is off or a resolution is already in flight/complete, so
    /// it's safe for `ContentLicensingTab` to call from `.task` on every appearance.
    func resolveBotPreferenceSyncZoneIfNeeded() async {
        guard appSettings.botPreferenceSyncUIEnabled, !botPreferenceSyncZoneResolutionStarted else { return }
        botPreferenceSyncZoneResolutionStarted = true
        let zoneID = await resolvedBotPreferenceSyncZoneID()
        botPreferenceSyncZoneID = zoneID
        // Gated on the raw key's presence, not just the decoded value equaling the default: an
        // explicit `.anglesite` choice with every other field untouched decodes to the same
        // `AIUsage()` as a document nobody has ever saved, so the pristine-value check alone
        // can't tell them apart and would silently revert a deliberate "Anglesite" pick back to
        // "Cloudflare" the next time this resolves (#1630).
        let hasExplicitChoice = LicensingStore(sourceDirectory: sourceDirectory)
            .hasExplicitBotBlocklistManagedBy()
        if zoneID != nil, licensingPolicy.usage == AIUsage(), !hasExplicitChoice {
            licensingPolicy.usage.botBlocklistManagedBy = .cloudflare
            savedLicensingPolicy.usage.botBlocklistManagedBy = .cloudflare
        }
    }

    /// Which plist entry is the website title. Internal (not `private`) because
    /// `WebsiteInspectorModel` (#714) is a second consumer — this stays the single owner of
    /// "which plist entry is the title" rather than duplicating the key list there. Pure and
    /// stateless, so `nonisolated` even though this type is `@MainActor`: that second consumer
    /// calls it from inside a `Task.detached` block, off the main actor.
    nonisolated static func isWebsiteTitleEntry(_ entry: PlistDocumentIO.PlistEntry) -> Bool {
        entry.key == "AnglesiteDisplayName" || entry.key == "displayName"
    }

    func entriesForSaving() -> [PlistDocumentIO.PlistEntry] {
        var merged = allEntries.filter { !Self.isWebsiteTitleEntry($0) }
        merged.append(contentsOf: entries)
        return merged
    }

    // MARK: - Workers tab actions (#710)
    //
    // Deliberately NOT a `DirtyFacet` below: worker toggles save at interaction time
    // (`setWorkerActive`), so this facet is never dirty and never participates in the
    // save-on-leave/⌘S aggregation.

    // MARK: Workers capability gate (#1683)

    /// Why every Workers-backed control is unavailable on a non-Cloudflare site. One string for
    /// both the replaced tab body and the two action-layer guards, so the owner reads the same
    /// sentence wherever they meet the wall.
    ///
    /// Names GitHub Pages outright rather than saying "your host doesn't support this": the app
    /// advises, it doesn't make the owner go diff `anglesite.json` to find out what it meant.
    /// `.githubPages` is the only non-Cloudflare kind today — revisit this wording (and probably
    /// make it a function of ``DeployTargetKind``) when a third one lands.
    static let workersUnavailableExplanation = String(
        localized: "These features aren't available for this site, because it publishes to GitHub Pages. Publish it with Cloudflare to use them.")

    /// Where this site publishes, read straight from `Source/anglesite.json` at each access —
    /// the same one-off-read pattern `ExperimentStatsModel`/`ConnectDomainModel`/
    /// `DomainConfigAuditModel` use, rather than caching a copy that a hand edit (or another
    /// window's write) could leave stale. A read failure degrades to `.cloudflare`, which is what
    /// an undeclared site means anyway — a settings pane can't decide a corrupt config file means
    /// "take features away."
    var deployTargetKind: DeployTargetKind {
        DeployTargetKind(identifier: try? DomainConfigStore(sourceDirectory: sourceDirectory).load().deployTarget)
    }

    /// Whether this site's host can run Workers at all. The Workers tab reads it to decide
    /// whether to show the catalog or the explanation, and both write paths guard on it.
    var supportsWorkers: Bool {
        DeployTargetCapabilities.supportsWorkers(for: deployTargetKind)
    }

    /// Loads everything the Workers tab shows: persisted `SiteSettings`, the worker catalog
    /// (network fetch with cache/empty degradation inside `WorkerCatalogFetcher`), and per-
    /// component-tied-worker affected pages via `ImpactAnalysis` over the Site Graph snapshot.
    /// Called from the tab's `.task`, so it re-runs (and re-fetches) on each tab open.
    ///
    /// Displays the *resolved* active set (`DeployCoordinator.resolveActiveWorkerIDs`), not
    /// `Config/`'s raw `activeWorkerIDs` (#1172 review follow-up): a hand-edited `anglesite.json`
    /// declaration the deploy path is about to trust would otherwise be invisible here, leaving
    /// the owner unable to see — or knowingly toggle off — a worker that's actually about to
    /// deploy.
    func loadWorkers() async {
        guard let configDirectory else {
            workerGroups = []
            workersFailure = OwnerFacingCopy.failure(String(
                localized: "These features aren't available right now, because Anglesite can't find this site's settings. Close the site and open it again."))
            return
        }
        isLoadingWorkers = true
        defer { isLoadingWorkers = false }
        var settings = (try? await SiteConfigStore(configDirectory: configDirectory).load()) ?? SiteSettings()
        let (resolvedActiveWorkerIDs, _) = DeployCoordinator.resolveActiveWorkerIDs(
            settings: settings, sourceDirectory: sourceDirectory
        )
        settings.activeWorkerIDs = resolvedActiveWorkerIDs
        workerSettings = settings
        inboxCaptureEnabled = settings.inboxCaptureEnabled ?? false
        inboxCaptureNamespaceID = settings.provisionedWorkerResources?.inboxKVNamespaceID
        inboxForwardEmail = DeployCoordinator.resolveInboxForwardEmail(sourceDirectory: sourceDirectory) ?? ""
        inboxForwardEmailError = nil
        workerLastDeployedIDs = settings.lastDeployedWorkerIDs ?? []
        workerIssuesRelay = settings.workerIssuesRelay
        needsServerCode = serverCodeAddition != .notNeeded
        let catalog = await workerCatalogProvider()
        let snapshot = graphSnapshotProvider()
        workerGroups = Self.workerGroups(catalog: catalog, settings: settings, snapshot: snapshot)
        workersFailure = catalog.isEmpty
            ? OwnerFacingCopy.failure(String(localized: "The worker catalog couldn't be loaded. Check your network connection and reopen this tab."))
            : nil
        activityPubUsername = DeployCoordinator.resolveEffectiveActivityPubUsername(siteDirectory: sourceDirectory) ?? ""
        activityPubUsernameError = nil
        movedFromAccounts = MovedFromAccounts.load(siteDirectory: sourceDirectory)
        movedFromFailure = nil
        allowsMorePostingApps = PostingAppAccess.bearerTokensSince(siteDirectory: sourceDirectory) != nil
        postingAppsFailure = nil
        allowsMastodonAppChanges = MastodonAppAccess.writesSince(siteDirectory: sourceDirectory) != nil
        mastodonAppsFailure = nil
        refreshOwnerPassword()
        // `actorURL` is nilable here (an unresolvable/malformed site URL doesn't skip the check,
        // it just narrows it to the local outbox ledger) — see `isActivityPubHandleLocked`'s own
        // doc comment for why that matters.
        let actorURL = DeployCoordinator.resolveSiteURL(siteDirectory: sourceDirectory).flatMap(URL.init(string:))
            .map { ActivityPubActor.actorURL(siteURL: $0, siteDirectory: sourceDirectory) }
        activityPubUsernameLocked = await DeployCoordinator.isActivityPubHandleLocked(
            actorURL: actorURL, configDirectory: configDirectory
        )
    }

    /// Persists the ActivityPub handle override to `.site-config`'s `AP_USERNAME` key (#1239),
    /// validating at entry per the design doc (`DeployCoordinator.isValidActivityPubUsername` —
    /// the same grammar `worker.ts` re-checks at request time). Lowercased before comparing or
    /// writing — the grammar is case-insensitive, but WebFinger's local-part lookup is
    /// exact-match case-sensitive (RFC 7565), so a mixed-case value would only resolve at that
    /// exact casing (`worker.ts`'s `resolvePreferredUsername` does the same normalization); this
    /// also keeps the displayed field in sync with what `resolveEffectiveActivityPubUsername`
    /// resolves after a reload. A value equal to the hostname-derived default is deduped — the
    /// key is removed rather than written, so `.site-config` doesn't grow a redundant line every
    /// time an owner types the default back in. No-ops when the handle is locked; the UI disables
    /// the field in that state, so this would only be reached via a bypass.
    func saveActivityPubUsername(_ newValue: String) {
        guard !activityPubUsernameLocked else { return }
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty || DeployCoordinator.isValidActivityPubUsername(trimmed) else {
            activityPubUsernameError = String(localized: "Handles can only contain letters, numbers, underscores, periods, and hyphens.")
            return
        }
        activityPubUsernameError = nil
        let normalized = trimmed.lowercased()
        let defaultUsername = DeployCoordinator.defaultActivityPubUsername(siteDirectory: sourceDirectory)
        let usesDefault = normalized.isEmpty || normalized == defaultUsername
        do {
            try SiteConfigFile.update(in: sourceDirectory) {
                $0 = usesDefault
                    ? SiteConfigFile.remove(["AP_USERNAME"], from: $0)
                    : SiteConfigFile.upsert([("AP_USERNAME", normalized)], into: $0)
            }
            activityPubUsername = usesDefault ? defaultUsername ?? "" : normalized
        } catch {
            // The field keeps what the owner typed, so they can try again.
            activityPubUsernameError = String(localized: "Anglesite couldn't save your handle. Try again.")
        }
    }

    /// Looks up the account typed in the Moved From field and adds its actor IRI to `.site-config`
    /// (#2568). The field keeps its text on a failure, so the owner can correct it.
    func addMovedFromAccount() async {
        let input = newMovedFromAccount.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !input.isEmpty, !isCheckingMovedFromAccount else { return }
        isCheckingMovedFromAccount = true
        movedFromFailure = nil
        defer { isCheckingMovedFromAccount = false }
        do {
            let actor = try await CommunityActorResolver(transport: accountResolverTransport).resolveActorID(input)
            guard MovedFromAccounts.canList(actor) else { throw CommunityActorResolverError.invalidHandle }
            if updateMovedFromAccounts({ MovedFromAccounts.adding(actor, to: $0) }) {
                newMovedFromAccount = ""
            }
        } catch {
            movedFromFailure = Self.movedFromLookupFailure(input, error)
        }
    }

    /// Takes one old account off the Moved From list.
    func removeMovedFromAccount(_ account: String) {
        updateMovedFromAccounts { MovedFromAccounts.removing(account, from: $0) }
    }

    /// Edits `.site-config`'s Moved From line and reloads the list from the result. An unreadable
    /// file fails here rather than being replaced by one that holds only this line.
    @discardableResult
    private func updateMovedFromAccounts(_ edit: (String) -> String) -> Bool {
        do {
            var updated = ""
            try SiteConfigFile.update(in: sourceDirectory) {
                $0 = edit($0)
                updated = $0
            }
            movedFromAccounts = MovedFromAccounts.entries(in: updated)
            movedFromFailure = nil
            return true
        } catch {
            movedFromFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save your old accounts."),
                safe: String(localized: "Your list is unchanged."),
                next: String(localized: "Try again."),
                error: error)
            return false
        }
    }

    /// Edits `.site-config` for a setting that takes effect at the next publish.
    private func updateSiteConfig(_ edit: (String) -> String) throws {
        try SiteConfigFile.update(in: sourceDirectory) { $0 = edit($0) }
    }

    /// Lets Mastodon apps make changes, or only read the account.
    func setAllowsMastodonAppChanges(_ isAllowed: Bool) {
        do {
            try updateSiteConfig { MastodonAppAccess.setting(isAllowed, in: $0) }
            allowsMastodonAppChanges = isAllowed
            mastodonAppsFailure = nil
        } catch {
            mastodonAppsFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save the setting for Mastodon apps."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Try again."),
                error: error)
        }
    }

    /// Lets in, or keeps out, posting apps that can't bind their sign-in to one device (#2686).
    func setAllowsMorePostingApps(_ isAllowed: Bool) {
        do {
            try updateSiteConfig { PostingAppAccess.setting(isAllowed, in: $0) }
            allowsMorePostingApps = isAllowed
            postingAppsFailure = nil
        } catch {
            postingAppsFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save the setting for posting apps."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Try again."),
                error: error)
        }
    }

    private static func movedFromLookupFailure(_ input: String, _ error: any Error) -> OwnerFacingCopy.Failure {
        let next: String
        switch error {
        case CommunityActorResolverError.requestFailed(status: 0, body: _),
             CommunityActorResolverError.requestFailed(status: 500..., body: _),
             CommunityActorResolverError.webfingerFailed(status: 500..., body: _):
            next = String(localized: "Check the address and your internet connection, then try again.")
        default:
            next = String(localized: "Enter it like @you@mastodon.social, then try again.")
        }
        return OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't find the account \(input)."),
            safe: String(localized: "Nothing was added."),
            next: next,
            error: error)
    }

    /// How the Moved From list names an old account: its handle when the IRI shows one, else the IRI.
    static func movedFromDisplayName(_ account: String) -> String {
        URL(string: account).flatMap(ActorHandle.derive(from:)) ?? DisplayString.safe(account)
    }

    // MARK: Server code (#2773)

    private var serverCodeAddition: StaticSiteWorker.Addition {
        StaticSiteWorker.addition(sourceDirectory: sourceDirectory, templateDirectory: templateDirectory)
    }

    /// Turns a feature on or off. On a site without server code, turning one on asks the owner first
    /// whether to add it, and the feature stays off until the answer is yes.
    func setFeature(_ feature: ServerFeature, isOn: Bool) async {
        if isOn, supportsWorkers, configDirectory != nil, !hasServerCode(orAskFor: feature) { return }
        switch feature {
        case .worker(let id): await setWorkerActive(id, isOn: isOn)
        case .inboxCapture: await setInboxCaptureEnabled(isOn)
        }
    }

    /// Asks the owner whether to add the server code, for a feature that is on already.
    func offerServerCode() {
        _ = hasServerCode(orAskFor: nil)
    }

    func dismissServerCodeOffer() {
        serverCodeOffer = nil
    }

    /// The owner's yes to `offer`: adds the server code, then turns on the feature that needs it.
    func addServerCode(_ offer: ServerCodeOffer) async {
        serverCodeOffer = nil
        guard !isAddingServerCode, let configDirectory, let templateDirectory else { return }
        isAddingServerCode = true
        defer { isAddingServerCode = false }
        do {
            try await StaticSiteWorker.add(
                replacing: offer.replacing, sourceDirectory: sourceDirectory, configDirectory: configDirectory,
                templateDirectory: templateDirectory)
        } catch {
            needsServerCode = serverCodeAddition != .notNeeded
            showServerCodeFailure(Self.serverCodeFailure(error), for: offer.feature)
            return
        }
        needsServerCode = false
        showServerCodeFailure(nil, for: offer.feature)
        await onServerCodeAdded()
        if case .worker(let id)? = offer.feature {
            await setWorkerActive(id, isOn: true)
            return
        }
        // Features that are on already couldn't run in the preview without the code.
        await onActiveWorkersChanged(workerSettings)
        if offer.feature == .inboxCapture { await setInboxCaptureEnabled(true) }
    }

    /// `true` when the site has server code. If not, asks whether to add it, or says why the site
    /// can't have it.
    private func hasServerCode(orAskFor feature: ServerFeature?) -> Bool {
        switch serverCodeAddition {
        case .notNeeded:
            needsServerCode = false
            return true
        case .available(let replacing):
            showServerCodeFailure(nil, for: feature)
            if !isAddingServerCode { serverCodeOffer = ServerCodeOffer(feature: feature, replacing: replacing) }
        case .blocked(let blocker):
            showServerCodeFailure(Self.serverCodeFailure(blocker), for: feature)
        }
        needsServerCode = true
        return false
    }

    /// Beside the switch that the owner used.
    private func showServerCodeFailure(_ failure: OwnerFacingCopy.Failure?, for feature: ServerFeature?) {
        if feature == .inboxCapture { inboxCaptureFailure = failure } else { workersFailure = failure }
    }

    /// What the question says under its title.
    static func serverCodeMessage(for offer: ServerCodeOffer) -> String {
        var parts = [String(localized: "The features in Workers need it. Anglesite adjusts this site's build settings for it and keeps it up to date from now on. Visitors see no change until you publish.")]
        if !offer.replacing.isEmpty {
            let files = offer.replacing.map(DisplayString.safe).formatted(.list(type: .and))
            parts.append(String(localized: "Anglesite replaces these files of this site: \(files). Your copies stay in the site's history."))
        }
        return parts.joined(separator: "\n\n")
    }

    private static func serverCodeFailure(_ blocker: StaticSiteWorker.Blocker) -> OwnerFacingCopy.Failure {
        switch blocker {
        case .packages([]):
            OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't read its own copy of the server code."),
                safe: String(localized: "Nothing was changed."),
                next: String(localized: "Install Anglesite again, then try again."))
        case .packages(let names):
            OwnerFacingCopy.failure(
                String(localized: "This site can't have Anglesite's server code, because it doesn't have the version that Anglesite needs of: \(names.formatted(.list(type: .and)))."),
                safe: String(localized: "Nothing was changed."))
        case .typeScriptSettings, .buildScript:
            OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(
                    happened: String(localized: "This site can't have Anglesite's server code, because Anglesite can't change its build settings."),
                    safe: String(localized: "Nothing was changed.")),
                detail: blocker == .buildScript
                    ? "package.json: Anglesite can't add its commands to the prebuild script."
                    : "tsconfig.json: Anglesite can't add the worker folder to the exclude list.")
        }
    }

    private static func serverCodeFailure(_ error: any Error) -> OwnerFacingCopy.Failure {
        switch error {
        case StaticSiteWorker.AdditionError.siteChanged:
            OwnerFacingCopy.failure(
                String(localized: "This site's files changed after Anglesite asked, so it didn't add the server code."),
                next: String(localized: "Try again."))
        case StaticSiteWorker.AdditionError.ownFilesNotSaved:
            OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save your files in the site's history, so it didn't replace them."),
                safe: String(localized: "Nothing was changed."),
                next: String(localized: "Try again."),
                error: error)
        case StaticSiteWorker.AdditionError.leftOutOfHistory(let paths):
            OwnerFacingCopy.Failure(
                summary: OwnerPhrasing.compose(
                    happened: String(localized: "This site's settings keep Anglesite's server code out of its history, so it can't be published."),
                    safe: String(localized: "Nothing was changed.")),
                detail: ".gitignore: " + paths.joined(separator: ", "))
        case StaticSiteWorker.AdditionError.notCommitted:
            OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't record the server code in the site's history, so the site doesn't use it yet."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Try again."),
                error: error)
        default:
            OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't add the server code to this site."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Try again."),
                error: error)
        }
    }

    /// Persists a settings-activated worker toggle immediately (design doc §8), in the settings and
    /// in the `anglesite.json` declaration (`DeployCoordinator.setWorkers`), then notifies the
    /// runtime so a live local `cf dev` session restarts with the new active set (§7).
    func setWorkerActive(_ workerID: String, isOn: Bool) async {
        // Defense in depth (#1683): the gated tab body never renders this toggle, so reaching
        // here means something bypassed the view. Refuse and explain rather than writing an
        // activation that `DeployModel`'s `as? CloudflareDeployTarget` fallback would then
        // silently decline to provision — same non-bypassable posture as `PreDeployCheck`.
        guard supportsWorkers else {
            workersFailure = OwnerFacingCopy.failure(Self.workersUnavailableExplanation)
            return
        }
        guard let configDirectory else { return }
        let settings: SiteSettings
        do {
            settings = try await DeployCoordinator.setWorkers(
                [workerID], isOn: isOn, configDirectory: configDirectory, sourceDirectory: sourceDirectory)
        } catch {
            workersFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save the Worker change."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Try again."),
                error: error)
            return
        }
        workerSettings = settings
        workersFailure = nil
        for groupIndex in workerGroups.indices {
            for rowIndex in workerGroups[groupIndex].rows.indices
            where workerGroups[groupIndex].rows[rowIndex].id == workerID {
                workerGroups[groupIndex].rows[rowIndex].status = .settingsActivated(isOn: isOn)
            }
        }
        refreshOwnerPassword()
        await onActiveWorkersChanged(settings)
    }

    /// Turning on does an instant local write plus a Cloudflare token-capability pre-check — no
    /// `cf` call happens here. Actual `INBOX_KV` namespace creation is deferred to the next
    /// deploy (`SocialWorkerProvisionCommand`'s new inbox block, #764) so this mirrors
    /// `setWorkerActive`'s "toggle now, provision later" contract exactly. Turning off never
    /// touches `provisionedWorkerResources` — the namespace and any staged submissions survive.
    func setInboxCaptureEnabled(_ enabled: Bool) async {
        // Gated up front (#1683) — including the *off* path. Turning off is still a
        // `Config/settings.plist` write on behalf of a feature this host can't run, and letting
        // it through would clear a value that becomes live again the moment the site is pointed
        // back at Cloudflare. Same defense-in-depth rationale as `setWorkerActive`.
        guard supportsWorkers else {
            inboxCaptureFailure = OwnerFacingCopy.failure(Self.workersUnavailableExplanation)
            return
        }
        guard let configDirectory else { return }
        let store = SiteConfigStore(configDirectory: configDirectory)
        guard enabled else {
            let settings: SiteSettings
            do {
                settings = try await store.update { $0.inboxCaptureEnabled = false }
            } catch {
                inboxCaptureFailure = OwnerFacingCopy.failure(
                    String(localized: "Anglesite couldn't save the inbox capture setting."),
                    safe: String(localized: "Your published site is unchanged."),
                    next: String(localized: "Try again."),
                    error: error)
                return
            }
            workerSettings = settings
            inboxCaptureEnabled = false
            inboxCaptureFailure = nil
            return
        }
        let token: String?
        do {
            token = try await cloudflareToken()
        } catch {
            inboxCaptureFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't read your Cloudflare sign-in."),
                safe: String(localized: "Nothing was changed."),
                next: String(localized: "Sign in again in Settings ▸ Hosting, then try again."),
                error: error)
            return
        }
        switch await InboxCaptureAccess.check(token: token, prober: capabilityProber) {
        case .allowed:
            break
        case .notSignedIn:
            inboxCaptureFailure = OwnerFacingCopy.failure(CloudflareTokenMessage.notFoundWithHint)
            return
        case .notAllowed, .unknown:
            inboxCaptureFailure = OwnerFacingCopy.failure(CloudflareTokenMessage.messageStorageNotAllowed)
            return
        }
        let settings: SiteSettings
        do {
            settings = try await store.update { $0.inboxCaptureEnabled = true }
        } catch {
            inboxCaptureFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save the inbox capture setting."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Try again."),
                error: error)
            return
        }
        workerSettings = settings
        inboxCaptureEnabled = true
        inboxCaptureFailure = nil
    }

    /// Persists the `/inbox` email-forwarding destination to `anglesite.json`'s
    /// `email.inboxForwardAddress` (#1570) — a dedicated field the owner explicitly opts into
    /// here, deliberately not reused from `email.dmarcReportEmail` (see `DomainConfig.Email`'s
    /// doc comment). A blank value writes an explicit empty string (not simply omitting the
    /// write) so it actually clears a previously-set address on disk —
    /// `DomainConfigStore.save`'s merge only preserves keys the caller doesn't mention, so
    /// turning forwarding back off has to write through, not just skip the write.
    func saveInboxForwardEmail(_ newValue: String) {
        let trimmed = newValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard trimmed.isEmpty || trimmed.contains("@") else {
            inboxForwardEmailError = String(localized: "Enter a valid email address.")
            return
        }
        inboxForwardEmailError = nil
        inboxForwardEmail = trimmed
        DomainConfigStore.update(sourceDirectory: sourceDirectory) { config in
            var email = config.email ?? DomainConfig.Email()
            email.inboxForwardAddress = trimmed
            config.email = email
        }
    }

    // MARK: - Publishing (#1682)

    /// The stored `deployTarget`, normalized through `DeployTargetSelection.canonicalID(forDeclared:)`
    /// — the same policy `DeployCommand`'s resolver goes through — so an absent, empty, or
    /// unrecognized declaration reads as Cloudflare here for exactly the reason it deploys through
    /// Cloudflare there, rather than because a second copy of that rule happens to agree.
    private static func loadDeployTargetID(sourceDirectory: URL) -> String {
        let declared = (try? DomainConfigStore(sourceDirectory: sourceDirectory).load())?.deployTarget
        return DeployTargetSelection.canonicalID(forDeclared: declared)
    }

    /// Persists where this site publishes to `anglesite.json`'s `deployTarget` (#1682). Writes
    /// the Cloudflare identifier explicitly rather than clearing the key when the owner switches
    /// back: `DomainConfigStore.save`'s merge only preserves keys the caller doesn't mention, and
    /// an explicit declaration is what makes the choice legible in the git history `Source/` is
    /// the source of truth for. Ignores an identifier this app version can't act on, so the
    /// picker and the deploy path can never disagree.
    func setDeployTarget(_ id: String) {
        guard DeployTargetSelection.selectableIDs.contains(id), id != deployTargetID else { return }
        deployTargetID = id
        DomainConfigStore.update(sourceDirectory: sourceDirectory) { $0.deployTarget = id }
    }

    // MARK: - Typography (#2557)

    /// The Typography group's rule switches two to a row, in reading order: quotes first, the
    /// US-style `quote-punctuation` (off by default) last. Holds every name in
    /// `DomainConfig.Typography.ruleNames` once.
    static let typographyRuleRows: [[String]] = [
        ["quotes", "apostrophe"],
        ["dashes", "ranges"],
        ["hyphen", "ellipsis"],
        ["spaces", "nbsp"],
        ["symbols", "quote-punctuation"],
    ]

    /// Whether the site's build fixes punctuation. On unless `anglesite.json` turns it off.
    var typographyEnabled: Bool {
        typography?.isEnabled ?? true
    }

    /// Whether the build uses one polytypo rule, with the template's defaults for a rule the
    /// file doesn't name (every rule on except `quote-punctuation`).
    func typographyRuleEnabled(_ rule: String) -> Bool {
        typography?.isRuleEnabled(rule) ?? DomainConfig.Typography.defaultValue(forRule: rule)
    }

    /// Turns automatic typography on or off for the site. Writes `"enabled"` explicitly either
    /// way: `DomainConfigStore`'s merge keeps keys it isn't given, so leaving it out would leave
    /// an earlier `false` in place.
    func setTypographyEnabled(_ on: Bool) {
        guard on != typographyEnabled else { return }
        writeTypography { $0.settingEnabled(on) }
    }

    /// Whether the safety check before publishing points out plain punctuation in the site's
    /// Markdown source (`typography.sourceCheck`, #2557). Off unless the owner turns it on, and
    /// never while typography itself is off.
    var typographySourceCheckEnabled: Bool {
        typography?.isSourceCheckEnabled ?? false
    }

    /// Turns the source check on or off. Writes `"sourceCheck"` explicitly either way, for the
    /// same reason as `setTypographyEnabled(_:)`.
    func setTypographySourceCheck(_ on: Bool) {
        guard on != typographySourceCheckEnabled else { return }
        writeTypography { $0.settingSourceCheck(on) }
    }

    /// Turns one polytypo rule on or off. Writes the value explicitly, also when it is the rule's
    /// default, for the same reason as `setTypographyEnabled(_:)`.
    func setTypographyRule(_ rule: String, enabled: Bool) {
        guard enabled != typographyRuleEnabled(rule) else { return }
        writeTypography { $0.settingRule(rule, enabled: enabled) }
    }

    /// Applies `change` to the `typography` value on disk (not this model's copy, which may be
    /// stale), under `DomainConfigStore.updateIfReadable`'s per-file lock, and shows the result. A failed
    /// write leaves the switches where they were and shows why. A saved one calls
    /// `onTypographyChanged` so the preview restarts with it.
    ///
    /// Refuses to write while `typographyLoadFailed` is set, and over a file that has stopped
    /// loading since: `DomainConfigStore.update`'s empty-config fallback would save the change
    /// on its own, and the merge would replace a `"typography": false` with an object that has
    /// no `"enabled"`, turning typography on.
    private func writeTypography(_ change: (DomainConfig.Typography) -> DomainConfig.Typography) {
        guard !typographyLoadFailed else {
            markTypographyUnreadable(nil)
            return
        }
        var written: DomainConfig.Typography?
        let result = DomainConfigStore(sourceDirectory: sourceDirectory).updateIfReadable { config in
            let next = change(config.typography ?? .settings(enabled: nil, rules: nil))
            config.typography = next
            written = next
        }
        switch result {
        case .saved:
            typography = written
            typographyFailure = nil
            commitSettings([DomainConfigStore.relativePath], "anglesite: update typography")
            onTypographyChanged()
        case .unreadable:
            markTypographyUnreadable(nil)
        case .saveFailed:
            typographyFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save this change."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Try again."))
        }
    }

    /// Locks the Typography group because `anglesite.json` doesn't load, and says so. `error`
    /// (the load's own, when there is one) goes only in Show Details and the log.
    private func markTypographyUnreadable(_ error: (any Error)?) {
        typographyLoadFailed = true
        typographyFailure = OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't read this site's settings file, so typography can't be changed right now."),
            next: String(localized: "Reopen these settings once the file is fixed."),
            error: error)
        if let error { logLoadFailure(file: "anglesite.json", error: error) }
    }

    /// Loads what the Social tab shows: persisted `SiteSettings` (for the Atmosphere toggle) and
    /// the site's Bluesky account. Called from the tab's `.task`, so it re-runs on each tab open —
    /// e.g. after a publish found out that Bluesky had ended the sign-in.
    func loadSocial() async {
        bluesky.load()
        siteHomePage = (try? WebsiteAnalyticsAsset.loadConfig(siteDirectory: sourceDirectory))
            .flatMap(SiteAddress.homePage(in:))
        guard let configDirectory else {
            socialSettings = SiteSettings()
            return
        }
        socialSettings = (try? await SiteConfigStore(configDirectory: configDirectory).load()) ?? SiteSettings()
    }

    /// Shows the profile links at once, and fills in the advice that depends on where the site's other
    /// address leads (#2695). Reads the files again each time, because the Move from Mastodon
    /// assistant can have changed them. After `loadSocial()`, which reads the site's address.
    func loadProfileLinks() async {
        let links = ProfileLinkCheck.links(sourceDirectory: sourceDirectory)
        profileLinksLayout = ProfileLinksLayoutMigration.layout(
            sourceDirectory: sourceDirectory, configDirectory: configDirectory)
        profileLinks = ProfileLinkCheck.rows(links: links, homePage: siteHomePage, answer: nil)
        guard let address = ProfileLinkCheck.addressToAsk(links: links, homePage: siteHomePage) else { return }
        let answer = await redirectProbe.redirect(from: address)
        guard !Task.isCancelled else { return }
        profileLinks = ProfileLinkCheck.rows(links: links, homePage: siteHomePage, answer: answer)
    }

    /// Persists the "Publish posts to the Atmosphere" toggle immediately (read-modify-write, same
    /// shape as ``setWorkerActive(_:isOn:)``) so a concurrently written field (e.g. a deploy
    /// updating `ATPROTO_DID`-adjacent state) isn't clobbered.
    func setPublishToAtmosphere(_ isOn: Bool) async {
        guard let configDirectory else { return }
        let store = SiteConfigStore(configDirectory: configDirectory)
        do {
            socialSettings = try await store.update { $0.publishToAtmosphere = isOn }
            socialFailure = nil
        } catch {
            socialFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save the Atmosphere setting."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Try again."),
                error: error)
        }
    }

    /// Persists the Markdown for Agents opt-out immediately (#1247) — read-modify-write of
    /// `Config/settings.plist`, same immediate-persist contract as `setWorkerActive`: this is
    /// app-owned deploy-mechanics state, not part of the tab's dirty-tracked licensing save.
    func setMarkdownForAgentsEnabled(_ enabled: Bool) async {
        guard let configDirectory else { return }
        let store = SiteConfigStore(configDirectory: configDirectory)
        do {
            try await store.update { $0.markdownForAgentsDisabled = enabled ? nil : true }
            markdownForAgentsEnabled = enabled
            markdownForAgentsFailure = nil
        } catch {
            markdownForAgentsFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save this change."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Try again."),
                error: error)
        }
    }

    /// Persists the audits' off-site link opt-in immediately (#2001) — same read-modify-write of
    /// `Config/settings.plist` and immediate-persist contract as `setMarkdownForAgentsEnabled`.
    /// Off is stored as `nil`, so a site that never opted in keeps no key for it.
    func setExternalLinkCheckEnabled(_ enabled: Bool) async {
        guard let configDirectory else { return }
        let store = SiteConfigStore(configDirectory: configDirectory)
        do {
            try await store.update { $0.externalLinkCheckEnabled = enabled ? true : nil }
            externalLinkCheckEnabled = enabled
            externalLinkCheckFailure = nil
        } catch {
            externalLinkCheckFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save this change."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Try again."),
                error: error)
        }
    }

    /// Turns keeping links to other sites working on or off (#2807), immediately, like
    /// `setExternalLinkCheckEnabled`. Off also gives every dead link its own address back, with the
    /// next publish.
    func setLinkArchiveEnabled(_ enabled: Bool) async {
        guard await saveLinkArchive({ $0.linkArchiveEnabled = enabled ? true : nil }) else { return }
        linkArchiveEnabled = enabled
        // After the setting is saved, so that the keeper can't write the file again.
        guard !enabled else { return }
        do {
            guard try SavedLinksStore(sourceDirectory: sourceDirectory).save([]) else { return }
            commitSettings([SavedLinksStore.relativePath], "anglesite: stop using saved copies of dead links")
        } catch {
            linkArchiveFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't give the links their own addresses back."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Turn this on and off again."),
                error: error)
        }
    }

    /// Saves the sites that the owner wants left out, in the form in which they are kept.
    /// `LinkArchiveKeeper` applies the list when it next works.
    @discardableResult
    func saveLinkArchiveExcludedSites() async -> Bool {
        guard isLinkArchiveDirty else { return true }
        guard !isSavingLinkArchive else { return false }
        isSavingLinkArchive = true
        defer { isSavingLinkArchive = false }
        let typed = linkArchiveExcludedSites
        let sites = LinkArchiveKeeper.siteNames(in: typed)
        guard await saveLinkArchive({ $0.linkArchiveExcludedSites = sites.isEmpty ? nil : sites }) else { return false }
        savedLinkArchiveExcludedSites = sites.joined(separator: ", ")
        // What the owner typed during the save stays, and is saved next.
        if linkArchiveExcludedSites == typed { linkArchiveExcludedSites = savedLinkArchiveExcludedSites }
        return true
    }

    private func saveLinkArchive(_ change: @escaping @Sendable (inout SiteSettings) -> Void) async -> Bool {
        guard let configDirectory else { return false }
        do {
            try await SiteConfigStore(configDirectory: configDirectory).update(change)
            linkArchiveFailure = nil
            return true
        } catch {
            linkArchiveFailure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't save this change."),
                safe: String(localized: "Your published site is unchanged."),
                next: String(localized: "Try again."),
                error: error)
            return false
        }
    }

    /// Dashboard deep-links are enabled only after the first deploy that included a worker
    /// (design doc §8) — before that there is nothing on Cloudflare to look at.
    var workerDashboardEnabled: Bool { !workerLastDeployedIDs.isEmpty }

    /// Whether ActivityPub is currently active — gates the handle field's visibility (#1239): it
    /// lives with the activation flow, not a buried always-visible setting the owner must
    /// discover before it means anything.
    var activityPubActive: Bool {
        isWorkerOn(WorkerComposition.activitypubWorkerID)
    }

    /// Whether apps can sign in to post to the site or to read with it, so the setting for them
    /// (`allowsMorePostingApps`) does something.
    var postingAppsActive: Bool {
        !effectiveWorkerIDs.isDisjoint(with: [WorkerComposition.micropubWorkerID, WorkerComposition.microsubWorkerID])
    }

    /// Whether Mastodon apps can sign in, so the setting for them (`allowsMastodonAppChanges`) does
    /// something.
    var mastodonAppsActive: Bool {
        activityPubActive && isWorkerOn(WorkerComposition.mastodonApiWorkerID)
    }

    /// Whether the site has a sign-in for its owner, by itself or because another feature needs it,
    /// so there is a password for it (`ownerPassword`).
    var ownerSignInActive: Bool {
        effectiveWorkerIDs.contains(WorkerComposition.indieauthWorkerID)
    }

    /// The workers that the owner turned on, and those that they bring with them.
    private var effectiveWorkerIDs: Set<String> {
        let rows = workerGroups.flatMap(\.rows)
        let settings = SiteSettings(
            activeWorkerIDs: rows.filter { $0.status == .settingsActivated(isOn: true) }.map(\.id))
        return WorkerActivation.effectiveActiveIDs(settings: settings, catalog: rows.map(\.descriptor), graph: nil)
    }

    /// Reads the site's password again, if the Workers tab shows its box.
    func refreshOwnerPassword() {
        if ownerSignInActive { ownerPassword.load() }
    }

    private func isWorkerOn(_ id: String) -> Bool {
        workerGroups
            .flatMap(\.rows)
            .contains { $0.id == id && $0.status == .settingsActivated(isOn: true) }
    }

    /// The deployed worker script is named after the site slug — the same derivation the deploy
    /// path uses (`SiteOperations`/`DeployModel`: `SiteSlug.derive(from: site.name)`).
    var workerDashboardLogsURL: URL {
        WorkerDashboardLinks.productionLogsURL(workerName: SiteSlug.derive(from: initialWebsiteTitle))
    }

    var workerDashboardAnalyticsURL: URL {
        WorkerDashboardLinks.analyticsURL(workerName: SiteSlug.derive(from: initialWebsiteTitle))
    }

    var workerDashboardIssuesURL: URL {
        WorkerDashboardLinks.issuesURL(workerName: SiteSlug.derive(from: initialWebsiteTitle))
    }

    /// Whether the one-time Cloudflare automation step is still owed (#2095 slice 3): the site is
    /// registered with the relay, but the owner hasn't confirmed pointing an automation at it with
    /// the current secret. Publishing normally makes the automation itself
    /// (`WorkerIssuesAutomationProvisioner`), which marks this done; the step stays as the fallback
    /// when the Cloudflare sign-in can't manage alerts.
    var workerIssuesSetupPending: Bool {
        guard let workerIssuesRelay else { return false }
        return !workerIssuesRelay.automationConfirmed
    }

    /// The webhook secret the automation must send, read on demand for the Copy button only —
    /// never held in model state.
    func workerIssuesWebhookSecret() -> String? {
        guard let siteID else { return nil }
        return try? keychain.read(account: SecretAccounts.workerIssuesWebhookSecret(siteID: siteID))
    }

    /// The owner finished the dashboard step.
    func confirmWorkerIssuesAutomation() async {
        guard let configDirectory else { return }
        let saved = try? await SiteConfigStore(configDirectory: configDirectory).update { @Sendable in
            $0.workerIssuesRelay?.automationConfirmed = true
        }
        if let saved { workerIssuesRelay = saved.workerIssuesRelay }
    }

    private static func workerGroups(
        catalog: [WorkerDescriptor],
        settings: SiteSettings,
        snapshot: SiteGraphExplorerSnapshot?
    ) -> [WorkerGroup] {
        let activeIDs = Set(settings.activeWorkerIDs ?? [])
        let rows = catalog.map { descriptor -> (group: String, row: WorkerRow) in
            let status: WorkerRow.Status
            switch descriptor.binding {
            case .componentTied(let componentIDs):
                status = .componentTied(affectedPages: affectedPages(
                    componentIDs: componentIDs, snapshot: snapshot))
            case .settingsActivated:
                status = .settingsActivated(isOn: activeIDs.contains(descriptor.id))
            }
            return (descriptor.group, WorkerRow(descriptor: descriptor, status: status))
        }
        return Dictionary(grouping: rows, by: \.group)
            .map { key, members in
                WorkerGroup(
                    id: key, name: key,
                    rows: members.map(\.row).sorted {
                        let byName = $0.descriptor.displayName.localizedStandardCompare($1.descriptor.displayName)
                        if byName != .orderedSame { return byName == .orderedAscending }
                        return $0.id < $1.id
                    })
            }
            .sorted { $0.id < $1.id }
    }

    /// Union of `ImpactAnalysis.affectedPages` across every graph node a worker's componentIDs
    /// resolve to, deduplicated by node id and title-sorted (id tiebreak) for stable display.
    private static func affectedPages(
        componentIDs: [String], snapshot: SiteGraphExplorerSnapshot?
    ) -> [SiteGraphNode] {
        guard let snapshot else { return [] }
        var byID: [String: SiteGraphNode] = [:]
        for componentID in componentIDs {
            for nodeID in WorkerActivation.componentNodeIDs(for: componentID, in: snapshot) {
                guard let report = ImpactAnalysis.analyze(snapshot: snapshot, targetID: nodeID) else { continue }
                for page in report.affectedPages { byID[page.id] = page }
            }
        }
        return byID.values.sorted {
            let byTitle = $0.title.localizedStandardCompare($1.title)
            if byTitle != .orderedSame { return byTitle == .orderedAscending }
            return $0.id < $1.id
        }
    }

    // MARK: - Aggregate dirty/save seam (#741)

    /// One independently dirty/saveable settings-pane facet hosted by this plist editor — one
    /// each for Website (`entries`), Analytics, and Redirects. `SiteWindowModel`'s aggregate
    /// dirty/save accounting (`hasUnsavedEdits`, `editCommandInFlight`, `saveAllEdits()`) folds
    /// over `dirtyFacets` instead of checking each pane by name, so a future settings pane (e.g. a
    /// `.well-known` tab) is registered here and needs no edits anywhere else — including
    /// `SiteWindowModel`'s save/close switch statements.
    private struct DirtyFacet {
        let isDirty: Bool
        let isSaving: Bool
        let save: () async -> Void
    }

    private var dirtyFacets: [DirtyFacet] {
        [
            DirtyFacet(isDirty: isDirty, isSaving: isSaving) { await self.save() },
            DirtyFacet(isDirty: isAnalyticsDirty, isSaving: isSavingAnalytics) { await self.saveAnalytics() },
            DirtyFacet(isDirty: isLangDirty, isSaving: isSavingLang) { await self.saveLang() },
            DirtyFacet(isDirty: isBusinessDetailsDirty, isSaving: isSavingBusinessDetails) {
                await self.saveBusinessDetails()
            },
            DirtyFacet(isDirty: isLinkArchiveDirty, isSaving: isSavingLinkArchive) {
                await self.saveLinkArchiveExcludedSites()
            },
            DirtyFacet(isDirty: siteMenu.isDirty, isSaving: siteMenu.isSaving) { await self.siteMenu.save() },
            DirtyFacet(isDirty: isRedirectsDirty, isSaving: isSavingRedirects) { await self.saveRedirects() },
            DirtyFacet(isDirty: isUTMCodesDirty, isSaving: isSavingUTMCodes) { await self.saveUTMCodes() },
            DirtyFacet(isDirty: isLicensingDirty, isSaving: isSavingLicensing) { await self.saveLicensing() },
            DirtyFacet(isDirty: isMtaStsDirty, isSaving: isSavingMtaSts) { await self.saveMtaSts() },
            DirtyFacet(isDirty: isSecurityReportingDirty, isSaving: isSavingSecurityReporting) { await self.saveSecurityReporting() },
        ]
    }

    /// True if any settings-pane facet has unsaved edits.
    var hasAnyUnsavedEdits: Bool { dirtyFacets.contains { $0.isDirty } }

    /// True while any settings-pane facet's own save is in flight.
    var isAnySaving: Bool { dirtyFacets.contains { $0.isSaving } }

    /// Saves every currently-dirty settings-pane facet. Each facet's own `save()` keeps its
    /// existing validation and error reporting (e.g. a validation failure just leaves that facet
    /// dirty with its own error string set) — one facet failing to save does not block the others.
    func saveAllDirty() async {
        await commitSettings.settled()
        for facet in dirtyFacets where facet.isDirty {
            await facet.save()
        }
    }
}
