import AppKit
import Foundation
import Observation
import AnglesiteCore

/// What ``SitePublishing`` needs from the window that shows the site. `SiteWindowModel` is the one
/// implementation in the app.
@MainActor
protocol SitePublishingHost: AnyObject {
    /// The site the window shows now.
    var site: SiteStore.Site? { get }
    var deploy: DeployModel { get }
    /// Whether Publish Site can start now.
    var canRunDeploy: Bool { get }
    /// Why this site can't be published at all, in the owner's words, or `nil`.
    var publishRefusal: String? { get }
    /// The site's running container, for a publish that may outlive the window.
    var containerControlProvider: DeployModel.ContainerControlProvider { get }
    /// Whether a backup or a site check is running, for work that may outlive the window.
    var isBackupOrCheckRunning: @MainActor () -> Bool { get }
    /// The addresses of the site's pages and posts, which a publish compares with the last one's.
    func currentRoutes(of siteID: String) async -> [String]

    var hasUnsavedEdits: Bool { get }
    func saveAllEdits() async
    /// Brings the preview's copy of the site up to date with the files on disk.
    func syncContentFromHost() async
    /// Shows the site's files again after they were put back to an earlier version.
    func showRestoredFiles(of siteID: String) async
    /// Opens Publish for a site that several people edit. `false` when the site has one editor.
    func opensTeamPublish() -> Bool
}

/// Everything about putting an open site's changes online: Publish Site, automatic publishing with
/// its pause, going back to an earlier version, and sharing a draft.
///
/// `SiteWindowModel` owns one for as long as its window is open, and is its ``SitePublishingHost``.
/// `DeployModel` runs a publish; this type decides when one may start, and what to ask first.
@MainActor
@Observable
final class SitePublishing {
    /// Set by the window as soon as both exist. Work that has begun holds the window until it ends.
    @ObservationIgnored weak var host: (any SitePublishingHost)?
    /// Comes before the first publish when the owner has something to set up. Set by the window.
    @ObservationIgnored weak var setupWizard: SetupWizardModel?

