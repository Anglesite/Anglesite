import AppKit
import Foundation
import Observation
import OSLog
import AnglesiteCore
import AnglesiteIntents
import AnglesiteIOS
import AnglesiteSiteModel

/// Which content the main pane shows: the live preview, or the inline text editor
/// for a specific file. Driven by navigator selection (`applyNavigatorSelection`).
enum MainPaneMode: Equatable {
    case preview
    case editor(FileRef)
    case graph
    case cleanup        // Site ▸ Cleanup… (#714 moved it out of the sidebar)
    case reader         // Website ▸ Reader… (V-4.3, #365)
    case followers      // Website ▸ Followers… (V-4.2, #364)
    case communities    // Website ▸ Communities… (V-5.1a, #368)
    case moderation     // Website ▸ Moderation… (V-5.1b/V-5.3, #907/#370)
    case contacts       // Website ▸ Contacts… (#966)

    /// True for every mode but `.preview` — the drill-in takeovers (#1748), each reached from the
    /// canvas. `SiteWindow`'s `mainPaneMode` `.onChange` uses this to restore navigator keyboard
    /// focus whenever one of these is dismissed, since none of the takeover views claim focus of
    /// their own when they mount. `.editor`'s associated `FileRef` doesn't matter here: switching
    /// files while still `.editor` isn't a takeover dismissal.
    var isTakeover: Bool {
        if case .preview = self { return false }
        return true
    }

    /// Whether `self` and `other` are the same takeover (or both `.preview`), ignoring
    /// `.editor`'s associated file — used to tell "left this takeover for a different one" apart
    /// from "opened a different file while already in the editor" (#1748), which isn't a
    /// dismissal and shouldn't steal focus back to the navigator.
    func isSameKind(as other: MainPaneMode) -> Bool {
        switch (self, other) {
        case (.preview, .preview), (.graph, .graph), (.cleanup, .cleanup), (.reader, .reader),
            (.followers, .followers), (.communities, .communities), (.moderation, .moderation),
            (.contacts, .contacts), (.editor, .editor):
            return true
        default:
            return false
        }
    }
}

enum ActiveEditor {
    case text(FileEditorModel)
    case plist(PlistEditorModel)

    var file: FileRef {
        switch self {
        case .text(let model): model.file
        case .plist(let model): model.file
        }
    }
}

/// Editor/inspector state that was open on a file when a delete closed it, held so a ⌘Z restore of
/// that file reopens what the delete took away (#675) — "an undo that brings the file back but
/// leaves the user staring at Preview would be only half a restore" (PR #608 review). Keyed by
/// relative path in `SiteWindowModel.closedSurfaces`.
struct ClosedFileSurfaces {
    let mode: MainPaneMode
    let editor: ActiveEditor?
    let inspector: InspectorContext?

    var isEmpty: Bool { editor == nil && inspector == nil }
}

/// Per-site coordinator for `SiteWindow`. Owns runtime startup, child model wiring,
/// selection transitions, editor persistence, and teardown; `SiteWindow` owns only
/// SwiftUI layout and scene storage.
@MainActor
@Observable
final class SiteWindowModel {
    private static let logger = Logger(subsystem: "io.dwk.anglesite", category: "SiteWindowModel")
    private let contentGraph: SiteContentGraph
    private let knowledgeIndex: SiteKnowledgeIndex
    private let semanticRanker: SemanticRanker?
    private let conventionsEngine: ProjectConventionsEngine

    /// The current site's learned voice/style conventions, if any — reused by WYSIWYG AI
    /// services (alt-text proposals, #1227 PR 1; writing help, #1227 PR 2) that need
    /// `AltTextPromptBuilder`/`BrandVoiceGuidance`-style guidance but sit outside
    /// `SiteAssistantSessionFactory`'s chat/postProcessor wiring. `nil` before a site has finished
    /// opening. `async` because `conventionsEngine` is an actor — same cross-actor `await`
    /// `SiteAssistantSessionFactory` already does for this lookup.
    func currentProjectConventions() async -> ProjectConventions? {
        guard let siteID = site?.id else { return nil }
        return await conventionsEngine.conventions(siteID: siteID)
    }
    private let contentIndexerStore: ContentIndexerStore
    private let integrationOps = IntegrationOperations.live()
    private let restrictedPostPublisher = RestrictedPostPublisher()
    private let contentCreation: ContentCreationWorkflow
    /// Owns the invisible-publish (#357) queue/watcher/connectivity-monitor lifecycle — see
    /// `InvisiblePublishCoordinator`'s own doc comment (one of #822's four extracted subsystems).
    @ObservationIgnored private let invisiblePublish = InvisiblePublishCoordinator()
    /// Keeps `global.css` following edits to the site's `DESIGN.md` made outside Anglesite's
    /// design flows (#2555) — see `DesignDocumentFollowCoordinator`.
    @ObservationIgnored private let designDocumentFollow = DesignDocumentFollowCoordinator()
    /// The banner `designDocumentFollowed` last showed by itself, which a newer one replaces.
    @ObservationIgnored private var lastDesignFollowNotice: SiteOpenUpdateNotice?
    @ObservationIgnored
    private var dismissSiteWindow: (() -> Void)?

    var site: SiteStore.Site?

    #if ANGLESITE_MAS
    /// Owns the security-scoped bookmark grant for this window's lifetime — see
    /// `SecurityScopedGrantController`'s own doc comment (one of #822's four extracted
    /// subsystems). Resolved from the site's persisted bookmark in `loadAndStart()` before any
    /// subprocess spawns; the directly spawned Node/Astro children inherit folder
    /// access. Released in `close()`.
    @ObservationIgnored private let grantController = SecurityScopedGrantController()
    #endif

    var preview: PreviewModel
    /// One per site window. Created lazily in `loadAndStart` once `siteID` is known; threaded
    /// into `PreviewView` so the WKWebView's script handler can route `anglesite:visible-elements`
    /// reports into it and AppKit's `appEntityUIElementProvider` can hit-test against its
    /// annotations (Siri AI Phase B / #146 + #148).
    var annotationProvider: PreviewAnnotationProvider?
    var deploy: DeployModel
    private(set) var invisiblePublishState: InvisiblePublishQueue.State = .idle {
        didSet { if invisiblePublishState != oldValue { invisiblePublishStateChangedAt = .now } }
    }
    /// Whether the owner paused automatic publishing for this site (#2213). Separate from
    /// ``invisiblePublishState``, which can show a failure while paused.
    private(set) var isPublishingPaused = false
    /// When ``invisiblePublishState`` was last entered, so a later Publish Site success can
    /// supersede a stale background failure in ``publishStatus`` (#2212).
    private(set) var invisiblePublishStateChangedAt: Date = .distantPast
    /// What visitors see right now, for the toolbar's publish status (#2212).
    var publishStatus: PublishStatus {
        PublishStatus(
            queueState: invisiblePublishState,
            isPublishing: deploy.isChangingLiveSite,
            lastPublished: deploy.lastPublished,
            hasPublishedBefore: deploy.hasPublishedBefore,
            queueStateChangedAt: invisiblePublishStateChangedAt,
            isPaused: isPublishingPaused)
    }
    var publish = PublishModel()
    var backup = BackupModel()
    var audit = AuditModel()
    /// The weight of the page in the preview, for the toolbar chip (#2170). Measured after each
    /// publish and audit by the `onPageWeights` hooks wired in `init`.
    let pageWeight = PageWeightModel()
    /// Keeps the site's links to other sites working (#2807), while its window is open.
    private let linkArchive = LinkArchiveModel()
    /// The token from this window's `SourcePublishGateRegistry.shared.register(...)` call
    /// (#1959) — threaded to `close()` so its deferred `unregister` can't clobber a fresher
    /// registration for the same site id from a since-reopened window (PR #1981 review).
    private var sourcePublishGateGeneration: SourcePublishGateRegistry.Generation?
    /// This window's place in the registry that Siri, Shortcuts and AppleScript publish and check
    /// sites through (#2616), while its site is open.
    private var openSiteRegistration: (registry: OpenSitePublisherRegistry, registration: OpenSitePublisherRegistry.Registration)?
    /// Drives this site's iCloud git sync (#881): status surface, `NSMetadataQuery` bundle-change
    /// observation, and the conflict banner/resolution sheet. No-ops entirely for a package that
    /// doesn't live in iCloud Drive — see `SyncModel.start(package:)`.
    var sync = SyncModel()
    /// Website ▸ Earlier Versions… (#2213).
    var earlierVersions = EarlierVersionsModel()
    /// Website ▸ Share a Draft… (#2781).
    var shareDraft = ShareDraftModel()
    /// When the version visitors see was published: the newest publish, or the one the newest
    /// go-back copied (#2213). Refreshed when publishing pauses and after going back, so the
    /// Publishing paused popover names the right version.
    private(set) var liveVersionDate: Date?
    /// Whether the newest publish is a go-back, or `nil` while that hasn't been read. Refreshed
    /// with ``liveVersionDate``.
    private var isGoneBack: Bool?
    /// Whether Publish Site may ask about newer work before it publishes: publishing is paused,
    /// and the site isn't known to be on its newest version (#2486).
    var publishSiteMayAskFirst: Bool { isPublishingPaused && isGoneBack != false }
    // Chat is now on both targets and backed by the on-device `FoundationModelAssistant`;
    // the panel UI is target-agnostic.
    /// `nil` until the site resolves in `loadAndStart`. The `didSet` hands a pending input-focus
    /// request over to the new model: View ▸ Show Chat (⌃⌘K) is enabled as soon as the window
    /// exists, before `loadAndStart` has created `chat`, so a keyboard-first user's `showChat()`
    /// can land while this is still `nil` (#1640). `SiteWindow` gates the pane on both
    /// `chatPresented` and `chat`, so `chatPresented == true` at assignment time means the pane
    /// was requested but never mounted — the request is re-raised here and `ChatView`'s
    /// appear-time `.task` consumes it when the pane first appears.
    var chat: ChatModel? {
        didSet {
            if chatPresented { chat?.requestInputFocus() }
        }
    }
    var chatPresented = false

    /// View ▸ Show/Hide Chat (⌃⌘K) and the toolbar Chat button. Showing goes through
    /// `showChat()` so the prompt input also takes keyboard focus (#1640); hiding just dismisses.
    func toggleChat() {
        if chatPresented {
            chatPresented = false
        } else {
            showChat()
        }
    }

    /// Presents the chat pane (a no-op on visibility if it's already open) and asks `ChatModel`
    /// to put keyboard focus in its prompt input, so a keyboard-only user lands ready to type
    /// rather than having to Tab across the window to reach the field (#679 checklist, #1640).
    /// If `chat` doesn't exist yet (site still resolving), `chatPresented` carries the request
    /// until `chat`'s `didSet` forwards it on assignment — see the property's doc comment.
    func showChat() {
        chatPresented = true
        chat?.requestInputFocus()
    }
    /// Created once the site resolves in `loadAndStart` (needs `siteDirectory`/`configDirectory`),
    /// same lifecycle as `chat`. Its own `sheetPresented` drives the `.sheet(isPresented:)` in
    /// `SiteWindow`, following `AuditModel`'s pattern rather than the item-based sheets.
    var styleGuide: ProjectConventionsModel?
    /// Non-nil ⟺ the Review Copy sheet is presented (`.sheet(item:)`), following the same
    /// coupling-presentation-to-the-model pattern as `siriReadinessModel`/`integrationWizardModel`.
    /// Built fresh each time (`presentCopyEdit`) with a new `ProjectConventionsStore` scoped to
    /// this site's `configDirectory` — the store is a stateless, file-backed actor (Task 10, #465).
    var copyEditModel: CopyEditReportModel?
    /// Non-nil ⟺ the Social Media Plan sheet is presented (`.sheet(item:)`), same coupling and
    /// fresh-`ProjectConventionsStore` pattern as `copyEditModel` (Task 13, #465).
    var socialPlanModel: SocialPlanModel?
    /// Non-nil ⟺ the Repurpose Post sheet is presented (`.sheet(item:)`), same coupling and
    /// fresh-`ProjectConventionsStore` pattern as `copyEditModel`/`socialPlanModel` (Task 16, #465).
    var repurposeModel: RepurposeModel?
    /// Non-nil ⟺ the Design Interview sheet is presented (`.sheet(item:)`), same fresh-
    /// construction-from-`site` pattern as `copyEditModel`/`socialPlanModel`/`repurposeModel` (#631).
    var designInterviewModel: DesignInterviewModel?
    /// Non-nil ⟺ the Email Setup wizard is presented (`.sheet(item:)`), same fresh-construction-
    /// from-`site` pattern as `copyEditModel`/`socialPlanModel` (#769). Reachable both from
    /// Website ▸ Email Setup… (grouped with Domain/Connect a Domain — it writes DNS records,
    /// same as those two, not a content-assistant tool) and from the "Set up email" button in
    /// the Domain sheet.
    var emailSetupModel: EmailSetupModel?
    /// Non-nil ⟺ the Experiment Results sheet is presented (`.sheet(item:)`), same fresh-
    /// construction-from-`site` pattern as `copyEditModel`/`emailSetupModel` (#769).
    var experimentStatsModel: ExperimentStatsModel?
    /// Non-nil ⟺ the Apply a Theme wizard is presented (`.sheet(item:)`), same coupling as
    /// `integrationWizardModel` (#1181). Fresh-construction-from-`site` like `designInterviewModel`,
    /// loading the same bundled `ThemeCatalog` `AssistantSessionAssembler` resolves for
    /// `SetupThemeTool`.
    var themeApplyWizardModel: ThemeApplyWizardModel?
    /// Website ▸ Design Settings… (#2555): the form over the site's `DESIGN.md`, built fresh from
    /// the site on each open, like `themeApplyWizardModel`.
    var designSettingsModel: DesignSettingsModel?
    /// The window's `UndoManager`, published down from `SiteWindow`'s
    /// `@Environment(\.undoManager)` so structural content operations (#675) and block-canvas
    /// ops (#1225, Task 9) register for Edit ▸ Undo. Weak + `@ObservationIgnored`: the window
    /// owns it and it isn't render state. Forwarded on set (environment arrives/changes) to
    /// `contentUndoCoordinator`, to `preview.wysiwygCanvas`'s `WYSIWYGUndoCoordinator` when a
    /// canvas is mounted, and to `preview` itself for the canvases it mounts later.
    @ObservationIgnored
    weak var windowUndoManager: UndoManager? {
        didSet {
            contentUndoCoordinator.undoManager = windowUndoManager
            stateUndoCoordinator.undoManager = windowUndoManager
            preview.wysiwygCanvas?.undoCoordinator.undoManager = windowUndoManager
            // Also stashed on the preview model itself (#1957): the canvas is mounted from a
            // navigation callback by default now, not only from the Edit Page toggle, and that
            // path has no menu action in the loop to hand the manager over.
            preview.windowUndoManager = windowUndoManager
        }
    }
    /// Bridges structural content operations — New / Duplicate / Delete / Rename — into the
    /// window's `UndoManager` so ⌘Z and ⇧⌘Z reverse and replay them (#675). Sibling of the
    /// block canvas's `WYSIWYGUndoCoordinator`; both register into the same manager and
    /// interleave LIFO. `lazy` only because the applier captures `self`; it has no per-site
    /// construction to wait for, so the `didSet` above can attach the manager to it on a cold
    /// open, before `loadAndStart()` has resolved a site.
    @ObservationIgnored
    private(set) lazy var contentUndoCoordinator = ContentUndoCoordinator { [weak self] mutation in
        guard let self else { return .failed }
        return await self.applyContentUndo(mutation)
    }

    /// Bridges app-state changes that are not site files into the window's `UndoManager`
    /// (#2358): an accepted assistant brand-voice save. Sibling of `contentUndoCoordinator`.
    @ObservationIgnored
    private(set) lazy var stateUndoCoordinator = StateUndoCoordinator()

    /// Assistant proposals waiting for the owner (#2318): page edits the chat wants to make and
    /// descriptions for images dropped on the live page. Shown in the chat panel as
    /// `SuggestionCard`s; nothing runs until the owner accepts.
    let assistantProposals = AssistantProposalInbox()

    /// The reviewer handed to the chat's edit tools and the live-page image description: shows
    /// each proposal in `assistantProposals`, and makes an accepted change that lands in a page
    /// file one ⌘Z step through `contentUndoCoordinator`. An accepted brand voice, which is app
    /// state rather than a site file, is one ⌘Z step through `stateUndoCoordinator` (#2358).
    func makeEditReviewer(sourceDirectory: URL, configDirectory: URL, siteID: String) -> AssistantProposalReviewer {
        let inbox = assistantProposals
        let engine = conventionsEngine
        // Points at the same `conventions.json` as the chat's own store; see
        // `AssistantSessionAssembler` for why a second instance is harmless.
        let conventionsStore = ProjectConventionsStore(configDirectory: configDirectory)
        return { [weak self] proposal, apply in
            var apply = apply
            if case .brandVoice(let answers) = proposal.kind {
                apply = BrandVoiceUndo.wrap(
                    apply, engine: engine, store: conventionsStore, siteID: siteID,
                    limitTo: BrandVoiceUndo.savedFields(answers),
                    register: { [weak self] change in
                        // Puts the changed brand-voice fields back to one side (#2398), then
                        // shows the result in an open Style Guide. A failed write re-arms ⌘Z.
                        let restore: @Sendable (BrandVoiceUndo.Fields, BrandVoiceUndo.Fields) async -> Bool = {
                            [weak self] side, expected in
                            let landed = await BrandVoiceUndo.restore(
                                side, expecting: expected, fields: change.fields, engine: engine, store: conventionsStore, siteID: siteID)
                            await self?.styleGuide?.refresh()
                            return landed
                        }
                        await MainActor.run { [weak self] in
                            self?.stateUndoCoordinator.register(StateUndoCoordinator.Step(
                                actionName: String(localized: "Assistant Suggestion"),
                                undo: { await restore(change.before, change.after) },
                                redo: { await restore(change.after, change.before) }))
                        }
                    })
            }
            // Every file the change wrote becomes one ⌘Z step (#2330: a theme writes several).
            let undoable = AssistantEditSnapshot.wrap(
                apply, relativePaths: proposal.filePaths, sourceDirectory: sourceDirectory,
                register: { [weak self] changes in
                    await MainActor.run { [weak self] in
                        let actionName = String(localized: "Assistant Suggestion")
                        self?.contentUndoCoordinator.register(group: changes.map {
                            ContentUndoCoordinator.Mutation(
                                relativePath: $0.relativePath, before: $0.before, after: $0.after,
                                actionName: actionName)
                        })
                    }
                })
            return await inbox.review(proposal, apply: undoable)
        }
    }

    var relatedPages: RelatedPagesModel
    var relatedPagesPresented = false
    /// Drives the toolbar search field and its suggestions (#520).
    var search: SiteSearchModel
    /// Drives the main-pane Cleanup view (Site ▸ Cleanup…, #714 moved it out of the sidebar).
    /// `scan()` runs once automatically when `ProjectCleanupView` first appears; the manual
    /// Rescan button re-runs it on demand afterward.
    var cleanup: ProjectCleanupModel
    /// Drives the main-pane Reader view (Website ▸ Reader…, V-4.3 #365): Microsub sign-in, follow,
    /// and timeline.
    var reader = MicrosubReaderModel()
    /// Drives the main-pane Followers view (Website ▸ Followers…, V-4.2 #364): the site's public
    /// ActivityPub followers collection, with lazily-enriched display identities.
    var followers = FollowersModel()
    /// Drives the main-pane Communities view (Website ▸ Communities…, V-5.1a #368): join/leave
    /// fediverse Group actors and read a per-group timeline.
    var communities = CommunitiesModel()
    /// Drives the main-pane Moderation view (Website ▸ Moderation…, V-5.1b/V-5.3 #907/#370):
    /// moderator display, and ban/remove actions over this site's members and posts.
    var moderation = ModerationModel()
    /// Drives the main-pane Contacts view (Website ▸ Contacts…, #966): the site's private list
    /// of known people, plus an opt-in Contacts.framework matching scan.
    var contacts = ContactsModel()
    /// Drives the Move from Mastodon assistant (Website ▸ Move from Mastodon…, #2671), and goes on
    /// with a move that has begun while the site is open.
    var mastodonMove = MastodonMoveModel()
    var oldPosts = OldPostsModel()
    /// Set by ``close(suddenTerminationLease:)``, which can run while `loadAndStart()` still waits.
    @ObservationIgnored private var isClosed = false
    /// Cached `SiteSettings.communityActorURL != nil`, refreshed once per site open in
    /// `loadAndStart()` — the gate for Website ▸ Moderation… (#907/#370). A cached `Bool`
    /// rather than a live synchronous read: `SiteConfigStore.read(from:fileManager:)` is
    /// documented as unsafe to call from `@MainActor` (it blocks on disk I/O), and
    /// `canOpenModeration` must be synchronous for `.disabled(...)` to read. Also re-read after
    /// every successful deploy (the `deploy.onPhaseTransition` hook in `init` calls
    /// ``refreshIsHostedCommunity()``, #1263 final review finding 4) — so creating a community
    /// and deploying it in the same window session enables the menu item live, without requiring
    /// the owner to close and reopen the site.
    private(set) var isHostedCommunity = false
    /// Which editing surfaces this site offers (#2050): an EmDash site hides the typed-content
    /// editors (New Post / Link Post / collection entries, the typed inspector form, Publish and
    /// Move to Drafts) and offers Website ▸ Open EmDash instead. Read from the package marker in
    /// `loadAndStart()` *before* ``site`` is set, so `SiteWindow`'s `NewContentActions` are right
    /// from their first build; `SiteWindow` also rebuilds them on any later change.
    /// Cached rather than computed for the same synchronous-`.disabled(...)` reason as
    /// ``isHostedCommunity``. `ContentCreationWorkflow` re-checks on every write, so this gate is
    /// UX, not the enforcement point.
    private(set) var editingSurfaces = SiteEditingSurfaces(kind: .anglesite)
    /// The EmDash admin Website ▸ Open EmDash opens — `SiteSettings.emdashAdminURL`, accepted only
    /// as `https` on an EmDash site (``SiteEditingSurfaces/emdashAdminURL(settings:)``). `nil`
    /// until provisioning or connecting EmDash writes it. Refreshed alongside
    /// ``isHostedCommunity``, so a deploy that provisions EmDash enables the item live.
    private(set) var emdashAdminURL: URL?
    /// Pages on an EmDash site the render backstop is holding back from readers (#2097), read
    /// from the site's D1 database. Empty on an Anglesite site, or when the site isn't set up to
    /// be read (no database id or token yet). Refreshed alongside ``isHostedCommunity``.
    private(set) var withheldPages: [WithheldPage] = []
    /// The owner hid the withheld-pages banner. It comes back when a page or a page's reasons
    /// change (``EmDashWithheldPages/noticeKey(_:)``).
    private var withheldPagesDismissedFor: [String]?
    var showsWithheldPagesNotice: Bool {
        !withheldPages.isEmpty && withheldPagesDismissedFor != EmDashWithheldPages.noticeKey(withheldPages)
    }
    /// Why Publish Site is unavailable for this site, or `nil` when it isn't (#2050, #2103) —
    /// `SiteEditingSurfaces.publishRefusal`, read from the package marker in `loadAndStart()`
    /// with no recents fallback. An Anglesite site publishes statically and an EmDash site as its
    /// EmDash Worker; only a site whose kind can't be confirmed is refused, as `DeployCommand`
    /// refuses it too.
    private(set) var publishRefusal: String?
    var harden = HardenModel()
    /// Branded QR codes for the site's pages (#2556).
    var qrCodes = QRCodeModel()
    var aiSearch = AISearchModel()
    var domainConfigAudit = DomainConfigAuditModel()
    /// Cloudflare Agent Readiness score for the deployed site (#1248).
    var agentReadiness = AgentReadinessModel()
    var onionRouting = OnionRoutingModel()
    /// One on-demand Safari-backed verification pass against the live preview, over the
    /// already-connected Safari MCP bridge from #1910 (#1911).
    var safariVerification = SafariVerificationModel()
    var domain = DomainModel()
    var connectDomain = ConnectDomainModel()
    var buyDomain = BuyDomainModel()
    var health = HealthModel(runner: DefaultHealthCheckRunner())
    /// Open GitHub security advisories and Dependabot alerts for this site's repo (#975, the
    /// inbound half of #843). Drives `SecurityReportsBadgeView` in the toolbar and the "Open
    /// reports" section of Website Settings ▸ Security Reports — both read this one instance.
    var securityReports = SecurityReportsModel()
    /// Drives the determinate startup progress bar shown in `mainPane` while the dev server boots.
    var startup = StartupProgressModel()
    /// Observed so an already-open window reacts to a `PreviewSiteIntent` navigation request.
    var router = WindowRouter.shared
    /// Non-nil ⟺ the Siri AI Readiness sheet is presented (`.sheet(item:)`); coupling presentation
    /// to the model rather than a separate Bool makes an empty, undismissable sheet impossible.
    var siriReadinessModel: SiriReadinessModel?
    /// Non-nil ⟺ the Add Integration wizard is presented. Coupling presentation to the model
    /// (`.sheet(item:)`) prevents an empty sheet if construction somehow lags.
    var integrationWizardModel: IntegrationWizardModel?
    /// Non-nil ⟺ the single-package dependency fix sheet is presented (`.sheet(item:)`) — the
    /// Security Reports tab's "Update available" action (#975). Since #1962 the site-open
    /// dependency check no longer presents this sheet; it applies its offers directly and reports
    /// through ``siteUpdateNotice``.
    var dependencyUpdateModel: DependencyUpdateModel?
    /// The package updates that `ExistingSiteMigration.run` applied in `loadAndStart()`, kept even
    /// when empty so the Security Reports tab's Dependabot-alert rows can offer the same fix
    /// (`DependencySync.fixOffer`, #975) without a second `package.json` read. Set once per site
    /// open; not re-derived reactively.
    private(set) var dependencySyncOffers = DependencySyncOffers()
    /// Non-nil ⟺ the non-blocking "Anglesite updated the parts of this site it maintains" banner
    /// is showing (#1962). Set once per site open by `loadAndStart()` from what
    /// `ExistingSiteMigration.run` actually applied, and again when an
    /// edit to `DESIGN.md` restyles the site (#2555, `designDocumentFollowed`); cleared by the
    /// banner's dismiss control. Never a sheet — the site stays fully usable while it's up.
    var siteUpdateNotice: SiteOpenUpdateNotice?
    /// When the update that ``siteUpdateNotice`` tells about was made at site open.
    private var siteUpdatedAt = Date.distantPast
    /// Whether the banner asks the owner to publish, because visitors still get the server code
    /// from before the update (#2642). Turns off by itself when the site is published.
    var siteUpdateAsksToPublish: Bool {
        siteUpdateNotice?.asksToPublish(
            lastPublished: deploy.lastPublished?.date, hasPublishedBefore: deploy.hasPublishedBefore,
            updatedAt: siteUpdatedAt) == true
    }
    /// Non-nil ⟺ the security.txt Adopt/Preserve sheet is presented (`.sheet(item:)`), set by the
    /// detection hook in `loadAndStart()` when `SecurityTxtMigrationChecker` finds an unmarked
    /// legacy file needing a decision (#745).
    var securityTxtMigrationModel: SecurityTxtMigrationModel?
    var newPagePresented = false
    var newCollectionPresented = false
    var newPostPresented = false
    /// What the New Collection sheet offers, read from the site when it opens (#2675).
    private(set) var newEntryTypes: [ContentTypeDescriptor] = []
    var newComponentPresented = false
    var quickCapturePresented = false
    /// URL pre-fill for the quick-capture sheet — set by the drop/paste/menu entry points
    /// immediately before flipping `quickCapturePresented` (#531).
    var quickCaptureURL: String?
    /// Website ▸ Effects… (#768, formerly Animations #1007). The gallery is self-contained (owns
    /// its own `EffectsGalleryModel`, resolves the bundled template itself) so a plain Bool is
    /// enough — no per-site data to carry, unlike the `.sheet(item:)` models above.
    var effectsPresented = false
    /// Website ▸ Connect for CMS Mode… (#800). `MicropubSiteConnectSheet` builds its own
    /// `MicropubOnboardingModel` from the `site` `SiteWindow`'s `.sheet(isPresented:)` closure
    /// already has in scope (same as the `NewPageSheet`/`NewCollectionEntrySheet` sheets), so a
    /// plain Bool is enough here too — same reasoning as `effectsPresented`.
    var micropubConnectPresented = false
    /// Non-nil ⟺ the Delete confirmation dialog is showing for this navigator item (#516).
    /// Hosted in `SiteWindow` (mirrors `revertConfirmationPresented`'s alert-hosting pattern) —
    /// set from both the navigator's row context menu and the Edit ▸ Delete menu command.
    var deleteConfirmation: NavigatorItem?
    /// Surfaces a Delete/Duplicate failure — mirrors `cleanup.deleteError`, but for content
    /// (page/post) delete/duplicate rather than Cleanup's dead-asset delete. Owner copy, with the
    /// operation's own reason (paths, thrown errors) under Show Details (#2292).
    var contentActionError: OwnerFacingCopy.Failure?
    /// Which content action `contentActionError` is about, so the alert's title can name it
    /// instead of a generic "Couldn't complete that action" (#2292). Set when each action starts.
    private(set) var contentActionKind: ContentActionKind = .other

