import AnglesiteSiteModel
import Foundation
import Observation

/// The steps of the Join a Site window: sign in to GitHub, choose a site that a team edits, and get a
/// full copy of it on this computer.
///
/// The rules are in ``GitHubSharedSites`` and ``SharedSiteJoiner``. This type shows their steps, and opens
/// the new site. Each app has its own words, and its own way to sign in with a page of GitHub.
@MainActor
@Observable
public final class JoinSiteModel {
    /// What the window shows.
    public enum Step: Equatable {
        case signIn
        case loading
        case sites
        case joining(GitHubSharedSites.Site)
    }

    /// What went wrong. The texts are technical, for a Details disclosure, but for the token's `message`.
    public enum Failure: Equatable, Sendable {
        /// GitHub doesn't take the pasted token, or it can't be kept.
        case token(message: String, detail: String?)
        /// GitHub doesn't accept the sign-in any more.
        case signInEnded
        case noConnection(String)
        /// GitHub didn't give the list of sites.
        case noList(String)
        /// The folder for the site is in iCloud Drive or OneDrive.
        case folderInCloud(String)
        /// The site is on this computer, and the app couldn't open it.
        case notOpened(packageName: String, String)
        /// The repository has no site.
        case notASite
        /// These files have names that don't work on every computer.
        case fileNames([String])
        case notDownloaded(String)
    }

    /// Gets a full copy of a site.
    public typealias Join = @Sendable (
        GitHubSharedSites.Site, SharedCopyAuthor, URL, @escaping @Sendable (SharedSiteJoiner.Step) async -> Void
    ) async throws -> AnglesitePackage

    public private(set) var step: Step = .loading
    public private(set) var failure: Failure?
    /// Who signed in, and what they can join.
    public private(set) var answer: GitHubSharedSites.Answer?
    /// The shared sites that are on this computer already, by their name on GitHub in small letters.
    private var sitesHere: [String: SiteStore.Site] = [:]
    /// The site that the person chose.
    public var selection: GitHubSharedSites.Site.ID?
    /// Where the new site goes.
    public var folder: URL
    /// How many bytes of the download are here. `nil` when the files are checked.
    public private(set) var received: Int64?
    /// The GitHub token that the person pastes, while there is no sign-in page.
    public var token = ""
    public private(set) var isCheckingToken = false

    private let readToken: @MainActor () async -> String?
    private let verifier: any GitHubTokenVerifying
    private let storeToken: @MainActor (String) throws -> Void
    private let load: @Sendable (String) async throws -> GitHubSharedSites.Answer
    private let findSitesHere: @Sendable () async -> [String: SiteStore.Site]
    private let join: Join
    private let register: @MainActor (AnglesitePackage) async throws -> SiteStore.Site
    @ObservationIgnored private var task: Task<Void, Never>?

    @ObservationIgnored private let onConnected: @MainActor (GitHubAccount) -> Void

    /// - Parameters:
    ///   - folder: Where a new site goes, until the person chooses another place.
    ///   - gitHubApp: The registration of the app with GitHub, whose sign-in can end.
    ///   - verifier: Asks GitHub whose token it is.
    ///   - readToken: The sign-in that is on this computer. Injectable for tests, as the next four.
    ///   - storeToken: Keeps a pasted token.
    ///   - load: Gets the list of sites from GitHub.
    ///   - findSitesHere: The shared sites that are on this computer already.
    ///   - join: Downloads a site.
    ///   - onConnected: Keeps whose token the person pasted.
    ///   - register: Puts the new site on the list of sites.
    public init(
        folder: URL, gitHubApp: GitHubAppRegistration? = GitHubAppRegistration.anglesite,
        verifier: any GitHubTokenVerifying = GitHubAPITokenVerifier(),
        readToken: (@MainActor () async -> String?)? = nil, storeToken: (@MainActor (String) throws -> Void)? = nil,
        load: (@Sendable (String) async throws -> GitHubSharedSites.Answer)? = nil,
        findSitesHere: (@Sendable () async -> [String: SiteStore.Site])? = nil, join: Join? = nil,
        onConnected: @escaping @MainActor (GitHubAccount) -> Void = { _ in },
        register: @escaping @MainActor (AnglesitePackage) async throws -> SiteStore.Site
    ) {
        self.folder = folder
        self.verifier = verifier
        self.readToken = readToken ?? {
            let store = PlatformSecretStore.make()
            await GitHubOAuthTokenSource.shared.refreshIfNeeded(for: gitHubApp, in: store, verifier: verifier)
            return try? store.readGitHubToken()
        }
        self.storeToken = storeToken ?? { try PlatformSecretStore.make().writeGitHubToken($0) }
        self.load = load ?? { try await GitHubSharedSites().load(token: $0) }
        self.findSitesHere = findSitesHere ?? { await Self.sharedSitesHere() }
        self.join = join ?? { site, author, folder, onStep in
            try await SharedSiteJoiner().join(site.address, name: site.name, author: author, into: folder, onStep: onStep)
        }
        self.onConnected = onConnected
        self.register = register
    }

