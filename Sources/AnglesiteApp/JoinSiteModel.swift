import AnglesiteCore
import AnglesiteSiteModel
import AppKit
import Foundation
import Observation

/// The steps of the Join a Site window: sign in to GitHub, choose a site that a team edits, and get a
/// full copy of it on this Mac.
///
/// The rules are in `GitHubSharedSites` and `SharedSiteJoiner`. This type shows their steps, and opens
/// the new site.
@MainActor
@Observable
final class JoinSiteModel {
    enum Step: Equatable {
        case signIn
        case loading
        case sites
        case joining(GitHubSharedSites.Site)
    }

    typealias Join = @Sendable (
        GitHubSharedSites.Site, SharedCopyAuthor, URL, @escaping @Sendable (SharedSiteJoiner.Step) async -> Void
    ) async throws -> AnglesitePackage

    private(set) var step: Step = .loading
    private(set) var failure: OwnerFacingCopy.Failure?
    /// Who signed in, and what they can join.
    private(set) var answer: GitHubSharedSites.Answer?
    /// The shared sites that are on this Mac already, by their name on GitHub in small letters.
    private var sitesHere: [String: SiteStore.Site] = [:]
    var selection: GitHubSharedSites.Site.ID?
    /// Where the new site goes.
    private(set) var folder: URL
    /// How many bytes of the download are here. `nil` when the files are checked.
    private(set) var received: Int64?
    /// The GitHub token that the person pastes, while there is no sign-in page.
    var token = ""
    private(set) var isCheckingToken = false

    /// `nil` until the app is registered with GitHub. The person pastes a token then.
    let gitHubSignIn: GitHubSignInModel?

    private let readToken: @MainActor () async -> String?
    private let verifier: any GitHubTokenVerifying
    private let storeToken: @MainActor (String) throws -> Void
    private let load: @Sendable (String) async throws -> GitHubSharedSites.Answer
    private let findSitesHere: @Sendable () async -> [String: SiteStore.Site]
    private let join: Join
    private let register: @MainActor (AnglesitePackage) async throws -> SiteStore.Site
    /// Asks for a folder, and starts at the one it gets. `nil` when the person cancels.
    private let askForFolder: @MainActor (URL) -> URL?
    @ObservationIgnored private var task: Task<Void, Never>?

    init(
        folder: URL? = nil, gitHubApp: GitHubAppRegistration? = GitHubAppRegistration.anglesite, gitHubSignIn: GitHubSignInModel? = nil,
        verifier: any GitHubTokenVerifying = GitHubAPITokenVerifier(),
        readToken: (@MainActor () async -> String?)? = nil, storeToken: (@MainActor (String) throws -> Void)? = nil,
        load: (@Sendable (String) async throws -> GitHubSharedSites.Answer)? = nil,
        findSitesHere: (@Sendable () async -> [String: SiteStore.Site])? = nil, join: Join? = nil,
        register: (@MainActor (AnglesitePackage) async throws -> SiteStore.Site)? = nil,
        askForFolder: (@MainActor (URL) -> URL?)? = nil
    ) {
        self.folder = folder ?? Self.defaultFolder(AppSettings.shared)
        self.verifier = verifier
        self.gitHubSignIn = gitHubSignIn ?? gitHubApp.map { registration in
            GitHubSignInModel(
                registration: registration, needsOwnRepositories: false,
                copyToClipboard: { text in
                    NSPasteboard.general.clearContents()
                    NSPasteboard.general.setString(text, forType: .string)
                },
                openURL: { NSWorkspace.shared.open($0) })
        }
        self.readToken = readToken ?? {
            let store = KeychainStore()
            await GitHubOAuthTokenSource.shared.refreshIfNeeded(for: gitHubApp, in: store, verifier: verifier)
            return try? store.readGitHubToken()
        }
        self.storeToken = storeToken ?? { try KeychainStore().writeGitHubToken($0) }
        self.load = load ?? { try await GitHubSharedSites().load(token: $0) }
        self.findSitesHere = findSitesHere ?? { await Self.sharedSitesOnThisMac() }
        self.join = join ?? { site, author, folder, onStep in
            try await SharedSiteJoiner().join(site.address, name: site.name, author: author, into: folder, onStep: onStep)
        }
        self.register = register ?? { try await SiteActions.registerPackage($0) }
        self.askForFolder = askForFolder ?? { Self.folderFromPanel(startingAt: $0) }
        self.gitHubSignIn?.onConnected = { [weak self] account in
            AppSettings.shared.gitHubAccount = account
            self?.start()
        }
    }

    /// The folder for new sites. A site that a team edits can't be in iCloud Drive, which is the usual
    /// place: iCloud and the team's copy would both change the files.
    static func defaultFolder(_ settings: AppSettings) -> URL {
        settings.sitesRootSource == .iCloudContainer
            ? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Sites", isDirectory: true) : settings.sitesRoot
    }

    var selected: GitHubSharedSites.Site? { answer?.sites.first { $0.id == selection } }

    /// The site on this Mac, when the person joined it before.
    func siteHere(_ site: GitHubSharedSites.Site) -> SiteStore.Site? { sitesHere[site.id.lowercased()] }

    /// Whether the window can close without a loss.
    var isJoining: Bool { if case .joining = step { true } else { false } }

    // MARK: The list

    /// Shows the sites, or the sign-in when there is none.
    func start() {
        task?.cancel()
        failure = nil
        step = .loading
        task = Task {
            guard let token = await readToken(), !token.isEmpty else {
                if !Task.isCancelled { step = .signIn }
                return
            }
            do {
                let answer = try await load(token), sitesHere = await findSitesHere()
                try Task.checkCancellation()
                self.answer = answer
                self.sitesHere = sitesHere
                if selected == nil { selection = answer.sites.count == 1 ? answer.sites[0].id : nil }
                step = .sites
            } catch {
                guard !Task.isCancelled else { return }
                show(error)
            }
        }
    }