    /// The content actions that report through `contentActionError`.
    enum ContentActionKind: Equatable {
        case delete, duplicate, publish, unpublish, other
        /// Edit ▸ Undo or Redo of a content change: the same applier runs both directions.
        case undo

        /// The alert title: what couldn't be done, in the owner's terms.
        var failureTitle: String {
            switch self {
            case .delete: String(localized: "Couldn't Delete the Item")
            case .duplicate: String(localized: "Couldn't Duplicate the Item")
            case .publish: String(localized: "Couldn't Publish the Post")
            case .unpublish: String(localized: "Couldn't Unpublish the Post")
            case .undo: String(localized: "Couldn't Undo or Redo")
            case .other: String(localized: "Couldn't Change Your Site")
            }
        }
    }
    /// Non-nil ⟺ the "Add Redirect?" prompt is showing (#530), holding the route that was just
    /// deleted (a page's `route`, or a post's `postRoute(for:)`) — set by `confirmDelete()` only
    /// when the delete actually succeeded. Never break an inbound URL a user didn't choose to
    /// abandon (#584).
    var pendingRedirectOfferRoute: String?
    /// `true` ⟺ the one-time "Screen new comments for spam?" alert (#2068) is showing. Set by
    /// ``offerScreeningModelIfNeeded()`` the first time this Mac opens or deploys a site with a
    /// provisioned inbox while a screening-model download is pinned and none is installed;
    /// `AppSettings.screeningModelOfferShown` makes it once per Mac, whatever the answer.
    var screeningModelOfferPresented = false
    /// Carries a requested `SettingsTab` across `openFile`'s async model-construction `Task` for
    /// `openWebsiteSettings(landOn:)` (#975 follow-up: the security-reports badge's "View all in
    /// Security Reports" button), the same "record a request, the target consumes and clears it"
    /// shape as `pendingRedirectOfferRoute` above. Unused when Website Settings is already open —
    /// that case sets `PlistEditorModel.requestedTab` directly instead, see `openWebsiteSettings`.
    private var pendingWebsiteSettingsTab: SettingsTab?
    /// The file and `Task` behind an in-flight `openFile` call (#1312, finding 3). `openFile`
    /// spawns a `Task` per call with no de-duplication; two calls for the *same* file issued
    /// before the first's `Task` body has run (e.g. a rapid double-click on the security-reports
    /// badge's "View all" button, both routed through `openWebsiteSettings(landOn:)`) used to race
    /// each other — each built its own `PlistEditorModel` and stashed/consumed
    /// `pendingWebsiteSettingsTab` independently, so whichever `Task` assigned `activeEditor` last
    /// won outright, discarding the other's model and often landing on neither requested tab. A
    /// second call for the same file now joins the already-in-flight `Task` instead of spawning a
    /// racing one; any freshly stashed `pendingWebsiteSettingsTab` is still picked up by that one
    /// `Task` when it reaches its tab-consuming check.
    private var inFlightOpenFile: (file: FileRef, task: Task<Void, Never>)?
    /// Editor/inspector state closed by a delete, keyed by the deleted file's relative path, so a
    /// ⌘Z restore of that file can put it back (#675). Written by every path that closes surfaces
    /// for a delete (`confirmDelete()` and `applyContentUndo`'s delete branch) and removed the
    /// moment it's consumed — by the restore, by `confirmDelete()`'s own `.failed` rollback, or by
    /// a site change — so it can't grow unbounded or outlive the site it belongs to.
    private var closedSurfaces: [String: ClosedFileSurfaces] = [:]
    /// File ▸ Revert to Saved is destructive, so it routes through a confirmation alert hosted by
    /// `SiteWindow` (#509).
    var revertConfirmationPresented = false
    var navigator: SiteNavigatorModel?
    var graphExplorer: SiteGraphExplorerModel
    var mainPaneMode: MainPaneMode = .preview
    /// The open file's editor state. Owned here (not in `MainPaneEditorView`) so navigating away can
    /// auto-save it and the Preview/Editor toggle keeps the buffer alive. Replaced when a different
    /// file opens; cleared on window close / site replay.
    var activeEditor: ActiveEditor?
    /// The right-hand inspector's current target (typed entry or plain page), or nil when the
    /// selection has no editable metadata. Set by `applyNavigatorSelection`.
    var inspectorContext: InspectorContext?
    /// The inspector's collection context — set by a `.directory` navigator selection, cleared by
    /// every other selection/pane transition. Only surfaces while the main pane shows the preview
    /// (see `inspectorSelection`, added with the component case in this slice).
    var collectionInspection: CollectionInspection?
    /// The hoisted Component Editor model (#714 slice 3) — created/rebuilt by
    /// `ensureComponentEditorLoaded()` when the active editor file is an `.astro` component, so
    /// the window inspector can host its Metadata/Style panes. It does NOT share `activeEditor`'s
    /// lifetime: route/pane transitions `nil` `activeEditor` (e.g. switching to Preview or to a
    /// non-component file) while this is retained, so it survives those round-trips and only
    /// *surfaces* while its file is the open editor pane — see `inspectorSelection`. It's replaced
    /// when a different component opens or the dev-server URL changes, and torn down on site
    /// change, window close, or the open component being deleted out from under it.
    private(set) var componentEditor: ComponentEditorModel?

    /// The hoisted Website inspector model (#714 v2 slice 1) — created/loaded on first use by
    /// `ensureWebsiteInspectorLoaded()`, keyed to the open site's `packageURL`. Persists across
    /// selection changes (unlike `inspectorSelection`'s targets): the website inspector is a
    /// second, mutually-exclusive trailing panel, not a per-selection context. Torn down on site
    /// change / window close alongside `componentEditor` — and, on a site change with the panel
    /// still presented, rebuilt against the new package in the same transaction, so the panel is
    /// never left presented over a nil model.
    private(set) var websiteInspector: WebsiteInspectorModel?

    /// Mirrors whether the website inspector panel is actually presented right now (#714 v2
    /// slice 1 fix round 1, Important 3). The model has no visibility into `SiteWindow`'s
    /// `@SceneStorage activeInspector`/`inspectorShown`, so `SiteWindow`'s toggle funcs and a
    /// scene-level `.onChange` keep this in sync, synchronously, on every path that can flip
    /// which inspector is active or shown. Exists solely so `clearInspectorThenSwitchPane`'s
    /// #1126 settle predicate can tell whether *any* inspector panel is visible before a
    /// main-pane swap, not just the selection one `inspectorSelection` already covers.
    var websiteInspectorPresented = false

    /// Withholds the website inspector panel (`true`) and puts it back (`false`), wired by
    /// `SiteWindow` to its own presentation state.
    ///
    /// Mirrors the existing `dismissSiteWindow` closure seam: presentation of the *website*
    /// inspector lives entirely in `SiteWindow`'s `@SceneStorage` (`inspectorShown` +
    /// `activeInspector`), which this model cannot reach — `websiteInspectorPresented` above is a
    /// read-only mirror, so before this seam existed the model could observe that panel but never
    /// take it down. `clearInspectorThenSwitchPane` needs exactly that: its #1126 settle only helps
    /// if a dismissal has actually been started before it waits, and for the website panel there
    /// was none, so the main pane swapped underneath a still-presented inspector and re-entered
    /// AppKit's update-constraints pass (`_postWindowNeedsUpdateConstraints` abort, #714 v2 slice
    /// 1 fix round 5).
    ///
    /// Two-edged rather than one-shot (fix round 6). Round 5 hid the panel by routing through
    /// `InspectorActivationPolicy`, which wrote the user's persisted `inspectorShown` preference to
    /// false — so an in-panel button like Metadata ▸ More Settings… closed the panel for good,
    /// across relaunches. The panel is now *suspended*: `SiteWindow` withholds it without touching
    /// the preference, and this model — the only place that knows when the swap finished — resumes
    /// it. Both edges therefore belong to one call site, `clearInspectorThenSwitchPane`.
    ///
    /// **Known residual, not introduced here.** Opening this panel's column while the *Graph* pane
    /// is showing sends AppKit into the same runaway update-constraints cycle (100% CPU, then an
    /// `__NSWindowGetDisplayCycleObserverForUpdateConstraints_block_invoke` →
    /// `objc_exception_rethrow` abort — crash report `Anglesite-2026-08-20-152412.ips`). A/B
    /// confirmed against this branch's parent commit, where a plain ⌥⌘J on the Graph pane aborts
    /// identically, so it is the same #1126-class residual the round-5 notes already record for
    /// the panel over the `.plist` settings editor, not a consequence of the suspension. It is
    /// *reachable* through the restore above, though: round 5 hid the panel by writing the
    /// preference off, which left nothing to reopen, and this round correctly puts it back. Six
    /// ⌥⌘J toggles over the Preview pane never raise the CPU at all, so the trigger is the weight
    /// of the main pane being relaid out beside the opening column. Fixing that belongs with the
    /// Graph pane's own layout, not here.
    ///
    /// Only that method drives this seam. Other `mainPaneMode` writes (`applyNavigatorSelection`'s
    /// `.route`/`.directory` returns to Preview, `openFile`'s "already the active editor" fast
    /// path, `deleteCleanupCandidate`) swap the pane without it, so a presented website panel rides
    /// those transitions live. They are left alone deliberately: they are synchronous, non-`async`
    /// paths that would each need their own dismiss/settle/swap/resume sequence, which is a larger
    /// change than this fix round takes on. If the #1126 class resurfaces on one of them, route it
    /// through `clearInspectorThenSwitchPane` rather than growing a second seam.
    @ObservationIgnored
    var setWebsiteInspectorSuspended: ((Bool) -> Void)?

    /// Memoizes the `WYSIWYGInspectorModel` `inspectorSelection` returns for a selected WYSIWYG
    /// block, so the license section's file read + XMP parse (`WYSIWYGInspectorModel.init` →
    /// `resolveLicenseSectionState`) doesn't re-run on every access — `SiteWindow.swift` reads
    /// `inspectorSelection` multiple times within a single `body` evaluation, and without this a
    /// large image's file got re-read and re-parsed several times per render pass (#1672 final
    /// review). Keyed on `(blockId, src)` rather than `blockId` alone: `src` is re-derived from
    /// the live block on every `inspectorSelection` access and compared against what the cached
    /// model was built with, so an edit to the block's `src` prop through any path — not just
    /// `setEmbeddedLicense`, which already refreshes its own `licenseSectionState` in place, but
    /// also e.g. the inspector's own "Source" text field writing `src` directly via
    /// `setString(_:for:)` — invalidates the cache and rebuilds against the new file instead of
    /// silently showing a stale license section. `@ObservationIgnored`: not view-relevant state,
    /// same as this file's other stored coordinators/caches.
    @ObservationIgnored
    private var cachedWYSIWYGInspectorModel: (blockId: BlockId, src: String?, model: WYSIWYGInspectorModel)?

    /// What the window inspector is inspecting, in precedence order. Component and collection are
    /// gated on the pane mode they belong to, so a stale value from an earlier selection can never
    /// shadow the current one after a pane toggle.
    var inspectorSelection: InspectorSelection? {
        if case .editor(let file) = mainPaneMode, let componentEditor,
           componentEditor.file.id == file.id {
            return .component(componentEditor)
        }
        if case .preview = mainPaneMode, let canvas = preview.wysiwygCanvas, let selectedBlockId = canvas.selectedBlockId {
            let src: String?
            if case .string(let value)? = canvas.model.blocks[selectedBlockId]?.props["src"] {
                src = value
            } else {
                src = nil
            }
            if let cached = cachedWYSIWYGInspectorModel, cached.blockId == selectedBlockId, cached.src == src {
                return .wysiwygBlock(cached.model)
            }
            let model = WYSIWYGInspectorModel(
                controller: canvas, blockId: selectedBlockId,
                sourceDirectory: preview.openSiteDirectory, routePath: preview.activeRoute ?? "/")
            cachedWYSIWYGInspectorModel = (blockId: selectedBlockId, src: src, model: model)
            return .wysiwygBlock(model)
        }
        if case .preview = mainPaneMode, let collectionInspection {
            return .collection(collectionInspection)
        }
        if let inspectorContext { return .page(inspectorContext) }
        return nil
    }

    private let gitRunner: BackupCommand.GitRunner
    private let githubToken: @Sendable () throws -> String?
    private let runningAppVersion: () -> String?

    init(
        contentGraph: SiteContentGraph,
        knowledgeIndex: SiteKnowledgeIndex,
        semanticRanker: SemanticRanker?,
        conventionsEngine: ProjectConventionsEngine,
        runtimeFactory: any SiteRuntimeFactory,
        contentIndexerStore: ContentIndexerStore,
        gitRunner: @escaping BackupCommand.GitRunner = BackupCommand.defaultRunner,
        githubToken: @escaping @Sendable () throws -> String? = { try KeychainStore().readGitHubToken() },
        runningAppVersion: @escaping () -> String? = { AppVersion.current() }
    ) {
        self.gitRunner = gitRunner
        self.githubToken = githubToken
        self.runningAppVersion = runningAppVersion
        self.contentGraph = contentGraph
        self.deploy = DeployModel(
            contentGraph: contentGraph,
            workerCatalog: { await WorkerCatalogFetcher.production().catalog() }
        )
        self.knowledgeIndex = knowledgeIndex
        self.semanticRanker = semanticRanker
        self.conventionsEngine = conventionsEngine
        self.contentIndexerStore = contentIndexerStore
        self.preview = PreviewModel(
            contentGraph: contentGraph,
            knowledgeIndex: knowledgeIndex,
            semanticRanker: semanticRanker,
            conventionsEngine: conventionsEngine,
            runtimeFactory: runtimeFactory
        )
        self.contentCreation = ContentCreationWorkflow.native(
            contentGraph: contentGraph,
            knowledgeIndex: knowledgeIndex,
            siteDirectory: { id in await SiteStore.shared.find(id: id)?.sourceDirectory }
        )
        self.graphExplorer = SiteGraphExplorerModel(graph: contentGraph)
        self.relatedPages = RelatedPagesModel(index: knowledgeIndex, ranker: semanticRanker)
        self.search = SiteSearchModel(index: knowledgeIndex, graph: contentGraph)
        self.cleanup = ProjectCleanupModel(knowledgeIndex: knowledgeIndex, contentGraph: contentGraph)
        // Wired once here (not per-site in loadAndStart): the hooks capture nothing from self
        // and receive the run's site id from the model, so there is nothing to rebind on
        // window replay — see CompletionNotificationHub's own doc comment.
        CompletionNotificationHub.wire(deploy: deploy, backup: backup, audit: audit, followers: followers)
        // Layered on top of (not inside) CompletionNotificationHub, which deliberately captures
        // nothing from this model: a successful backup or deploy is one of #881's three debounced
        // push triggers (design doc §2's "App wiring" paragraph). `[weak self]` mirrors the same
        // "an abandoned window doesn't block the operation's own terminal notification" contract —
        // if the window is already gone by the time this fires, there's no sync status surface
        // left to update either, and the site's next open runs `siteOpened()` regardless.
        let backupHook = backup.onPhaseTransition
        backup.onPhaseTransition = { [weak self] siteID, phase in
            backupHook?(siteID, phase)
            if case .succeeded = phase { self?.sync.backupCompleted() }
        }
        let deployHook = deploy.onPhaseTransition
        let deploySound: DialupSoundEffectPlaying = DialupSoundEffectPlayer()
        deploy.onPhaseTransition = { [weak self] siteID, phase in
            deployHook?(siteID, phase)
            if case .succeeded = phase {
                self?.sync.deployCompleted()
                // #1263 final review finding 4: a community created and deployed in the same
                // window session must not stay stuck on the `loadAndStart()`-time `false` — the
                // very deploy that provisions the Group actor and writes `communityActorURL` is
                // exactly the one that should unlock Website ▸ Moderation… live.
                Task { [weak self] in await self?.refreshIsHostedCommunity() }
                // The publish may be the one that puts the private feed online (#2733).
                if self?.mainPaneMode == .contacts {
                    Task { [weak self] in await self?.contacts.loadPrivateFeedAddress() }
                }
            }
            if case .running = phase {
                deploySound.play()
            } else {
                deploySound.stop()
                self?.publishDidEnd()
            }
            // #2315: Stop Publishing also stops the background queue, so the stopped changes
            // don't go online a few seconds later anyway. Only an owner-started publish can end
            // as `.canceled`.
            // It's the same pause as Pause Automatic Publishing (#2213), so the status and
            // Website ▸ Resume Publishing follow it.
            if case .canceled = phase { Task { await self?.setPublishingPaused(true) } }
        }
        deploy.onPageWeights = { [weak self] siteID, weights in
            self?.pageWeight.record(weights, from: .publish, siteID: siteID)
        }
        deploy.onOutboundLinks = { [weak self] siteID, links in
            self?.linkArchive.record(links, siteID: siteID)
        }
        audit.onPageWeights = { [weak self] siteID, weights in
            self?.pageWeight.record(weights, from: .audit, siteID: siteID)
        }
        // Publish Site publishes itself, so background publishing resumes on its normal schedule.
        deploy.onOwnerStartedPublish = { [weak self] in Task { await self?.setPublishingPaused(false) } }
    }

    /// Brings an open Site Settings up to date after a publish. The publish may have made the
    /// site's password, or sent a new one, even if it failed later (#2707). Apart from the
    /// `deploy.onPhaseTransition` hook, so that a test can call it: the hook also posts a system
    /// notification, which ends a process that has no app bundle.
    func publishDidEnd() {
        if case .plist(let settings)? = activeEditor { settings.refreshOwnerPassword() }
    }

    /// Re-reads `SiteSettings.communityActorURL != nil` from disk and updates the cached
    /// ``isHostedCommunity`` gate. No-ops until `loadAndStart()` has set ``site``. Called once at
    /// site open (via `loadAndStart()`) and again after every successful deploy (the
    /// `deploy.onPhaseTransition` hook above) — see ``isHostedCommunity``'s doc comment for why a
    /// single load isn't enough.
    private func refreshIsHostedCommunity() async {
        guard let site else { return }
        let settings = try? await SiteConfigStore(configDirectory: site.configDirectory).load()
        isHostedCommunity = settings?.communityActorURL != nil
        emdashAdminURL = settings.flatMap { editingSurfaces.emdashAdminURL(settings: $0) }
        // The second Moderation… gate (#2066) lives on the model that owns the queue, so the view
        // and this menu item read one flag; the same deploy that provisions the inbox flips it.
        await moderation.refreshCanReviewComments()
        await offerScreeningModelIfNeeded(hasInbox: !(settings?.provisionedWorkerResources?.d1DatabaseID ?? "").isEmpty)
        await refreshWithheldPages()
    }

    /// Re-reads the render backstop's withheld pages for an EmDash site (#2097). Pages the site
    /// serves again are cleared by the loader, so a fixed article's notice goes away on its own.
    /// A read that can't happen (no database or token, offline) leaves the last list in place.
    private func refreshWithheldPages() async {
        guard let site, editingSurfaces.externalContentEditor == .emdash else {
            withheldPages = []
            return
        }
        let sourceDirectory = site.sourceDirectory
        let configDirectory = site.configDirectory
        let pages = await Task.detached(priority: .utility) {
            await EmDashWithheldPages.loadIfConfigured(sourceDirectory: sourceDirectory, configDirectory: configDirectory)
        }.value
        if let pages { withheldPages = pages }
    }

    /// Hides the withheld-pages banner until the withheld pages or their reasons change.
    func dismissWithheldPagesNotice() {
        withheldPagesDismissedFor = EmDashWithheldPages.noticeKey(withheldPages)
    }

    /// Reads the site kind from the package marker off the main actor (a plist read under the
    /// package's security scope), falling back to the recents entry's kind if the marker can't
    /// be read.
    private static func loadEditingSurfaces(for site: SiteStore.Site) async -> SiteEditingSurfaces {
        let sourceDirectory = site.sourceDirectory
        let fallback = site.kind
        return await Task.detached(priority: .userInitiated) {
            SiteEditingSurfaces.forSourceDirectory(sourceDirectory, unreadableMarkerFallback: fallback)
        }.value
    }

    /// The one-time offer to download the screening model (#2068): shown once per Mac, the
    /// first time a site with a provisioned inbox opens or deploys while a download is pinned
    /// (`KevModelAssetPin.isConfigured`) and no model is installed. Never a silent download —
    /// the alert's Download button is the only thing that starts one, and Settings ▸ General
    /// is the way back if the owner picks Not Now.
    private func offerScreeningModelIfNeeded(hasInbox: Bool) async {
        guard hasInbox, KevModelAssetPin.isConfigured, !AppSettings.shared.screeningModelOfferShown else { return }
        // Five `fileExists` probes under Application Support; off the main actor.
        let installed = await Task.detached { KevModelLocator.installedAssets() != nil }.value
        // Re-checked after the suspension: two windows opening or deploying together both pass
        // the guard above, and only the first to get here may show the alert.
        guard !installed, !AppSettings.shared.screeningModelOfferShown else { return }
        AppSettings.shared.screeningModelOfferShown = true
        screeningModelOfferPresented = true
    }

    var activeEditorFile: FileRef? {
        activeEditor?.file
    }

    /// Returns the main pane to the canvas (View ▸ Preview, ⌘1) — the one way back from any
    /// drill-in takeover (Editor, Graph, Cleanup) via each one's Done control (#714 v2 slice 2).
    /// Async because leaving a dirty text/plist editor autosaves off-main first; an unresolved
    /// external conflict aborts the switch, same contract `leaveCurrentEditor()` gives every other
    /// caller. A no-op when there's nothing to flush: `leaveCurrentEditor()` itself reads `true`
    /// immediately whenever `mainPaneMode` isn't `.editor` (Graph/Cleanup have nothing to save).
    ///
    /// Deliberately leaves `activeEditor` untouched: a file that was open stays loaded in memory
    /// so reopening it from the navigator resumes it instead of reloading from disk.
    func returnToCanvas() {
        Task { if await leaveCurrentEditor() { mainPaneMode = .preview } }
    }

    /// Called from `SiteWindow`'s `mainPaneMode` `.onChange` (#1748): whenever `oldMode` was a
    /// takeover and `newMode` leaves it for something else — `returnToCanvas()`, a navigator
    /// click, or switching straight into a different takeover — asks the navigator to claim
    /// keyboard focus. None of the takeover views (Graph's Explorer outline, a file editor, …)
    /// claim focus of their own when they mount, so SwiftUI otherwise leaves focus nil once the
    /// dismissed takeover's view leaves the tree: a later click can still select a navigator row
    /// without making it first responder, so arrow keys/Return go nowhere until the user presses
    /// Tab. See `MainPaneMode.isSameKind` for why switching files within an already-open editor
    /// doesn't count as a dismissal here.
    func focusNavigatorIfTakeoverDismissed(from oldMode: MainPaneMode, to newMode: MainPaneMode) {
        guard oldMode.isTakeover, !oldMode.isSameKind(as: newMode) else { return }
        navigator?.requestFocus()
    }

    /// Returns whether the pane actually switched to Graph — `false` when `leaveCurrentEditor()`/
    /// `leaveCurrentInspector()` aborted (e.g. an external-change conflict dialog is now showing),
    /// so callers that queue follow-up work (like `revealCitationInGraph`) can skip it rather than
    /// mutating `graphExplorer` state the user never navigated to see.
    @discardableResult
    func showGraph() async -> Bool {
        guard await leaveCurrentEditor(), await leaveCurrentInspector() else { return false }
        await clearInspectorThenSwitchPane(to: .graph)
        return true
    }

