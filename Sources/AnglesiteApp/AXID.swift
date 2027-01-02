import AnglesiteCore

/// Stable accessibility identifiers for AX-driven automation (#1535).
///
/// Never user-visible and never localized: VoiceOver reads `accessibilityLabel`s, while these
/// strings exist so UI automation (System Events / AXUIElement scripts today, an XCUITest
/// target if one lands) can address controls without depending on localized, wording-sensitive
/// labels. See `docs/testing-macos-app.md` § Accessibility identifiers.
///
/// Naming: dotted `<surface>.<control>` paths with camelCase segments — `navigator.list`,
/// `debug.sourceFilter`.
/// Site-window toolbar controls derive theirs from `SiteToolbarItemID` so the two stable-ID
/// namespaces can never drift apart. Like those customization IDs, values are frozen once
/// shipped — automation scripts key off them (`AXIDTests` enforces format and uniqueness).
enum AXID {
    /// Identifier for a site-window toolbar control, derived from its frozen customization ID
    /// (`SiteToolbarItemIDTests` freezes the raw values).
    static func toolbar(_ id: SiteToolbarItemID) -> String { "toolbar.\(id.rawValue)" }

    // MARK: Site navigator (sidebar)

    static let navigatorList = "navigator.list"
    static let navigatorRenameField = "navigator.renameField"

    // MARK: Sites launcher

    /// The launcher's site list (#1641) — automation selects a row and performs `AXShowMenu` on it.
    static let launcherList = "launcher.list"

    // MARK: Shared sheet chrome

    /// The title/subtitle group every `SheetHeader`-based sheet and drawer renders; automation
    /// reads its accessibility label to learn which sheet is frontmost.
    static let sheetHeader = "sheet.header"

    // MARK: Site-update notice banner (#1962)

    /// The non-blocking "Anglesite updated the parts of this site it maintains" banner docked
    /// above the site content — automation reads its label to confirm the site-open migration
    /// reported (rather than blocked on a sheet).
    static let siteUpdateNoticeBanner = "siteUpdateNotice.banner"
    /// The banner's Publish Site button, for an update that visitors get only then (#2642).
    static let siteUpdateNoticePublish = "siteUpdateNotice.publish"

    /// The EmDash-site banner saying pages are being held back from readers (#2097).
    static let withheldPagesBanner = "withheldPages.banner"

    // MARK: Main-pane takeover header (#714 v2 slice 2)

    /// The title group `MainPaneTakeoverHeader` renders for every takeover (Editor/Settings,
    /// Graph, Cleanup) — same one-shared-id-per-family convention as `sheetHeader` above:
    /// automation reads its label to learn which takeover is frontmost.
    static let mainPaneTakeoverHeader = "mainPaneTakeover.header"
    /// `MainPaneTakeoverHeader`'s Done control — a stable, non-localized way to drive "return to
    /// canvas" without depending on the (localized) "Done" label.
    static let mainPaneTakeoverDone = "mainPaneTakeover.done"

    // MARK: Website Settings takeover (#1751)