    /// Another person, or a token that can reach more sites.
    func signInAgain() {
        task?.cancel()
        gitHubSignIn?.cancel()
        failure = nil
        step = .signIn
    }

    /// Checks the pasted token, and keeps it only when GitHub takes it.
    func submitToken() async {
        guard !isCheckingToken else { return }
        isCheckingToken = true
        defer { isCheckingToken = false }
        failure = nil
        let outcome = await GitHubTokenOnboarding(verifier: verifier).run(
            token: token, persist: storeToken, onConnected: { AppSettings.shared.gitHubAccount = $0 }, delay: {}, isCancelled: { step != .signIn })
        switch outcome {
        case .proceed:
            token = ""
            start()
        case .stay(let message, let detail): failure = .init(summary: message, detail: detail)
        case .abort: break
        }
    }

    private func show(_ error: any Error) {
        step = answer == nil ? .signIn : .sites
        switch error as? GitHubSharedSites.Problem {
        case .signIn:
            step = .signIn
            failure = .init(summary: String(localized: "GitHub doesn't accept the sign-in any more. Sign in again."), detail: nil)
        case .network:
            failure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't reach GitHub."), next: String(localized: "Check your internet connection, then try again."),
                error: error)
        default:
            failure = OwnerFacingCopy.failure(
                String(localized: "Anglesite couldn't get your sites from GitHub."), next: String(localized: "Try again in a few minutes."),
                error: error)
        }
    }

    // MARK: The download

    /// Asks where the new site goes.
    @discardableResult
    func chooseFolder() -> Bool {
        guard let url = askForFolder(folder) else { return false }
        folder = url
        return true
    }

    /// Waits for a person, so a test gives its own `askForFolder`.
    private static func folderFromPanel(startingAt folder: URL) -> URL? {
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.directoryURL = folder
        panel.prompt = String(localized: "Choose")
        panel.message = String(localized: "Choose the folder for the site. It can't be in iCloud Drive.")
        return panel.runModal() == .OK ? panel.url : nil
    }

    /// Downloads the chosen site and opens it. A site that is on this Mac already only opens.
    func joinSelected(onJoined: @escaping @MainActor (SiteStore.Site) -> Void) {
        guard step == .sites, let site = selected, let author = answer?.person.author else { return }
        if let here = siteHere(site) { return onJoined(here) }
        failure = nil
        #if ANGLESITE_MAS
        // The app can write only to a folder that the person chose.
        guard chooseFolder() else { return }
        #endif
        guard !FileManager.default.isUbiquitousItem(at: folder) else {
            failure = .init(
                summary: String(localized: "A site that a team edits can't be in iCloud Drive. Choose another folder."), detail: folder.path)
            return
        }
        step = .joining(site)
        received = 0
        task = Task { [folder] in
            do {
                let package = try await join(site, author, folder) { [weak self] step in await self?.show(step) }
                // The site is complete now, so a late Cancel doesn't take it away.
                step = .sites
                do {
                    onJoined(try await register(package))
                } catch {
                    failure = OwnerFacingCopy.failure(
                        String(localized: "The site is on this Mac, but Anglesite couldn't open it."),
                        next: String(localized: "Choose File ▸ Open Site…, then choose “\(package.url.lastPathComponent)”."), error: error)
                }
            } catch {
                step = .sites
                guard !(error is CancellationError) else { return }
                failure = Self.failure(for: error)
                let reason = failure?.detail ?? ""
                await LogCenter.shared.append(source: "team", level: .error, text: "couldn't join \(site.id): \(reason)")
            }
        }
    }

    /// Cancel: a download stops, and nothing of it stays.
    func cancelJoin() { task?.cancel() }

    /// The window closes.
    func close() {
        task?.cancel()
        gitHubSignIn?.cancel()
    }

    private func show(_ step: SharedSiteJoiner.Step) {
        switch step {
        case .downloading(let received): self.received = received
        case .checking: received = nil
        }
    }

    private static func failure(for error: any Error) -> OwnerFacingCopy.Failure {
        switch error {
        case SharedSiteJoiner.Problem.notASite:
            .init(summary: String(localized: "This isn't a site that Anglesite can open. Ask the person who made it."), detail: nil)
        case SharedSiteJoiner.Problem.files(let paths):
            .init(
                summary: String(localized: "Some files in this site have names that don't work on every computer. Ask the person who made the site to rename them."),
                detail: paths.joined(separator: "\n"))
        default:
            .init(
                summary: String(localized: "Anglesite couldn't download the site. Check your internet connection and the free space on this Mac, then try again."),
                detail: (error as? SharedCopyFailure)?.reason ?? OwnerPhrasing.technicalDetail(for: error))
        }
    }

    /// The sites on this Mac that a team edits. A copy of the same repository that one person made for
    /// themselves isn't one of them.
    private nonisolated static func sharedSitesOnThisMac() async -> [String: SiteStore.Site] {
        try? await SiteStore.shared.load()
        let bootstrap = RepoBootstrap.live()
        var found: [String: SiteStore.Site] = [:]
        for site in await SiteStore.shared.sites where site.isValid && SharedSiteUpdater.isShared(configDirectory: site.configDirectory) {
            guard let remote = await bootstrap.remote(of: site.sourceDirectory) else { continue }
            found["\(remote.owner)/\(remote.name)".lowercased()] = site
        }
        return found
    }
}