    /// Switches the main pane to Cleanup (Site ▸ Cleanup…, #714 moved it out of the sidebar).
    /// Mirrors `showGraph()`'s leave-current-surface-first guard.
    func presentCleanup() {
        Task {
            guard await leaveCurrentEditor(), await leaveCurrentInspector() else { return }
            activeEditor = nil
            await clearInspectorThenSwitchPane(to: .cleanup)
        }
    }

    /// Switches the main pane to Reader (Website ▸ Reader…, V-4.3 #365). Mirrors
    /// `presentCleanup()`'s leave-current-surface-first guard.
    func presentReader() {
        Task {
            guard await leaveCurrentEditor(), await leaveCurrentInspector() else { return }
            activeEditor = nil
            await clearInspectorThenSwitchPane(to: .reader)
        }
    }

    /// Switches the main pane to Followers (Website ▸ Followers…, V-4.2 #364). Mirrors
    /// `presentReader()`'s leave-current-surface-first guard.
    func presentFollowers() {
        Task {
            guard await leaveCurrentEditor(), await leaveCurrentInspector() else { return }
            activeEditor = nil
            await clearInspectorThenSwitchPane(to: .followers)
        }
    }

    /// Switches the main pane to Communities (Website ▸ Communities…, V-5.1a #368). Mirrors
    /// `presentFollowers()`'s leave-current-surface-first guard.
    func presentCommunities() {
        Task {
            guard await leaveCurrentEditor(), await leaveCurrentInspector() else { return }
            activeEditor = nil
            await clearInspectorThenSwitchPane(to: .communities)
        }
    }

    /// Switches the main pane to Moderation (Website ▸ Moderation…, V-5.1b/V-5.3 #907/#370).
    /// Mirrors `presentCommunities()`'s leave-current-surface-first guard. Unlike Communities,
    /// this is gated (`canOpenModeration`) — see that property's doc comment.
    ///
    /// Reloads `moderation`'s member/post snapshots and pending-follow-request list on every
    /// presentation, not just once at site open (`ModerationModel.configure(site:)`'s own doc
    /// comment has the detail): the sync jobs that write those snapshot files run later, from
    /// `PreviewModel` after the dev server starts, so without this a freshly provisioned
    /// community would show an empty Moderation pane for the rest of the window session.
    func presentModeration() {
        Task {
            guard await leaveCurrentEditor(), await leaveCurrentInspector() else { return }
            activeEditor = nil
            await moderation.reload()
            // The held-comments queue is an inbox fetch (network), so it refreshes alongside the
            // pane rather than holding it back — `ModerationModel.reload()`'s doc has the detail.
            Task { await moderation.reloadHeldComments() }
            await clearInspectorThenSwitchPane(to: .moderation)
        }
    }

    /// Switches the main pane to Contacts (Website ▸ Contacts…, #966). Mirrors
    /// `presentModeration()`'s leave-current-surface-first guard.
    func presentContacts() {
        Task {
            guard await leaveCurrentEditor(), await leaveCurrentInspector() else { return }
            activeEditor = nil
            await clearInspectorThenSwitchPane(to: .contacts)
        }
    }

    /// Ensures the Followers collection is loaded before a Contacts.framework matching scan
    /// runs, so a promotion suggestion doesn't come up empty just because the owner never opened
    /// Followers… this session (#966 design doc §5).
    func candidateFollowerURLsForContactsMatching() async -> [URL] {
        if followers.state == .idle {
            await followers.load()
        }
        return followers.rows.map(\.actor)
    }

    /// Clears the inspector and swaps the main pane, giving the inspector's own
    /// `.inspector(isPresented:)` dismissal a moment to settle in its own SwiftUI transaction
    /// before `mainPaneMode` tears down and rebuilds the entire detail view. Doing both in the
    /// same synchronous step — clearing the inspector state (which flips the inspector's binding
    /// to false) and swapping `mainPaneMode` right after — sent macOS 27 beta's AppKit layout
    /// engine into an unrecoverable constraint-update storm that hung the window and then
    /// crashed the app (#1126), most reliably via Graph but not exclusive to it. Same class of
    /// problem, same mitigation (`AppKitConstraintStormMitigation`), as the sheet-dismissal delay
    /// in `loadAndStart()` below — skipped entirely when there was no inspector to dismiss.
    ///
    /// For Graph/Cleanup/Reader/Followers/Communities the inspector has no companion to reopen,
    /// so clearing it here is the whole story. `openFile` also routes through here — a component
    /// file's `ComponentEditorModel` inspector companion is presented separately afterward by
    /// `ensureComponentEditorLoaded()`, with its own settle delay (#1139); see that call site.
    /// The `.directory` navigator-selection case deliberately does NOT go through here: it swaps
    /// `inspectorContext`'s page context for a new `collectionInspection` while staying presented,
    /// and `inspectorSelection` must never observe a transient nil in between (#968/#969's
    /// presentation-binding setter race) — adding this method's delay there would reopen exactly
    /// that gap.
    @MainActor
    private func clearInspectorThenSwitchPane(to mode: MainPaneMode) async {
        // `inspectorSelection != nil` alone used to equal "an inspector panel is presented", but
        // the website inspector (#714 v2 slice 1) presents without any selection — OR in
        // `websiteInspectorPresented` so this predicate still matches actual presentation
        // (fix round 1, Important 3).
        let wasInspecting = inspectorSelection != nil || websiteInspectorPresented
        let suspendingWebsitePanel = websiteInspectorPresented
        // Commit the website inspector's in-flight edit before its panel leaves the view tree.
        // Its `TextField`s save on focus loss, and suspension unmounts them without ever
        // delivering one, so a Title/Language typed-but-not-committed edit would be silently
        // dropped by the pane switch (#714 v2 slice 1 fix round 6, Important 3). This is the same
        // flush-before-leaving contract `leaveCurrentEditor()`/`leaveCurrentInspector()` give the
        // other two dirty-able surfaces — done here rather than in `leaveCurrentInspector()`
        // because the trigger is the *unmount*, which happens only on this path (the navigator's
        // direct `mainPaneMode` writes leave the panel presented, so its fields keep their focus
        // and their normal commit-on-blur).
        //
        // The result is deliberately ignored, unlike `leaveCurrentInspector()`'s: this model has
        // no conflict-resolution flow (that belongs to `PlistEditorModel`, the deep editor), so a
        // failed write surfaces as `saveError` inside the panel instead of vetoing a pane switch
        // the user asked for — matching how `close()`/`handleSiteChanged()` already treat it.
        if suspendingWebsitePanel, let websiteInspector, websiteInspector.isDirty {
            await websiteInspector.saveAll()
        }
        // Clearing `inspectorContext`/`collectionInspection` starts the *selection* inspector's
        // dismissal; the website inspector's presentation is scene state this model doesn't own,
        // so it needs an explicit suspension through `SiteWindow`'s seam — otherwise `settle()`
        // below waited out a dismissal that never began and the pane swapped under a genuinely
        // presented panel, which is the actual `_postWindowNeedsUpdateConstraints` abort (#1126
        // class) the smoke test hit via ⌥⌘J → ⌘3/⌘1 and via Metadata ▸ More Settings… (whose
        // `openFile` on `Info.plist` routes here too, rebuilding the whole detail view as the
        // heavyweight `.plist` settings editor). Both clears run before the single `settle()`, so
        // the two dismissals share one SwiftUI transaction rather than stacking two waits.
        //
        // Not yet the whole story: with the panel presented *over* the `.plist` settings editor,
        // ⌘3 still aborts in the same class (crash reports `Anglesite-2026-08-20-132733.ips`,
        // `-133259.ips`). The same switches with no website inspector presented survive, so the
        // remaining trigger is on this panel's side, not a general pane-switch defect.
        if suspendingWebsitePanel { setWebsiteInspectorSuspended?(true) }
        inspectorContext = nil
        collectionInspection = nil
        if wasInspecting {
            await AppKitConstraintStormMitigation.settle()
        }
        mainPaneMode = mode
        // Put the panel back. The suspension is a temporary withholding, not a dismissal — the
        // user's activation preference was never touched — so leaving it withheld would be the
        // very regression this round fixes, only transient instead of persisted.
        //
        // Behind a second settle, and awaited rather than fired-and-forgotten: resuming remounts
        // the panel's `Form` (`SiteWindow.inspectorContent`'s gate renders a zero-size leaf while
        // suspended), and a fresh inspector subtree mounting into an expanding column *is* #1139's
        // crash shape. Coalescing that remount with the pane rebuild above is the mirror image of
        // the dismissal case this whole method exists for, and gets the same treatment `openFile`
        // gives the Component Editor's inspector presentation: its own transaction, one settle
        // later. Callers are already in a `Task`, so the extra 300 ms delays nothing on screen —
        // the new pane is up and interactive throughout.
        if suspendingWebsitePanel {
            await AppKitConstraintStormMitigation.settle()
            setWebsiteInspectorSuspended?(false)
        }
    }

    /// Resolves a chat citation's file path to a Site Graph Explorer node and reveals it there
    /// (#314): switches the main pane to Graph and selects the node. Returns `false` — and does
    /// nothing — when the path doesn't match any node in the current snapshot, so the caller
    /// (`ChatView`'s citation click handler) can fall back to opening the file directly.
    ///
    /// The pane switch and selection happen asynchronously (a fire-and-forget
    /// `Task { await showGraph() }`) — the `Bool` this returns reflects only whether a matching
    /// node was found, not whether the navigation has finished.
    @discardableResult
    func revealCitationInGraph(_ path: String) -> Bool {
        guard let node = graphExplorer.snapshot.nodes.first(where: { $0.filePath == path }) else {
            return false
        }
        Task { [weak self] in
            guard let self, await self.showGraph() else { return }
            self.graphExplorer.revealNode(node)
        }
        return true
    }

    func openSiriReadiness() {
        guard siriReadinessModel == nil, let indexer = contentIndexerStore.indexer, let site else { return }
        siriReadinessModel = SiriReadinessModel(
            probes: SiriReadinessProbes.site(siteID: site.id, graph: contentGraph, indexer: indexer)
        )
    }

    var canOpenSiriReadiness: Bool {
        contentIndexerStore.indexer != nil && site != nil
    }

    func openIntegrationWizard() {
        guard integrationWizardModel == nil, let site else { return }
        integrationWizardModel = IntegrationWizardModel(service: integrationOps, siteID: site.id)
    }

    /// Mirrors `canOpenSiriReadiness`/`openSiriReadiness`: the enablement check reuses the exact
    /// same catalog resolution `openThemeApplyWizard` guards on, so the menu item can never be
    /// enabled for a click that silently does nothing (#1181 review).
    var canOpenThemeApplyWizard: Bool { site != nil && resolvedThemeCatalog() != nil }

    /// Presents the Apply a Theme wizard (Website ▸ Apply a Theme…, #1181), same fresh-
    /// construction-from-`site` pattern as `presentDesignInterview`.
    func openThemeApplyWizard(settings: AppSettings = .shared, bundle: Bundle = .main) {
        guard themeApplyWizardModel == nil, let site,
              let catalog = resolvedThemeCatalog(settings: settings, bundle: bundle) else { return }
        themeApplyWizardModel = ThemeApplyWizardModel(
            catalog: catalog,
            businessType: SiteBusinessType.read(sourceDirectory: site.sourceDirectory) ?? "",
            package: AnglesitePackage(url: site.packageURL)
        )
    }

    /// Best-effort load of the bundled `ThemeCatalog` — same tolerance `AssistantSessionAssembler`
    /// uses for `SetupThemeTool`, so a missing/unreadable template resolves to `nil` rather than
    /// crashing. `settings`/`bundle` mirror `TemplateRuntime.resolve(settings:bundle:)`'s own test
    /// seam (defaulting to the live app values) so tests can point at a fixture template.
    private func resolvedThemeCatalog(settings: AppSettings = .shared, bundle: Bundle = .main) -> ThemeCatalog? {
        guard let templateURL = TemplateRuntime.resolve(settings: settings, bundle: bundle).url else { return nil }
        return try? ThemeCatalog.load(templateURL: templateURL)
    }

    func openStyleGuide() {
        guard let styleGuide else { return }
        Task { await styleGuide.presentSheet() }
    }

    var canOpenCopyEdit: Bool { site != nil }

    /// Website ▸ Moderation… (#907/#370) is only meaningful once this site is a *deployed*
    /// hosted community — `communityActorURL` is set by `DeployCoordinator.persistProvisionedResources`
    /// after a successful deploy with a Group actor (Phase 2), not at creation time. Unlike
    /// Communities/Followers (always enabled once a site is focused), a personal site or an
    /// undeployed community never enables this — there's nothing to moderate yet.
    /// Since #2066 also enabled when the held-comments queue applies
    /// (`ModerationModel.canReviewComments`: a decision model is installed *and* this site has a
    /// provisioned inbox), so the queue is reachable on a personal site with an inbox — and a
    /// site with neither never gets an item that opens an always-empty pane.
    var canOpenModeration: Bool { isHostedCommunity || moderation.canReviewComments }

    /// Website ▸ Move from Mastodon… (#2671). A hosted community's actor is a group, so it has no
    /// owner's account to move to it.
    var canMoveFromMastodon: Bool { site?.isValid == true && !isHostedCommunity && mastodonMove.isConfigured }
    /// Website Settings' button for the assistant, or `nil` where there is nothing to move.
    var moveFromMastodonAction: (() -> Void)? {
        guard canMoveFromMastodon else { return nil }
        return { [mastodonMove] in mastodonMove.open() }
    }
    /// Website ▸ Keep Old Mastodon Posts… (#2693). The pages are plain files, so every kind of site
    /// can have them, wherever it publishes.
    var canKeepOldPosts: Bool { site?.isValid == true && oldPosts.isConfigured }

    /// Website ▸ Open EmDash (#2050): shown on an EmDash site, enabled once its admin URL is known.
    var showsOpenEmDash: Bool { editingSurfaces.externalContentEditor == .emdash }
    var canOpenEmDash: Bool { emdashAdminURL != nil }

    /// Opens this site's EmDash admin in the owner's browser, where writers and editors work.
    func openEmDash() {
        guard let emdashAdminURL else { return }
        NSWorkspace.shared.open(emdashAdminURL)
    }

    /// Presents the Review Copy sheet (#465). Reconstructs a `ProjectConventionsStore` from the
    /// site's `configDirectory` — the same expression `ProjectConventionsModel.init` uses for
    /// `styleGuide` at `loadAndStart` (~line 1068) — rather than reaching into that model's
    /// private store, since the store is a stateless file-backed actor keyed off the directory.
    func presentCopyEdit() {
        guard copyEditModel == nil, let site else { return }
        copyEditModel = CopyEditReportModel(
            siteID: site.id,
            sourceDirectory: site.sourceDirectory,
            conventionsStore: ProjectConventionsStore(configDirectory: site.configDirectory),
            registerUndo: { [weak self] mutation in self?.contentUndoCoordinator.register(mutation) }
        )
    }

    var canOpenSocialPlan: Bool { site != nil }

    var canOpenDesignInterview: Bool { site != nil }

    /// Website ▸ Design Settings… (#2555) needs only a focused site: the form reads the site's
    /// own `DESIGN.md` and `global.css`.
    var canOpenDesignSettings: Bool { site != nil }

    /// Presents the design settings form for the focused site.
    func presentDesignSettings() {
        guard designSettingsModel == nil, let site else { return }
        designSettingsModel = DesignSettingsModel(package: AnglesitePackage(url: site.packageURL))
    }

    /// Website ▸ Effects… (#768, formerly Animations #1007), same shape as `canOpenSocialPlan` —
    /// gated on a site window being focused, even though the gallery itself only reads the
    /// bundled template.
    var canOpenEffects: Bool { site != nil }

    /// Presents the Effects gallery sheet (Website ▸ Effects…, #768). Mirrors `presentReader()`'s
    /// naming (`present…`), but toggles a plain Bool rather than switching `mainPaneMode` — the
    /// gallery is a modal browse surface, not a main-pane mode.
    func presentEffects() {
        effectsPresented = true
    }

    /// Website ▸ Connect for CMS Mode… (#800), same shape as `canOpenEffects` — gated on a site
    /// window being focused.
    var canOpenMicropubConnect: Bool { site != nil }

    /// Presents the CMS-mode connect sheet (Website ▸ Connect for CMS Mode…, #800). Same
    /// plain-Bool pattern as `presentEffects()`.
    func presentMicropubConnect() {
        micropubConnectPresented = true
    }

    /// Presents the Social Media Plan sheet (#465), same pattern as `presentCopyEdit`.
    func presentSocialPlan() {
        guard socialPlanModel == nil, let site else { return }
        socialPlanModel = SocialPlanModel(
            siteID: site.id,
            sourceDirectory: site.sourceDirectory,
            conventionsStore: ProjectConventionsStore(configDirectory: site.configDirectory)
        )
    }

    /// Presents the Design Interview sheet (#631), same fresh-construction-from-`site` pattern as
    /// `presentCopyEdit`/`presentSocialPlan`. Builds a standalone `FoundationModelAssistant`
    /// rather than reusing the site's shared `chat` assistant — the interview is its own
    /// independent conversation, not a turn appended to the main chat's session/transcript.
    func presentDesignInterview() {
        guard designInterviewModel == nil, let site else { return }
        designInterviewModel = DesignInterviewModel(
            businessType: SiteBusinessType.read(sourceDirectory: site.sourceDirectory) ?? "",
            assistant: FoundationModelAssistant(tier: .onDevice),
            package: AnglesitePackage(url: site.packageURL),
            siteID: site.id
        )
    }

    var canOpenWebsiteSettings: Bool { site != nil }

    /// Website ▸ Website Settings… (#959): a menu shortcut into the same package `Info.plist`
    /// the navigator's Website row already opens via `applyNavigatorSelection`'s
    /// `.websiteSettings` case — slice-1 interim (spec §7,
    /// docs/superpowers/specs/2026-07-13-website-design-window-cleanup-design.md), same surface
    /// either way, not a separate one.
    func openWebsiteSettings() {
        guard let site else { return }
        let layout = SiteFileTree.layout(for: site.packageURL)
        guard let infoPlist = layout.infoPlist else { return }
        openFile(FileRef(url: infoPlist, group: .metadata, name: "Info.plist"))
    }

    var canOpenEmailSetup: Bool { site != nil }

    /// Presents the Email Setup wizard (#769), same fresh-construction pattern as
    /// `presentCopyEdit`. Prefills the domain field from `anglesite.json`'s declared hostname
    /// when the owner has already gone through Domain/Connect a Domain; leaves it blank
    /// otherwise (the wizard itself doesn't require the site to be attached to a domain yet).
    func presentEmailSetup() {
        guard emailSetupModel == nil, let site else { return }
        let config = try? DomainConfigStore(sourceDirectory: site.sourceDirectory).load()
        emailSetupModel = EmailSetupModel(
            siteID: site.id, sourceDirectory: site.sourceDirectory, configDirectory: site.configDirectory,
            domain: config?.domain?.hostname ?? "", currentProvider: config?.email?.provider)
    }

    var canOpenExperimentStats: Bool { site != nil }

    /// Presents the Experiment Results sheet (#769), same fresh-construction pattern as
    /// `presentCopyEdit`. Kicks off the live-prefill fetch (#1270 §4/§10 slice 4) right after
    /// presentation — fire-and-forget, since a no-op/failed prefill just leaves the sheet's
    /// manual-entry fields at their defaults.
    func presentExperimentStats() {
        guard experimentStatsModel == nil, let site else { return }
        let model = ExperimentStatsModel(
            siteID: site.id, sourceDirectory: site.sourceDirectory, configDirectory: site.configDirectory,
            currentRoute: preview.activeRoute ?? "/")
        experimentStatsModel = model
        Task { await model.loadLivePrefillIfAvailable() }
    }

    /// Presents the Repurpose Post sheet (#465), same pattern as `presentCopyEdit`/`presentSocialPlan`.
    func presentRepurpose(slug: String) {
        guard repurposeModel == nil, let site else { return }
        repurposeModel = RepurposeModel(
            siteID: site.id, sourceDirectory: site.sourceDirectory, slug: slug,
            conventionsStore: ProjectConventionsStore(configDirectory: site.configDirectory)
        )
    }

    /// Resolves a Navigator row id to its post's slug, then presents — mirrors `duplicate(id:)`'s
    /// id→Post resolution pattern for reaching the actor-isolated `SiteContentGraph` from the
    /// Navigator's context menu, which only carries a `NavigatorItem.id` (Task 16, #465).
    func presentRepurpose(postRowID id: String) async {
        guard let post = await contentGraph.post(id: id) else { return }
        presentRepurpose(slug: post.slug)
    }

    /// The `.failed`-state pane's Retry button — same recovery as Site ▸ Start Dev Server (#515),
    /// kept as one code path rather than two that could drift.
    func retryPreview() {
        preview.startDevServer()
    }

    /// The `.failed`-state pane's "Restart Networking" button (#812), shown only when
    /// `VmnetFailureRecovery.isRecoverable` recognizes the failure. Drops this process's cached
    /// vmnet network (`PreviewModel.resetNetworking()`) before retrying, so the retry that follows
    /// doesn't just fail against the same wedged network object.
    func restartNetworkingAndRetry() {
        Task {
            await preview.resetNetworking()
            retryPreview()
        }
    }

    func previewStateChanged(_ state: SiteRuntimeState) {
        startup.ingest(state: state)
        guard preview.canDeploy else { return }
        invisiblePublish.retryPendingIfDeployable()
    }

    func handleSiteChanged() {
        stopInvisiblePublishing()
        pageWeight.open(siteID: site?.id)
        siriReadinessModel = nil
        // Undo records are site-relative paths plus captured contents — replaying a different
        // site into this window makes every pending one meaningless, and applying one would write
        // into the new site (#675).
        contentUndoCoordinator.invalidateAll()
        stateUndoCoordinator.invalidateAll()
        // Same for waiting assistant proposals (#2318): each one targets the old site's files.
        assistantProposals.dismissAll()
        closedSurfaces.removeAll()
        // Persist any unsaved edits before dropping the old site's editor on replay (#188 reuse).
        persistEditorBufferBestEffort()
        activeEditor = nil
        // Overwrite unconditionally on teardown (save(), not flushBeforeLeaving): no conflict
        // alert can be shown on a closing window, so a conflict-gated flush would silently drop
        // the edits. Last-writer-wins, matching the .text/.plist teardown above.
        if let model = inspectorContext?.model { Task { await model.save() } }
        // Mirrors the `inspectorContext` flush above — `saveAll()` no-ops per-field when clean, so
        // this is safe to fire unconditionally (fix round 1, Important 2: this used to drop a
        // dirty title/lang edit silently on a site swap).
        if let websiteInspector { Task { await websiteInspector.saveAll() } }
        inspectorContext = nil
        collectionInspection = nil
        componentEditor = nil
        websiteInspector = nil
        mainPaneMode = .preview
        // Re-create immediately, in this same synchronous transaction, whenever the website
        // inspector is presented right now (fix round 4, Criticals 1 and 2). This handler runs on
        // `SiteWindow`'s `.onChange(of: model.site?.id)`, which covers BOTH the initial nil →
        // loaded transition and a later site swap, and `websiteInspectorPresented` is already
        // mirrored by `SiteWindow`'s `initial: true` handlers before the site resolves. So this is
        // the guaranteed creation path for every activation that no toggle press covers:
        //   - scene restoration with `activeInspector` persisted as `.website` (the panel is the
        //     first thing built for the restored window; no toggle ever fires),
        //   - ⌥⌘J pressed while the window still shows "Loading site…" (the toggle's own
        //     `ensureWebsiteInspectorLoaded()` no-ops with no site, but the activation still
        //     flips),
        //   - a site swap while the panel is up (the teardown three lines above would otherwise
        //     leave it presented with nothing to render).
        // Leaving it nil in any of those cases rendered the panel permanently blank.
        if websiteInspectorPresented { ensureWebsiteInspectorLoaded() }
    }

    func close(suddenTerminationLease: SuddenTerminationController.Lease? = nil) {
        // A waiting "Couldn't save" choice can't be shown any more: answer Keep Editing, so the
        // navigation that asked doesn't wait forever.
        resolveFailedSaveLeave(discard: false)
        stopInvisiblePublishing()
        isClosed = true
        mastodonMove.stop()
        // Unlike a publish (below), a draft is no use to an owner who can't see its link.
        shareDraft.stop()
        oldPosts.stop()
        followers.stopPendingPolling()
        sync.stop()
        preview.close()
        startup.stop()
        // Note: an in-flight Deploy/Backup/Audit is intentionally NOT cancelled or cleaned up
        // here. The operation's Task retains its model through the async call, so it runs to a
        // real terminal phase after the window closes — and its completion hooks (wired in init,
        // capturing nothing from self) still post the notification and clear the Dock token then
        // (#526). An eager Dock clear here would be wrong: the still-running deploy's next
        // milestone would simply re-add it.
        // Unregister the annotation provider from the shared registry so
        // `ElementEntityQuery` stops resolving stale entity ids for a window that's no
        // longer on screen.
        if let provider = annotationProvider {
            PreviewAnnotationProviderRegistry.shared.unregister(siteID: provider.siteID)
            annotationProvider = nil
        }
        // #1959: this window's runtime is going away with it — a later push of this site (a Siri
        // backup, say) must refuse rather than scan through a closed runtime. But per the
        // invariant documented just above for Deploy/Backup/Audit generally, an in-flight
        // Backup/Publish that was already running when this window closed must still reach its
        // own gate check through this (about-to-suspend) runtime rather than being stranded with
        // a misleading refusal — so the unregister waits for both to reach a terminal phase
        // first. `generation` (captured at registration) keeps this deferred unregister from
        // clobbering a fresher registration if the site is reopened before it fires (PR #1981
        // review).
        if let site, let generation = sourcePublishGateGeneration {
            let siteID = site.id
            Task { [backup, publish] in
                await backup.awaitCompletion()
                await publish.awaitCompletion()
                SourcePublishGateRegistry.shared.unregister(siteID: siteID, generation: generation)
            }
        }
        sourcePublishGateGeneration = nil
        stopAnsweringRequests()
        chat = nil
        styleGuide = nil
        copyEditModel = nil
        socialPlanModel = nil
        repurposeModel = nil
        emailSetupModel = nil
        // Closing the window drops a command that was waiting for a sheet.
        questionWaitingForSheet = nil
        experimentStatsModel = nil
        navigator?.stop()
        navigator = nil
        graphExplorer.stop()
        // Window closing: persist unsaved edits unconditionally (consistent with
        // auto-save-on-leave). No conflict dialog is possible during teardown, so we don't gate
        // on a flush return value — just write the buffer best-effort, off the main actor.
        let editorSaveTask = persistEditorBufferBestEffort()
        activeEditor = nil
        // Overwrite unconditionally on teardown (save(), not flushBeforeLeaving): no conflict
        // alert can be shown on a closing window, so a conflict-gated flush would silently drop
        // the edits. Last-writer-wins, matching the .text/.plist teardown above.
        let inspectorWasDirty = inspectorContext?.model.isDirty == true
        let inspectorSaveTask = (inspectorContext?.model).map { model in
            Task { await model.save() }
        }
        // Mirrors the `inspectorContext` flush immediately above — fix round 1, Important 2: this
        // used to drop a dirty website-inspector title/lang edit silently on window close, three
        // lines below the sibling teardown that already flushed `inspectorContext`.
        let websiteInspectorWasDirty = websiteInspector?.isDirty == true
        let websiteInspectorSaveTask = websiteInspector.map { inspector in
            Task { await inspector.saveAll() }
        }
        inspectorContext = nil
        collectionInspection = nil
        componentEditor = nil
        websiteInspector = nil
        let closeTerminationLease = suddenTerminationLease
            ?? ((editorSaveTask != nil || inspectorWasDirty || websiteInspectorWasDirty)
                ? SuddenTerminationController.shared.acquire() : nil)
        #if ANGLESITE_MAS
        let closingScopedURL = grantController.release()
        #endif
        let closingSource = site?.sourceDirectory
        Task { @MainActor in
            await editorSaveTask?.value
            _ = await inspectorSaveTask?.value
            _ = await websiteInspectorSaveTask?.value
            // A save made just before closing may still be on its way into the site's history, which
            // needs the access released below. Its commit keeps the app alive itself.
            if let closingSource { await SettingsCommitter.settled(in: closingSource) }
            #if ANGLESITE_MAS
            closingScopedURL?.stopAccessingSecurityScopedResource()
            #endif
            closeTerminationLease?.release()
        }
    }