    /// The Settings tab picker — `PlistEditorView.tabBar`'s accessibility representation, whose
    /// segments are otherwise only addressable by their localized tab names.
    static let settingsTabs = "settings.tabs"
    /// The Menu tab's list of links and folders (#2945).
    static let settingsMenuList = "settings.menu.list"
    /// The Menu tab's Add button.
    static let settingsMenuAdd = "settings.menu.add"
    /// The Workers tab's Cloudflare-dashboard deep links.
    static let settingsWorkersLogs = "settings.workers.logs"
    /// The Workers tab's "Issues" dashboard link (#2095), shown while Worker error tracking is on.
    static let settingsWorkersIssues = "settings.workers.issues"
    /// The Workers tab's one-time error-report setup guide (#2095 slice 3).
    static let settingsWorkersIssuesSetup = "settings.workers.issuesSetup"
    static let settingsWorkersAnalytics = "settings.workers.analytics"
    /// The Workers tab's button for a site that has no server code (#2773).
    static let settingsAddServerCode = "settings.workers.addServerCode"
    /// The Workers tab's Moved From field and its Add button (#2568).
    static let settingsMovedFromField = "settings.workers.movedFrom.field"
    static let settingsMovedFromAdd = "settings.workers.movedFrom.add"
    /// The button there that opens the Move from Mastodon assistant (#2671).
    static let settingsMoveFromMastodon = "settings.workers.movedFrom.assistant"
    /// The switch there that lets in posting apps without a bound sign-in (#2686).
    static let settingsPostingApps = "settings.workers.postingApps"
    /// The switch there that lets Mastodon apps make changes.
    static let settingsMastodonApps = "settings.workers.mastodonApps"
    /// The buttons there that copy the site owner password and make a new one (#2707).
    static let settingsOwnerPasswordCopy = "settings.workers.ownerPassword.copy"
    static let settingsOwnerPasswordNew = "settings.workers.ownerPassword.new"
    /// The Social tab's button that copies the site's own address (#2667).
    static let settingsCopySiteAddress = "settings.social.siteAddress.copy"
    /// The Social tab's button that copies the address to enter in Gravatar (#2695).
    static let settingsCopyGravatarAddress = "settings.social.gravatarAddress.copy"
    /// A Workers-tab row's activation switch, keyed by the catalog's worker id
    /// (`WorkerDescriptor.id`, e.g. `solid-pod`) — stable and non-localized, unlike the
    /// catalog-supplied display name that is the switch's only label.
    static func settingsWorkerToggle(_ workerID: String) -> String { "settings.workers.toggle.\(workerID)" }
    /// A Workers-tab row's status cell, keyed the same way: the "Inactive — not used" text, the
    /// "Active — used on N pages" popover button, or the switch's On/Off text — whichever the row
    /// renders. One id per row, so automation reads the row's state without knowing which shape it
    /// took.
    static func settingsWorkerStatus(_ workerID: String) -> String { "settings.workers.status.\(workerID)" }
    /// The Website tab's Keep links to other sites working switch (#2807), and the sites it leaves out.
    static let settingsLinkArchiveToggle = "settings.linkArchive.enabled"
    static let settingsLinkArchiveExcludedSites = "settings.linkArchive.excludedSites"
    /// The Website tab's Typography switch (#2557): whether the site's build fixes punctuation.
    static let settingsTypographyToggle = "settings.typography.enabled"
    /// One Typography rule's checkbox, keyed by polytypo's rule id (`quotes`, `quote-punctuation`,
    /// …) — stable and non-localized, and hyphenated like the per-worker family above.
    static func settingsTypographyRule(_ rule: String) -> String { "settings.typography.rule.\(rule)" }
    /// The Typography group's "Check my writing for plain quotes" checkbox (#2557):
    /// `typography.sourceCheck`.
    static let settingsTypographySourceCheck = "settings.typography.sourceCheck"

    // MARK: Debug pane

    static let debugSourceFilter = "debug.sourceFilter"
    /// One severity's filter, keyed by the console standard's own name for it.
    static func debugSeverityFilter(_ severity: String) -> String { "debug.severity.\(severity)" }
    static let debugSearchField = "debug.search"
    static let debugPauseToggle = "debug.pause"
    static let debugAutoScrollToggle = "debug.autoScroll"
    static let debugClearButton = "debug.clear"
    static let debugCopyButton = "debug.copy"
    static let debugSaveButton = "debug.save"
    /// The Server section's headline and the Local Workers subheading beneath it — both AX
    /// headings (#1752), so the Debug window's heading rotor has somewhere to land.
    static let debugServerHeader = "debug.serverHeader"
    static let debugLocalWorkersHeader = "debug.localWorkersHeader"

    /// A Local Workers row and its parts, keyed by the owning site's stable id
    /// (`WorkersDevSession.siteID`; a site has at most one dev session, so it is the row identity).
    /// `debugWorkerRow` is the `.contain` group labelled with the site name; the rest are the
    /// controls inside it. The URL link and copy button exist only while the session is
    /// `.running` with a URL; the failure text only while it is `.failed`.
    static func debugWorkerRow(_ siteID: String) -> String { "debug.worker.\(siteID)" }
    static func debugWorkerName(_ siteID: String) -> String { "debug.worker.\(siteID).name" }
    static func debugWorkerStatus(_ siteID: String) -> String { "debug.worker.\(siteID).status" }
    static func debugWorkerURL(_ siteID: String) -> String { "debug.worker.\(siteID).url" }
    static func debugWorkerCopy(_ siteID: String) -> String { "debug.worker.\(siteID).copy" }
    static func debugWorkerFailure(_ siteID: String) -> String { "debug.worker.\(siteID).failure" }

    // MARK: Developer tools (#1964)

    /// Settings ▸ Advanced ▸ "Show developer tools" — the one toggle behind which every code
    /// editor and the Safari bridge setup live (`DeveloperToolsVisibility`).
    static let settingsDeveloperToolsToggle = "settings.developerTools.toggle"
    /// Settings ▸ Advanced ▸ Developer Tools ▸ "Track errors in your site's Workers" (#2095) —
    /// shown only while developer tools are on (`DeveloperToolsVisibility.showsWorkerIssuesSetting`).
    static let settingsWorkerIssuesToggle = "settings.developerTools.workerIssues"

    // MARK: Safari MCP Bridge (#1910)