    public var selected: GitHubSharedSites.Site? { answer?.sites.first { $0.id == selection } }

    /// The site on this computer, when the person joined it before.
    public func siteHere(_ site: GitHubSharedSites.Site) -> SiteStore.Site? { sitesHere[site.id.lowercased()] }

    /// Whether a download runs, which a closed window would end.
    public var isJoining: Bool { if case .joining = step { true } else { false } }

    // MARK: The list

    /// The window closed while GitHub checked a token.
    @ObservationIgnored private var isClosed = false

    /// Shows the sites, or the sign-in when there is none.
    public func start() {
        isClosed = false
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
    public func signInAgain() {
        task?.cancel()
        failure = nil
        step = .signIn
    }

    private static let refusedToken = "GitHub didn’t take that token. Create a new one, and copy all of it."

    /// Checks the pasted token, and keeps it only when GitHub takes it.
    public func submitToken() async {
        guard !isCheckingToken else { return }
        isCheckingToken = true
        defer { isCheckingToken = false }
        failure = nil
        let outcome = await GitHubTokenOnboarding(verifier: verifier).run(
            token: token,
            persist: {
                if isClosed { throw CancellationError() }
                try storeToken($0)
            }, onConnected: onConnected, delay: {}, isCancelled: { step != .signIn || isClosed })
        guard !isClosed else { return }
        switch outcome {
        case .proceed:
            token = ""
            start()
        case .stay(let message, let detail):
            // The usual text has the steps for another kind of token than the one from this window's link.
            let isRefused = message == GitHubTokenVerifyError.invalidToken.userMessage
            failure = .token(message: isRefused ? Self.refusedToken : message, detail: detail)
        case .abort: break
        }
    }

    private func show(_ error: any Error) {
        step = answer == nil ? .signIn : .sites
        switch error as? GitHubSharedSites.Problem {
        case .signIn:
            step = .signIn
            failure = .signInEnded
        case .network: failure = .noConnection(OwnerPhrasing.technicalDetail(for: error))
        default: failure = .noList(OwnerPhrasing.technicalDetail(for: error))
        }
    }

    // MARK: The download

    /// Downloads the chosen site and opens it. A site that is on this computer already only opens.
    public func joinSelected(onJoined: @escaping @MainActor (SiteStore.Site) -> Void) {
        guard step == .sites, let site = selected, let author = answer?.person.author else { return }
        if let here = siteHere(site) { return onJoined(here) }
        failure = nil
        guard !CloudFolder.contains(folder) else {
            failure = .folderInCloud(folder.path)
            return
        }
        step = .joining(site)
        received = 0
        task = Task { [folder] in
            do {
                let package = try await join(site, author, folder) { [weak self] step in await self?.show(step) }
                // The site is complete now, so a late Cancel doesn't take it away, and doesn't reach this task.
                do {
                    let site = try await Task { try await register(package) }.value
                    step = .sites
                    onJoined(site)
                } catch {
                    step = .sites
                    failure = .notOpened(packageName: package.url.lastPathComponent, OwnerPhrasing.technicalDetail(for: error))
                }
            } catch {
                step = .sites
                guard !(error is CancellationError) else { return }
                failure = Self.failure(for: error)
                await LogCenter.shared.append(source: "team", level: .error, text: "couldn't join \(site.id): \(error)")
            }
        }
    }

    /// Cancel: a download stops, and nothing of it stays.
    public func cancelJoin() { task?.cancel() }

    /// The window closes.
    public func close() {
        isClosed = true
        task?.cancel()
    }

    private func show(_ step: SharedSiteJoiner.Step) {
        switch step {
        case .downloading(let received): self.received = received
        case .checking: received = nil
        }
    }

    private static func failure(for error: any Error) -> Failure {
        switch error {
        case SharedSiteJoiner.Problem.notASite: .notASite
        case SharedSiteJoiner.Problem.files(let paths): .fileNames(paths)
        default: .notDownloaded((error as? SharedCopyFailure)?.reason ?? OwnerPhrasing.technicalDetail(for: error))
        }
    }

    /// The sites on this computer that a team edits. A copy of the same repository that one person made for
    /// themselves isn't one of them.
    private nonisolated static func sharedSitesHere() async -> [String: SiteStore.Site] {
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