    /// Flush the open editor before leaving it: auto-saves a dirty buffer, but returns false (and the
    /// model raises its conflict alert) when the file changed externally — so the caller aborts the
    /// switch instead of clobbering the other tool's edit. Safe to call when not editing. Async
    /// because the save/check IO runs off the main actor.
    // MARK: - Site operations (shared by the toolbar and the Site menu, #511)

    /// Deploy, Backup, and Audit are mutually exclusive: each is unavailable while any of the
    /// three runs (matches the long-standing toolbar behavior).
    private var siteOperationRunning: Bool {
        deploy.isRunning || backup.isRunning || audit.isRunning
    }

    var canRunDeploy: Bool { site?.isValid == true && !siteOperationRunning && preview.canDeploy && publishRefusal == nil }
    var canRunBackup: Bool { site?.isValid == true && !siteOperationRunning }
    var canRunAudit: Bool { site?.isValid == true && !siteOperationRunning && preview.canDeploy }
    /// Whether the last audit's results include the weight finding for the page in the preview, so
    /// the page-weight chip can open them instead of running another audit (#2170). The whole
    /// finding has to match: its detail holds the size, and results with an older size would
    /// contradict the chip.
    var auditHasPageWeightFinding: Bool {
        guard case .succeeded(let report, _) = audit.phase, let finding = pageWeight.page?.finding else { return false }
        return report.findings.contains(finding)
    }
    var canRunHarden: Bool { site?.isValid == true && !harden.isRunning }
    /// QR codes need an open, valid site; the sheet itself explains when it isn't published yet.
    var canMakeQRCode: Bool { site?.isValid == true && qrCodes.canOpen }

    /// Page ▸ QR Code for This Page… (#2556): a code for the page shown in the preview.
    func openQRCodeForCurrentPage() {
        qrCodes.open(route: preview.activeRoute ?? "/")
    }

    /// Website ▸ QR Codes… (#2556): the site's saved codes.
    func openQRCodes() {
        qrCodes.open(route: nil)
    }
    var canRunAISearch: Bool { site?.isValid == true && !aiSearch.isRunning }
    var canRunDomainConfigAudit: Bool { site?.isValid == true && !domainConfigAudit.isRunning }
    var canRunAgentReadiness: Bool { site?.isValid == true && !agentReadiness.isRunning }
    var canRunOnionRouting: Bool { site?.isValid == true && !onionRouting.isRunning }
    /// Always enabled while a valid site is open and no pass is already running — mirrors
    /// `canRunAgentReadiness`'s shape. Whether a live preview URL actually exists is checked
    /// inside `runSafariVerification()`/`SafariVerificationModel.run(previewURL:)`, which
    /// surfaces a clear failure in the sheet rather than disabling the menu item outright.
    var canRunSafariVerification: Bool { site?.isValid == true && !safariVerification.isRunning }
    var canRecheckHealth: Bool { site != nil }
    var canOpenDomain: Bool { site != nil && !domain.isRunning }
    var canOpenIntegrationWizard: Bool { site != nil }
    var canOpenPreviewInBrowser: Bool { preview.readyURL != nil }
    var canShowGraph: Bool { site != nil }
    /// Whether "Keep a Copy on Cloudflare" or "Publish to GitHub" can start (#1266).
    var canKeepCopy: Bool { site?.isValid == true && !publish.isRunning }

    /// Publish Site. While publishing is paused after going back to an earlier version, and the
    /// site's files hold newer work, it asks the same question as Resume Publishing first, so one
    /// click can't replace the version the owner went back to (#2486).
    func deploySite() {
        guard let site, canRunDeploy else { return }
        guard isPublishingPaused else {
            startPublish()
            return
        }
        guard !resumeInFlight, resumeQuestion == nil else { return }
        resumeInFlight = true
        Task {
            defer { resumeInFlight = false }
            // Read again rather than trust the flag: this decides whether to publish over a version.
            if await refreshLiveVersion(), let question = await newerWorkQuestion(for: site, publishesSite: true) {
                ask(question)
            } else {
                startPublish()
            }
        }
    }

    /// Whether a sheet is showing on this window. Set by `WindowSheetBridge`.
    @ObservationIgnored var isSheetShowing: () -> Bool = { false }

    /// A question that a sheet was in the way of. ``sheetDidClose()`` decides again from scratch,
    /// since the site may have changed meanwhile.
    private var questionWaitingForSheet: ResumeQuestion?

    /// Shows `question`, or, when a sheet is showing, waits for it to close: an alert set
    /// underneath a sheet may never appear, and would then block both commands that ask it.
    private func ask(_ question: ResumeQuestion) {
        if isSheetShowing() {
            questionWaitingForSheet = question
        } else {
            resumeQuestion = question
        }
    }

    /// Carries on with the command whose question was waiting for a sheet to close.
    func sheetDidClose() {
        guard let waiting = questionWaitingForSheet else { return }
        questionWaitingForSheet = nil
        if waiting.publishesSite { deploySite() } else { resumePublishing() }
    }

    /// Why an A/B test's publish can't run now, in owner terms, or `nil` when it can. The test's
    /// sheet stays open until its publish ends, so anything that would stop to ask is refused.
    func experimentPublishUnavailableReason(sourceDirectory: URL) -> String? {
        // `deploySite()`'s own `canRunDeploy` guard first — it returns silently, which would strand
        // the sheet on "Starting your test…" — then `DeployModel`'s token/license/in-flight
        // preconditions, whose sheets can't present over this one anyway (#1518 review, I5).
        guard canRunDeploy else {
            return "Your site isn't ready to publish yet. Wait for the preview to finish starting (or for the current task to end), then start your test."
        }
        guard !publishSiteMayAskFirst else {
            return "Your site is showing an earlier version. Close this and choose Publish Site to publish your latest changes, then start your test."
        }
        return deploy.deployUnavailableReason(siteDirectory: sourceDirectory)
    }

    /// True from Publish Site until `deploy` takes over, while the page list is read. A site check
    /// from outside the window must not start in between (#2616).
    @ObservationIgnored private var isStartingPublish = false

    /// Build, scan, and `cf deploy` — the container control is resolved by `DeployModel`
    /// itself, via the provider below, at the moment the deploy actually runs (#823).
    private func startPublish() {
        guard let site, canRunDeploy else { return }
        isStartingPublish = true
        Task { @MainActor in
            defer { isStartingPublish = false }
            // Posts are routed too (#584) — a vanished post's URL must trip the same
            // orphaned-route scan as a vanished page's, not vanish silently from the snapshot.
            let pageRoutes = await contentGraph.pages(for: site.id).map(\.route)
            let postRoutes = await contentGraph.posts(for: site.id).compactMap(postAddress(for:))
            let currentRoutes = pageRoutes + postRoutes
            deploy.deploy(
                siteID: site.id, siteDirectory: site.sourceDirectory,
                configDirectory: site.configDirectory, currentRoutes: currentRoutes,
                containerControlProvider: { [preview] in await preview.activeContainerControl() },
                siteName: site.name)
        }
    }

    func backupSite() {
        guard let site, canRunBackup else { return }
        backup.backup(siteID: site.id, siteDirectory: site.sourceDirectory)
    }

    func auditSite() {
        guard let site, canRunAudit else { return }
        audit.audit(
            siteID: site.id, siteDirectory: site.sourceDirectory,
            containerControlProvider: { [preview] in await preview.activeContainerControl() })
    }

    /// Resolves the current live preview URL (including any active page route and ESI preview
    /// mode) and starts one `SafariVerificationModel` pass. `preview.displayURL` is `nil` until
    /// the dev server reaches `.ready` — `SafariVerificationModel.run(previewURL:)` reports that
    /// as a clear failure rather than this method silently no-op'ing.
    func runSafariVerification() {
        guard canRunSafariVerification else { return }
        safariVerification.run(previewURL: preview.displayURL)
    }

    func recheckHealth() {
        guard let site else { return }
        health.recheck(siteID: site.id, siteDirectory: site.sourceDirectory)
    }

    /// Resolves this site's GitHub origin via the injected `gitRunner`, sharing
    /// `GitRemoteResolver.origin(in:runner:)` with `PlistEditorModel.currentRemoteRepo()` — see
    /// that type's doc comment for why `PublishModel`'s `RepoBootstrap`-based resolution stays
    /// separate. `nil` for no remote, a non-GitHub remote, or a failed git call.
    private func currentGitHubRemote() async -> RemoteRepo? {
        guard let site else { return nil }
        return await GitRemoteResolver.origin(in: site.sourceDirectory, runner: gitRunner)
    }

    /// Kicks off a `securityReports` check and returns the settling `Task` so callers (and
    /// tests) can await completion; production callers other than tests discard it. Called from
    /// `loadAndStart()` on every site open (not awaited there, so it never delays open) and from
    /// the badge popover / Settings-tab "Check for reports" action — one code path, many triggers.
    @discardableResult
    func recheckSecurityReports() -> Task<Void, Never> {
        Task { [weak self] in
            guard let self else { return }
            let repo = await self.currentGitHubRemote()
            let token = (try? self.githubToken()) ?? nil
            await self.securityReports.recheck(repo: repo, token: token).value
        }
    }

    /// Writes `offers` into the site's `package.json` for `presentDependencyFixSheet(_:)`'s
    /// single-offer sheet (#975). `loadAndStart()`'s package updates go through
    /// `ExistingSiteMigration.run` instead. A write that fails leaves the site as it was, and the
    /// action isn't treated as an update.
    private func applyDependencySyncOffers(_ offers: DependencySyncOffers, sourceDirectory: URL, configDirectory: URL) {
        guard (try? DependencySyncApplier.apply(
            offers, sourceDirectory: sourceDirectory, configDirectory: configDirectory,
            runningAppVersion: runningAppVersion())) != nil else { return }
        preview.isUpdatingDependencies = true
    }

    /// Presents the `security.txt` Adopt/Preserve sheet (#745) and suspends until the owner
    /// answers — the one migration decision still put to the owner, asked through
    /// `ExistingSiteMigration.run`'s `securityTxtDecision` seam so the windowed and headless
    /// paths share the rest of the migration verbatim (#1962).
    private func askSecurityTxtDecision() async -> SecurityTxtMigrationApplier.Decision {
        await withCheckedContinuation { (continuation: CheckedContinuation<SecurityTxtMigrationApplier.Decision, Never>) in
            securityTxtMigrationModel = SecurityTxtMigrationModel { [weak self] decision in
                self?.securityTxtMigrationModel = nil
                continuation.resume(returning: decision)
            }
        }
    }

    /// The site-update banner's dismiss control (#1962).
    func dismissSiteUpdateNotice() {
        siteUpdateNotice = nil
    }

    /// Opens the dependency-update sheet pre-scoped to a single package bump — the Security
    /// Reports tab's "Update available" action (#975) for a Dependabot alert
    /// `DependencySync.fixOffer` already matched against the bundled template. Reuses the same
    /// apply path as the automatic offer sheet, just for one offer instead of the full set.
    func presentDependencyFixSheet(_ offer: DependencyUpdateOffer) {
        guard let site else { return }
        let offers = DependencySyncOffers(updates: [offer])
        dependencyUpdateModel = DependencyUpdateModel(offers: offers) { [weak self] accepted in
            guard let self else { return }
            if accepted {
                self.applyDependencySyncOffers(offers, sourceDirectory: site.sourceDirectory, configDirectory: site.configDirectory)
            }
            self.dependencyUpdateModel = nil
        }
    }

    /// The Info.plist `FileRef` that `.websiteSettings` navigator selection and
    /// `openWebsiteSettings(landOn:)` both open — the same file the slice-1 interim note above
    /// describes. `nil` when there's no open site or the package layout can't locate Info.plist.
    private func websiteSettingsFileRef() -> FileRef? {
        guard let site else { return nil }
        let layout = SiteFileTree.layout(for: site.packageURL)
        guard let infoPlist = layout.infoPlist else { return nil }
        return FileRef(url: infoPlist, group: .metadata, name: "Info.plist")
    }

    /// Opens Website Settings landed on `tab` — the security-reports toolbar badge's "View all in
    /// Security Reports" button (#975 follow-up) calls this so the popover's summary has a route
    /// into the tab that's the actual triage surface. If the settings editor is already open,
    /// the request lands directly on its live `PlistEditorModel`; otherwise it's stashed in
    /// `pendingWebsiteSettingsTab` for `openFile`'s async model-construction `Task` to consume.
    func openWebsiteSettings(landOn tab: SettingsTab) {
        guard let file = websiteSettingsFileRef() else { return }
        if case .plist(let plistEditorModel) = activeEditor, activeEditorFile?.id == file.id {
            plistEditorModel.requestedTab = tab
        } else {
            pendingWebsiteSettingsTab = tab
        }
        openFile(file)
    }

    func openPreviewInBrowser() {
        guard let url = preview.readyURL else { return }
        NSWorkspace.shared.open(url)
    }

    // MARK: - Dev-server commands (Site menu, #515)

    /// Thin pass-throughs so `WebsiteCommands` reads one focused model, like every other Site
    /// item. Enablement rules live in `DevServerControls` (AnglesiteCore, CI-tested); the state
    /// plumbing lives in `PreviewModel`.
    var canStartDevServer: Bool { preview.canStartDevServer }
    var canStopDevServer: Bool { preview.canStopDevServer }
    var canRestartDevServer: Bool { preview.canRestartDevServer }

    func startDevServer() { preview.startDevServer() }
    func stopDevServer() { preview.stopDevServer() }
    func restartDevServer() { preview.restartDevServer() }

    // MARK: - File-menu targets (#513)

    var canRevealInFinder: Bool {
        activeEditorFile != nil || inspectorContext != nil || site != nil
    }

    /// File ▸ Reveal in Finder: the most specific focused surface wins — the open editor's file,
    /// else the inspected page's source file, else the site's `Source/` directory (the package
    /// itself is opaque in Finder, so revealing its contents is the useful target).
    func revealInFinder() {
        if let file = activeEditorFile {
            NSWorkspace.shared.activateFileViewerSelecting([file.url])
        } else if let model = inspectorContext?.model {
            NSWorkspace.shared.activateFileViewerSelecting([model.file.url])
        } else if let site {
            NSWorkspace.shared.activateFileViewerSelecting([site.sourceDirectory])
        }
    }

    /// The window's Quick Look responder-chain seam (#1617) — set once by
    /// `QuickLookPreviewHost.makeNSViewController` when the invisible host view is created, mirroring
    /// `windowUndoManager`'s externally-supplied-`weak var` pattern. `weak` so a torn-down view
    /// controller doesn't stay pinned alive through this model.
    weak var quickLookController: QuickLookPreviewController?

    var canShareSite: Bool { site != nil }

    /// File ▸ Share…: shows (or hides, if already showing) an in-app Quick Look preview of the
    /// site's `.anglesite` package, scoped down from the menu-bar spec's full Share vision per the
    /// WYSIWYG design doc §5 — no `NSSharingServicePicker`, no package export.
    func shareSite() {
        quickLookController?.packageURL = site?.packageURL
        quickLookController?.togglePanel()
    }

    var canRenameNavigatorItem: Bool {
        guard let navigator, let selection = navigator.selection else { return false }
        return navigator.canRename(selection)
    }

    /// File ▸ Rename…: begins the navigator's inline-edit flow for the selected item (same path as
    /// its context menu). Site display-name rename stays in the launcher's context menu.
    func renameNavigatorItem() {
        guard let navigator, let selection = navigator.selection, navigator.canRename(selection) else { return }
        navigator.beginEditing(selection)
    }

    /// True when the main-pane editor or the inspector holds unsaved edits — drives File ▸ Save /
    /// Revert to Saved enablement (#509). The `.plist` editor hosts several independent settings-pane
    /// dirty flags (Website, Analytics, Redirects, …); `PlistEditorModel.hasAnyUnsavedEdits` (#741)
    /// aggregates all of them, matching `PlistEditorModel.flushBeforeLeaving()` (PR #532 review).
    var hasUnsavedEdits: Bool {
        let editorDirty = switch activeEditor {
        case .text(let model): model.isDirty
        case .plist(let model): model.hasAnyUnsavedEdits
        case nil: false
        }
        return editorDirty || (inspectorContext?.model.isDirty ?? false) || (websiteInspector?.isDirty ?? false)
    }

    /// True while any save/revert IO is in flight on either editing surface. File ▸ Save / Revert
    /// disable during it: none of the editor models guard `load()` against a concurrent in-flight
    /// `save()`, so a revert racing a slow save could desync the buffer from disk (PR #532 review).
    var editCommandInFlight: Bool { menuEditCommandRunning || isSavingAnyEdit }

    /// Serializes File ▸ Save / Revert themselves (the per-model `isSaving` flags only cover each
    /// model's own write).
    private var menuEditCommandRunning = false

    /// True while `saveAllEdits()` runs. Unlike `menuEditCommandRunning`, a revert doesn't set it,
    /// so Revert to Saved never reads as "Saving…".
    private var isSavingAllEdits = false

    /// Whether the owner's work is saved, for the toolbar's save status (#2289). Separate from
    /// ``publishStatus``, which describes the live site.
    var saveStatus: SaveStatus {
        SaveStatus(
            hasUnsavedEdits: hasUnsavedEdits,
            isSaving: isSavingAnyEdit,
            failure: saveFailure)
    }

    /// True while any editing surface writes, from File ▸ Save or from an autosave when the
    /// owner leaves an editor.
    private var isSavingAnyEdit: Bool {
        if isSavingAllEdits { return true }
        switch activeEditor {
        case .text(let model): if model.isSaving { return true }
        case .plist(let model): if model.isAnySaving { return true }
        case nil: break
        }
        if inspectorContext?.model.isSaving == true { return true }
        return (websiteInspector?.isSavingTitle ?? false) || (websiteInspector?.isSavingLang ?? false)
    }

    /// The text behind a save that failed and left its edits unsaved, or `nil`, for the save
    /// status's Details disclosure: the technical detail (#2292) when there is one, else the owner
    /// summary. Each editing surface keeps its own failure; this reads the first one while that
    /// surface still holds edits.
    ///
    /// It reads only the surfaces open now. A failure on a surface that was replaced (a site
    /// replay, or a teardown that saves directly) is gone with it. The settings panes show their
    /// own save errors beside their fields and are not read here.
    private var saveFailure: String? {
        if case .text(let model) = activeEditor, model.isDirty, let error = model.saveError {
            return model.saveErrorDetail ?? error
        }
        if let model = inspectorContext?.model, model.isDirty, let error = model.saveError {
            return model.saveErrorDetail ?? error
        }
        if let websiteInspector, websiteInspector.isDirty { return websiteInspector.saveError }
        return nil
    }

    /// The "Couldn't save" choice shown when the owner leaves an editor whose save failed (#2289):
    /// Keep Editing stays, Discard Changes re-reads the file and goes on. `SiteWindow` presents it
    /// as an alert. `nil` when no choice is waiting.
    private(set) var failedSaveLeavePrompt: FailedSaveLeavePrompt?

    struct FailedSaveLeavePrompt: Identifiable {
        let id = UUID()
        /// The failed save's message, for the alert.
        let message: String
        fileprivate let continuation: CheckedContinuation<Bool, Never>
    }

    /// Asks the owner whether to discard edits that couldn't be saved. Returns `true` for Discard
    /// Changes. A prompt already waiting answers Keep Editing first, so no caller waits forever.
    private func confirmDiscardAfterFailedSave(_ message: String) async -> Bool {
        resolveFailedSaveLeave(discard: false)
        return await withCheckedContinuation { continuation in
            failedSaveLeavePrompt = FailedSaveLeavePrompt(message: message, continuation: continuation)
        }
    }

    /// Answers ``failedSaveLeavePrompt``. A no-op when nothing is waiting.
    func resolveFailedSaveLeave(discard: Bool) {
        guard let prompt = failedSaveLeavePrompt else { return }
        failedSaveLeavePrompt = nil
        prompt.continuation.resume(returning: discard)
    }

    /// File ▸ Save. Writes every dirty editing surface: a page's content (main-pane editor) and its
    /// metadata (inspector) are one document to the user, so Save covers both. Each model's `save()`
    /// no-ops when clean; the plist editor's settings-pane facets save via `saveAllDirty()` (#741).
    func saveAllEdits() async {
        guard !menuEditCommandRunning else { return }
        menuEditCommandRunning = true
        isSavingAllEdits = true
        defer {
            menuEditCommandRunning = false
            isSavingAllEdits = false
        }
        switch activeEditor {
        case .text(let model):
            await model.save()
        case .plist(let model):
            await model.saveAllDirty()
        case nil: break
        }
        if let model = inspectorContext?.model {
            let wasDirty = model.isDirty
            let saved = await model.save()
            // A dirty inspector save (`GenericPageInspectorModel`/`PageMetadataModel`/
            // `TypedEntryEditorModel`) commits straight to host `Source/` HEAD, the same way
            // `NativeContentOperations` does for create/duplicate/delete — but unlike those, it
            // never routed through `refreshAfterContentMutation()`, so a running container's guest
            // clone fell behind. `InProcessEditPersistence.importBundle` is fast-forward-only, so
            // the next in-preview block-canvas edit's exported commit no longer had HEAD as its parent
            // and was silently refused — the preview still showed the change, but nothing landed
            // in Source/ (#1851). Catching the guest up here closes that gap the same way the
            // content-mutation paths already do.
            if wasDirty && saved { await preview.syncContentFromHost() }
        }
        // The website inspector (#714 v2 slice 1) is a third dirty-able editing surface `hasUnsavedEdits`
        // already counts — `saveAll()` no-ops per-field when clean, matching the other two above.
        if let websiteInspector { await websiteInspector.saveAll() }
    }

    /// File ▸ Revert to Saved: present the confirmation alert (no-op when nothing is dirty, so a
    /// stale-enabled menu item can't surface a pointless prompt).
    func requestRevertToSaved() {
        guard hasUnsavedEdits, !editCommandInFlight else { return }
        revertConfirmationPresented = true
    }

    /// Discard unsaved edits by re-reading each dirty surface from disk. Uses `load()` — not
    /// `reloadFromDisk()`, which is conflict-flow-specific and no-ops without a pending conflict.
    /// `load()` re-reads every settings-pane facet, so `hasAnyUnsavedEdits` (#741) fully reverts.
    func confirmRevertToSaved() async {
        guard !menuEditCommandRunning else { return }
        menuEditCommandRunning = true
        defer { menuEditCommandRunning = false }
        switch activeEditor {
        case .text(let model) where model.isDirty: await model.load()
        case .plist(let model) where model.hasAnyUnsavedEdits: await model.load()
        default: break
        }
        if let model = inspectorContext?.model, model.isDirty { await model.load() }
        // Mirrors the two branches above: reverting the website inspector means re-reading its
        // fields from disk, discarding the in-memory title/lang edit.
        if let websiteInspector, websiteInspector.isDirty { await websiteInspector.load() }
    }

    func leaveCurrentEditor() async -> Bool {
        guard case .editor = mainPaneMode else { return true }
        switch activeEditor {
        case .text(let model):
            if await model.flushBeforeLeaving() { return true }
            // A conflict raises its own alert. A failed save would otherwise veto every
            // navigation with no word why, so ask (#2289).
            guard model.conflictDiskContents == nil, let error = model.saveError,
                  await confirmDiscardAfterFailedSave(error) else { return false }
            await model.load()
            return true
        case .plist(let model):
            guard await model.flushBeforeLeaving() else { return false }
            return await model.finishTitleRenameBeforeLeaving { title in await saveWebsiteTitle(title) }
        case nil:
            return true
        }
    }

    /// Flush the inspector's editor before changing selection or tearing down — autosaves a dirty
    /// buffer, returns false (and the model raises its conflict alert) on an external conflict so the
    /// caller aborts the switch. Safe when no inspector is active.
    ///
    /// This is the everyday auto-save-on-leave path (fires on nearly every Navigator selection
    /// change), so it needs the same post-commit guest sync as `saveAllEdits()` — see that
    /// method's comment (#1851) for why a dirty inspector save left unsynced silently breaks the
    /// next in-preview block-canvas edit.
    func leaveCurrentInspector() async -> Bool {
        guard let model = inspectorContext?.model else { return true }
        let wasDirty = model.isDirty
        let flushed = await model.flushBeforeLeaving()
        if wasDirty && flushed { await preview.syncContentFromHost() }
        if flushed { return true }
        // Same as `leaveCurrentEditor()`: a failed save asks instead of silently vetoing (#2289).
        guard model.conflictDiskContents == nil, let error = model.saveError,
              await confirmDiscardAfterFailedSave(error) else { return false }
        await model.load()
        return true
    }

