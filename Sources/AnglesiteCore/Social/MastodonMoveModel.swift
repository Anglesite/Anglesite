import Foundation
import Observation

/// The state behind the Move from Mastodon assistant (#2671): the owner types the old handle, signs
/// in, confirms, and presses one button on the old server. The assistant does the rest.
///
/// The move takes longer than the sheet stays open, and longer than the app runs. So
/// ``MastodonMoveRecord`` holds the place, ``configure(site:actions:)`` picks it up when the site
/// opens, and the work goes on with the sheet closed.
@MainActor
@Observable
public final class MastodonMoveModel {
    /// What the sheet shows.
    public enum Step: Equatable, Sendable {
        /// Ask for the old handle.
        case start
        /// Sign in, and read the old account.
        case reading
        /// Show what was found, and ask the one time before anything is published or followed.
        case review
        case preparing(Preparation)
        /// Everything is in place: the owner presses the button on the old server.
        case ready
        case following
        case finished
    }

    /// The parts of getting the site ready, in order.
    public enum Preparation: Equatable, Sendable {
        case saving, publishing, checking
    }

    /// What went wrong. The app words each one for the owner; `detail` is for Show Details only.
    public enum Failure: Equatable, Sendable {
        case accountNotFound(String, detail: String)
        case signInNotOffered(server: String)
        /// The owner signed in to another account than the one they typed.
        case wrongAccount(signedInAs: String)
        case oldAccountUnreadable(detail: String)
        case noAccountsInFile
        case siteNotPublished
        /// The site publishes to a host that can't run its Fediverse account.
        case hostNotSupported
        case notSaved(detail: String)
        case pictureUnavailable(detail: String)
        case publishFailed(summary: String, detail: String?)
        case handleNotFound
        case siteCannotAcceptFollows(detail: String)
        case oldAccountNotListed
        case keyRefused
        case movedElsewhere(String)
        case oldServerUnreachable(detail: String)
        case followsStopped(detail: String)

        init(_ problem: MastodonMoveChecker.Problem) {
            self = switch problem {
            case .handleNotFound: .handleNotFound
            case .siteCannotAcceptFollows(let detail): .siteCannotAcceptFollows(detail: detail)
            case .oldAccountNotListed: .oldAccountNotListed
            case .keyRefused: .keyRefused
            case .movedElsewhere(let other): .movedElsewhere(other)
            case .oldServerUnreachable(let detail): .oldServerUnreachable(detail: detail)
            }
        }
    }

    /// How long the move needs the old account and its server.
    public enum OldServer: Equatable, Sendable {
        /// The site hasn't asked every account yet, so there is no date.
        case needed
        case neededUntil(Date)
        case notNeeded(since: Date)
    }

    /// The open site.
    public struct Site: Sendable, Equatable {
        public let id: String
        public let sourceDirectory: URL
        public let configDirectory: URL

        public init(id: String, sourceDirectory: URL, configDirectory: URL) {
            self.id = id
            self.sourceDirectory = sourceDirectory
            self.configDirectory = configDirectory
        }
    }

    /// How a publish that the assistant asked for ended.
    public enum PublishOutcome: Sendable, Equatable {
        case published
        /// `summary` is already worded for the owner.
        case failed(summary: String, detail: String?)
    }

    /// What the assistant needs from the app around it.
    public struct Actions {
        /// Shows the old server's sign-in page and returns the address it ends at, in the app's own
        /// callback scheme. `nil` when the owner closed the page.
        public var signIn: @MainActor (_ page: URL) async throws -> URL?
        /// Publishes the site.
        public var publish: @MainActor () async -> PublishOutcome
        /// Opens a page in the owner's browser.
        public var openPage: @MainActor (URL) -> Void
        /// Puts text on the clipboard.
        public var copy: @MainActor (String) -> Void

        public init(
            signIn: @escaping @MainActor (_ page: URL) async throws -> URL?,
            publish: @escaping @MainActor () async -> PublishOutcome,
            openPage: @escaping @MainActor (URL) -> Void,
            copy: @escaping @MainActor (String) -> Void
        ) {
            self.signIn = signIn
            self.publish = publish
            self.openPage = openPage
            self.copy = copy
        }
    }