    /// Owns the automatic-publish (#357) queue, file watcher and connectivity monitor.
    @ObservationIgnored private let invisiblePublish = InvisiblePublishCoordinator()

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
            isPublishing: host?.deploy.isChangingLiveSite ?? false,
            lastPublished: host?.deploy.lastPublished,
            hasPublishedBefore: host?.deploy.hasPublishedBefore ?? false,
            queueStateChangedAt: invisiblePublishStateChangedAt,
            isPaused: isPublishingPaused)
    }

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

    private var hasOpenSite: Bool { host?.site?.isValid == true }

    private var hasBeenPublished: Bool {
        guard let deploy = host?.deploy else { return false }
        return deploy.lastPublished != nil || deploy.hasPublishedBefore
    }

    // MARK: - Publish Site

    /// Publish Site. While publishing is paused after going back to an earlier version, and the
    /// site's files hold newer work, it asks the same question as Resume Publishing first, so one
    /// click can't replace the version the owner went back to (#2486).
    func deploySite() {
        guard let host, let site = host.site, host.canRunDeploy else { return }
        if host.opensTeamPublish() { return }
        guard isPublishingPaused else {
            startPublish(askingForSetup: !hasBeenPublished)
            return
        }
        guard !resumeInFlight, resumeQuestion == nil else { return }
        resumeInFlight = true
        Task {
            defer { resumeInFlight = false }
            // Read again rather than trust the flag: this decides whether to publish over a version.
            if await refreshLiveVersion(), let question = await newerWorkQuestion(for: site, in: host, publishesSite: true) {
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
        guard let host, host.canRunDeploy else {
            return "Your site isn't ready to publish yet. Wait for the preview to finish starting (or for the current task to end), then start your test."
        }
        guard !publishSiteMayAskFirst else {
            return "Your site is showing an earlier version. Close this and choose Publish Site to publish your latest changes, then start your test."
        }
        // The setup wizard can't show over the test's sheet, and a test needs visitors anyway.
        if !hasBeenPublished, setupWizard?.mayOpenBeforeFirstPublish == true {
            return "Your site isn't online yet. Close this and choose Publish Site, then start your test."
        }
        return host.deploy.deployUnavailableReason(siteDirectory: sourceDirectory)
    }

    /// True from Publish Site until `deploy` takes over, while the page list is read. A site check
    /// from outside the window must not start in between (#2616).
    private(set) var isStartingPublish = false

    /// Build, scan, and `cf deploy` — the container control is resolved by `DeployModel`
    /// itself, via the provider below, at the moment the deploy actually runs (#823).
    ///
    /// - Parameter askingForSetup: Whether the setup wizard may come first. It goes on to this publish itself.
    private func startPublish(askingForSetup: Bool = false) {
        guard let host, let site = host.site, host.canRunDeploy else { return }
        isStartingPublish = true
        Task { @MainActor in
            defer { isStartingPublish = false }
            if askingForSetup, await setupWizard?.opensBeforeFirstPublish() == true { return }
            host.deploy.deploy(
                siteID: site.id, siteDirectory: site.sourceDirectory,
                configDirectory: site.configDirectory, currentRoutes: await host.currentRoutes(of: site.id),
                containerControlProvider: host.containerControlProvider,
                siteName: site.name)
        }
    }

    // MARK: - Automatic publishing (#357)

    /// Starts automatic publishing for the site the window opened.
    func start(for site: CurrentSite) {
        isGoneBack = nil
        // With several people, half-finished work of each one would go public. They press Publish.
        guard !SharedSiteUpdater.isShared(configDirectory: site.configDirectory) else { return stop() }
        invisiblePublish.start(
            for: site,
            publisher: { [weak self] in
                guard let self else { return .deferred(reason: "the site window closed") }
                return await self.publishAutomatically(siteID: site.id)
            },
            onStateChange: { [weak self] state in self?.invisiblePublishState = state },
            onPausedChange: { [weak self] paused in
                self?.isPublishingPaused = paused
                if paused { Task { _ = await self?.refreshLiveVersion() } }
            }
        )
    }

    /// Stops automatic publishing. The window calls this before it shows another site, and when it closes.
    func stop() {
        invisiblePublish.stop()
        invisiblePublishState = .idle
        isPublishingPaused = false
    }

    /// Ends what only makes sense while the window shows. A publish that has begun runs to its end (#526).
    func windowIsClosing() {
        // Unlike a publish, a draft is no use to an owner who can't see its link.
        shareDraft.stop()
        // A command that was waiting for a sheet.
        questionWaitingForSheet = nil
    }

    /// Gives the site that the window shows now its own Share a Draft sheet, so that nothing that is
    /// still on its way for the last site reaches it.
    func startWithoutDrafts() {
        shareDraft.stop()
        shareDraft = ShareDraftModel()
    }

    /// Tries a waiting publish again, now that the site can be published.
    func retryPendingIfDeployable() {
        invisiblePublish.retryPendingIfDeployable()
    }

    /// Publish Site starts. It publishes itself, so automatic publishing resumes on its normal
    /// schedule (#2315).
    func ownerPublishStarted() async {
        await invisiblePublish.ownerPublishStarted()
        await setPublishingPaused(false)
    }

    /// Publish Site ended: see ``InvisiblePublishCoordinator/ownerPublishEnded(succeeded:)``.
    func ownerPublishEnded(succeeded: Bool) {
        invisiblePublish.ownerPublishEnded(succeeded: succeeded)
    }

    // MARK: - Pause and resume (#2213)

    /// Whether Website ▸ Pause Automatic Publishing applies: a site is open, it has been
    /// published (pausing holds visitors on the last published version, so there must be one),
    /// and publishing isn't already paused.
    var canPauseAutomaticPublishing: Bool {
        hasOpenSite && !isPublishingPaused && hasBeenPublished
    }

    /// Whether Website ▸ Resume Publishing applies.
    var canResumePublishing: Bool { hasOpenSite && isPublishingPaused }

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
            guard let host, let site = host.site else { return }
            if let question = await newerWorkQuestion(for: site, in: host, publishesSite: false) {
                ask(question)
            } else {
                await resumeNow(publishingSiteFiles: false)
            }
        }
    }

    /// The question to ask before `site`'s newer work replaces the version visitors see, or `nil`
    /// when there's nothing to ask. Shared by Resume Publishing and Publish Site (#2486).
    private func newerWorkQuestion(
        for site: SiteStore.Site, in host: any SitePublishingHost, publishesSite: Bool
    ) async -> ResumeQuestion? {
        // An unsaved edit has to be on disk before deciding: otherwise it isn't counted as
        // newer work, and would land on top of the earlier version once publishing resumes.
        await host.saveAllEdits()
        await host.syncContentFromHost()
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
        if question.publishesSite, host?.canRunDeploy == true {
            startPublish()
            return
        }
        Task { await resumeNow(publishingSiteFiles: true) }
    }

    /// "Keep … and Edit From There": puts the site's files back to the live version's, as a new
    /// commit (the newer work stays in the history, #72), then resumes. Publishing stays paused
    /// if the files couldn't be put back.
    func keepLiveVersionAndEdit() {
        guard let question = resumeQuestion, let commit = question.restoring, let host, let site = host.site else { return }
        resumeQuestion = nil
        Task {
            // Write any unsaved edit first, so it's kept in the history rather than saved over
            // the restored files afterwards. (A block-canvas edit landing mid-restore is refused
            // by its fast-forward-only import, #1851, rather than mixed in.)
            await host.saveAllEdits()
            let date = question.liveVersionDate.formatted(.iso8601)
            let result = await SourceRestore.restore(
                siteDirectory: site.sourceDirectory, toCommit: commit,
                message: "Go back to the version published \(date)",
                savingMessage: "Save changes before going back to the version published \(date)")
            switch result {
            case .success(let created):
                await host.showRestoredFiles(of: site.id)
                await resumeNow(publishingSiteFiles: created != nil)
            case .failure(.failed(let reason)):
                await LogCenter.shared.append(
                    source: "publish:\(site.id)", level: .error,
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
    func setPublishingPaused(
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
        hasOpenSite && hasBeenPublished
    }

    /// Opens the Earlier Versions sheet.
    func showEarlierVersions() {
        guard let site = host?.site, canShowEarlierVersions else { return }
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
        guard let host, let site = host.site else { return .notRestorable }
        let wasPaused = isPublishingPaused
        // Building a version again takes minutes, in which the owner can close the window or quit
        // (#2483). The saved pause then says that it is this go-back's, not the owner's.
        let newest = await PublishHistoryStore(configDirectory: site.configDirectory).entries().last?.deploymentID
        await setPublishingPaused(true, goingBackFrom: newest)
        // §3 step 1: never go back unpaused, or a waiting edit would publish over the version.
        guard isPublishingPaused else {
            await LogCenter.shared.append(
                source: "deploy:\(site.id)", level: .error,
                text: "couldn't go back: automatic publishing couldn't be paused first (it hasn't started yet)")
            return .failed
        }
        let date = entry.publishedAt.formatted(.dateTime.weekday(.wide).month(.wide).day().hour().minute())
        if let failure = await host.deploy.goBack(
            to: entry, siteID: site.id, siteDirectory: site.sourceDirectory, configDirectory: site.configDirectory,
            message: String(localized: "Went back to the version from \(date)"),
            containerControlProvider: host.containerControlProvider,
            isOtherWorkRunning: host.isBackupOrCheckRunning,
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

    var canShareDraft: Bool { hasOpenSite }

    /// Opens the Share a Draft sheet.
    func showShareDraft() {
        guard let host, let site = host.site, canShareDraft else { return }
        let draftSite = DraftSharing.Site(
            id: site.id, sourceDirectory: site.sourceDirectory, configDirectory: site.configDirectory)
        let sharing = host.deploy.draftSharing(for: draftSite.sourceDirectory)
        shareDraft.open(
            actions: .init(
                list: { await sharing.drafts(of: draftSite) },
                share: { [weak self] in await self?.share(draftSite) ?? .failure(.notReady) },
                delete: { await sharing.delete($0, of: draftSite) }),
            newDraftRefusal: host.deploy.newDraftRefusal(for: draftSite.sourceDirectory))
    }

    private func share(_ draftSite: DraftSharing.Site) async -> Result<SharedDraft, DraftSharing.Failure> {
        // The draft is built from what is saved, and the sheet covers the editors.
        guard let host else { return .failure(.notReady) }
        if host.hasUnsavedEdits { await host.saveAllEdits() }
        guard host.site?.id == draftSite.id else { return .failure(.notReady) }
        guard !host.hasUnsavedEdits else { return .failure(.unsavedChanges) }
        let isBackupOrCheckRunning = host.isBackupOrCheckRunning
        let result = await host.deploy.shareDraft(
            of: draftSite,
            containerControlProvider: host.containerControlProvider,
            isOtherWorkRunning: { isBackupOrCheckRunning() || isStartingPublish })
        // A background publish that came due meanwhile was put off, and nothing else tries it again.
        invisiblePublish.retryPendingIfDeployable()
        return result
    }

    /// Reads the publish history again, and returns whether the newest publish is a go-back.
    @discardableResult
    private func refreshLiveVersion() async -> Bool {
        isGoneBack = nil
        guard let site = host?.site else { liveVersionDate = nil; return false }
        let entries = await PublishHistoryStore(configDirectory: site.configDirectory).entries()
        liveVersionDate = EarlierVersions.liveVersion(in: entries)?.publishedAt
        let goneBack = EarlierVersions.isGoneBack(in: entries)
        isGoneBack = goneBack
        return goneBack
    }

    private func publishAutomatically(siteID: String) async -> InvisiblePublishQueue.Result {
        guard let host, let site = host.site, site.id == siteID else {
            return .deferred(reason: "the site is no longer open")
        }
        // #2315: the queue can begin a publish just before a pause reaches it; refuse that one.
        // The queue keeps the work pending and reports `.paused`, not this reason.
        guard !invisiblePublish.isPaused else { return .deferred(reason: "automatic publishing is paused") }
        guard !host.isBackupOrCheckRunning() else {
            return .deferred(reason: "another site operation is running")
        }
        return await host.deploy.deployAutomatically(
            siteID: site.id,
            siteDirectory: site.sourceDirectory,
            configDirectory: site.configDirectory,
            currentRoutes: await host.currentRoutes(of: site.id),
            containerControlProvider: host.containerControlProvider,
            isOtherWorkRunning: host.isBackupOrCheckRunning,
            siteName: site.name
        )
    }

    // MARK: - Publishing from Siri, Shortcuts and AppleScript (#2616)

    /// Publishes the open site as Publish Site does, without presenting anything. `nil` when this
    /// window doesn't show `siteID` any more. A pause stays as it is: whoever asked has already
    /// been told when the site shows an earlier version (#2604).
    func publishOnRequest(siteID: String, onProgress: ProgressHandler?) async -> DeployCommand.Result? {
        guard let host, let site = host.site, site.id == siteID else { return nil }
        if let refusal = host.publishRefusal { return .failed(reason: refusal, exitCode: nil) }
        guard !host.isBackupOrCheckRunning() else {
            return .failed(reason: DeployModel.NotReady.operationRunning.ownerReason, exitCode: nil)
        }
        return await host.deploy.deployOnRequest(
            siteID: site.id,
            siteDirectory: site.sourceDirectory,
            configDirectory: site.configDirectory,
            currentRoutes: await host.currentRoutes(of: site.id),
            containerControlProvider: host.containerControlProvider,
            isOtherWorkRunning: host.isBackupOrCheckRunning,
            siteName: site.name,
            onProgress: onProgress
        )
    }
}