    /// Best-effort off-main save of the open editor's buffer when the editor is torn down (window
    /// close or site replay), where no conflict dialog can be shown. Consistent with the
    /// auto-save-on-leave model; last-writer-wins on the rare teardown-time external conflict.
    /// The `.plist` editor flushes every dirty settings-pane facet via `saveAllDirty()` (#741) — a
    /// prior version only ever persisted the Website entries here, silently dropping unsaved
    /// Analytics/Redirects edits on window close.
    @discardableResult
    private func persistEditorBufferBestEffort() -> Task<Void, Never>? {
        switch activeEditor {
        case .text(let model) where model.isDirty:
            let url = model.file.url
            let contents = model.text
            return Task.detached(priority: .userInitiated) {
                do {
                    _ = try FileDocumentIO.save(contents, to: url)
                    await model.commitSavedFile().value
                } catch {
                    // No owner surface is left at teardown, so the Debug pane is the only record
                    // that these edits were not written (#2292 review: logs are sacred).
                    await LogCenter.shared.append(
                        source: "editor", stream: .stderr,
                        text: "couldn't save \(url.lastPathComponent) when its editor closed; the unsaved edits were not written: \(error.localizedDescription)") // owner-error-text: not shown (Debug pane)
                }
            }
        case .plist(let model):
            guard model.hasAnyUnsavedEdits else { return nil }
            return Task { await model.saveAllDirty() }
        case .text, nil:
            return nil
        }
    }

    // MARK: - Lifecycle

    /// React to registry changes for this window's site (#188, #266). Subscribes to the store's
    /// broadcast only after `site` is resolved. On the first snapshot that no longer contains this
    /// site's id — an explicit `remove(id:)` from the launcher, or a `refresh()` that prunes a stale
    /// entry — dismisses the window: `dismissWindow()` triggers `onDisappear`, which stops the
    /// dev-server/MCP subprocess and releases the MAS security-scoped grant, so no teardown is
    /// duplicated here. Otherwise, if the entry's `name` changed (a rename via `setDisplayName`),
    /// refresh the local `@State site` so `.navigationTitle` and the drawer headings update live.
    /// The `for await` loop is cancelled when the window tears down or `site` changes, which
    /// terminates the stream and prunes the store-side continuation.
    func observeStoreChanges() async {
        guard let resolvedID = site?.id else { return }
        for await snapshot in SiteStore.shared.changeStream() {
            guard let entry = snapshot.first(where: { $0.id == resolvedID }) else {
                dismissSiteWindow?()
                return
            }
            if entry.name != site?.name {
                site?.name = entry.name
            }
        }
    }

    /// Apply (and clear) any pending `PreviewSiteIntent`, `OpenPageIntent` or `OpenPostIntent`
    /// navigation for `siteID`: show the page the way a sidebar click does, so that it also comes
    /// forward when the window shows an editor (#2758), or reset the preview to the site root.
    /// Called from `loadAndStart` (cold-open, where `.onChange` won't fire for the value set before
    /// the window observed it) and from `.onChange(of: router.pendingNavigation)` (an already-open window) — the dual cold/warm
    /// handling `SitesLauncherView` uses for `newSiteRequested`. `consumeNavigation` is keyed by
    /// siteID, so other sites' windows observing the same dict no-op here.
    @MainActor
    func applyPendingNavigation(for siteID: String) {
        switch router.consumeNavigation(for: siteID) {
        case .some(.some(let route)): showBlockedFindingPage(BlockedFindingTarget(page: route, reveal: nil))
        case .some(.none): preview.clearRoute()
        case .none: break
        }
    }

    /// Apply (and clear) any pending `StartDesignInterviewIntent` request for `siteID`: presents
    /// the design-interview sheet if it isn't already up. Same dual cold/warm calling convention
    /// as `applyPendingNavigation` — called from `loadAndStart` (cold-open) and from
    /// `.onChange(of: router.pendingDesignInterview)` (an already-open window).
    @MainActor
    func applyPendingDesignInterviewRequest(for siteID: String) {
        guard router.consumeDesignInterviewRequest(for: siteID) else { return }
        presentDesignInterview()
    }

    /// Apply (and clear) a pending blocked-publish request for `siteID` (#2288): the owner clicked
    /// the notification for a publish the safety check stopped, so show the findings. Same
    /// cold/warm calling convention as `applyPendingDesignInterviewRequest`. A window opened
    /// fresh has no blocked outcome in memory, so there the findings come from the site's
    /// settings, where every block is recorded until a later publish succeeds (#2490).
    ///
    /// - Returns: The task that reads the stored findings on that cold path, so a caller (a test)
    ///   can wait for it; `nil` when the findings were in memory or there was no request.
    @MainActor
    @discardableResult
    func applyPendingBlockedPublishRequest(for siteID: String) -> Task<Void, Never>? {
        guard router.consumeBlockedPublishDetailsRequest(for: siteID) else { return nil }
        // Deploy only: it is the one operation that posts a blocked notice with
        // `opensBlockedDetails` (`CompletionNoticeBuilder.deploy`). If Publish to GitHub or Backup
        // start to post one, route it to that model's `blockedPresented` here.
        if deploy.hasBlockedDetails {
            deploy.presentBlocked()
        } else if let site, site.id == siteID {
            let configDirectory = site.configDirectory
            return Task { [deploy] in await deploy.presentBlocked(configDirectory: configDirectory) }
        }
        return nil
    }

    /// Route a navigator selection: pages/posts switch to preview and navigate; files open the editor.
    /// Async — leaving the current editor flushes it to disk off the main actor first, and aborts the
    /// switch if an external conflict needs resolving.
    @MainActor
    @discardableResult
    func applyNavigatorSelection(_ id: String?) -> Task<Void, Never>? {
        guard let id, let target = navigator?.target(for: id) else { return nil }
        switch target {
        case .route(let route):
            // Returned (and kept as the latest) so "Show the Page" can wait until this navigation is
            // final (#2328 review).
            let task = Task {
                // Captured before any `await` below, so a faster subsequent selection changing
                // `navigator.selection` in the meantime can't be mistaken for this task's own
                // request — same reasoning as the `.directory` branch below (#714 final review,
                // Important 3 follow-up).
                let requestedID = id
                guard await leaveCurrentEditor(), await leaveCurrentInspector() else { return }
                let context = await makeInspectorContext(forNavigatorID: id)
                // `makeInspectorContext` awaits real work, a suspension point a faster subsequent
                // selection (e.g. a `.directory` pick) can land in during. That branch's own guard
                // stops IT from clobbering a newer selection, but this branch's unconditional
                // `collectionInspection = nil` was the unguarded mirror image: `.route` outranks
                // nothing, but its stale `nil` would still wipe out a newer `.directory`
                // selection's just-assigned `collectionInspection` once this task resumed. Bail
                // unless this is still the live selection (same `navigator?.selection` liveness
                // check as `.directory`), and skip the related-pages load below too — a stale
                // selection shouldn't populate that either.
                guard navigator?.selection == requestedID else { return }
                // One synchronous transaction — every flip below lands together, AFTER the awaits
                // above, so `inspectorSelection` never passes through a transient nil between the
                // old context and this one. `activeEditor`/`mainPaneMode` used to flip to Preview
                // *before* awaiting `makeInspectorContext`, which (with a component inspector
                // showing in editor mode) opened exactly that nil window: `inspectorSelection`
                // reads nil while the old `.component` context is gone and the new page context
                // hasn't landed yet, the live `.inspector` panel's presentation gate reads that as
                // "nothing to show" and auto-dismisses, and SwiftUI's asynchronous write-back of
                // `isPresented = false` can land AFTER this task resumes — permanently persisting
                // `inspectorShown = false` even though the page context ends up correct (the
                // presentation-binding setter race, #968/#969; found here in #714 slice-3 GUI
                // smoke). See the `.directory` branch below for the mirror case.
                activeEditor = nil
                mainPaneMode = .preview
                if route.isEmpty || route == "/" { preview.clearRoute() } else { preview.navigate(toRoute: route) }
                inspectorContext = context
                collectionInspection = nil
                // Clears the third `inspectorSelection` sibling alongside `collectionInspection`
                // above — otherwise a block selected before this navigation would keep shadowing
                // the new `.page` context, since edit mode (`wysiwygCanvas`) is a separate toggle
                // this pane switch doesn't touch (#1588 Task 8 follow-up).
                preview.wysiwygCanvas?.selectedBlockId = nil
                // Load related-page suggestions for the newly selected page.
                if let siteID = site?.id {
                    let filePath: String?
                    if let page = await contentGraph.page(id: id) {
                        filePath = page.filePath
                    } else if let post = await contentGraph.post(id: id) {
                        filePath = post.filePath
                    } else {
                        filePath = nil
                    }
                    if let path = filePath {
                        await relatedPages.load(siteID: siteID, path: path)
                    }
                }
            }
            latestNavigatorTask = task
            return task
        case .file(let file):
            openFile(file)
            return nil
        case .websiteSettings:
            // Same target as Website ▸ Website Settings… (#959) — see `openWebsiteSettings`.
            openWebsiteSettings()
            return nil
        case .directory(let collection, let route):
            // #714 slice 3 (§6): a directory shows its route in the preview and its properties
            // (type, entries, feeds, template) in the inspector's collection context.
            let task = Task {
                // Captured before any `await` below, so a faster subsequent selection changing
                // `navigator.selection` in the meantime can't be mistaken for this task's own
                // request (#714 final review, Important 3).
                let requestedID = id
                guard await leaveCurrentEditor(), await leaveCurrentInspector() else { return }
                let inspection = await makeCollectionInspection(
                    collection: collection, route: route, navigatorID: id)
                // `makeCollectionInspection` awaits the content-graph actor and, for a real
                // collection, a detached feed probe — real suspension points a faster subsequent
                // selection (e.g. a `.route` pick) can land in between. `.collection` outranks
                // `.page` in `inspectorSelection`, so an unguarded assignment here would silently
                // shadow that newer selection's page context once this stale task resumes. Bail
                // unless this is still the live selection — `navigator?.selection` is the same
                // signal `SiteNavigatorView`'s List binding drives and `SiteWindow`'s
                // `.onChange(of: navigator.selection)` reacts to, so it always reflects the
                // current selection by the time we get here.
                guard navigator?.selection == requestedID else { return }
                // One synchronous transaction — every flip below lands together, AFTER the awaits
                // above, so `inspectorSelection` never passes through a transient nil between the
                // old context and `.collection`. These used to flip to Preview (nil-ing
                // `inspectorContext`) *before* awaiting `makeCollectionInspection`, which opened
                // exactly that nil window: `inspectorSelection` reads nil while the old context is
                // gone and `collectionInspection` hasn't landed yet, the live `.inspector` panel's
                // presentation gate reads that as "nothing to show" and auto-dismisses, and
                // SwiftUI's asynchronous write-back of `isPresented = false` can land AFTER this
                // task resumes — permanently persisting `inspectorShown = false` even though the
                // collection context ends up correct (the presentation-binding setter race,
                // #968/#969; found here in #714 slice-3 GUI smoke). See the `.route` branch above
                // for the mirror case. Accepted tradeoff: preview navigation now happens a
                // probe-latency later than before (imperceptible in practice).
                activeEditor = nil
                inspectorContext = nil
                mainPaneMode = .preview
                preview.navigate(toRoute: route)
                collectionInspection = inspection
                // Clears the third `inspectorSelection` sibling alongside `inspectorContext`
                // above — otherwise a block selected before this navigation would keep shadowing
                // the new `.collection` context, since edit mode (`wysiwygCanvas`) is a separate
                // toggle this pane switch doesn't touch (#1588 Task 8 follow-up).
                preview.wysiwygCanvas?.selectedBlockId = nil
            }
            latestNavigatorTask = task
            return task
        }
    }

    /// The most recent navigator navigation (#2328 review). Selecting a row programmatically also
    /// fires the sidebar's `onChange(of: selection)`, which starts a second navigation for the
    /// same row; "Show the Page" waits for that one too.
    @ObservationIgnored private var latestNavigatorTask: Task<Void, Never>?

    /// Waits for `task`, then for any navigator navigation started after it, until none is newer.
    @MainActor
    private func awaitNavigatorSettled(from task: Task<Void, Never>?) async {
        var awaited = task
        await awaited?.value
        while let latest = latestNavigatorTask, latest != awaited {
            awaited = latest
            await latest.value
        }
    }

    /// Routes an activated toolbar-search hit (#520). A hit whose route matches a live navigator
    /// row goes through `applyNavigatorSelection` so the sidebar selection, preview, inspector,
    /// and Related Pages panel all land where a sidebar click would have put them; everything
    /// else opens its file. `SiteSearchDestination` owns that decision (and is tested in
    /// AnglesiteCore) — this method only executes it.
    @MainActor
    func openSearchHit(_ hit: SiteSearchIndex.Hit) {
        guard let site else { return }
        let destination = SiteSearchDestination.resolve(
            hit: hit, navigatorRouteIDs: navigator?.routeIDs ?? [:])
        // Dismiss the suggestions list first: both branches below can suspend, and leaving the
        // dropdown up over the destination reads as the navigation not having happened.
        search.clear()

        switch destination {
        case .navigator(let id):
            navigator?.selection = id
            applyNavigatorSelection(id)
        case .file(let path, let group):
            let url = site.sourceDirectory.appendingPathComponent(path)
            openFile(FileRef(
                url: url, group: group,
                name: hit.title ?? url.lastPathComponent))
        }
    }

    /// The page a blocked-publish finding's "Show the Page" asked for, held until the sheet has
    /// gone (#2288). Navigating in the same tick as the dismissal can drop an alert that
    /// `leaveCurrentEditor()` raises (an external-change conflict) while the sheet animates out,
    /// so the sheet's `onDismiss` calls ``showPendingBlockedFindingPage()`` instead.
    @ObservationIgnored var pendingBlockedFinding: BlockedFindingTarget?

    /// What to mark once the preview shows the finding's page (#2306). Set by
    /// ``showBlockedFindingPage(_:)``; taken when its navigation is final or by the page's load,
    /// as ``FindingRevealTiming`` decides.
    @ObservationIgnored private var pendingFindingReveal: BlockedFindingTarget?

    /// Called from the blocked-publish sheets' `onDismiss`: shows the page "Show the Page" asked
    /// for, if any. A plain "Later" leaves nothing pending, so this no-ops.
    @MainActor
    func showPendingBlockedFindingPage() {
        guard let target = pendingBlockedFinding else { return }
        pendingBlockedFinding = nil
        showBlockedFindingPage(target)
    }

    /// "Show the Page" on a blocked-publish finding (#2288), after the sheet is gone. A page the
    /// navigator shows goes through the same path as a sidebar click; any other address (a
    /// generated page, or a tree still loading) only moves the preview. When the finding is page
    /// text, the page then marks it and selects its block (#2306): at once if the preview already
    /// shows that page, else after the page loads. Either way only once the navigation is final,
    /// so its block-selection reset can't undo the mark's selection (#2328 review).
    @MainActor
    func showBlockedFindingPage(_ target: BlockedFindingTarget) {
        let displayBefore = preview.displayURL
        pendingFindingReveal = target.reveal != nil ? target : nil
        let pageAddress = target.page
        switch BlockedFindingDestination.resolve(
            pageAddress: pageAddress, navigatorRouteIDs: navigator?.routeIDs ?? [:]) {
        case .navigator(let id):
            navigator?.selection = id
            let navigation = applyNavigatorSelection(id)
            Task {
                await awaitNavigatorSettled(from: navigation)
                await finishFindingNavigation(target, displayBefore: displayBefore)
            }
        case .preview(let route):
            Task {
                guard await leaveCurrentEditor(), await leaveCurrentInspector() else {
                    await finishFindingNavigation(target, displayBefore: displayBefore)
                    return
                }
                // No navigator row matches, so no page context replaces the current one: clear
                // the inspector before the pane switch (the #968/#969-safe path `showGraph()`
                // and `presentCleanup()` use), and drop the old sidebar row and block selection
                // (#1588) so neither keeps pointing at the previous page.
                navigator?.selection = nil
                preview.wysiwygCanvas?.selectedBlockId = nil
                activeEditor = nil
                await clearInspectorThenSwitchPane(to: .preview)
                if route == "/" { preview.clearRoute() } else { preview.navigate(toRoute: route) }
                await finishFindingNavigation(target, displayBefore: displayBefore)
            }
        }
    }

    /// The navigation for "Show the Page" is final: reveal now when no load will follow and the
    /// page is showing, leave it to the load, or drop it (#2328 review).
    @MainActor
    private func finishFindingNavigation(_ target: BlockedFindingTarget, displayBefore: URL?) async {
        guard pendingFindingReveal == target else { return }
        let shown = preview.webView?.url
        switch FindingRevealTiming.afterNavigation(
            displayBefore: displayBefore, displayAfter: preview.displayURL, shownPath: shown?.path, page: target.page) {
        case .wait:
            return
        case .drop:
            pendingFindingReveal = nil
        case .reveal:
            pendingFindingReveal = nil
            await handleFinding(target)
        }
    }

    @MainActor
    func openGraphNode(_ node: SiteGraphNode, site: SiteStore.Site) {
        guard let filePath = node.filePath else { return }
        let group: FileGroup
        switch node.kind {
        case .page:
            group = .pages
        case .collection, .contentEntry:
            group = .posts
        case .layout, .component:
            group = .components
        case .style:
            group = .styles
        case .asset:
            NSWorkspace.shared.activateFileViewerSelecting([site.sourceDirectory.appendingPathComponent(filePath)])
            return
        }
        let url = site.sourceDirectory.appendingPathComponent(filePath)
        openFile(FileRef(url: url, group: group, name: node.title))
    }

    @MainActor
    func openFile(_ file: FileRef) {
        if activeEditorFile?.id == file.id {
            // Bypasses `clearInspectorThenSwitchPane`, so a presented website inspector is neither
            // flushed nor suspended across this swap (see `setWebsiteInspectorSuspended`'s doc
            // comment for the full list of such paths and why they're left as-is). Reachable via
            // More Settings… when `Info.plist` is already the active editor but the pane has since
            // returned to Preview. Left synchronous deliberately: routing it through the async
            // sequence would also have to join `inFlightOpenFile`'s bookkeeping.
            mainPaneMode = .editor(file)
            return
        }
        // A second call for the file an in-flight `Task` is already opening joins that `Task`
        // rather than racing a second one against it (#1312, finding 3) — see
        // `inFlightOpenFile`'s doc comment. Calls for a *different* file are unaffected.
        if let inFlight = inFlightOpenFile, inFlight.file.id == file.id {
            return
        }
        // `[self]` is explicit rather than implicit so the `onOpenDependencyFix` closure below can
        // spell its own `[weak self]` capture without the compiler flagging the mismatch against an
        // implicitly-captured strong `self` in this outer scope.
        let task = Task { [self] in
            // Only clear the record if it's still this call's own — a *different* file's call
            // that started and overwrote `inFlightOpenFile` while this one was suspended (e.g.
            // awaiting `leaveCurrentEditor()`) must keep owning it, or a third call for that
            // other file would wrongly conclude nothing is in flight and race a second `Task`
            // against it — the exact bug this property exists to prevent, just one file removed
            // (review finding on this PR). A same-file second call never reaches here at all (the
            // guard above returns before spawning), so this file-id check is equivalent to (and
            // simpler than) comparing task identity.
            defer { if inFlightOpenFile?.file.id == file.id { inFlightOpenFile = nil } }
            guard await leaveCurrentEditor(), await leaveCurrentInspector() else {
                pendingWebsiteSettingsTab = nil
                return
            }
            let kind = EditorKind.resolve(for: file)
            switch kind {
            case .text, .component, .markdown:
                // `.component` also builds a plain `FileEditorModel`: `MainPaneEditorView` re-resolves
                // `EditorKind` itself and renders `ComponentEditorView` (backed by the same
                // `FileEditorModel` for its Source-mode escape hatch) when a `componentContext` is
                // wired in at the call site — see `SiteWindow.mainPaneContent`.
                // Like an inspector's save, a commit here leaves the preview's copy behind the site's
                // history, and its next edit to this file would be refused (#1851).
                activeEditor = .text(FileEditorModel(
                    file: file, sourceDirectory: site?.sourceDirectory,
                    onCommitted: { [preview] in await preview.syncContentFromHost() }))
            case .plist:
                // The data-providing closures capture the per-window child models directly (they
                // outlive any editor and are never replaced) rather than `self` — no ownership
                // cycle, since none of them owns the editor model. `onOpenDependencyFix` is the
                // deliberate exception: presenting the fix sheet is window-level state, so it
                // routes back through `presentDependencyFixSheet(_:)` on `self`, captured weakly
                // so a closed window's model isn't kept alive by an editor that outlives it.
                let graphExplorer = graphExplorer
                let preview = preview
                let securityReports = securityReports
                let dependencySyncOffers = dependencySyncOffers
                activeEditor = .plist(PlistEditorModel(
                    file: file,
                    websiteTitle: site?.name ?? file.name,
                    sourceDirectory: site?.sourceDirectory ?? file.url.deletingLastPathComponent(),
                    configDirectory: site?.configDirectory,
                    siteID: site?.id,
                    graphSnapshotProvider: { graphExplorer.snapshot },
                    onActiveWorkersChanged: { settings in
                        await preview.activeWorkersChanged(settings)
                    },
                    onServerCodeAdded: { [preview] in await preview.syncContentFromHost() },
                    containerControlProvider: { [preview] in await preview.activeContainerControl() },
                    securityReports: securityReports,
                    dependencySyncOffers: dependencySyncOffers,
                    onOpenDependencyFix: { [weak self] offer in self?.presentDependencyFixSheet(offer) },
                    onTypographyChanged: { [preview] in preview.requestDevServerRestart() }
                ))
                if let tab = pendingWebsiteSettingsTab, case .plist(let plistEditorModel) = activeEditor {
                    pendingWebsiteSettingsTab = nil
                    plistEditorModel.requestedTab = tab
                }
            }
            // Same mitigation as Graph/Cleanup/Reader/Followers/Communities (#1126): give a
            // presented inspector's dismissal its own transaction before the pane rebuild below,
            // rather than coalescing both into one.
            await clearInspectorThenSwitchPane(to: .editor(file))
            if kind == .component {
                // `ensureComponentEditorLoaded()`'s synchronous prefix (the `componentEditor =
                // editor` assignment, before its `await editor.load()` suspends) flips
                // `inspectorSelection` from nil to `.component`, presenting the window inspector
                // for the first time. Calling it right after the pane swap above coalesces that
                // *presentation* into the same transaction as the main-pane rebuild — the mirror
                // image of #1126's dismissal case, and the actual trigger of the Component
                // Editor's own AppKit constraint-update storm crash (#1139). Give the pane swap a
                // moment to settle first, same 300ms mitigation as `clearInspectorThenSwitchPane`.
                // Any resulting transient close/reopen flicker of an already-presented inspector
                // is the same benign transient-nil window `SiteWindow`'s `inspectorPresented`
                // binding already tolerates (it preserves `inspectorShown` across a nil selection
                // rather than clobbering it — see its setter, #968/#969) — it does not reintroduce
                // the "inspector never returns" failure mode that guard was written for.
                //
                // This can stack with `clearInspectorThenSwitchPane`'s own conditional sleep just
                // above (up to ~600ms total when a different file's inspector was already
                // presented): the two delays guard two *different* transaction boundaries — old
                // inspector dismissing vs. pane rebuild, then pane rebuild vs. new inspector
                // presenting — so collapsing them back into one wait would reopen whichever gap
                // it skipped. Deliberate, not an oversight; unlike that one, this sleep isn't
                // conditioned on `wasInspecting` because the storm trigger here is the pane
                // rebuild + inspector *presentation* landing together, which happens regardless
                // of whether an inspector was already up.
                await AppKitConstraintStormMitigation.settle()
            }
            await ensureComponentEditorLoaded()
        }
        inFlightOpenFile = (file, task)
    }

    /// Routes a Cleanup-section row: components/layouts/pages open in the existing in-app editor
    /// (reusing `openFile`, so `.astro` components still get the rich Component Editor via
    /// `EditorKind.resolve`'s `.components`-group check); images have no in-app editor, so Open
    /// reveals the file in Finder instead.
    @MainActor
    func openCleanupCandidate(_ candidate: DeadAssetScanner.CleanupCandidate) {
        guard let site else { return }
        let url = site.sourceDirectory.appendingPathComponent(candidate.path)
        switch candidate.kind {
        case .image:
            NSWorkspace.shared.activateFileViewerSelecting([url])
        case .component, .layout:
            openFile(FileRef(url: url, group: .components, name: url.lastPathComponent))
        case .page:
            openFile(FileRef(url: url, group: .pages, name: url.lastPathComponent))
        }
    }

    /// Deletes a Cleanup-section candidate, discarding (without saving) any editor tab *or*
    /// Inspector context open on that same file — flushing either via its normal leave path would
    /// re-write the buffer to disk and silently resurrect the file `cleanup.delete` removes. A
    /// page selected via the navigator's `.route` branch populates `inspectorContext` (not
    /// `activeEditor`), so both are checked independently.
    ///
    /// Discarded *before* calling `cleanup.delete`, not after: `delete` suspends across two
    /// awaited git subprocess calls, and Swift frees the `@MainActor` during that suspension — any
    /// other main-actor action (the Preview/Editor toggle, closing the window) could otherwise
    /// flush a still-open dirty buffer back to disk while the delete is in flight or immediately
    /// after, resurrecting the file. Discarding first closes that window entirely. Tradeoff: if
    /// the delete subsequently fails, an unsaved edit in that editor/inspector is already gone —
    /// in the ordinary failure case (dirty tree, no HEAD copy, rejecting hook) the file itself is
    /// still untouched, though not in the rare double-failure case `processGitDelete` itself logs
    /// (commit *and* its rollback both fail). Either way this is accepted as strictly preferable
    /// to a silent, undetected resurrection of a file git already recorded as removed.
    ///
    /// On success, also force-refreshes `navigator` and `graphExplorer`: neither observes anything
    /// that fires for a component/layout/page deleted this way (the only thing that does,
    /// `SiteContentGraph`, is never touched here), so without this a stale entry for the deleted
    /// file would stay selectable/openable in the main Navigator tree or the Site Graph explorer —
    /// the same resurrection risk this method just closed for the editor/inspector, reachable
    /// through a different surface.
    ///
    /// **Known residual risk:** the guards above only cover editor/inspector state open *at the
    /// moment this method starts*. Nothing stops a *new* selection on `deletedURL` from
    /// (re)populating `activeEditor`/`inspectorContext` while `cleanup.delete` is still suspended
    /// on its git subprocess calls — the Navigator isn't disabled or told a delete is in flight for
    /// this path. Closing that fully would need a "deleting" set consulted by
    /// `applyNavigatorSelection`/`openFile`/`openCleanupCandidate`, or disabling Navigator
    /// selection for the duration; not attempted here given how narrow the window is in practice
    /// (a `git rm` + `commit` pair, not user-perceptible latency) relative to the scope of that
    /// change.
    @MainActor
    func deleteCleanupCandidate(_ candidate: DeadAssetScanner.CleanupCandidate) async {
        guard let site else { return }
        let deletedURL = site.sourceDirectory.appendingPathComponent(candidate.path)
        if activeEditorFile?.url == deletedURL {
            activeEditor = nil
            mainPaneMode = .preview
        }
        if inspectorContext?.model.file.url == deletedURL {
            inspectorContext = nil
        }
        if componentEditor?.file.url == deletedURL {
            componentEditor = nil
        }
        guard await cleanup.delete(candidate) else { return }
        await refreshAfterContentMutation()
        await graphExplorer.refreshNow()
    }

