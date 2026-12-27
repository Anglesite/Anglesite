import AnglesiteCore
import AnglesiteIOS

/// The commands of the iPad menu bar and hardware keyboard (#1435): what each one does, and when it
/// can. An open "Edit Site" session covers the whole window, so while one is open the commands act on
/// it, and the ones for posts are off. `MobileCommands` in the app target only names them and gives
/// them their keys.
extension SiteShellModel {
    /// The session on screen, or `nil` while the posts are.
    public var presentedEditSession: EditSessionModel? {
        editingSite.flatMap(editSession(for:))
    }

    /// The session on screen, unless its publish sheet covers it.
    private var frontEditSession: EditSessionModel? {
        presentedEditSession.flatMap { $0.isPublishPresented ? nil : $0 }
    }

    /// The composer on screen, when it can take a send: none is under way, and no question about a
    /// conflict is open.
    private var sendableComposer: PostComposerModel? {
        guard editingSite == nil, let composer, !composer.phase.isSending, !composer.phase.isConflict
        else { return nil }
        return composer
    }

    // MARK: - Posts

    /// Whether New Post can start one.
    public var canStartNewPost: Bool { editingSite == nil && sessionState == .ready }

    /// Whether Save Draft has a post to save.
    public var canSaveDraft: Bool { sendableComposer != nil }

    /// Saves the open post to the site as a draft, then refreshes the list.
    public func saveDraft() async {
        guard let composer = sendableComposer else { return }
        await composer.saveDraft()
        await refreshPosts(afterSending: composer)
    }

    private func refreshPosts(afterSending composer: PostComposerModel) async {
        if composer.phase.didSend { await postList?.refresh() }
    }

    // MARK: - Publish

    /// What Publish acts on.
    public enum PublishTarget: Equatable, Sendable {
        /// The post in the composer.
        case post
        /// The whole site, through the session's publish sheet.
        case site
    }

    /// What Publish would act on now.
    public var publishTarget: PublishTarget { editingSite == nil ? .post : .site }

    /// Whether Publish can act.
    public var canPublish: Bool {
        switch publishTarget {
        case .post: sendableComposer != nil
        case .site: frontEditSession?.publishing != nil
        }
    }

    /// Publishes the open post, or opens the session's publish sheet, as the button on screen does.
    public func publish() async {
        switch publishTarget {
        case .post:
            guard let composer = sendableComposer else { return }
            await composer.publish()
            await refreshPosts(afterSending: composer)
        case .site:
            guard canPublish else { return }
            frontEditSession?.isPublishPresented = true
        }
    }

    // MARK: - The session

    /// Whether Edit Site or Show Posts can act: there is a site, and no publish sheet is in front.
    public var canToggleEditSession: Bool {
        editingSite == nil ? selectedSite != nil : frontEditSession != nil
    }

    /// Opens the selected site's session, or goes back to its posts and leaves the session warm.
    public func toggleEditSession() {
        guard canToggleEditSession else { return }
        if editingSite != nil {
            editingSite = nil
        } else if let site = selectedSite {
            presentEditSession(for: site)
        }
    }

    /// Whether Stop Editing has a session to end.
    public var canStopEditing: Bool { frontEditSession?.isSessionActive == true }

    /// Ends the session on screen and goes back to the posts.
    public func stopEditing() async {
        guard canStopEditing, let site = editingSite, let session = frontEditSession else { return }
        await session.stop()
        if editingSite == site { editingSite = nil }
    }

    // MARK: - Reload, Back, Forward

    /// The live preview that Reload, Back, and Forward act on, if one is on screen.
    private var frontPreview: PreviewNavigationModel? {
        frontEditSession.flatMap { $0.navigation.hasPage ? $0.navigation : nil }
    }

    /// Whether Reload can act: on the live preview, or on the list of posts.
    public var canReload: Bool {
        editingSite == nil ? sessionState == .ready : frontPreview != nil
    }

    /// Reloads the live preview, or the list of posts while no session is on screen.
    public func reload() async {
        guard canReload else { return }
        if editingSite == nil {
            await postList?.refresh()
        } else {
            frontPreview?.reload()
        }
    }

    /// Whether Back has a page to go to.
    public var canGoBack: Bool { frontPreview?.canGoBack == true }

    /// Goes back in the live preview.
    public func goBack() { frontPreview?.goBack() }

    /// Whether Forward has a page to go to.
    public var canGoForward: Bool { frontPreview?.canGoForward == true }

    /// Goes forward in the live preview.
    public func goForward() { frontPreview?.goForward() }
}