    /// The Safari MCP Bridge section's "Bridge port" text field.
    static let settingsSafariMCPBridgePort = "settings.safariMCPBridge.port"
    /// The Safari MCP Bridge section's connection status row (`SafariMCPBridgeStatusRow`) —
    /// covers the reachability label and the "Check Again" button together.
    static let settingsSafariMCPBridgeStatus = "settings.safariMCPBridge.status"

    // MARK: Contacts (#2733)

    static let contactsCopyPrivateFeedAddress = "contacts.copyPrivateFeedAddress"
    /// The Bluesky handle in the sheet that adds or edits a contact (#1237).
    static let contactsAccountField = "contacts.accountField"

    // MARK: New Site (#2106)

    /// The New Site chooser's EmDash choice: set up a new one, or connect one the owner has.
    static let newSiteEmDashSetup = "newSite.emdashSetup"
    /// The New Site chooser's picker of the owner's existing EmDash sites.
    static let newSiteEmDashSite = "newSite.emdashSite"

    // MARK: Publish Site (#2116)

    /// The Workers plan question's answers, asked once the first time an EmDash site publishes.
    static let deployWorkersPlanPaid = "deploy.workersPlan.paid"
    static let deployWorkersPlanFree = "deploy.workersPlan.free"
    /// The Website inspector's toggle that changes that answer later.
    static let websiteInspectorWorkersPaidPlan = "websiteInspector.workersPaidPlan"
    /// Copies the code that shows that a copied website is the owner's (#1615).
    static let deployWebsiteProofCopyCode = "deploy.websiteProof.copyCode"

    // MARK: Move from Mastodon (#2671)

    static let mastodonMoveHandle = "mastodonMove.handle"
    static let mastodonMoveSignIn = "mastodonMove.signIn"
    static let mastodonMoveCopyProfile = "mastodonMove.copyProfile"
    static let mastodonMoveFollowAgain = "mastodonMove.followAgain"
    static let mastodonMoveConfirm = "mastodonMove.confirm"
    static let mastodonMoveOpenPage = "mastodonMove.openPage"
    static let mastodonMoveCloseServer = "mastodonMove.closeServer"

    // MARK: Keep Old Mastodon Posts (#2693)

    static let oldPostsChoose = "oldPosts.choose"
    static let oldPostsAdd = "oldPosts.add"
    static let oldPostsRemove = "oldPosts.remove"
    static let oldPostsKeepAddresses = "oldPosts.keepAddresses"

    /// Every hand-assigned identifier, for `AXIDTests`' uniqueness/format checks (the
    /// toolbar family is generated from `SiteToolbarItemID`, and the per-worker / per-site
    /// families above from their stable ids; each is frozen by its own formatting test).
    static let allStatic: [String] = [
        navigatorList, navigatorRenameField,
        launcherList,
        sheetHeader,
        siteUpdateNoticeBanner, siteUpdateNoticePublish,
        withheldPagesBanner,
        mainPaneTakeoverHeader, mainPaneTakeoverDone,
        settingsTabs, settingsMenuList, settingsMenuAdd, settingsWorkersLogs, settingsWorkersAnalytics,
        settingsWorkersIssues, settingsWorkersIssuesSetup, settingsAddServerCode, settingsTypographyToggle,
        settingsLinkArchiveToggle, settingsLinkArchiveExcludedSites,
        settingsMovedFromField, settingsMovedFromAdd, settingsMoveFromMastodon, settingsPostingApps,
        settingsMastodonApps,
        settingsOwnerPasswordCopy, settingsOwnerPasswordNew,
        settingsCopySiteAddress, settingsCopyGravatarAddress,
        mastodonMoveHandle, mastodonMoveSignIn, mastodonMoveCopyProfile, mastodonMoveFollowAgain,
        mastodonMoveConfirm, mastodonMoveOpenPage, mastodonMoveCloseServer,
        oldPostsChoose, oldPostsAdd, oldPostsRemove, oldPostsKeepAddresses,
        settingsTypographySourceCheck,
        debugSourceFilter, debugSearchField,
        debugPauseToggle, debugAutoScrollToggle,
        debugClearButton, debugCopyButton, debugSaveButton,
        debugServerHeader, debugLocalWorkersHeader,
        settingsDeveloperToolsToggle, settingsWorkerIssuesToggle,
        settingsSafariMCPBridgePort, settingsSafariMCPBridgeStatus,
        contactsCopyPrivateFeedAddress, contactsAccountField,
        newSiteEmDashSetup, newSiteEmDashSite,
        deployWorkersPlanPaid, deployWorkersPlanFree, deployWebsiteProofCopyCode, websiteInspectorWorkersPaidPlan,
    ]
}