    /// Build the inspector context for a content navigator id: the typed descriptor form when the
    /// file resolves to a content type, the plain title/description form for a frontmatter-bearing
    /// markdown page, or nil (plain `.astro`/other → preview only, no inspector).
    private func makeInspectorContext(forNavigatorID id: String) async -> InspectorContext? {
        guard let source = site?.sourceDirectory else { return nil }
        let relPath: String
        let group: FileGroup
        let displayName: String
        let route: String
        var hasKnownAddress = true
        if let page = await contentGraph.page(id: id) {
            relPath = page.filePath; group = .pages; displayName = page.title ?? page.route; route = page.route
        } else if let post = await contentGraph.post(id: id) {
            relPath = post.filePath; group = .posts; displayName = post.title; route = postRoute(for: post)
            hasKnownAddress = post.hasKnownAddress
        } else {
            return nil
        }
        let url = source.appendingPathComponent(relPath)
        let file = FileRef(url: url, group: group, name: displayName)
        // An EmDash site's posts are edited in EmDash (#2050), so its typed form never opens here.
        if editingSurfaces.typedContent, let descriptor = await Task.detached(priority: .userInitiated, operation: {
            ContentTypeResolver.descriptor(forRelativePath: relPath, registry: .site(siteDirectory: source))
        }).value {
            return .typed(TypedEntryEditorModel(
                file: file, descriptor: descriptor, route: route, sourceDirectory: source,
                configDirectory: site?.configDirectory, siteID: site?.id, hasKnownAddress: hasKnownAddress))
        }
        if isFrontmatterPage(relPath) {
            return .page(PageMetadataModel(
                file: file, route: route, sourceDirectory: source, hasKnownAddress: hasKnownAddress))
        }
        // Plain .astro / other: no safe generic way to parse or rewrite its frontmatter (JS, not
        // YAML), so title/description/body stay read-only (#1100) — the search/crawling toggles
        // are the one exception (#1093), backed by the shared robots config, not this file.
        return .generic(GenericPageInspectorModel(file: file, route: route, sourceDirectory: source))
    }

    /// Assembles the collection context for a `.directory` selection: title/children from the
    /// navigator node, entry count from the graph, feed routes from the (off-main) probe, and
    /// type/template identity from the registry. Read-mostly v1 (#714 §6).
    private func makeCollectionInspection(
        collection: String?, route: String, navigatorID: String
    ) async -> CollectionInspection? {
        guard let site else { return nil }
        let node = navigator?.node(for: navigatorID)
        let entryCount: Int
        if let collection {
            entryCount = await contentGraph.posts(for: site.id)
                .filter { $0.collection == collection }.count
        } else {
            entryCount = node?.children?.count ?? 0
        }
        let feeds: [SiteFileTree.DetectedFeed]
        if let collection {
            let packageURL = site.packageURL
            feeds = await Task.detached {
                SiteFileTree.detectedFeeds(siteRoot: packageURL, collection: collection)
            }.value
        } else {
            feeds = []
        }
        let sourceDirectory = site.sourceDirectory
        let descriptor = await Task.detached {
            collection.flatMap { ContentTypeRegistry.site(siteDirectory: sourceDirectory).descriptor(forCollection: $0) }
        }.value
        return CollectionInspection(
            title: node?.title ?? route, route: route, collection: collection,
            entryCount: entryCount, feeds: feeds,
            contentTypeName: descriptor?.displayName,
            // A collection the site brought itself has no microformat that Anglesite knows of.
            microformat: descriptor?.declaration == nil ? descriptor?.projections.microformat : nil)
    }

    /// Builds the Component Editor's context from current preview state. Mirrors what
    /// `SiteWindow.mainPaneContent` used to construct inline: `editRouter` is deliberately
    /// `preview.editRouter` — the registered, chat-history-wired router the preview canvas uses —
    /// so edits made through either canvas behave identically.
    private func makeComponentEditorContext(site: SiteStore.Site) -> ComponentEditorContext {
        ComponentEditorContext(
            baseURL: preview.readyURL,
            modelClient: ComponentModelClient(mcpClient: { [preview] in await preview.mcpClient() }),
            sourceRoot: site.sourceDirectory,
            site: CurrentSite(site),
            editRouter: preview.editRouter,
            onOpenFile: { [weak self] file in self?.openFile(file) },
            duplicateComponent: { [weak self] relativePath in
                await self?.duplicateComponent(relativePath: relativePath) ?? .siteNotFound
            }
        )
    }

    /// Backing cache for `effectPlacementController` below — see that property's doc comment for
    /// the route-staleness fix this pair implements. `@ObservationIgnored` because
    /// `effectPlacementController` is read from a view body (`SiteWindow`'s placement-HUD overlay)
    /// and writes this cache as a side effect — an observation-tracked write during a view update
    /// is exactly the invalidate-while-rendering shape SwiftUI warns about. Nothing observes the
    /// cache itself: the HUD tracks the returned controller's own `@Observable` state, and a route
    /// change re-evaluates the reading body anyway (via `preview.activeRoute`).
    @ObservationIgnored
    private var cachedEffectPlacementController: (path: String, controller: EffectPlacementController)?

    /// Main-actor snapshot of this site's scanned pages, refreshed alongside every
    /// `SiteContentGraph` rescan. `SiteContentGraph` is an actor, so a synchronous computed
    /// property (`effectPlacementController`) can't read it — but it needs the route → source-file
    /// mapping to hand `PageModelClient`/`insertBlock` a real `.astro` path rather than a route
    /// (#768 final review, Finding 1). Empty until the first rescan lands, which
    /// ``PageSourcePath/resolve(route:pages:)`` covers with its naming-convention fallback.
    private var scannedPages: [SiteContentGraph.Page] = []

    /// Resolves the live preview's current route to its project-relative `.astro` source path,
    /// via the same `PageSourcePath.resolve(route:pages:)` call `effectPlacementController` makes
    /// below. Exposed (rather than `scannedPages` itself) so `PreviewNavigationCommands`'s Edit
    /// Page toggle — a separate `Commands`/`FocusedValue`-reading type with no access to this
    /// model's private state — can resolve the real path `PreviewModel.enterEditMode(path:)`
    /// needs (#1222) without duplicating the resolution logic or the scanned-pages cache.
    var activePageSourcePath: String {
        PageSourcePath.resolve(route: preview.activeRoute, pages: scannedPages)
    }

    /// Keeps the block canvas on the page the preview just navigated to (#1957 — the canvas is
    /// the site window's default state, so it follows every finished navigation rather than
    /// waiting for Site ▸ Edit Page). `url` is where the web view landed (`WKWebView.url` in
    /// `PreviewView.Coordinator.webView(_:didFinish:)`); its path is the route, resolved through
    /// the same `PageSourcePath.resolve(route:pages:)` as `activePageSourcePath` — but from the
    /// *navigated* URL, not `preview.activeRoute`, because a link the owner clicked inside the
    /// preview changes the former and not the latter. A `nil` URL (a navigation that finished
    /// with no URL — never seen in practice) falls back to the active route.
    func syncEditMode(afterNavigationTo url: URL?) {
        let route = url?.path ?? preview.activeRoute
        let path = PageSourcePath.resolve(route: route, pages: scannedPages)
        Task {
            await preview.syncEditMode(toPath: path)
            // After the sync, so the block editor has stamped its block ids (#2306).
            await revealPendingFinding(at: url)
        }
    }

    /// Marks a blocked-publish finding on the page that just loaded, if "Show the Page" asked for
    /// it (#2306). The first navigation after the request takes it, so a later visit to the same
    /// page never re-marks a stale finding.
    @MainActor
    private func revealPendingFinding(at url: URL?) async {
        guard let pending = pendingFindingReveal, pending.reveal != nil else { return }
        switch FindingRevealTiming.onLoad(
            loadedPath: url?.path, headingToPath: preview.displayURL?.path, page: pending.page) {
        case .wait:
            return
        case .drop:
            pendingFindingReveal = nil
        case .reveal:
            pendingFindingReveal = nil
            await handleFinding(pending)
        }
    }

    /// Marks the finding on the open page; for "Make It a Link", first makes it a link (#2306).
    @MainActor
    private func handleFinding(_ target: BlockedFindingTarget) async {
        guard let reveal = target.reveal else { return }
        if target.makeLink { await linkFinding(reveal) }
        await revealFinding(reveal)
    }

    /// "Make It a Link" (#2306): asks the page to make the email a `mailto:` link through the block
    /// editor, so the change is an ordinary edit, saved to the page's source and undoable. When the
    /// page can't (the address is in a layout, or already the text of another link), the owner is
    /// told, and the address is still marked so they can change it by hand. The owner publishes
    /// or backs up again when ready (owner decision 2026-12-08): nothing retries automatically.
    @MainActor
    private func linkFinding(_ reveal: FindingReveal) async {
        guard let webView = preview.webView else { return }
        let raw: String?
        do {
            raw = try await webView.evaluateJavaScript(reveal.linkScript) as? String
        } catch {
            raw = nil
            await LogCenter.shared.append(
                source: "safety-check", stream: .stderr,
                text: "Make It a Link: couldn't ask the page to link the email: \(error.localizedDescription)")  // owner-error-text: not shown (Debug pane)
        }
        let result = raw.flatMap(FindingReveal.LinkResult.decode)
        await LogCenter.shared.append(
            source: "safety-check", stream: result?.linked == true ? .stdout : .stderr,
            text: "Make It a Link: linked=\(result?.linked ?? false) reason=\(result?.reason?.rawValue ?? "none") block=\(result?.blockId ?? "none")")
        if result?.linked == true {
            // The change is on the page, not in this window's chrome, so VoiceOver hears it here.
            if let window = NSApp.mainWindow {
                NSAccessibility.post(
                    element: window,
                    notification: .announcementRequested,
                    userInfo: [
                        .announcement: String(localized: "The email address is now a link."),
                        .priority: NSAccessibilityPriorityLevel.high.rawValue,
                    ])
            }
        } else {
            contentActionError = ContentActionFailure.plain(String(localized: "Anglesite couldn't make this email address a link. It's marked on the page: select it, then choose Format ▸ Add Link, or delete it."))
        }
    }

    /// "Remove It" on an environment-file finding (#2306): keeps the file on this Mac and out of
    /// git (``IgnoreFileRepair``). The sheet shows the outcome; the owner publishes or backs up
    /// again when ready.
    @MainActor
    func removeFindingFile(_ path: String) async -> IgnoreFileRepair.Outcome {
        guard let site else { return .failed("No site is open.") }
        let outcome = await IgnoreFileRepair().repair(sourceDirectory: site.sourceDirectory, relPath: path)
        let text: String
        switch outcome {
        case .repaired: text = "Remove It: \(path) added to .gitignore and no longer tracked; the file is still on disk."
        case .alreadyRepaired: text = "Remove It: \(path) was already ignored and untracked."
        case .refused: text = "Remove It: refused \(path), which isn't an environment file inside the site."
        case .failed(let reason): text = "Remove It: \(path): \(reason)"
        }
        let failed: Bool
        switch outcome {
        case .repaired, .alreadyRepaired: failed = false
        case .refused, .failed: failed = true
        }
        await LogCenter.shared.append(source: "safety-check", stream: failed ? .stderr : .stdout, text: text)
        return outcome
    }

    /// "Fix Punctuation" on the opt-in typography advisory (#2557): the site's own
    /// `scripts/typography-check.ts` typesets the file in the preview's container, and
    /// ``TypesetSourceRepair`` writes the result to `Source/` and saves it as a new version. The
    /// preview picks the change up from there. Only stderr reaches the Debug pane: stdout carries
    /// the file's whole new text.
    @MainActor
    func fixFindingPunctuation(_ path: String) async -> TypesetSourceRepair.Outcome {
        guard let site else { return .failed("No site is open.") }
        guard let container = await preview.activeContainerControl() else {
            await LogCenter.shared.append(
                source: "safety-check", stream: .stderr,
                text: "Fix Punctuation: \(path): the preview isn't running, so the check can't run.")
            return .failed("The preview isn't running.")
        }
        let repair = TypesetSourceRepair(run: { argv in
            let result = try await container.control.exec(
                siteID: container.siteID, argv: argv, environment: [:],
                workingDirectory: "/workspace/site",
                onOutput: { line, stream in
                    guard stream == .stderr else { return }
                    Task { await LogCenter.shared.append(source: "safety-check", stream: .stderr, text: line) }
                })
            return (stdout: result.stdout, exitCode: result.exitCode)
        })
        let outcome = await repair.repair(sourceDirectory: site.sourceDirectory, relPath: path)
        let text: String
        let failed: Bool
        switch outcome {
        case .repaired:
            text = "Fix Punctuation: \(path) typeset and saved."
            failed = false
        case .alreadyRepaired:
            text = "Fix Punctuation: \(path) had nothing left to fix."
            failed = false
        case .refused:
            text = "Fix Punctuation: refused \(path), which isn't a Markdown file inside src/ or is reached through a symbolic link."
            failed = true
        case .notUTF8:
            text = "Fix Punctuation: \(path) isn't UTF-8 text, so it wasn't changed."
            failed = true
        case .failed(let reason):
            text = "Fix Punctuation: \(path): \(reason)"
            failed = true
        }
        await LogCenter.shared.append(source: "safety-check", stream: failed ? .stderr : .stdout, text: text)
        return outcome
    }

    /// Asks the preview page to find, mark and select the finding (#2306). The page never returns
    /// the value, so the log line records only what was found.
    @MainActor
    private func revealFinding(_ reveal: FindingReveal) async {
        guard let webView = preview.webView else { return }
        let raw: String?
        do {
            raw = try await webView.evaluateJavaScript(reveal.script) as? String
        } catch {
            await LogCenter.shared.append(
                source: "safety-check", stream: .stderr,
                text: "Show the Page: couldn't ask the page to mark the \(reveal.kind.rawValue): \(error.localizedDescription)")  // owner-error-text: not shown (Debug pane)
            return
        }
        guard let result = raw.flatMap(FindingReveal.Result.decode) else {
            await LogCenter.shared.append(
                source: "safety-check", stream: .stderr,
                text: "Show the Page: the page bridge isn't loaded, so the \(reveal.kind.rawValue) wasn't marked.")
            return
        }
        await LogCenter.shared.append(
            source: "safety-check", stream: .stdout,
            text: "Show the Page: \(reveal.kind.rawValue) found=\(result.found) exact=\(result.exact) block=\(result.blockId ?? "none")")
        // The page marks only the exact value (#2328 review). When it isn't in the page's text
        // (it can be in a link address or hidden data), say so rather than leave the owner
        // looking for a mark that isn't there.
        if !result.exact {
            contentActionError = ContentActionFailure.plain(String(localized: "Anglesite opened the page, but couldn't find the exact place on it. The item may be in a link or in hidden page data."))
        }
    }

    /// The click-to-place controller for the Effects gallery sheet (Website ▸ Effects…, #768).
    /// `EffectPlacementController` captures its target `path` once at construction (`path` is a
    /// `private let` on that type), so a controller built once per site-open and never refreshed
    /// would silently keep applying edits against whatever route was active when the site first
    /// opened — even after the owner navigates the live preview to a different page while the
    /// window stays open (flagged during Task 10's review as a bug for Task 12 to close). This
    /// (re)builds the controller, keyed on the live preview's current route
    /// (`preview.activeRoute`), exactly like `ensureComponentEditorLoaded`'s (file, baseURL)-keyed
    /// rebuild for `componentEditor` above: accessing this property when the cached controller's
    /// path no longer matches the current route replaces it with a fresh one for the new route. A
    /// controller with a placement already in flight, or one sitting in a terminal state awaiting
    /// the gallery's transient-banner acknowledgment (`state != .idle`), is never swapped out from
    /// under itself — only an idle cached controller is eligible for a route-triggered rebuild, so
    /// an in-progress pick always resolves against the path it actually started against.
    var effectPlacementController: EffectPlacementController {
        let path = activePageSourcePath
        if let cached = cachedEffectPlacementController,
           cached.path == path || cached.controller.state != .idle {
            return cached.controller
        }
        let controller = makeEffectPlacementController(path: path)
        cachedEffectPlacementController = (path, controller)
        return controller
    }

    /// Builds the click-to-place controller for the Effects gallery. Mirrors
    /// `makeComponentEditorContext`'s `editRouter: preview.editRouter` reuse — placements apply
    /// through the same registered router the preview/Component Editor canvases use.
    private func makeEffectPlacementController(path: String) -> EffectPlacementController {
        EffectPlacementController(
            path: path,
            pageModelClient: PageModelClient(mcpClient: { [preview] in await preview.mcpClient() }),
            editRouter: preview.editRouter
        )
    }

    /// Ensures the site's `blocks.manifest.json` has entries for every shipped placeable effect —
    /// and that the component files those entries point at actually exist in the site. Idempotent
    /// and cheap (a JSON merge plus, on a pre-feature site, a handful of file copies), so it runs
    /// once per site attach rather than on every gallery open.
    ///
    /// Failures are logged, not swallowed: `BlockManifestSync.sync` throws `.corruptSiteManifest`
    /// instead of overwriting a manifest it can't parse *specifically* so the failure is visible,
    /// which a bare `try?` at the only call site quietly undid (#768 final review, Finding 9).
    private func syncBlockManifest(site: SiteStore.Site) async {
        guard let templateDirectory = TemplateRuntime.resolve().url else {
            await LogCenter.shared.append(
                source: "effects", stream: .stderr,
                text: "Skipped placeable-effect sync: the website template isn't available.")
            return
        }
        let templateManifest = templateDirectory.appendingPathComponent("blocks.manifest.json")
        let siteManifest = site.sourceDirectory.appendingPathComponent("blocks.manifest.json")
        do {
            let outcome = try BlockManifestSync.sync(
                templateBlocksManifest: templateManifest, siteBlocksManifest: siteManifest)
            if !outcome.addedPaths.isEmpty || !outcome.copiedComponentPaths.isEmpty {
                await LogCenter.shared.append(
                    source: "effects", stream: .stdout,
                    text: "Registered \(outcome.addedPaths.count) placeable effect(s); copied \(outcome.copiedComponentPaths.count) component file(s) into the site.")
            }
            if !outcome.skippedMissingComponentPaths.isEmpty {
                await LogCenter.shared.append(
                    source: "effects", stream: .stderr,
                    text: "Left \(outcome.skippedMissingComponentPaths.count) effect(s) unregistered — their component files are missing from the template: \(outcome.skippedMissingComponentPaths.joined(separator: ", "))")
            }
        } catch {
            await LogCenter.shared.append(
                source: "effects", stream: .stderr,
                text: "Couldn't sync placeable effects into blocks.manifest.json: \(error)")
        }
    }

    /// (Re)builds the hoisted component editor for the active editor file when it is an `.astro`
    /// component — keyed on (file, dev-server baseURL) exactly like `ComponentEditorView`'s old
    /// view-local `LoadKey`: a nil→non-nil `readyURL` transition rebuilds the model so the harness
    /// canvas can load; a repeat call for the same (file, baseURL) is idempotent only while the
    /// existing model is healthy — an unhealthy one (a failed or cancelled `load()`) is rebuilt
    /// instead, never returned as-is (#714 final review, Important 2). Clears the editor for
    /// non-component files.
    @MainActor
    func ensureComponentEditorLoaded() async {
        guard let site, let file = activeEditorFile,
              EditorKind.resolve(for: file) == .component else {
            componentEditor = nil
            return
        }
        // Only skip the rebuild when the existing model is actually healthy — a prior `load()`
        // that failed (including a `CancellationError` from a pane toggle mid-load, which lands
        // in `load()`'s generic `catch` as `.other`) must not wedge this file on a permanently
        // broken instance forever (#714 final review, Important 2). `.notConnected` recovery is
        // already handled above by the `baseURL` key changing once the dev server comes up.
        if let existing = componentEditor, existing.file.id == file.id,
           existing.context.baseURL == preview.readyURL,
           existing.loadError == nil, existing.model != nil {
            return
        }
        let editor = ComponentEditorModel(file: file, context: makeComponentEditorContext(site: site))
        componentEditor = editor
        await editor.load()
    }

    /// Creates the hoisted Website inspector for the open site the first time it's needed, then
    /// returns it as-is on every later call — the website inspector isn't rebuilt on repeat
    /// activation the way the component editor is; `handleSiteChanged()`/`close(...)` tear it down
    /// instead when a rebuild is actually warranted (a different site). Loading is kicked off in a
    /// detached `Task` rather than awaited here so this stays a synchronous MainActor call: callers
    /// need a same-transaction read-then-write for the #968/#969 presentation-gate discipline,
    /// which an `async` signature would break.
    ///
    /// **The invariant every caller upholds** (#714 v2 slice 1, fix rounds 3–4): whenever the
    /// website inspector becomes presented, this has already run — synchronously, before the
    /// activation state the panel renders from is written. A GUI smoke found the panel reserving
    /// space and toggling correctly while its content stayed permanently blank, because the only
    /// thing that created the model was a `.task` attached to the panel's own `if let websiteModel
    /// = model.websiteInspector { … }` subtree: with the model nil that subtree renders nothing,
    /// SwiftUI doesn't run `.task` for a subtree that renders nothing, and so the task that would
    /// have created the model could never run. Hence the three callers, in order of how reliably
    /// each fires:
    ///
    /// - `SiteWindow.activateInspector(_:)` — every toggle press, before `activeInspector` flips.
    /// - `handleSiteChanged()` — every site load or swap while the panel is presented, covering
    ///   scene restoration onto a persisted `.website` activation and ⌥⌘J pressed before the site
    ///   finished loading, neither of which involves a toggle press with a site in hand.
    /// - The `.task(id:)` on the panel's content — now backed by a non-empty placeholder branch so
    ///   it can actually fire, but kept as belt-and-braces rather than a guarantee.
    ///
    /// The guard below makes calling it from all three idempotent.
    @MainActor
    func ensureWebsiteInspectorLoaded() {
        guard websiteInspector == nil, let site else { return }
        let inspector = WebsiteInspectorModel(packageURL: site.packageURL)
        websiteInspector = inspector
        Task { await inspector.load() }
    }

    private func isFrontmatterPage(_ relPath: String) -> Bool {
        let ext = (relPath as NSString).pathExtension.lowercased()
        return ext == "md" || ext == "mdx" || ext == "markdown"
    }

    nonisolated static let healthAssistantPrompt =
        "Audit this site for issues and suggest improvements to make it deploy-ready. Review the available site content and call out concrete files or sections when relevant."

    /// Renames the site in the Sites list, the window title and Open Recent after Website
    /// Settings saved its title. Returns the error when that failed, for the Title field's note
    /// (#2430); the Debug pane gets it too.
    @discardableResult
    func saveWebsiteTitle(_ title: String) async -> (any Error)? {
        guard let id = site?.id else { return nil }
        do {
            guard let updated = try await SiteStore.shared.setDisplayName(title, for: id) else { return nil }
            site = updated
            return nil
        } catch {
            await LogCenter.shared.append(
                source: "editor", stream: .stderr,
                text: "Saving website title failed: \(OwnerPhrasing.technicalDetail(for: error))"
            )
            return error
        }
    }

    /// Every successful native content mutation (create/duplicate/delete/publish/undo/cleanup)
    /// needs all three of these: the Navigator force-refreshed (#586 — its own change-stream
    /// observer is decoupled from this call), a running container preview told to catch up
    /// (#1420 — `NativeContentOperations` commits straight to host `Source/`, which an
    /// already-booted container's guest clone has no other way to learn about), and the WKWebView
    /// itself reloaded — `syncContentFromHost()` only updates the guest's working copy, it doesn't
    /// touch whatever page the preview already has loaded, so a page/post that didn't exist at
    /// last navigation stays a 404 until something reloads it (#1420).
    private func refreshAfterContentMutation() async {
        await navigator?.refreshNow()
        await preview.syncContentFromHost()
        preview.reloadPreview()
    }

    /// `contentCreation`'s successful create already rescans `SiteContentGraph` and publishes a
    /// change event, but the Navigator consumes that event on its own long-running observer `Task`
    /// (`SiteNavigatorModel.start()`) — decoupled from this call, so nothing guarantees it has
    /// drained and rebuilt `sections` before the New-content sheet reads `.created` and dismisses
    /// itself. Force-refreshing here closes that race, same as `createComponent` already did (#586).
    func createPage(
        title: String,
        route: String?,
        template: ContentScaffold.PageTemplate
    ) async -> ContentCreateResult {
        guard let site else { return .siteNotFound }
        let result = await contentCreation.createPage(
            siteID: site.id,
            title: title,
            route: route,
            template: template
        )
        if case .created(let filePath, _) = result {
            await refreshAfterContentMutation()
            registerContentUndo(
                actionName: ContentUndoCoordinator.createActionName("Page"),
                relativePath: filePath, before: nil, after: createdContents(at: filePath))
        }
        return result
    }

    /// Opens the New Collection sheet with the types that this site's content config declares.
    func presentNewCollectionEntry() async {
        guard let sourceDirectory = site?.sourceDirectory else { return }
        newEntryTypes = await Task.detached(priority: .userInitiated) {
            ContentTypeRegistry.newEntryTypes(siteDirectory: sourceDirectory)
        }.value
        newCollectionPresented = true
    }