    /// The network, the clock and the site's history, replaced in tests.
    struct Environment: Sendable {
        var accountTransport: MastodonAccountClient.Transport = MastodonAccountClient.defaultTransport
        /// For the site's own actor, its outbox, and handle lookups.
        var actorTransport: MastodonAccountClient.Transport = CommunityActorResolver.defaultTransport
        var pictureTransport: MastodonAccountClient.Transport = MastodonMovePreparation.pictureTransport
        var commit: MastodonMovePreparation.Commit = NativeContentOperations.processGitCommitPaths
        var uncommitted: MastodonMovePreparation.Uncommitted = MastodonMovePreparation.uncommittedPaths
        var sleep: @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) }
        var now: @Sendable () -> Date = { Date() }
        var calendar: Calendar = .autoupdatingCurrent
    }

    /// The scheme that ``Actions/signIn`` waits for.
    public nonisolated static let callbackScheme = MastodonAccountClient.callbackScheme

    /// A publish can take a moment to reach every Cloudflare location.
    nonisolated static let checkAttempts = 6
    nonisolated static let checkPause: Duration = .seconds(5)
    /// Between two looks at the old server, while the owner is on its move page.
    nonisolated static let watchPause: Duration = .seconds(30)
    /// The looks at that pace, half an hour of them. An owner who leaves the move for some other day
    /// doesn't need the old server asked twice a minute until then.
    nonisolated static let quickLooks = 60
    /// Between two rounds of the follow list. Each round is one or two requests when nothing is due.
    nonisolated static let followPause: Duration = .seconds(10 * 60)
    /// How long the old server can go on telling the followers' servers about the move. Mastodon
    /// tries 16 more times, and waits at most 1.5 × n⁴ + 15 seconds, and some for chance, before
    /// each one: 75 hours together. Each server that hears of the move then reads the old account.
    nonisolated static let deliveryTime: TimeInterval = 75 * 60 * 60

    public private(set) var step: Step = .start
    public private(set) var failure: Failure?
    public private(set) var record: MastodonMoveRecord?
    /// Whether the last checks are running again, just before the old server's page opens.
    public private(set) var isChecking = false
    /// The followers that the site gained since the move, once known.
    public private(set) var followersArrived: Int?
    /// The site's own handle, `@name@host`, once the site has an address.
    public private(set) var siteHandle: String?
    /// The app couldn't end its sign-in on the old server, so the owner should.
    public private(set) var signOutFailed = false
    /// The old server doesn't show the move to an app that isn't signed in, so the owner has to say
    /// that the account has moved.
    public private(set) var needsWordOfMove = false
    /// The places in the site that still name the old account. `nil` until the move is finished and
    /// the app has looked.
    public private(set) var oldAccountLinks: [OldAccountLink]?
    /// Whether the site's articles are in EmDash, where the app can't look for such places.
    public private(set) var articlesAreInEmDash = false
    /// Whether the assistant is attached to an open site.
    public private(set) var isConfigured = false
    /// Bound to the sheet.
    public var isPresented = false
    public var oldHandle = ""
    /// The review step's two choices.
    public var copiesProfile = true
    public var followsAgain = true

    @ObservationIgnored private var site: Site?
    @ObservationIgnored private var actions: Actions?
    @ObservationIgnored private var siteURL: URL?
    /// The running step. One at a time, so that two never write the record at once.
    @ObservationIgnored private var work: Task<Void, Never>?
    private let secretStore: any SecretStore
    private let environment: Environment

    /// - Parameter secretStore: Where the site's own publish key is. Nothing about the old account
    ///   is ever written there.
    public convenience init(secretStore: any SecretStore = PlatformSecretStore.make()) {
        self.init(secretStore: secretStore, environment: Environment())
    }

    init(secretStore: any SecretStore, environment: Environment) {
        self.secretStore = secretStore
        self.environment = environment
    }

    // MARK: - Opening and closing

    /// Attaches the assistant to the open site, and goes on with a move that has begun.
    public func configure(site: Site, actions: Actions) {
        stop()
        self.site = site
        self.actions = actions
        isConfigured = true
        signOutFailed = false
        needsWordOfMove = false
        failure = nil
        followersArrived = nil
        oldAccountLinks = nil
        isPresented = false
        oldHandle = ""
        resolveAddress()
        record = try? MastodonMoveRecord.store(in: site.configDirectory).load()
        signOutFailed = record?.signOutFailed == true
        addMissingMoveDate()
        resume()
    }

    /// Stops the work, as when the window closes. Everything that matters is already saved.
    public func stop() {
        work?.cancel()
        isChecking = false
    }

    /// Shows the assistant at the step the move is at.
    public func open() {
        resolveAddress()
        if step == .start { failure = siteFailure }
        if step == .finished {
            run {
                await $0.findOldAccountLinks()
                // Some accept days later. Nothing is due any more, so this only reads.
                if $0.record?.followsAgain == true { await $0.followOnce() }
            }
        }
        isPresented = true
    }

    /// Whether the owner can go back to the first step. Once the account has moved, the list is the
    /// only record of who is left to follow.
    public var canStartOver: Bool {
        switch step {
        case .review, .ready, .finished: true
        case .start, .reading, .preparing, .following: false
        }
    }

    /// Forgets this move. It changes nothing on the site or on the old server.
    public func startOver() {
        guard canStartOver, let site else { return }
        stop()
        try? FileManager.default.removeItem(at: MastodonMoveRecord.store(in: site.configDirectory).url)
        record = nil
        failure = nil
        followersArrived = nil
        oldAccountLinks = nil
        needsWordOfMove = false
        step = .start
    }

    /// Why this site can't take a move at all yet.
    private var siteFailure: Failure? {
        guard let site else { return .siteNotPublished }
        let declared = try? DomainConfigStore(sourceDirectory: site.sourceDirectory).load().deployTarget
        guard DeployTargetCapabilities.supportsWorkers(for: DeployTargetKind(identifier: declared)) else {
            return .hostNotSupported
        }
        return siteURL == nil ? .siteNotPublished : nil
    }

    private func resolveAddress() {
        guard let site else { return }
        siteURL = DeployCoordinator.resolveSiteURL(siteDirectory: site.sourceDirectory).flatMap(URL.init(string:))
        siteHandle = siteURL?.host.flatMap { host in
            DeployCoordinator.resolveEffectiveActivityPubUsername(siteDirectory: site.sourceDirectory)
                .map { "@\($0)@\(host)" }
        }
    }

    private func resume() {
        switch record?.stage {
        case nil: step = .start
        case .review: if let record { showReview(record) }
        case .ready:
            step = .ready
            run { await $0.watchForMove() }
        case .following:
            step = .following
            run { await $0.keepFollowing() }
        case .finished: step = .finished
        }
    }

    /// Shows the review step with the choices in `record`, so that a "no" survives a quit.
    private func showReview(_ record: MastodonMoveRecord) {
        copiesProfile = record.copiesProfile
        followsAgain = record.followsAgain
        step = .review
    }

    /// Starts `body` in place of the running step.
    private func run(_ body: @escaping @MainActor (MastodonMoveModel) async -> Void) {
        let previous = work
        previous?.cancel()
        work = Task { [weak self] in
            // It may be in the middle of a save, which must not land after one of ours.
            await previous?.value
            guard let self, !Task.isCancelled else { return }
            await body(self)
        }
    }

    /// Waits for the running step, for tests.
    func settled() async { await work?.value }

    // MARK: - 1. The old account

    /// Signs in to the account in ``oldHandle`` and reads it.
    public func connect() {
        guard step == .start else { return }
        run { await $0.read(accountsFromFile: nil) }
    }

    /// Uses the "Follows" file exported from the old account, for a server that doesn't let an app
    /// sign in. The file holds no profile, so there is none to copy.
    ///
    /// - Parameter contents: The text of the file.
    public func useExportedFile(_ contents: String) {
        guard step == .start else { return }
        let handles = MastodonFollowsFile.handles(in: contents)
        guard !handles.isEmpty else {
            failure = .noAccountsInFile
            return
        }
        run { await $0.read(accountsFromFile: handles) }
    }

    private func read(accountsFromFile handles: [String]?) async {
        guard let site, let siteURL, let actions, siteFailure == nil else {
            failure = siteFailure
            return
        }
        let handle = Self.normalizedHandle(oldHandle)
        failure = nil
        signOutFailed = false
        step = .reading
        let outcome: Result<MastodonMoveRecord, any Error>
        do {
            outcome = .success(try await readAccount(
                handle, handles: handles, site: site, siteURL: siteURL, signIn: actions.signIn))
        } catch {
            outcome = .failure(error)
        }
        guard !Task.isCancelled else {
            if step == .reading { step = .start }
            return
        }
        switch outcome {
        case .success(let read):
            guard await save(read) else {
                step = .start
                return
            }
            showReview(read)
        case .failure(let error):
            step = .start
            failure = Self.readFailure(error, handle: handle)
        }
    }

    private struct WrongAccount: Error { let handle: String }
    private struct SignInCancelled: Error {}

    private func readAccount(
        _ handle: String, handles: [String]?, site: Site, siteURL: URL,
        signIn: @MainActor (URL) async throws -> URL?
    ) async throws -> MastodonMoveRecord {
        let oldActor = try await CommunityActorResolver(transport: environment.actorTransport).resolveActorID(handle)
        guard MovedFromAccounts.canList(oldActor), let server = MastodonAccountClient.server(ofActor: oldActor),
              let (name, host) = CommunityActorResolver.parseHandle(handle)
        else { throw CommunityActorResolverError.invalidHandle }
        let siteActor = ActivityPubActor.actorURL(
            siteURL: siteURL, siteDirectory: site.sourceDirectory).absoluteString
        let ownActors = ownActors(oldActor: oldActor, siteActor: siteActor, site: site)
        func follows(_ accounts: [(acct: String, actor: String?)]) -> [MastodonFollow] {
            MastodonMoveRecord.follows(from: accounts, server: host, ownActors: ownActors, siteHost: siteURL.host)
        }
        if let handles {
            return MastodonMoveRecord(
                oldHandle: "@\(name)@\(host)", oldActor: oldActor, username: name,
                follows: follows(handles.map { ($0, nil) }))
        }

        let client = MastodonAccountClient(server: server, transport: environment.accountTransport)
        // Mastodon lets no app sign in to an account that has moved, so look before the sign-in.
        if let target = try? await client.lookUp(username: name).moved { try refuse(target, siteActor: siteActor) }
        let request = try await client.beginSignIn()
        guard let callback = try await signIn(request.authorizeURL) else { throw SignInCancelled() }
        let session = try await client.finishSignIn(callback: callback, for: request)

        let account: MastodonAccount, following: [MastodonAccount]
        do {
            account = try await client.ownAccount(session)
            // Before the list: someone else's list must not be read, let alone saved.
            guard account.uri.map({ $0 == oldActor }) ?? (account.username.caseInsensitiveCompare(name) == .orderedSame)
            else { throw WrongAccount(handle: "@\(account.username)@\(host)") }
            if let target = account.moved { try refuse(target, siteActor: siteActor) }
            following = try await client.following(of: account, session)
        } catch {
            signOutFailed = await !signOut(session, client)
            if case MastodonAccountError.requestFailed(let status, _) = error, [401, 403].contains(status) {
                throw MastodonAccountError.signInNotOffered
            }
            throw error
        }
        // Everything is read, so the sign-in ends here and not after the move. The app never has to
        // store it.
        signOutFailed = await !signOut(session, client)
        let profile = MastodonProfile(account)
        return MastodonMoveRecord(
            oldHandle: "@\(name)@\(host)", oldActor: oldActor, username: account.username,
            profile: profile.isEmpty ? nil : profile,
            follows: follows(following.map { ($0.acct, $0.uri) }), signOutFailed: signOutFailed)
    }

    /// Refuses an account that already moved to some place other than this site.
    private func refuse(_ target: MastodonAccount.MoveTarget, siteActor: String) throws {
        guard target.uri != siteActor, "@\(target.acct)".caseInsensitiveCompare(siteHandle ?? "") != .orderedSame
        else { return }
        throw MastodonMoveChecker.Problem.movedElsewhere(target.uri ?? target.acct)
    }

    /// Ends the sign-in, also when the step was cancelled in the meantime.
    private func signOut(_ session: MastodonSession, _ client: MastodonAccountClient) async -> Bool {
        await Task { (try? await client.signOut(session)) != nil }.value
    }

    private func ownActors(oldActor: String, siteActor: String, site: Site) -> Set<String> {
        Set(MovedFromAccounts.load(siteDirectory: site.sourceDirectory)).union([oldActor, siteActor])
    }

    private static func readFailure(_ error: any Error, handle: String) -> Failure? {
        switch error {
        case is SignInCancelled, MastodonAccountError.denied: nil
        case let error as WrongAccount: .wrongAccount(signedInAs: error.handle)
        case let problem as MastodonMoveChecker.Problem: Failure(problem)
        case MastodonAccountError.signInNotOffered: .signInNotOffered(server: hostName(of: handle))
        case let error as CommunityActorResolverError: .accountNotFound(handle, detail: "\(error)")
        default: .oldAccountUnreadable(detail: "\(error)")
        }
    }

    private static func hostName(of handle: String) -> String {
        CommunityActorResolver.parseHandle(handle)?.host ?? handle
    }

    /// The handle for what the owner typed, which may also be the address of the profile page
    /// (`https://mastodon.social/@you`).
    static func normalizedHandle(_ input: String) -> String {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard text.contains("/") else { return text }
        let address = text.contains("://") ? text : "https://\(text)"
        guard let url = URL(string: address), let host = url.host, url.lastPathComponent.hasPrefix("@"),
              url.pathComponents.count == 2
        else { return text }
        return "\(url.lastPathComponent)@\(host)"
    }

    // MARK: - 2 and 3. The site

    /// The owner's one confirmation: publish, and follow the accounts again after the move.
    public func confirm() {
        guard step == .review else { return }
        run { await $0.prepare(copyingProfile: $0.copiesProfile, followingAgain: $0.followsAgain) }
    }

    /// Publishes and checks again, after a check that a publish may put right.
    public func publishAgain() {
        guard step == .ready, canPublishAgain else { return }
        run { await $0.publishAndCheck(ifItFails: .ready) }
    }

    /// Whether another publish may put the last failed check right.
    public var canPublishAgain: Bool {
        switch failure {
        case .handleNotFound, .siteCannotAcceptFollows, .oldAccountNotListed, .keyRefused, .publishFailed: true
        default: false
        }
    }

    private func prepare(copyingProfile: Bool, followingAgain: Bool) async {
        guard let site, var record else { return }
        failure = nil
        step = .preparing(.saving)
        record.copiesProfile = copyingProfile
        record.followsAgain = followingAgain
        guard await save(record) else {
            step = .review
            return
        }
        do {
            try await MastodonMovePreparation(
                sourceDirectory: site.sourceDirectory, configDirectory: site.configDirectory,
                transport: environment.pictureTransport, commit: environment.commit,
                uncommitted: environment.uncommitted
            ).run(oldActor: record.oldActor, profile: copyingProfile ? record.profile : nil)
        } catch {
            guard !Task.isCancelled else { return }
            step = .review
            failure = switch error {
            case MastodonMovePreparation.Problem.pictureUnavailable(let detail): .pictureUnavailable(detail: detail)
            case MastodonMovePreparation.Problem.notSaved(let detail): .notSaved(detail: detail)
            default: .notSaved(detail: "\(error)")
            }
            return
        }
        await publishAndCheck(ifItFails: .review)
    }

    private func publishAndCheck(ifItFails fallback: Step) async {
        guard let actions else { return }
        failure = nil
        step = .preparing(.publishing)
        let outcome = await actions.publish()
        guard !Task.isCancelled else { return }
        if case .failed(let summary, let detail) = outcome {
            step = fallback
            failure = .publishFailed(summary: summary, detail: detail)
            if fallback == .ready { await watchForMove() }
            return
        }
        step = .preparing(.checking)
        // The first publish can give the site its address.
        resolveAddress()
        guard let checker = makeChecker() else {
            step = fallback
            failure = .keyRefused
            return
        }
        var problem = await checker.problem()
        for _ in 1..<Self.checkAttempts {
            guard problem?.publishingMayHelp == true else { break }
            guard (try? await environment.sleep(Self.checkPause)) != nil else { return }
            problem = await checker.problem()
        }
        guard !Task.isCancelled, var record else { return }
        // Counted now, before anyone can arrive.
        if record.followersBefore == nil { record.followersBefore = await followerCount() }
        guard !Task.isCancelled else { return }
        record.stage = .ready
        // Copied, so there is no reason to keep it.
        record.profile = nil
        guard await save(record) else {
            step = fallback
            return
        }
        step = .ready
        failure = problem.map(Failure.init)
        await watchForMove()
    }

    private func makeChecker() -> MastodonMoveChecker? {
        guard let site, let siteURL, let siteHandle, let record, let client = oldServer(record)
        else { return nil }
        return MastodonMoveChecker(
            siteHandle: siteHandle,
            siteActor: ActivityPubActor.actorURL(siteURL: siteURL, siteDirectory: site.sourceDirectory),
            oldActor: record.oldActor, username: record.username, publishToken: publishToken(site),
            client: client, transport: environment.actorTransport)
    }

    private func oldServer(_ record: MastodonMoveRecord) -> MastodonAccountClient? {
        MastodonAccountClient.server(ofActor: record.oldActor).map {
            MastodonAccountClient(server: $0, transport: environment.accountTransport)
        }
    }

    private func publishToken(_ site: Site) -> String? {
        try? secretStore.read(account: SecretAccounts.activityPubPublishToken(siteID: site.id))
    }

    private func followerCount() async -> Int? {
        guard let site, let siteURL else { return nil }
        let siteActor = ActivityPubActor.actorURL(siteURL: siteURL, siteDirectory: site.sourceDirectory)
        return try? await ActivityPubFollowersClient(actorURL: siteActor, transport: environment.actorTransport)
            .collection().totalItems
    }

    // MARK: - 4. The one manual step

    /// Checks everything one more time, and only then opens the old server's move page, with the
    /// site's handle on the clipboard.
    public func openMovePage() {
        guard step == .ready, !isChecking else { return }
        run { await $0.checkAndOpen() }
    }

    private func checkAndOpen() async {
        failure = nil
        isChecking = true
        let checker = makeChecker()
        let problem = await checker?.problem()
        guard !Task.isCancelled else { return }
        isChecking = false
        guard let checker, let siteHandle, let actions else {
            failure = .keyRefused
            return
        }
        if let problem {
            failure = Failure(problem)
        } else {
            actions.copy(siteHandle)
            actions.openPage(checker.client.movePageURL)
        }
        await watchForMove()
    }

    /// Looks at the old server until the account shows the move, so that the owner doesn't have to
    /// come back and say so.
    private func watchForMove() async {
        guard let checker = makeChecker() else { return }
        var looks = 0
        while !Task.isCancelled {
            let state: MastodonMoveChecker.MoveState?
            do {
                state = try await checker.moveState()
            } catch is MastodonMoveChecker.PrivateServer {
                needsWordOfMove = !Task.isCancelled
                return
            } catch {
                state = nil
            }
            switch state {
            case .movedHere:
                guard !Task.isCancelled else { return }
                await beginFollowing()
                return
            case .movedElsewhere(let other):
                guard !Task.isCancelled else { return }
                failure = .movedElsewhere(other)
                return
            case .notMoved, nil:
                break
            }
            looks += 1
            let pause = looks < Self.quickLooks ? Self.watchPause : Self.followPause
            guard (try? await environment.sleep(pause)) != nil else { return }
        }
    }

    /// The owner says that the account has moved, for a server where the app can't see it.
    public func accountHasMoved() {
        guard step == .ready, needsWordOfMove else { return }
        run { await $0.beginFollowing() }
    }

    private func beginFollowing() async {
        guard let record else { return }
        await beginFollowing(with: record)
    }

    private func beginFollowing(with record: MastodonMoveRecord) async {
        var record = record
        record.stage = .following
        if record.movedAt == nil { record.movedAt = environment.now() }
        guard await save(record) else { return }
        failure = nil
        step = .following
        await keepFollowing()
    }

    // MARK: - 5. After the move

    /// Tries again now, after a stop or for the accounts that weren't found.
    public func followAgainNow() {
        guard step == .following || step == .finished, var record else { return }
        for index in record.follows.indices where record.follows[index].state == .notFound {
            record.follows[index].state = .waiting
            record.follows[index].failedLookups = nil
        }
        run { await $0.beginFollowing(with: record) }
    }

    /// Whether ``followAgainNow()`` has something to do.
    public var canFollowAgain: Bool {
        guard let record, record.followsAgain, step == .following || step == .finished else { return false }
        return step == .following ? failure != nil : record.follows.contains { $0.state == .notFound }
    }

    /// Follows the list, then waits a day for the second round. Ends when nothing is left to send.
    private func keepFollowing() async {
        while !Task.isCancelled {
            await countArrivals()
            guard let record else { return }
            if record.followsAgain {
                await followOnce()
                guard !Task.isCancelled else { return }
            } else {
                failure = nil
            }
            guard var after = self.record else { return }
            let isDone = !after.followsAgain
                || !after.follows.contains { $0.state == .waiting || $0.state == .sent }
            if isDone, failure == nil {
                after.stage = .finished
                if await save(after) {
                    step = .finished
                    await findOldAccountLinks()
                    return
                }
            }
            guard (try? await environment.sleep(Self.followPause)) != nil else { return }
        }
    }

    private func followOnce() async {
        guard let site, let siteURL, let record, let client = oldServer(record), let token = publishToken(site) else {
            failure = .keyRefused
            return
        }
        let communities = CommunitiesLedger.load(from: site.configDirectory)?.communities ?? []
        let siteActor = ActivityPubActor.actorURL(siteURL: siteURL, siteDirectory: site.sourceDirectory)
        let refollow = MastodonRefollow(
            siteActor: siteActor, publishToken: token,
            ownActors: ownActors(oldActor: record.oldActor, siteActor: siteActor.absoluteString, site: site),
            alreadyAsked: Set(communities.map(\.actorID.absoluteString)),
            oldServer: client, transport: environment.actorTransport,
            sleep: environment.sleep, now: environment.now)
        do {
            try await refollow.run(record.follows) { @MainActor follows in
                guard var record = self.record else { throw CancellationError() }
                record.follows = follows
                try await self.store(record)
            }
            failure = nil
        } catch is CancellationError {
        } catch MastodonRefollow.Stop.keyRefused {
            failure = .keyRefused
        } catch {
            guard !Task.isCancelled else { return }
            failure = .followsStopped(detail: "\(error)")
        }
    }

    private func countArrivals() async {
        guard let before = record?.followersBefore, let now = await followerCount(), !Task.isCancelled else { return }
        followersArrived = max(0, now - before)
    }

    // MARK: - 6. The old server

    /// How long the owner must keep the old account and its server. The date is the start of the
    /// first day on which nothing needs them.
    ///
    /// It waits for the second round of follows, because that can ask the old server for an account
    /// that can't be found.
    public var oldServer: OldServer {
        guard step == .finished, let movedAt = record?.movedAt else { return .needed }
        let calendar = environment.calendar
        let end = movedAt.addingTimeInterval(Self.deliveryTime)
        guard let day = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: end)) else {
            return .needed
        }
        return environment.now() < day ? .neededUntil(day) : .notNeeded(since: day)
    }

    /// Gives a move from before #2696 a date. The first follow went out just after the app saw the
    /// move. With no follow to go by, now is late but safe.
    private func addMissingMoveDate() {
        guard let site, var record, record.movedAt == nil else { return }
        guard record.stage == .following || record.stage == .finished else { return }
        record.movedAt = record.follows.compactMap(\.sentAt).min() ?? environment.now()
        guard (try? MastodonMoveRecord.store(in: site.configDirectory).save(record)) != nil else { return }
        self.record = record
    }

    private func findOldAccountLinks() async {
        guard let site, let record else { return }
        let declared = try? DomainConfigStore(sourceDirectory: site.sourceDirectory).load().deployTarget
        let search = OldAccountLinks(handle: record.oldHandle, actor: record.oldActor)
        let found = await Task.detached { search.find(in: site.sourceDirectory) }.value
        guard !Task.isCancelled else { return }
        articlesAreInEmDash = declared == EmDashDeployTarget.id
        oldAccountLinks = found
    }

    // MARK: - The record

    /// Saves `record` and shows it. A failure shows on the sheet.
    private func save(_ record: MastodonMoveRecord) async -> Bool {
        do {
            try await store(record)
            return !Task.isCancelled
        } catch {
            if !(error is CancellationError) { failure = .notSaved(detail: "\(error)") }
            return false
        }
    }

    private func store(_ record: MastodonMoveRecord) async throws {
        guard let site else { throw CancellationError() }
        // A step for a site that is no longer open must not write into the one that is.
        try Task.checkCancellation()
        let store = MastodonMoveRecord.store(in: site.configDirectory)
        try await Task.detached { try store.save(record) }.value
        try Task.checkCancellation()
        self.record = record
    }
}
