import AppKit
import Foundation
import Observation
import AnglesiteCore

/// Drives the Reader pane (Website ▸ Reader…, V-4.3 #365): sign in to the site's own deployed
/// IndieAuth server, follow a feed, and render the resulting Microsub timeline. App glue only —
/// protocol logic lives in `AnglesiteCore` (`SiteIndieAuthClient`, `MicrosubClient`, `DPoPKeyPair`).
@MainActor
@Observable
final class MicrosubReaderModel {
    enum SignInState: Equatable {
        case signedOut
        /// The authorize URL is open in the system browser; waiting on the user to paste back the
        /// callback URL from the address bar (see `SiteIndieAuthLoopback`'s doc comment for why
        /// there's no automatic capture).
        case awaitingCallback
        case signedIn(me: String)
    }

    private(set) var signInState: SignInState = .signedOut
    private(set) var channels: [MicrosubChannel] = []
    private(set) var selectedChannelID: String?
    private(set) var timeline: [MicrosubTimelineEntry] = []
    private(set) var isLoading = false
    /// The failure the alert shows (#2292): an owner-phrased three-part `summary` (what
    /// happened, what is safe, the next step) and the thrown error as `detail`, which the alert's
    /// Show Details button opens. Set through ``showError(_:_:)``; cleared by ``dismissError()``.
    private(set) var errorFailure: OwnerFacingCopy.Failure?
    /// The alert title: what couldn't be done, in the owner's terms.
    private(set) var errorTitle = String(localized: "Couldn't Finish That")
    /// The owner summary of `errorFailure`; `errorMessageDetail` holds its Show Details text.
    var errorMessage: String? { errorFailure?.summary }
    var errorMessageDetail: String? { errorFailure?.detail }
    /// What the alert's Try Again button runs, for a failure whose next step is to repeat the
    /// same load (#2326 review): choosing Website ▸ Reader… again doesn't reload a pane that's
    /// already showing, so the copy can't send the owner there. `nil` hides the button.
    private(set) var errorRetry: (@MainActor () async -> Void)?
    var followURLText = ""
    var pastedCallbackText = ""

    private var siteID: String?
    private var siteURL: URL?
    private let secretStore: any SecretStore
    private let indieAuthClient: SiteIndieAuthClient
    private let microsubTransport: MicrosubClient.Transport
    private var pendingAuthRequest: SiteIndieAuthRequest?
    private var microsubClient: MicrosubClient?

    init(
        secretStore: any SecretStore = PlatformSecretStore.make(),
        indieAuthClient: SiteIndieAuthClient = SiteIndieAuthClient(),
        microsubTransport: @escaping MicrosubClient.Transport = MicrosubClient.defaultTransport
    ) {
        self.secretStore = secretStore
        self.indieAuthClient = indieAuthClient
        self.microsubTransport = microsubTransport
    }

    /// Records which site this reader talks to and restores an already-signed-in session from the
    /// Keychain, if any. No network I/O. Called once per site open from
    /// `SiteWindowModel.loadAndStart()`, mirroring `ProjectCleanupModel.configure(site:)`.
    func configure(site: CurrentSite) {
        siteID = site.id
        siteURL = DeployCoordinator.resolveSiteURL(siteDirectory: site.sourceDirectory).flatMap { URL(string: $0) }
        restoreSession()
    }

    private func restoreSession() {
        guard let siteID, let siteURL,
              let token = try? secretStore.readIndieAuthAccessToken(siteID: siteID), !token.isEmpty,
              let keyPair = try? secretStore.readIndieAuthDPoPKeyPair(siteID: siteID)
        else { return }
        // The exact `me` claim isn't persisted separately from the token — the site's own origin
        // is what it always canonicalizes to for a single-owner endpoint, so it's a fine display
        // value without a second Keychain round-trip.
        signInState = .signedIn(me: siteURL.absoluteString)
        microsubClient = MicrosubClient(
            endpoint: siteURL.appendingPathComponent("microsub"), accessToken: token, dpopKeyPair: keyPair,
            transport: microsubTransport
        )
    }

    var canStartSignIn: Bool { siteURL != nil && signInState == .signedOut }