    /// Opens the New Post sheet or, on a site with no blog, the New Collection sheet: a post has
    /// nowhere to go there, and the site's own collections are what the owner can add to (#2675).
    func presentNewPost() async {
        guard let sourceDirectory = site?.sourceDirectory else { return }
        let hasBlog = await Task.detached(priority: .userInitiated) {
            PostCollectionResolver.resolve(siteDirectory: sourceDirectory) != .noBlogCollection
        }.value
        if hasBlog {
            newPostPresented = true
        } else {
            await presentNewCollectionEntry()
        }
    }

    /// See `createPage`'s force-refresh note (#586) — same race, same fix.
    func createCollectionEntry(
        title: String,
        slug: String?,
        descriptor: ContentTypeDescriptor,
        fieldValues: [String: String] = [:]
    ) async -> ContentCreateResult {
        guard let site else { return .siteNotFound }
        let result = await contentCreation.createTyped(
            siteID: site.id,
            typeID: descriptor.id,
            title: title,
            slug: slug,
            fieldValues: fieldValues
        )
        if case .created(let filePath, _) = result {
            await refreshAfterContentMutation()
            registerContentUndo(
                actionName: ContentUndoCoordinator.createActionName(descriptor.displayName),
                relativePath: filePath, before: nil, after: createdContents(at: filePath))
        }
        return result
    }

    /// See `createPage`'s force-refresh note (#586) — same race, same fix.
    func createLinkPost(
        title: String, urlString: String, commentary: String, imageURL: String?, draft: Bool
    ) async -> ContentCreateResult {
        guard let site else { return .siteNotFound }
        let result = await contentCreation.createTyped(
            siteID: site.id,
            typeID: "bookmark",
            title: title,
            slug: nil,
            fieldValues: LinkPostCreation.fieldValues(urlString: urlString, commentary: commentary, draft: draft)
        )
        if case .created(let filePath, _) = result {
            // Before the refresh and the undo snapshot, not after: the capture adds `image:` to
            // the file, and `createdContents(at:)` below is what Undo restores — reading it first
            // would register an "after" state that no longer matches disk (#1451).
            _ = await LinkPostImageCapture().capture(
                imageURL: imageURL, createResult: result, siteDirectory: site.sourceDirectory)
            await refreshAfterContentMutation()
            registerContentUndo(
                actionName: ContentUndoCoordinator.createActionName("Link Post"),
                relativePath: filePath, before: nil, after: createdContents(at: filePath))
        }
        return result
    }

    /// See `createPage`'s force-refresh note (#586) — same race, same fix. `collection: nil` is
    /// deliberate: the native service resolves it to the site's declared blog collection
    /// (`PostCollectionResolver` — `blog` on the shipped template, not a hardcoded `posts`, #1716).
    func createPost(title: String) async -> ContentCreateResult {
        guard let site else { return .siteNotFound }
        let result = await contentCreation.createPost(siteID: site.id, title: title, collection: nil, slug: nil)
        if case .created(let filePath, _) = result {
            await refreshAfterContentMutation()
            registerContentUndo(
                actionName: ContentUndoCoordinator.createActionName("Post"),
                relativePath: filePath, before: nil, after: createdContents(at: filePath))
        }
        return result
    }

    /// Whether this site can publish restricted (`visibility: contacts`) posts right now — a
    /// resolvable Micropub session must exist (#1566 design §5.1). Gates the New Post sheet's
    /// visibility picker.
    func canPublishRestrictedPosts() async -> Bool {
        guard let site else { return false }
        return await restrictedPostPublisher.isAvailable(siteID: site.id, sourceDirectory: site.sourceDirectory)
    }

    /// Creates a restricted post directly via Micropub — never touches `Source/`, so unlike
    /// `createPost(title:)` this never calls `refreshAfterContentMutation()` or
    /// `registerContentUndo(...)`, both of which assume a `Source/`-relative file path.
    func createRestrictedPost(title: String, body: String) async -> ComposerCreateOutcome {
        guard let site else { return .siteNotFound }
        return await restrictedPostPublisher.createPost(
            title: title, body: body, siteID: site.id, sourceDirectory: site.sourceDirectory)
    }

    /// Components aren't tracked in `SiteContentGraph` at all, so there's no change-stream event to
    /// race with — this force-refresh is the *only* way the Navigator learns about a new component.
    /// Same reasoning as `deleteCleanupCandidate`'s force-refresh for non-graph-tracked files.
    func createComponent(name: String) async -> ContentCreateResult {
        guard let site else { return .siteNotFound }
        let result = await contentCreation.createComponent(siteID: site.id, name: name)
        if case .created(let filePath, _) = result {
            await refreshAfterContentMutation()
            registerContentUndo(
                actionName: ContentUndoCoordinator.createActionName("Component"),
                relativePath: filePath, before: nil, after: createdContents(at: filePath))
        }
        return result
    }

    /// Duplicates the component at `relativePath` (design spec §6.3: "duplicate-and-modify" —
    /// surfaced on the Component Editor's own palette, since project components aren't tracked
    /// in `SiteContentGraph` or shown in the page-only Navigator). Same force-refresh reasoning
    /// as `createComponent`.
    func duplicateComponent(relativePath: String) async -> ContentCreateResult {
        guard let site else { return .siteNotFound }
        let result = await contentCreation.duplicateComponent(siteID: site.id, relativePath: relativePath)
        if case .created(let filePath, let identifier) = result {
            await refreshAfterContentMutation()
            registerContentUndo(
                actionName: ContentUndoCoordinator.duplicateActionName(identifier),
                relativePath: filePath, before: nil, after: createdContents(at: filePath))
        }
        return result
    }

    /// Registers a completed structural content operation for Edit ▸ Undo / Redo (#675). One line
    /// per call site; everything about stack mechanics lives in `ContentUndoCoordinator`.
    /// `before`/`after` are the file's contents on either side of the operation, `nil` meaning the
    /// file did not exist. A `nil` contents read (unreadable encoding, permissions) simply means
    /// no undo record — never a blocked operation.
    private func registerContentUndo(
        actionName: String, relativePath: String, before: String?, after: String?
    ) {
        guard before != nil || after != nil else { return }
        // A create/duplicate: the file didn't exist a moment ago, so nothing can be owed to it.
        // Drops any snapshot an earlier, never-undone delete of this same path left behind.
        if before == nil { closedSurfaces[relativePath] = nil }
        contentUndoCoordinator.register(ContentUndoCoordinator.Mutation(
            relativePath: relativePath, before: before, after: after, actionName: actionName))
    }

    /// Reads the contents a create/duplicate just wrote, so the operation's redo side is captured.
    /// Best-effort, per `registerContentUndo`.
    private func createdContents(at relativePath: String) -> String? {
        guard let site else { return nil }
        return try? String(
            contentsOf: site.sourceDirectory.appendingPathComponent(relativePath), encoding: .utf8)
    }

    /// Closes any editor/inspector open on `url` and snapshots what was closed under
    /// `relativePath`, so a later restore of that file can reopen it. Shared by `confirmDelete()`
    /// and `applyContentUndo`'s delete branch, which must both close surfaces *before* the delete
    /// call — a suspended editor flush across the git calls would otherwise resurrect the file.
    @discardableResult
    private func closeSurfaces(for url: URL, relativePath: String) -> ClosedFileSurfaces {
        var editor: ActiveEditor?
        let mode = mainPaneMode
        if activeEditorFile?.url == url, let open = activeEditor {
            editor = open
            activeEditor = nil
            mainPaneMode = .preview
        }
        var inspector: InspectorContext?
        if inspectorContext?.model.file.url == url {
            inspector = inspectorContext
            inspectorContext = nil
        }
        let closed = ClosedFileSurfaces(mode: mode, editor: editor, inspector: inspector)
        // Assigned unconditionally, `nil` included: closing nothing has to *clear* any snapshot a
        // previous delete of this same path left behind unconsumed, or a later restore would
        // reopen an editor holding a long-dead buffer for a file that has since been recreated.
        closedSurfaces[relativePath] = closed.isEmpty ? nil : closed
        return closed
    }

    /// Reopens whatever `closeSurfaces(for:relativePath:)` snapshotted for `relativePath`, and
    /// forgets it. No-op when nothing was open.
    private func reopenSurfaces(for relativePath: String) {
        guard let closed = closedSurfaces.removeValue(forKey: relativePath) else { return }
        if let editor = closed.editor {
            activeEditor = editor
            mainPaneMode = closed.mode
        }
        if let inspector = closed.inspector {
            inspectorContext = inspector
        }
    }

    /// Shared by every content-action failure path below whose `contentCreation` call resolves
    /// `.siteNotFound` (#987) — matches `NewContentSheets`' wording for the same case, so a user
    /// who hits this from a create flow and a content-action flow sees consistent text.
    private static var siteNotFoundMessage: String { String(localized: "This site is no longer available.") }

    /// Reports a Navigator row that outlived its `SiteContentGraph` entry (#987) — a page/post
    /// deleted outside the app, or a rescan racing the action. Falls back to a generic phrase
    /// when `navigator` itself no longer has the row either (e.g. no `loadAndStart()` ran, as in
    /// most of this file's own tests).
    private func reportUnresolvedRow(id: String) {
        contentActionError = ContentActionFailure.plain(String(localized: "\(navigator?.item(for: id)?.title ?? "This item") is no longer part of this site's content."))
    }

    /// The `ContentUndoCoordinator` applier: realize `mutation.before` at its path — write those
    /// exact bytes, or delete the file when `before` is nil. Both halves route through
    /// `contentCreation`, so an undo commits and rescans the content graph exactly like the
    /// operation it reverses; the Navigator is force-refreshed for the same reason the create and
    /// delete paths do it (its observer task is decoupled from this call, #586).
    /// Internal rather than private only so `SiteWindowModelTests` can drive it directly.
    @MainActor
    func applyContentUndo(
        _ mutation: ContentUndoCoordinator.Mutation
    ) async -> ContentUndoCoordinator.ApplyOutcome {
        contentActionKind = .undo
        guard let site else { return .failed }
        let url = site.sourceDirectory.appendingPathComponent(mutation.relativePath)
        // The change being undone may still be on its way into the site's history (#2679), and the
        // undo is committed on top of it.
        await SettingsCommitter.settled(in: site.sourceDirectory)

        guard let contents = mutation.before else {
            closeSurfaces(for: url, relativePath: mutation.relativePath)
            switch await contentCreation.deleteContent(
                siteID: site.id, relativePath: mutation.relativePath) {
            case .deleted:
                await refreshAfterContentMutation()
                // Resolved against the *rebuilt* tree rather than by comparing paths up front:
                // whatever row backed this file is simply gone now, and a selection pointing at a
                // node that no longer exists leaves the sidebar highlighting nothing openable.
                if let selection = navigator?.selection, navigator?.item(for: selection) == nil {
                    navigator?.selection = nil
                }
                return .applied
            case .failed(let reason, let kind):
                contentActionError = ContentActionFailure.failure(.undo, reason: reason, kind: kind)
                // The delete never touched the file, so put back what closing it took away.
                reopenSurfaces(for: mutation.relativePath)
                return .failed
            case .siteNotFound:
                contentActionError = ContentActionFailure.plain(Self.siteNotFoundMessage)
                reopenSurfaces(for: mutation.relativePath)
                return .failed
            }
        }

        switch await contentCreation.restoreContent(
            siteID: site.id, relativePath: mutation.relativePath, contents: contents) {
        case .created:
            await refreshAfterContentMutation()
            reopenSurfaces(for: mutation.relativePath)
            return .applied
        case .failed(let reason, let kind):
            contentActionError = ContentActionFailure.failure(.undo, reason: reason, kind: kind)
            // `restoreContent` reports `.failed` both when the write itself failed and when only
            // its recommit did — reopen iff the file actually made it back to disk, matching the
            // check the retired one-shot undo affordance used.
            if FileManager.default.fileExists(atPath: url.path) {
                await refreshAfterContentMutation()
                reopenSurfaces(for: mutation.relativePath)
            }
            return .failed
        case .siteNotFound:
            contentActionError = ContentActionFailure.plain(Self.siteNotFoundMessage)
            return .failed
        }
    }

    /// Resolves `deleteConfirmation` to its page/post record, deletes via
    /// `contentCreation.deleteContent`, and clears the confirmation. Mirrors
    /// `deleteCleanupCandidate`'s ordering: editor/inspector state open on the file being deleted
    /// is discarded *before* the delete call (not after), so a suspended flush across the git
    /// subprocess calls can't resurrect the file. Unlike `deleteCleanupCandidate` (dead assets,
    /// rarely under active edit), pages/posts routinely are — so the discarded state is snapshotted
    /// and restored on `.failed`, rather than silently dropped, since a failed delete never
    /// actually touched the file (PR #585 review); on success it's kept keyed by path so a ⌘Z
    /// restore reopens it (#675).
    @MainActor
    func confirmDelete() async {
        contentActionKind = .delete
        guard let item = deleteConfirmation else { return }
        deleteConfirmation = nil
        guard let site, case .route = item.target else { return }

        let relPath: String
        // Captured before the delete call, not derived after: `.deleted(filePath:)` doesn't carry
        // a route. Both pages and posts are redirect-offer candidates (#584) — a post's route is
        // derived via `postAddress(for:)`, the same helper the navigator uses to give posts a
        // `.route` target in the first place.
        var deletedRoute: String?
        if let page = await contentGraph.page(id: item.id) {
            relPath = page.filePath
            deletedRoute = page.route
        } else if let post = await contentGraph.post(id: item.id) {
            relPath = post.filePath
            deletedRoute = postAddress(for: post)
        } else {
            // Reachable whenever the row outlived the graph entry behind it (a page deleted
            // outside the app, a rescan mid-dialog). Reported rather than returned silently:
            // an unexplained no-op here is exactly what #968 was raised about.
            contentActionError = ContentActionFailure.plain(String(localized: "\(item.title) is no longer part of this site's content."))
            return
        }

        let deletedURL = site.sourceDirectory.appendingPathComponent(relPath)
        // Read before the delete call, not after: the file is gone from disk once the delete
        // succeeds. Best-effort — a read failure (unreadable encoding, permissions) just means no
        // ⌘Z record, not a blocked delete.
        let savedContents = try? String(contentsOf: deletedURL, encoding: .utf8)
        closeSurfaces(for: deletedURL, relativePath: relPath)

        let result = await contentCreation.deleteContent(siteID: site.id, relativePath: relPath)
        switch result {
        case .deleted:
            if navigator?.selection == item.id { navigator?.selection = nil }
            // `deleteContent` only rescans `SiteContentGraph`; the Navigator's own consumption of
            // that change is a decoupled async observer task, so nothing guarantees it has rebuilt
            // `sections` yet — force it, same race/fix as the create paths (#586).
            await refreshAfterContentMutation()
            registerContentUndo(
                actionName: ContentUndoCoordinator.deleteActionName(item.title),
                relativePath: relPath, before: savedContents, after: nil)
            if let deletedRoute {
                pendingRedirectOfferRoute = deletedRoute
            }
        case .failed(let reason, let kind):
            contentActionError = ContentActionFailure.failure(.delete, reason: reason, kind: kind)
            // A failed delete never touched the file, so put back what closing it took away.
            reopenSurfaces(for: relPath)
        case .siteNotFound:
            contentActionError = ContentActionFailure.plain(Self.siteNotFoundMessage)
            reopenSurfaces(for: relPath)
        }
    }

    /// Duplicates the page/post at `id`. Non-destructive, so no confirmation. On success, refreshes
    /// the Navigator (deterministic — doesn't rely on `SiteContentGraph`'s change-stream having
    /// already been drained by the time this returns) and selects the new item, whose id follows
    /// the documented `SiteContentGraph.Page`/`Post` format (`"{siteID}:page:{route}"` /
    /// `"{siteID}:post:{slug}"`) — `identifier` in `ContentCreateResult.created` is exactly the
    /// route (page) or slug (post, with its collection in front for one of the site's own) per
    /// that type's own doc comment.
    @MainActor
    func duplicate(id: String) async {
        contentActionKind = .duplicate
        guard let site else { return }

        let result: ContentCreateResult
        let isPost: Bool
        let sourceTitle: String
        if let page = await contentGraph.page(id: id) {
            isPost = false
            sourceTitle = page.title ?? page.route
            result = await contentCreation.duplicatePage(
                siteID: site.id, relativePath: page.filePath, title: sourceTitle)
        } else if let post = await contentGraph.post(id: id) {
            isPost = true
            sourceTitle = post.title
            result = await contentCreation.duplicatePost(
                siteID: site.id, relativePath: post.filePath, collection: post.collection, title: sourceTitle)
        } else {
            reportUnresolvedRow(id: id)
            return
        }

        switch result {
        case .created(let filePath, let identifier):
            await refreshAfterContentMutation()
            navigator?.selection = isPost ? "\(site.id):post:\(identifier)" : "\(site.id):page:\(identifier)"
            // Named for the *source* item, not the generated "About Copy" — "Undo Duplicate
            // “About”" is what the user recognizes as the action they just took.
            registerContentUndo(
                actionName: ContentUndoCoordinator.duplicateActionName(sourceTitle),
                relativePath: filePath, before: nil, after: createdContents(at: filePath))
        case .failed(let reason, let kind):
            contentActionError = ContentActionFailure.failure(.duplicate, reason: reason, kind: kind)
        case .siteNotFound:
            contentActionError = ContentActionFailure.plain(Self.siteNotFoundMessage)
        }
    }

    /// Publishes the post at `id` (#798): sets `draft: false`, re-stamping `publishDate` only on
    /// a first publish. Non-destructive (Unpublish reverses it), so no confirmation — same
    /// no-confirmation precedent as `duplicate(id:)`.
    @MainActor
    func publish(id: String) async {
        contentActionKind = .publish
        guard let site else { return }
        guard let post = await contentGraph.post(id: id) else {
            reportUnresolvedRow(id: id)
            return
        }
        let result = await contentCreation.publish(
            siteID: site.id, relativePath: post.filePath, collection: post.collection)
        switch result {
        case .created:
            await refreshAfterContentMutation()
        case .failed(let reason, let kind):
            contentActionError = ContentActionFailure.failure(.publish, reason: reason, kind: kind)
            // The file changed on disk even though history missed it: refresh so the list
            // matches the "saved" message (#2448 review).
            if kind == .savedButNotCommitted { await refreshAfterContentMutation() }
        case .siteNotFound:
            contentActionError = ContentActionFailure.plain(Self.siteNotFoundMessage)
        }
    }

    /// Unpublishes the post at `id` (#798): sets `draft: true`, leaving `publishDate` untouched.
    @MainActor
    func unpublish(id: String) async {
        contentActionKind = .unpublish
        guard let site else { return }
        guard let post = await contentGraph.post(id: id) else {
            reportUnresolvedRow(id: id)
            return
        }
        let result = await contentCreation.unpublish(
            siteID: site.id, relativePath: post.filePath, collection: post.collection)
        switch result {
        case .created:
            await refreshAfterContentMutation()
        case .failed(let reason, let kind):
            contentActionError = ContentActionFailure.failure(.unpublish, reason: reason, kind: kind)
            // The file changed on disk even though history missed it: refresh so the list
            // matches the "saved" message (#2448 review).
            if kind == .savedButNotCommitted { await refreshAfterContentMutation() }
        case .siteNotFound:
            contentActionError = ContentActionFailure.plain(Self.siteNotFoundMessage)
        }
    }

    /// Scan `sourceDirectory` and load the result into `contentGraph`. Called from `loadAndStart`
    /// so the graph is warm (`isPopulated(siteID:) == true`) before the first chat turn, not just
    /// after the first content create/delete (#660).
    func refreshContentGraph(siteID: String, sourceDirectory: URL) async {
        await contentGraph.rescan(siteID: siteID, projectRoot: sourceDirectory)
        // Mirror the freshly-scanned pages into `scannedPages` so the synchronous
        // `effectPlacementController` can resolve a route to its real source file.
        scannedPages = await contentGraph.pages(for: siteID)
    }

    func loadAndStart(siteID: String?, openSitesWindow: () -> Void, dismissSiteWindow: @escaping () -> Void) async {
        self.dismissSiteWindow = dismissSiteWindow
        isClosed = false
        // The site that this window showed until now.
        mastodonMove.stop()
        // A new model, so that nothing that is still on its way for that site reaches this one's sheet.
        shareDraft.stop()
        shareDraft = ShareDraftModel()
        oldPosts.stop()
        // SwiftUI's NSPersistentUIManager will happily restore a WindowGroup with a
        // nil payload, or one whose value no longer matches a known site (sites.json
        // edited externally, a previous-session site was removed, etc). Both cases
        // route back to the launcher rather than stranding the user in an empty or
        // unresolvable SiteWindow.
        guard let siteID else {
            openSitesWindow()
            dismissSiteWindow()
            return
        }
        let store = SiteStore.shared
        do {
            try await store.load()
        } catch {
            // Non-fatal: we'll fall back to whatever's already in the persisted list.
        }
        guard let resolved = await store.find(id: siteID) else {
            openSitesWindow()
            dismissSiteWindow()
            return
        }
        editingSurfaces = await Self.loadEditingSurfaces(for: resolved)
        let sourceDirectory = resolved.sourceDirectory
        publishRefusal = await Task.detached(priority: .userInitiated) {
            SiteEditingSurfaces.publishRefusal(sourceDirectory: sourceDirectory)
        }.value
        site = resolved
        await refreshIsHostedCommunity()
        // Reset alongside `annotationProvider` below: a restored `WindowGroup` can replay a
        // different siteID into the same model instance, and a cached controller built against
        // the previous site's route would be exactly the kind of staleness
        // `effectPlacementController`'s cache is meant to avoid.
        cachedEffectPlacementController = nil
        // Same reasoning for the page snapshot the controller's path is resolved from: it belongs
        // to whichever site was attached before, and `refreshContentGraph` below repopulates it.
        scannedPages = []
        // Idempotent per-site setup (#768): merges the template's placeable-effect entries into
        // this site's `blocks.manifest.json` once per attach, not on every Effects gallery open.
        await syncBlockManifest(site: resolved)
        // Constructed once and threaded into every child model below instead of each one
        // separately re-deriving `id`/`sourceDirectory`/`packageURL`/`configDirectory` from
        // `resolved` at its own call site (#822) — see `CurrentSite`'s own doc comment.
        let currentSite = CurrentSite(resolved)
        AppSettings.shared.lastOpenedSiteID = resolved.id
        try? await store.touch(id: resolved.id)
        // #881: pull on site open. `SyncModel.start` no-ops entirely for a package that isn't in
        // iCloud Drive, so a plain local site sees zero sync activity here.
        sync.start(package: AnglesitePackage(url: resolved.packageURL))
        // #975: fired here (not awaited) so a slow/offline GitHub check never delays site open —
        // the toolbar badge and Settings tab populate whenever it settles.
        recheckSecurityReports()

        #if ANGLESITE_MAS
        await grantController.acquireGrant(for: resolved, in: store)
        #endif

        // Recreate the provider whenever the resolved siteID changes — SwiftUI's
        // `WindowGroup` can replay a different value into the same view instance on restore,
        // so a `nil` check alone isn't enough; a stale provider would hold the wrong siteID
        // and Siri would hit-test against the wrong site's entities.
        if annotationProvider?.siteID != resolved.id {
            if let old = annotationProvider {
                PreviewAnnotationProviderRegistry.shared.unregister(siteID: old.siteID)
            }
            let provider = PreviewAnnotationProvider(siteID: resolved.id, graph: contentGraph)
            annotationProvider = provider
            // Register so `ElementEntityQuery` resolves entity ids in production (not just
            // under the `ElementEntityProviderOverride.scoped` TaskLocal that tests use).
            PreviewAnnotationProviderRegistry.shared.register(provider, for: resolved.id)
        }

        // `SiteRuntimeState.ready` carries associated values (siteID/url/workersDevURL), so this
        // is a pattern match, not `== .ready` (`Sources/AnglesiteCore/Site/SiteRuntime.swift:15`).
        let wasRuntimeAlreadyReady: Bool = {
            if case .ready = preview.state { return true }
            return false
        }()

        // #1962 (owner decision D1): the app applies every update it maintains — the packages the
        // bundled template moved on, and the app-owned `scripts/`/`src/lib/` files — without
        // asking, then tells the owner in consequences through a non-blocking banner
        // (`siteUpdateNotice`). The two blocking sheets this replaced ("Dependency Updates
        // Available", "Site Scripts Customized") asked the owner to adjudicate semver ranges and
        // raw file paths; #1053 already says the app knows the answer for these.
        //
        // One implementation for this windowed path and the headless App Intents path
        // (`SiteOperations.deploy` → `ExistingSiteMigration.runNoninteractively`): app-owned files
        // are created/refreshed/restored identically on both; only the one genuinely ambiguous
        // item — a hand-authored `security.txt` the checker can't classify — is a question, and
        // here it's asked through the Adopt/Preserve sheet (#745).
        let migration = await ExistingSiteMigration.run(
            sourceDirectory: resolved.sourceDirectory,
            configDirectory: resolved.configDirectory,
            templateDirectory: TemplateRuntime.resolve().url,
            runningAppVersion: runningAppVersion(),
            securityTxtDecision: { [weak self] in
                await self?.askSecurityTxtDecision() ?? .preserve
            },
            source: "site:\(resolved.id):open"
        )
        dependencySyncOffers = migration.dependencyOffers ?? DependencySyncOffers()
        // The packages may need a download, so the loading view says what takes the time.
        if !migration.packagePaths.isEmpty { preview.isUpdatingDependencies = true }
        siteUpdateNotice = SiteOpenUpdateNotice.build(
            migration: migration,
            runsServerCode: await CloudflareConfigFile.runsWorker(configDirectory: resolved.configDirectory))
        siteUpdatedAt = .now
        if !migration.committed {
            // Files are correctly migrated on disk (git-recoverable either way) but the commit
            // itself failed — surfaced per the design doc's "surface partial failures"
            // requirement rather than silently retrying forever with no signal. The pending-commit
            // record already ensures the next site-open retries it.
            Self.logger.error(
                "existing-site migration wrote files for \(resolved.id, privacy: .public) but couldn't commit them — will retry on next open"
            )
        }
        if migration.committed, !migration.isEmpty, wasRuntimeAlreadyReady {
            // The common case (a fresh site-open) hasn't started the runtime yet at this point in
            // `loadAndStart()`, so `preview.open()` below naturally picks up the migrated files.
            // This only fires for the narrow case where the runtime was already running before
            // this pass began (design doc "Runtime refresh").
            preview.restartDevServer()
        }
        styleGuide = ProjectConventionsModel(
            engine: conventionsEngine,
            siteID: resolved.id,
            siteDirectory: resolved.sourceDirectory,
            configDirectory: resolved.configDirectory
        )
        // Seed the shared engine from any persisted override BEFORE preview.open() below
        // triggers the runtime's own boot-time rebuild — engine.seed(...) is a no-op once a
        // value is present, so seeding order matters: seed first, or a restored override is
        // silently discarded by the runtime's fresh scan (#313).
        await styleGuide?.seedFromDisk()
        preview.open(site: currentSite)
        // #1959: publish this window's runtime as where the source push gate verifies and scans
        // this site — `BackupModel`/`PublishModel` (and a Siri backup of an open site) route
        // through `SourcePublishGate.live`, which looks the site up here. Resolved at check time,
        // not now: the container is still booting at this point, and a check before it's ready
        // must refuse rather than skip. See `PreviewModel.sourcePublishGateProvider(for:)` for why
        // a runtime with no container capability at all still registers a provider here instead
        // of being left unregistered (PR #1981 review).
        sourcePublishGateGeneration = SourcePublishGateRegistry.shared.register(
            PreviewModel.sourcePublishGateProvider(for: preview), for: resolved.id)
        startAnsweringRequests(for: resolved.id)
        startInvisiblePublishing(for: currentSite)
        linkArchive.start(for: currentSite)
        designDocumentFollow.start(for: currentSite) { [weak self] outcome in
            self?.designDocumentFollowed(outcome, siteID: currentSite.id)
        }
        // Warm the content graph now rather than waiting for the first create/delete (#660), so
        // `SearchContentTool`'s `isPopulated` check is already reliable by the time the chat
        // assistant is wired up below. Kicked off in the background (not awaited here) so its
        // filesystem walk runs concurrently with the Navigator's and Graph Explorer's own,
        // independent scans just below rather than serializing three full-tree walks; only
        // awaited right before `SiteAssistantSessionFactory.makeSession` constructs
        // `SearchContentTool`, the one thing that actually needs it done. Runs unconditionally —
        // the scan is deterministic filesystem I/O, independent of whether a container runtime
        // is available.
        let contentGraphRefresh = Task {
            await refreshContentGraph(siteID: resolved.id, sourceDirectory: resolved.sourceDirectory)
        }
        // Warm the knowledge index here for the same reason, and on the same terms (#980): it is
        // a filesystem scan of Source/ that needs no container, no MCP, and no dev server. Until
        // this, the only thing that populated it on the open path was the runtime — *after*
        // `control.start` and `connect(...)` in `LocalContainerSiteRuntime` — so every index
        // consumer (toolbar search #520, assistant retrieval, Related Pages) silently returned
        // nothing for as long as the container took to boot, and forever on a machine where the
        // runtime can't start at all. Searching a page by its own name and getting "No matching
        // content" is indistinguishable from a real miss, which is what made it worth fixing here
        // rather than leaving search to inherit it.
        //
        // The runtime still rebuilds when it comes up; `SiteKnowledgeIndex` is an actor and
        // rebuild is idempotent, so the two serialize and the later one simply refreshes from the
        // hydrated repo. Not awaited — nothing below needs it, and the assistant's tools read the
        // index lazily at call time.
        Task { [knowledgeIndex] in
            await knowledgeIndex.rebuild(siteID: resolved.id, projectRoot: resolved.sourceDirectory)
        }
        // Scan from the package ROOT (not Source/): SiteFileTree's adaptive layout detects the
        // `.anglesite` package here and resolves Source/ for Components/Styles plus the sibling
        // Config/ + Info.plist for the Metadata group. Handing it Source/ would hide Metadata.
        // Stop any prior navigator (window replay into the same instance) right before replacing it,
        // so its observe task doesn't leak and keep streaming for the stale site. Done here at the
        // deterministic replacement point rather than in `onChange(of: site?.id)`, which could race
        // this creation and stop the freshly-made navigator instead.
        navigator?.stop()
        let navModel = SiteNavigatorModel(graph: contentGraph)
        navModel.typedContentEnabled = editingSurfaces.typedContent
        // Rename is the one structural operation this model doesn't own (it's the navigator's
        // inline edit, also reached from File ▸ Rename…), so the navigator registers its own ⌘Z
        // record through this hook rather than duplicating the coordinator (#675).
        navModel.registerUndo = { [weak self] mutation in
            self?.contentUndoCoordinator.register(mutation)
        }
        navModel.start(site: currentSite)
        navigator = navModel
        graphExplorer.start(site: currentSite)
        // Before the network waits below. A window that closed while the site loaded must not start
        // follows that nothing can stop.
        if !isClosed, !Task.isCancelled { configureMastodonMove(for: currentSite) }
        oldPosts.configure(sourceDirectory: currentSite.sourceDirectory, configDirectory: currentSite.configDirectory)
        cleanup.configure(site: currentSite)
        reader.configure(site: currentSite)
        followers.configure(site: currentSite)
        await followers.loadPending()
        followers.startPendingPollingIfNeeded()
        communities.configure(site: currentSite)
        await moderation.configure(site: currentSite)
        contacts.configure(site: currentSite)
        domain.configure(site: currentSite)
        connectDomain.configure(site: currentSite)
        buyDomain.configure(site: currentSite)
        harden.configure(site: currentSite)
        qrCodes.configure(site: currentSite)
        domainConfigAudit.configure(site: currentSite)
        agentReadiness.configure(site: currentSite)
        // Cold-open path for any `PreviewSiteIntent` (#139) navigation; the already-open window
        // is handled reactively by `.onChange(of: router.pendingNavigation)` in `body`.
        applyPendingNavigation(for: resolved.id)
        applyPendingDesignInterviewRequest(for: resolved.id)
        applyPendingBlockedPublishRequest(for: resolved.id)
        await contentGraphRefresh.value
        let assistantSession = AssistantSessionAssembler.makeSession(
            for: currentSite,
            preview: preview,
            contentGraph: contentGraph,
            knowledgeIndex: knowledgeIndex,
            semanticRanker: semanticRanker,
            conventionsEngine: conventionsEngine,
            integrationService: integrationOps,
            proposals: assistantProposals,
            editReviewer: makeEditReviewer(
                sourceDirectory: currentSite.sourceDirectory, configDirectory: currentSite.configDirectory,
                siteID: currentSite.id),
            graphSnapshotProvider: { [weak self] in
                guard let self else { return SiteGraphExplorerSnapshot(nodes: [], edges: []) }
                return await MainActor.run { self.graphExplorer.snapshot }
            }
        )
        chat = assistantSession.chat
        preview.setEditObserver(
            assistantSession.editObserver,
            postProcess: assistantSession.editPostProcessor
        )
        deploy.onScanComplete = { [health] outcome in
            health.ingestDeployOutcome(outcome)
        }
        publish.refreshRemote(source: resolved.sourceDirectory)
        await deploy.loadLastPublished(configDirectory: resolved.configDirectory)
    }

