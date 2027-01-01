import Foundation

/// The Anglesite GitHub App that "Sign In with GitHub" authorizes against (#2310).
///
/// A GitHub App, not an OAuth App: its fine-grained permissions can match the personal access
/// token the owner used to create by hand, and its device-flow tokens refresh without a client
/// secret, so the app ships no secret.
///
/// ``anglesite`` is `nil` until the App is registered. While it is `nil`, publishing keeps the
/// pasted-token prompt (`GitHubTokenPromptView`). To turn the sign-in on, register the App and
/// fill in its client ID and slug. The registration needs:
///
/// - **Device flow:** enabled ("Enable Device Flow"). Without it every poll answers
///   `device_flow_disabled`.
/// - **Repository permissions:** Contents (read and write), Administration (read and write, to
///   create the site's repository), Pages (read and write, for GitHub Pages publishing),
///   Repository security advisories (read), Dependabot alerts (read), and Checks (read, to tell
///   a team whether a change is live). No account permissions. Apart from Checks, these match the
///   personal access token Settings ▸ Hosting describes.
/// - **User-to-server token expiration:** turned off. The app's git pushes and REST calls read
///   the token synchronously and can't refresh it mid-call; a non-expiring token keeps them
///   working. If expiration stays on, the token is still refreshed before each publish
///   (``GitHubOAuthTokenSource``), but a backup push or security-alert read more than eight hours
///   after the last publish would fail until the next one.
///   A site that a team edits refreshes it in its regular check. GitHub lets
///   [only apps registered before January 5, 2027](https://docs.github.com/en/apps/creating-github-apps/authenticating-with-a-github-app/refreshing-user-access-tokens)
///   turn expiration off.
/// - **Where can it be installed:** any account.
///
/// The client ID is public (it appears in the device-flow request and in the authorization page
/// URL), so it can live in source. The App's client secret and private key are never needed by
/// the app and must never be committed.
public struct GitHubAppRegistration: Sendable, Equatable {
    /// The App's OAuth client ID (`Iv1.…` or `Iv23…`), not its numeric App ID.
    public let clientID: String
    /// The App's URL slug, as in `https://github.com/apps/<slug>`.
    public let slug: String

    public init(clientID: String, slug: String) {
        self.clientID = clientID
        self.slug = slug
    }

    /// The page where the owner installs the App on their account, so it can reach the site's
    /// repository.
    public var installURL: URL {
        URL(string: "https://github.com/apps/\(slug)/installations/new")!
    }

    /// The registered Anglesite GitHub App, or `nil` until one is registered (see the type's
    /// doc for the settings it needs).
    public static let anglesite: GitHubAppRegistration? = nil
}
