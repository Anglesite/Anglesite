import Foundation

/// "Sign In with GitHub" from start to stored token, independent of any UI (#2310): get a code,
/// hand it to the UI, wait for the owner to approve it on github.com, find out who signed in,
/// store the token, then check that the App can reach the owner's repositories.
///
/// The UI layer (`GitHubSignInModel`) only shows the code and the result; the order of the steps
/// and every GitHub rule live here so they are testable with no network.
public struct GitHubDeviceSignIn: Sendable {
    /// Whether the App can reach the repository a publish creates in the owner's account.
    public enum Access: Equatable, Sendable {
        /// The App is installed on the owner's account for all repositories.
        case ready
        /// The App isn't installed on the owner's account, or only for some repositories, so a
        /// new repository would be out of its reach. The owner fixes this on the App's install
        /// page (``GitHubAppRegistration/installURL``).
        case needsInstall
    }

    /// A finished sign-in.
    public struct Result: Equatable, Sendable {
        public let account: GitHubAccount
        public let access: Access
    }

    private let registration: GitHubAppRegistration
    private let client: GitHubDeviceFlowClient
    private let verifier: any GitHubTokenVerifying
    private let now: @Sendable () -> Date

    public init(
        registration: GitHubAppRegistration,
        client: GitHubDeviceFlowClient,
        verifier: any GitHubTokenVerifying,
        now: (@Sendable () -> Date)? = nil
    ) {
        self.registration = registration
        self.client = client
        self.verifier = verifier
        self.now = now ?? { Date() }
    }

    /// Runs the sign-in. `showCode` gets the code to approve as soon as GitHub issues it; the run
    /// then waits (cancellable) until the owner approves, refuses, or the code expires. The token
    /// is stored in `store` only after GitHub confirms who it belongs to.
    public func run(
        store: any SecretStore,
        showCode: @escaping @Sendable (GitHubDeviceAuthorization) async -> Void
    ) async throws -> Result {
        let authorization = try await client.requestCode(clientID: registration.clientID)
        await showCode(authorization)
        let token = try await client.waitForToken(clientID: registration.clientID, authorization: authorization)
        let issuedAt = now()
        try Task.checkCancellation()

        let account: GitHubAccount
        switch await verifier.verify(token: token.accessToken) {
        case .success(let verified): account = verified
        case .failure(.network): throw GitHubDeviceFlowError.network
        case .failure(.invalidToken): throw GitHubDeviceFlowError.rejected(code: "bad_credentials")
        case .failure(.unavailable): throw GitHubDeviceFlowError.unexpectedResponse(status: 0)
        }
        // Cancelled after approval: the owner walked away, so don't store a sign-in they no
        // longer expect.
        try Task.checkCancellation()
        try store.writeGitHubOAuthCredential(token.credential(issuedAt: issuedAt))

        let access = (try? await access(token: token.accessToken, login: account.login)) ?? .needsInstall
        return Result(account: account, access: access)
    }

    /// Checks again whether the App can reach the owner's repositories — after the owner comes
    /// back from the install page.
    ///
    /// Only an installation on the owner's **personal** account counts, because
    /// `HTTPRepoProvider` always creates the site's repository with `POST /user/repos`. Publishing
    /// into an organization would need this check to accept that organization's installation too.
    /// One page of installations (100) is enough: these are only this App's installations.
    public func access(token: String, login: String) async throws -> Access {
        let installations = try await client.installations(token: token)
        let own = installations.first { $0.accountLogin.caseInsensitiveCompare(login) == .orderedSame }
        return own?.coversAllRepositories == true ? .ready : .needsInstall
    }
}