    // MARK: - Invisible publishing (#357)

    /// Internal, with ``stopInvisiblePublishing()``, for tests; `loadAndStart()` is the only caller.
    func startInvisiblePublishing(for site: CurrentSite) {
        isGoneBack = nil
        invisiblePublish.start(
            for: site,
            publisher: { [weak self] in
                guard let self else { return .deferred(reason: "the site window closed") }
                return await self.performInvisiblePublish(siteID: site.id)
            },
            onStateChange: { [weak self] state in self?.invisiblePublishState = state },
            onPausedChange: { [weak self] paused in
                self?.isPublishingPaused = paused
                if paused { Task { _ = await self?.refreshLiveVersion() } }
            }
        )
    }

    func stopInvisiblePublishing() {
        invisiblePublish.stop()
        invisiblePublishState = .idle
        isPublishingPaused = false
        // Stopped alongside: both follow the same open site's `Source/` (#2555).
        designDocumentFollow.stop()
        // And this one commits changes to it (#2807).
        linkArchive.stop()
    }

    // MARK: - DESIGN.md follow (#2555)

    /// Tells the owner, without interrupting, that an edit to `DESIGN.md` changed the site's
    /// design (or couldn't), in the site-update banner. A banner still up from the site's open
    /// keeps its message and gains this one as a detail line, so neither is lost.
    private func designDocumentFollowed(_ outcome: DesignDocumentFollowOutcome, siteID: String) {
        guard site?.id == siteID else { return }
        let notice = outcome.notice
        if let current = siteUpdateNotice, current != lastDesignFollowNotice {
            siteUpdateNotice = SiteOpenUpdateNotice(
                message: current.message, details: current.details + [notice.message] + notice.details,
                publishMessage: current.publishMessage)
        } else {
            siteUpdateNotice = notice
            lastDesignFollowNotice = notice
        }
        if case .failure(let error)? = outcome.result {
            Task {
                await LogCenter.shared.append(
                    source: "design:\(siteID)", stream: .stderr,
                    text: "design: couldn't follow DESIGN.md: \(error)")
            }
        }
    }

    /// Whether Website ▸ Pause Automatic Publishing applies: a site is open, it has been
    /// published (pausing holds visitors on the last published version, so there must be one),
    /// and publishing isn't already paused.
    var canPauseAutomaticPublishing: Bool {
        site?.isValid == true && !isPublishingPaused
            && (deploy.lastPublished != nil || deploy.hasPublishedBefore)
    }

    /// Whether Website ▸ Resume Publishing applies.
    var canResumePublishing: Bool { site?.isValid == true && isPublishingPaused }

    /// Holds automatic publishing until the owner resumes (#2213, design doc §4). Edits keep
    /// being saved; they publish on resume.
    func pauseAutomaticPublishing() {
        Task {
            await setPublishingPaused(true)
            // The status line doesn't announce a pause (the action that paused it does), so
            // say it here.
            guard isPublishingPaused else { return }
            NSAccessibility.post(
                element: NSApp as Any, notification: .announcementRequested,
                userInfo: [
                    .announcement: String(localized: "Automatic publishing paused"),
                    .priority: NSAccessibilityPriorityLevel.high.rawValue,
                ])
        }
    }

    /// Resumes automatic publishing; changes made while paused publish at once.
    ///
    /// After going back, when the site's files hold newer work than the live version, it asks
    /// one question first (design doc §4): ``resumeQuestion``.
    func resumePublishing() {
        guard !resumeInFlight, resumeQuestion == nil else { return }
        resumeInFlight = true
        Task {
            defer { resumeInFlight = false }
            guard let site else { return }
            if let question = await newerWorkQuestion(for: site, publishesSite: false) {
                ask(question)
            } else {
                await resumeNow(publishingSiteFiles: false)
            }
        }
    }

    /// The question to ask before `site`'s newer work replaces the version visitors see, or `nil`
    /// when there's nothing to ask. Shared by Resume Publishing and Publish Site (#2486).
    private func newerWorkQuestion(for site: SiteStore.Site, publishesSite: Bool) async -> ResumeQuestion? {
        // An unsaved edit has to be on disk before deciding: otherwise it isn't counted as
        // newer work, and would land on top of the earlier version once publishing resumes.
        await saveAllEdits()
        await preview.syncContentFromHost()
        let (decision, newerWorkConfirmed) = await ResumeDecision.read(
            sourceDirectory: site.sourceDirectory, configDirectory: site.configDirectory)
        guard case .ask(let date, let restoring) = decision else { return nil }
        return ResumeQuestion(
            liveVersionDate: date, restoring: restoring, newerWorkConfirmed: newerWorkConfirmed,
            publishesSite: publishesSite)
    }

    /// The resume question (#2213 §4), while it's showing.
    struct ResumeQuestion: Equatable {
        let liveVersionDate: Date
        /// The commit "Keep … and Edit From There" restores; `nil` hides that choice.
        let restoring: String?
        /// Whether the site's files were checked and do hold newer work; `false` when they
        /// couldn't be read, so the question doesn't claim more than the app knows.
        var newerWorkConfirmed = true
        /// Whether Publish Site asked (#2486), so "Publish My Newer Changes" runs that publish.
        var publishesSite = false
    }

    var resumeQuestion: ResumeQuestion? {
        didSet { if let resumeQuestion { resumeQuestionPublishesSite = resumeQuestion.publishesSite } }
    }
    /// Which command the question is for, for its title. Outlives ``resumeQuestion``, so the title
    /// doesn't change while the alert closes.
    private(set) var resumeQuestionPublishesSite = false
    /// Set while ``resumePublishing()`` or ``deploySite()`` decides, so a repeated command doesn't
    /// run it twice.
    private var resumeInFlight = false
    /// Shown when "Keep … and Edit From There" couldn't put the site's pages back.
    var resumeFailureMessage: String?

    /// "Publish My Newer Changes": resumes, and publishes the site's files as they are. After
    /// Publish Site, that's the publish the owner asked for, which resumes automatic publishing
    /// as it starts (`deploy.onOwnerStartedPublish`).
    func publishNewerChanges(_ question: ResumeQuestion) {
        resumeQuestion = nil
        if question.publishesSite, canRunDeploy {
            startPublish()
            return
        }
        Task { await resumeNow(publishingSiteFiles: true) }
    }

    /// "Keep … and Edit From There": puts the site's files back to the live version's, as a new
    /// commit (the newer work stays in the history, #72), then resumes. Publishing stays paused
    /// if the files couldn't be put back.
    func keepLiveVersionAndEdit() {
        guard let question = resumeQuestion, let commit = question.restoring, let site else { return }
        resumeQuestion = nil
        Task {
            // Write any unsaved edit first, so it's kept in the history rather than saved over
            // the restored files afterwards. (A block-canvas edit landing mid-restore is refused
            // by its fast-forward-only import, #1851, rather than mixed in.)
            await saveAllEdits()
            let date = question.liveVersionDate.formatted(.iso8601)
            let result = await SourceRestore.restore(
                siteDirectory: site.sourceDirectory, toCommit: commit,
                message: "Go back to the version published \(date)",
                savingMessage: "Save changes before going back to the version published \(date)")
            switch result {
            case .success(let created):
                // The Navigator, the container's copy and the page on screen all catch up, as
                // after any other change to the site's files (#586, #1420).
                await navigator?.refreshNow()
                do {
                    try await preview.syncContentFromHostOrThrow()
                } catch SiteRuntimePersistenceError.runtimeNotRunning {
                    // No preview running; it starts from the restored files.
                } catch {
                    await LogCenter.shared.append(
                        source: "publish:\(site.id)", stream: .stderr,
                        text: "the preview couldn't catch up with the restored files: \(error.localizedDescription)") // owner-error-text: not shown (Debug pane)
                }
                preview.reloadPreview()
                await resumeNow(publishingSiteFiles: created != nil)
            case .failure(.failed(let reason)):
                await LogCenter.shared.append(
                    source: "publish:\(site.id)", stream: .stderr,
                    text: "couldn't put the site's files back to \(commit): \(reason)")
                resumeFailureMessage = String(localized: "Your pages couldn't be put back to that version. Nothing was lost, and publishing is still paused.")
            }
        }
    }

    private func resumeNow(publishingSiteFiles: Bool) async {
        await setPublishingPaused(false, publishingNow: true, publishingSiteFiles: publishingSiteFiles)
        // Announced here, when it happens, rather than when the next publish finishes (which
        // can take a while, or fail).
        guard !isPublishingPaused else { return }
        NSAccessibility.post(
            element: NSApp as Any, notification: .announcementRequested,
            userInfo: [
                .announcement: String(localized: "Publishing resumed"),
                .priority: NSAccessibilityPriorityLevel.high.rawValue,
            ])
    }

    /// `publishingNow`: when resuming, publish waiting changes at once (Resume Publishing) rather
    /// than on the normal schedule (Publish Site, which publishes itself).
    /// `goingBackFrom`: see ``InvisiblePublishQueue/pause(goingBackFrom:)``.
    private func setPublishingPaused(
        _ paused: Bool, goingBackFrom: String? = nil, publishingNow: Bool = false, publishingSiteFiles: Bool = false
    ) async {
        if let now = await invisiblePublish.setPaused(
            paused, goingBackFrom: goingBackFrom, publishingNow: publishingNow, publishingSiteFiles: publishingSiteFiles) {
            isPublishingPaused = now
            // The live version may have changed since the last pause.
            if now { await refreshLiveVersion() }
        }
    }

    // MARK: - Earlier versions (#2213)

    /// Whether Website ▸ Earlier Versions… applies: a site is open and has been published.
    var canShowEarlierVersions: Bool {
        site?.isValid == true && (deploy.lastPublished != nil || deploy.hasPublishedBefore)
    }

    /// Opens the Earlier Versions sheet.
    func showEarlierVersions() {
        guard let site, canShowEarlierVersions else { return }
        earlierVersions.performGoBack = { [weak self] entry, leavingPaused, onRebuild in
            guard let self else { return .failed }
            return await self.goBack(to: entry, leavingPaused: leavingPaused, onRebuild: onRebuild)
        }
        earlierVersions.isPublishingPaused = { [weak self] in self?.isPublishingPaused ?? false }
        Task { await earlierVersions.open(configDirectory: site.configDirectory) }
    }

    /// Goes back to `entry` (design doc §3–§4): pauses automatic publishing first, so no
    /// publish lands in the middle or right after, and leaves it paused on success, so newer
    /// changes don't replace the version the owner chose. On failure, publishing returns to how
    /// it was. Returns `nil` on success.
    ///
    /// `leavingPaused: false` (Undo Go Back, when publishing wasn't paused before the go-back it
    /// undoes) resumes publishing once it has gone back, so Undo puts things back as they were.
    /// `onRebuild` runs if the version has to be built again, which takes a while (#2483).
    func goBack(
        to entry: PublishHistoryEntry, leavingPaused: Bool = true, onRebuild: @MainActor () -> Void = {}
    ) async -> PublishGoBack.Failure? {
        guard let site else { return .notRestorable }
        let wasPaused = isPublishingPaused
        // Building a version again takes minutes, in which the owner can close the window or quit
        // (#2483). The saved pause then says that it is this go-back's, not the owner's.
        let newest = await PublishHistoryStore(configDirectory: site.configDirectory).entries().last?.deploymentID
        await setPublishingPaused(true, goingBackFrom: newest)
        // §3 step 1: never go back unpaused, or a waiting edit would publish over the version.
        guard isPublishingPaused else {
            await LogCenter.shared.append(
                source: "deploy:\(site.id)", stream: .stderr,
                text: "couldn't go back: automatic publishing couldn't be paused first (it hasn't started yet)")
            return .failed
        }
        let date = entry.publishedAt.formatted(.dateTime.weekday(.wide).month(.wide).day().hour().minute())
        if let failure = await deploy.goBack(
            to: entry, siteID: site.id, siteDirectory: site.sourceDirectory, configDirectory: site.configDirectory,
            message: String(localized: "Went back to the version from \(date)"),
            containerControlProvider: { [preview] in await preview.activeContainerControl() },
            isOtherWorkRunning: { [backup, audit] in backup.isRunning || audit.isRunning },
            onRebuild: onRebuild
        ) {
            if !wasPaused { await setPublishingPaused(false, publishingNow: true) }
            return failure
        }
        // Going back is newer than a publish that was waiting for the sheet to close.
        questionWaitingForSheet = nil
        await refreshLiveVersion()
        // The pause is the owner's from here on.
        await setPublishingPaused(leavingPaused, publishingNow: true)
        return nil
    }

    // MARK: - Share a Draft (#2781)

    var canShareDraft: Bool { site?.isValid == true }

    /// Opens the Share a Draft sheet.
    func showShareDraft() {
        guard let site, canShareDraft else { return }
        let draftSite = DraftSharing.Site(
            id: site.id, sourceDirectory: site.sourceDirectory, configDirectory: site.configDirectory)
        let sharing = deploy.draftSharing(for: draftSite.sourceDirectory)
        shareDraft.open(
            actions: .init(
                list: { await sharing.drafts(of: draftSite) },
                share: { [weak self] in await self?.share(draftSite) ?? .failure(.notReady) },
                delete: { await sharing.delete($0, of: draftSite) }),
            newDraftRefusal: deploy.newDraftRefusal(for: draftSite.sourceDirectory))
    }

    private func share(_ draftSite: DraftSharing.Site) async -> Result<SharedDraft, DraftSharing.Failure> {
        // The draft is built from what is saved, and the sheet covers the editors.
        if hasUnsavedEdits { await saveAllEdits() }
        guard site?.id == draftSite.id else { return .failure(.notReady) }
        guard !hasUnsavedEdits else { return .failure(.unsavedChanges) }
        let result = await deploy.shareDraft(
            of: draftSite,
            containerControlProvider: { [preview] in await preview.activeContainerControl() },
            isOtherWorkRunning: { [backup, audit] in backup.isRunning || audit.isRunning || isStartingPublish })
        // A background publish that came due meanwhile was put off, and nothing else tries it again.
        invisiblePublish.retryPendingIfDeployable()
        return result
    }

    /// Reads the publish history again, and returns whether the newest publish is a go-back.
    @discardableResult
    private func refreshLiveVersion() async -> Bool {
        isGoneBack = nil
        guard let site else { liveVersionDate = nil; return false }
        let entries = await PublishHistoryStore(configDirectory: site.configDirectory).entries()
        liveVersionDate = EarlierVersions.liveVersion(in: entries)?.publishedAt
        let goneBack = EarlierVersions.isGoneBack(in: entries)
        isGoneBack = goneBack
        return goneBack
    }

    private func performInvisiblePublish(siteID: String) async -> InvisiblePublishQueue.Result {
        guard let site, site.id == siteID else { return .deferred(reason: "the site is no longer open") }
        // #2315: the queue can begin a publish just before a pause reaches it; refuse that one.
        // The queue keeps the work pending and reports `.paused`, not this reason.
        guard !invisiblePublish.isPaused else { return .deferred(reason: "automatic publishing is paused") }
        guard !backup.isRunning, !audit.isRunning else {
            return .deferred(reason: "another site operation is running")
        }
        let pageRoutes = await contentGraph.pages(for: site.id).map(\.route)
        let postRoutes = await contentGraph.posts(for: site.id).compactMap(postAddress(for:))
        return await deploy.deployAutomatically(
            siteID: site.id,
            siteDirectory: site.sourceDirectory,
            configDirectory: site.configDirectory,
            currentRoutes: pageRoutes + postRoutes,
            containerControlProvider: { [preview] in await preview.activeContainerControl() },
            isOtherWorkRunning: { [backup, audit] in backup.isRunning || audit.isRunning },
            siteName: site.name
        )
    }

    // MARK: - Publishing and checking from Siri, Shortcuts and AppleScript (#2616)

    /// Lets a publish or a site check that starts outside this window run in it, while `siteID` is open here.
    /// Internal, with ``stopAnsweringRequests()``, for tests; `loadAndStart()` is the only caller.
    func startAnsweringRequests(for siteID: String, in registry: OpenSitePublisherRegistry = .shared) {
        stopAnsweringRequests()
        let registration = registry.register({ [weak self] onProgress in
            await self?.publishOnRequest(siteID: siteID, onProgress: onProgress)
        }, checker: { [weak self] onProgress in
            await self?.checkOnRequest(siteID: siteID, onProgress: onProgress)
        }, isReady: { [weak self] in
            await self?.preview.activeContainerControl() != nil
        }, for: siteID)
        openSiteRegistration = (registry, registration)
    }

    func stopAnsweringRequests() {
        guard let (registry, registration) = openSiteRegistration else { return }
        openSiteRegistration = nil
        registry.unregister(registration)
    }

    /// Publishes the open site as Publish Site does, without presenting anything. `nil` when this
    /// window doesn't show `siteID` any more. A pause stays as it is: whoever asked has already
    /// been told when the site shows an earlier version (#2604).
    private func publishOnRequest(siteID: String, onProgress: ProgressHandler?) async -> DeployCommand.Result? {
        guard let site, site.id == siteID else { return nil }
        if let publishRefusal { return .failed(reason: publishRefusal, exitCode: nil) }
        guard !backup.isRunning, !audit.isRunning else {
            return .failed(reason: DeployModel.NotReady.operationRunning.ownerReason, exitCode: nil)
        }
        let pageRoutes = await contentGraph.pages(for: site.id).map(\.route)
        let postRoutes = await contentGraph.posts(for: site.id).compactMap(postAddress(for:))
        return await deploy.deployOnRequest(
            siteID: site.id,
            siteDirectory: site.sourceDirectory,
            configDirectory: site.configDirectory,
            currentRoutes: pageRoutes + postRoutes,
            containerControlProvider: { [preview] in await preview.activeContainerControl() },
            isOtherWorkRunning: { [backup, audit] in backup.isRunning || audit.isRunning },
            siteName: site.name,
            onProgress: onProgress
        )
    }

    // MARK: - Move from Mastodon (#2671)

    private func configureMastodonMove(for site: CurrentSite) {
        let siteID = site.id
        mastodonMove.configure(
            site: .init(id: siteID, sourceDirectory: site.sourceDirectory, configDirectory: site.configDirectory),
            actions: .init(
                signIn: { page in
                    do {
                        return try await SiteMicropubSignIn().authenticate(
                            authorizeURL: page, callbackScheme: MastodonMoveModel.callbackScheme)
                    } catch is SiteWebAuthenticationCancelled {
                        return nil
                    }
                },
                publish: { [weak self] in
                    // Its own task: closing the window stops the assistant, but a publish that has
                    // begun runs to its end, like any other (#526).
                    let result = await Task { await self?.publishOnRequest(siteID: siteID, onProgress: nil) }.value
                    return MastodonMoveFailure.outcome(of: result)
                },
                openPage: { NSWorkspace.shared.open($0) },
                copy: {
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString($0, forType: .string)
                }))
    }

    /// Checks the open site as Check Site does, without opening the sheet. `nil` when this window
    /// doesn't show `siteID` any more.
    private func checkOnRequest(siteID: String, onProgress: ProgressHandler?) async -> AuditCommand.Result? {
        guard let site, site.id == siteID else { return nil }
        guard !isPublishingOrBackingUp else {
            return .failed(reason: AuditModel.busyReason, exitCode: nil, logTail: [])
        }
        // The owner's answer would start the publish while the check runs.
        guard !deploy.isWaitingForAnswerToPublish else {
            return .failed(reason: AuditModel.publishWaitingReason, exitCode: nil, logTail: [])
        }
        return await audit.auditOnRequest(
            siteID: site.id, siteDirectory: site.sourceDirectory,
            containerControlProvider: { [preview] in await preview.activeContainerControl() },
            isOtherWorkRunning: { isPublishingOrBackingUp || deploy.isWaitingForAnswerToPublish },
            onProgress: onProgress)
    }

    private var isPublishingOrBackingUp: Bool {
        deploy.isRunning || isStartingPublish || backup.isRunning
    }
}
