import Foundation
import AnglesiteCore

/// State behind `GitHubSignInView` (#2310): runs `GitHubDeviceSignIn`, puts the code on the
/// clipboard and opens GitHub's page for it, so the owner never copies a token or a code by hand.
///
/// All GitHub rules live in `GitHubDeviceSignIn`; this maps its steps to what the sheet shows.
@MainActor
@Observable
final class GitHubSignInModel {
    enum State: Equatable {
        /// Nothing started yet: the sheet explains what Anglesite does with access.
        case idle
        /// Asking GitHub for a code.
        case requestingCode
        /// The code is on the clipboard and GitHub's page is open; waiting for the owner to approve.
        case waitingForApproval(userCode: String, verificationURI: URL)
        /// Signed in, but the App can't reach a new repository in the owner's account yet.
        case needsInstall(GitHubAccount)
        /// Checking again after the owner came back from the install page.
        case checkingAccess(GitHubAccount)
        /// Signed in with access; the parked publish is about to continue.
        case connected(GitHubAccount)
        /// The owner sentence, and the error's technical text for Show Details (#2292).
        case failed(message: String, detail: String? = nil)
    }

    private(set) var state: State = .idle

    /// Called once the owner is signed in and the App can reach their repositories.
    var onConnected: (@MainActor (GitHubAccount) -> Void)?

    let registration: GitHubAppRegistration
    private let signIn: GitHubDeviceSignIn
    private let store: any SecretStore
    private let copyToClipboard: (String) -> Void
    private let openURL: (URL) -> Void
    private let needsOwnRepositories: Bool
    private let logCenter: LogCenter
    private var task: Task<Void, Never>?
    /// Bumped by every start and cancel, so a run that ends after the owner moved on can't
    /// overwrite the newer state.
    private var generation = 0

    /// - needsOwnRepositories: whether the App must reach the person's own account, where a publish makes
    ///   the repository. A person who joins a team's site only needs the one of the team.
    init(
        registration: GitHubAppRegistration,
        needsOwnRepositories: Bool = true,
        signIn: GitHubDeviceSignIn? = nil,
        store: (any SecretStore)? = nil,
        copyToClipboard: @escaping (String) -> Void,
        openURL: @escaping (URL) -> Void,
        logCenter: LogCenter = .shared
    ) {
        self.registration = registration
        self.needsOwnRepositories = needsOwnRepositories
        self.signIn = signIn ?? GitHubDeviceSignIn(
            registration: registration, client: GitHubDeviceFlowClient(), verifier: GitHubAPITokenVerifier())
        self.store = store ?? KeychainStore()
        self.copyToClipboard = copyToClipboard
        self.openURL = openURL
        self.logCenter = logCenter
    }

    var isBusy: Bool {
        switch state {
        case .requestingCode, .waitingForApproval, .checkingAccess, .connected: return true
        case .idle, .needsInstall, .failed: return false
        }
    }

    /// "Sign In with GitHub". Starts over from any state that isn't already running.
    func start() {
        guard !isBusy else { return }
        generation += 1
        let mine = generation
        state = .requestingCode
        let signIn = signIn
        let store = store
        task = Task { [weak self] in
            do {
                let result = try await signIn.run(store: store) { [weak self] authorization in
                    await self?.show(authorization, for: mine)
                }
                self?.finish(result.account, access: result.access, for: mine)
            } catch is CancellationError {
                // `cancel()` already reset the state.
            } catch {
                await self?.logCenter.append(
                    source: "github-sign-in", level: .error, text: "GitHub sign-in failed: \(error)")
                self?.fail(error, for: mine)
            }
        }
    }

    /// Cancel, or the sheet closing: stops waiting on GitHub. A code the owner already approved
    /// is simply never used.
    func cancel() {
        generation += 1
        task?.cancel()
        task = nil
        state = .idle
    }

    /// "Open GitHub Again" while waiting: the owner closed the browser tab, or copied something
    /// else over the code.
    func openCodePageAgain() {
        guard case .waitingForApproval(let userCode, let verificationURI) = state else { return }
        copyToClipboard(userCode)
        openURL(verificationURI)
    }

    /// "Open GitHub" on the install step.
    func openInstallPage() {
        openURL(registration.installURL)
    }

    /// "Check Again" on the install step, and when Anglesite becomes active again after the owner
    /// visited the install page.
    func checkAccessAgain() {
        guard case .needsInstall(let account) = state else { return }
        generation += 1
        let mine = generation
        state = .checkingAccess(account)
        let signIn = signIn
        let store = store
        task = Task { [weak self] in
            do {
                guard let token = try store.readGitHubOAuthCredential()?.accessToken else {
                    self?.fail(GitHubDeviceFlowError.rejected(code: "missing"), for: mine)
                    return
                }
                let access = try await signIn.access(token: token, login: account.login)
                self?.finish(account, access: access, for: mine)
            } catch is CancellationError {
            } catch {
                await self?.logCenter.append(
                    source: "github-sign-in", level: .error,
                    text: "Checking the GitHub App installation failed: \(error)")
                self?.finishCheckFailed(account, for: mine)
            }
        }
    }

    // MARK: - Steps

    private func show(_ authorization: GitHubDeviceAuthorization, for run: Int) {
        guard run == generation else { return }
        copyToClipboard(authorization.userCode)
        openURL(authorization.verificationURI)
        state = .waitingForApproval(userCode: authorization.userCode, verificationURI: authorization.verificationURI)
    }

    private func finish(_ account: GitHubAccount, access: GitHubDeviceSignIn.Access, for run: Int) {
        guard run == generation else { return }
        task = nil
        switch needsOwnRepositories ? access : .ready {
        case .ready:
            state = .connected(account)
            onConnected?(account)
        case .needsInstall:
            state = .needsInstall(account)
        }
    }

    /// A failed re-check keeps the install step up: the owner can try again.
    private func finishCheckFailed(_ account: GitHubAccount, for run: Int) {
        guard run == generation else { return }
        task = nil
        state = .needsInstall(account)
    }

    private func fail(_ error: any Error, for run: Int) {
        guard run == generation else { return }
        task = nil
        state = .failed(message: Self.message(for: error), detail: OwnerPhrasing.technicalDetail(for: error))
    }

    /// One owner-facing sentence per failure. None of them names OAuth, tokens, the device flow,
    /// or the Debug pane: the error itself goes under Show Details (#2292).
    static func message(for error: any Error) -> String {
        switch error as? GitHubDeviceFlowError {
        case .network:
            return String(localized: "Anglesite couldn't reach GitHub. Check your internet connection, then try again.")
        case .denied:
            return String(localized: "GitHub sign-in was cancelled. To publish, sign in again and choose Authorize.")
        case .expired:
            return String(localized: "The GitHub code expired before it was approved. Sign in again to get a new code.")
        case .disabled, .rejected, .unexpectedResponse, .none:
            return String(localized: "GitHub didn't accept the sign-in. Try again in a moment.")
        }
    }
}