    /// Starts sign-in: builds the authorize URL against the site's own IndieAuth server and opens
    /// it in the system browser. The server redirects the browser to a loopback URL nothing is
    /// listening on; the user copies that final URL from the address bar into `pastedCallbackText`
    /// and calls `completeSignIn()`.
    func startSignIn() async {
        guard let siteURL else {
            showError(String(localized: "Couldn't Start Sign-In"), message: String(localized: "This site has no known public URL yet. Publish it at least once, then try again."))
            return
        }
        dismissError()
        do {
            let request = try await indieAuthClient.makeAuthorizationRequest(
                siteURL: siteURL,
                scope: SiteIndieAuthLoopback.microsubScope,
                clientID: SiteIndieAuthLoopback.clientID,
                redirectURI: SiteIndieAuthLoopback.redirectURI
            )
            pendingAuthRequest = request
            signInState = .awaitingCallback
            NSWorkspace.shared.open(request.authorizeURL)
        } catch {
            showError(String(localized: "Couldn't Start Sign-In"), OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't start signing in to your site."),
                safe: String(localized: "Nothing was changed."),
                next: String(localized: "Try again."),
                error: error))
        }
    }

    /// Completes sign-in from the callback URL the user pasted into `pastedCallbackText`.
    func completeSignIn() async {
        guard let request = pendingAuthRequest, let siteID, let siteURL else { return }
        let trimmed = pastedCallbackText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let callbackURL = URL(string: trimmed), !trimmed.isEmpty else {
            showError(String(localized: "Couldn't Sign In"), message: String(localized: "That doesn't look like a web address. Copy the whole address from your browser's address bar, then paste it again."))
            return
        }
        dismissError()
        do {
            let code = try SiteIndieAuthClient.authorizationCode(from: callbackURL, matching: request)
            let keyPair = DPoPKeyPair()
            let token = try await indieAuthClient.exchange(code: code, for: request, dpopKeyPair: keyPair)
            try secretStore.writeIndieAuthAccessToken(token.accessToken, siteID: siteID)
            try secretStore.writeIndieAuthDPoPKeyPair(keyPair, siteID: siteID)
            pendingAuthRequest = nil
            pastedCallbackText = ""
            signInState = .signedIn(me: token.me)
            microsubClient = MicrosubClient(
                endpoint: siteURL.appendingPathComponent("microsub"),
                accessToken: token.accessToken, dpopKeyPair: keyPair,
                transport: microsubTransport
            )
        } catch {
            showError(String(localized: "Couldn't Sign In"), OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't finish signing in to your site."),
                safe: String(localized: "You aren't signed in yet, and your feeds are unchanged."),
                next: String(localized: "Click Cancel, then choose Sign In… again."),
                error: error))
            return
        }
        // Outside the catch above: a channel-load failure reports itself (with Try Again), and
        // must not be reworded as a sign-in failure — the sign-in did succeed.
        await loadChannels()
    }

    func dismissError() {
        errorFailure = nil
        errorRetry = nil
    }

    /// The alert's Try Again button: closes the alert, then repeats the load that failed.
    func retryAfterError() async {
        let retry = errorRetry
        dismissError()
        await retry?()
    }

    private func showError(_ title: String, _ failure: OwnerFacingCopy.Failure, retry: (@MainActor () async -> Void)? = nil) {
        errorTitle = title
        errorFailure = failure
        errorRetry = retry
    }

    /// A failure with nothing technical to hide: the message is the whole story.
    private func showError(_ title: String, message: String, retry: (@MainActor () async -> Void)? = nil) {
        showError(title, OwnerFacingCopy.Failure(summary: message, detail: nil), retry: retry)
    }

    func cancelSignIn() {
        pendingAuthRequest = nil
        pastedCallbackText = ""
        signInState = .signedOut
    }

    func signOut() {
        if let siteID { try? secretStore.clearIndieAuthSession(siteID: siteID) }
        signInState = .signedOut
        microsubClient = nil
        channels = []
        timeline = []
        selectedChannelID = nil
        pendingAuthRequest = nil
    }

    /// Loads the channel list, creating a default "Following" channel on first use (a brand-new
    /// Microsub reader has none — a reserved `notifications` channel exists server-side but is not
    /// meant to hold followed feeds), then loads the selected channel's timeline.
    func loadChannels() async {
        guard let microsubClient else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            var list = try await microsubClient.listChannels().filter { $0.uid != "notifications" }
            if list.isEmpty {
                let created = try await microsubClient.createChannel(name: "Following")
                list = [created]
            }
            channels = list
            if selectedChannelID == nil || !list.contains(where: { $0.id == selectedChannelID }) {
                selectedChannelID = list.first?.id
            }
            await loadTimeline()
        } catch {
            showError(String(localized: "Couldn't Load Your Channels"), OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't load your Reader channels."),
                safe: String(localized: "The feeds you follow are unchanged."),
                next: String(localized: "Click Try Again."),
                error: error),
                retry: { [weak self] in await self?.loadChannels() })
        }
    }

    func selectChannel(_ channelID: String) {
        guard channelID != selectedChannelID else { return }
        selectedChannelID = channelID
        Task { await loadTimeline() }
    }

    func loadTimeline() async {
        guard let microsubClient, let selectedChannelID else { return }
        isLoading = true
        defer { isLoading = false }
        do {
            let page = try await microsubClient.timeline(channel: selectedChannelID)
            timeline = page.items
        } catch {
            showError(String(localized: "Couldn't Load the Timeline"), OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't load the posts in this channel."),
                safe: String(localized: "The feeds you follow are unchanged."),
                next: String(localized: "Click Try Again."),
                error: error),
                retry: { [weak self] in await self?.loadTimeline() })
        }
    }

    /// Follows `followURLText` into the selected channel (creating a default one first if none
    /// exists yet), then refreshes the timeline.
    func follow() async {
        let url = followURLText.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !url.isEmpty, let microsubClient else { return }
        dismissError()
        if channels.isEmpty {
            await loadChannels()
            // That load already reported its own failure, with details and Try Again; the
            // no-channel guard below must not replace it (#2326 review).
            if errorFailure != nil { return }
        }
        guard let channel = selectedChannelID ?? channels.first?.id else {
            showError(String(localized: "Couldn't Follow the Feed"), message: String(localized: "Anglesite couldn't find a channel to follow this feed in. Click Try Again."),
                      retry: { [weak self] in await self?.follow() })
            return
        }
        do {
            try await microsubClient.follow(url: url, channel: channel)
            followURLText = ""
            await loadTimeline()
        } catch {
            showError(String(localized: "Couldn't Follow the Feed"), OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't follow \(url)."),
                safe: String(localized: "The feeds you already follow are unchanged."),
                next: String(localized: "Check the address, then try again."),
                error: error))
        }
    }
}
