#if canImport(Darwin)
import Clibgit2
import Foundation
import SwiftGit2

/// Cloudflare Artifacts `RepoProvider` (#1266): creates the repository in the owner's own
/// Cloudflare account over the REST API, then wires `origin` and pushes in-process, like
/// `HTTPRepoProvider` does for GitHub. It uses the Cloudflare sign-in the app already has, so there
/// is no second account and no token to paste.
///
/// A site that can't be sent leaves nothing behind: the repository made a moment before is
/// deleted and `origin` is removed, so the owner can try again or publish to GitHub instead. The
/// likely cause is room — a free Cloudflare account takes 32 MB for each site and 100 MB in all, and
/// Cloudflare has no way to ask which plan an account is on.
public struct ArtifactsRepoProvider: RepoProvider {
    private let access: ArtifactsGitAccess
    /// Where `origin` points, given the created repository. Its own URL in production; tests point
    /// it at a local bare repo, since a scripted API makes no real one.
    private let remoteURL: @Sendable (ArtifactsRemote) -> String

    /// Creates a provider. The defaults are the production configuration.
    public init(
        access: ArtifactsGitAccess = .live,
        remoteURL: @escaping @Sendable (ArtifactsRemote) -> String = { $0.remoteURL }
    ) {
        self.access = access
        self.remoteURL = remoteURL
    }

    /// True when the stored Cloudflare sign-in can use Artifacts.
    public func isAuthenticated() async -> Bool { await access.isAvailable() }

    /// Creates the repository, wires `origin` in `source`, and pushes its current branch.
    /// `isPrivate` changes nothing: Artifacts repositories are always private.
    public func createAndPush(name: String, isPrivate: Bool, source: URL) async throws -> RemoteRepo {
        let (created, remote, branch) = try await create(name: name, source: source)
        let secret = await access.secret(for: remote, scope: .write)
        let url = remoteURL(remote)
        let failure = await InProcessGit.offPool { () -> String? in
            guard case .success(let repo) = Repository.at(source) else { return "couldn't open the site's history" }
            let credentials: Credentials
            switch InProcessGit.credentials(forRemoteURL: url, tokenProvider: { nil }, artifacts: secret) {
            case .success(let found): credentials = found
            case .failure(let failure): return failure.text
            }
            let refspec = "refs/heads/\(branch):refs/heads/\(branch)"
            guard case .failure(let error) = repo.push(remoteName: "origin", refspec: refspec, credentials: credentials) else { return nil }
            return InProcessGit.pushFailureDetail(error, remoteURL: url)
        }
        guard let failure else { return created }
        if await undoCreate(created, source: source) {
            throw RepoBootstrapError(reason: "Couldn't send the site to \(remote.remoteURL): \(failure)", kind: .notSent)
        }
        throw RepoBootstrapError(reason: "Created \(remote.remoteURL), but the push failed: \(failure)", kind: .createdNotPushed)
    }

    /// Creates the repository and wires `origin`, without pushing (#2350): the caller sends a
    /// snapshot of the current files instead.
    public func create(name: String, isPrivate: Bool, source: URL) async throws -> RemoteRepo {
        try await create(name: name, source: source).created
    }

    /// Deletes a repository this provider just created and removes `origin`. Removes `origin` even
    /// when Cloudflare can't be reached, so the site doesn't read as already published; the answer
    /// is then `false`, because the empty repository is still there.
    public func undoCreate(_ created: RemoteRepo, source: URL) async -> Bool {
        guard created.host == .cloudflareArtifacts,
              let remote = ArtifactsRemote(accountID: created.owner, repo: created.name) else { return false }
        let originRemoved = await InProcessGit.offPool { () -> Bool in
            SwiftGit2Bootstrap.ensureInitialized
            guard case .success(let repo) = Repository.at(source) else { return false }
            return git_remote_delete(repo.pointer, "origin") == GIT_OK.rawValue
        }
        guard let token = try? await access.cloudflareToken(),
              (try? await access.client.deleteRepo(remote, token: token)) != nil else { return false }
        return originRemoved
    }

    private func create(name: String, source: URL) async throws -> (created: RemoteRepo, remote: ArtifactsRemote, branch: String) {
        // Read the site first: a problem here must not leave an empty repository behind.
        let branch = await InProcessGit.offPool { () -> String? in
            SwiftGit2Bootstrap.ensureInitialized
            guard case .success(let repo) = Repository.at(source) else { return nil }
            guard case .success(let head) = repo.HEAD(), let name = (head as? Branch)?.name else { return "main" }
            return name
        }
        guard let branch else {
            throw RepoBootstrapError(reason: "\(source.path) isn't a git repository to push from.", kind: .historyFailed)
        }
        // `RepoBootstrap` already returned for an `origin` it knows, so this one is somewhere else.
        let origin = await InProcessGit.offPool { () -> String? in
            guard case .success(let repo) = Repository.at(source), case .success(let remote) = repo.remote(named: "origin") else { return nil }
            return remote.URL
        }
        if let origin {
            throw RepoBootstrapError(reason: "The site's origin is already \(origin).", kind: .hasOtherOrigin)
        }
        let token = try await cloudflareToken()
        let created: ArtifactsRemote
        do {
            created = try await createRepo(
                name: name, branch: branch, accountID: try await access.accountID(token), token: token)
        } catch let error as RepoBootstrapError {
            throw error
        } catch let error as ArtifactsAPIError {
            throw RepoBootstrapError(reason: ArtifactsRepoFailure.message(for: error), kind: ArtifactsRepoFailure.kind(for: error))
        } catch {
            throw RepoBootstrapError(reason: "Couldn't find the Cloudflare account: \(error)", kind: .hostRefused)
        }
        guard let repo = RemoteRepo(created) else {
            throw RepoBootstrapError(reason: "Cloudflare returned an unexpected response.", kind: .mayHaveCreated)
        }

        let url = remoteURL(created)
        let failure = await InProcessGit.offPool { () -> String? in
            guard case .success(let opened) = Repository.at(source) else { return "couldn't open the site's history" }
            guard case .failure(let error) = opened.addRemote(named: "origin", url: url) else { return nil }
            return InProcessGit.errorText(error)
        }
        if let failure {
            // Not `undoCreate`: an `origin` that was already there isn't this provider's to remove.
            let removed = (try? await access.client.deleteRepo(created, token: token)) != nil
            throw RepoBootstrapError(
                reason: "Couldn't connect the site to \(created.remoteURL): \(failure)", kind: removed ? .notSent : .createdNotPushed)
        }
        return (repo, created, branch)
    }

    /// Creates `name`, or `name-2`, `name-3`… when it is taken. The owner never sees these names,
    /// so a clash (two sites with one title) isn't a question for them.
    private func createRepo(name: String, branch: String, accountID: String, token: String) async throws -> ArtifactsRemote {
        for attempt in 1...9 {
            guard let remote = ArtifactsRemote(accountID: accountID, repo: attempt == 1 ? name : "\(name)-\(attempt)") else {
                throw RepoBootstrapError(reason: "“\(name)” can't be used as a name on Cloudflare.", kind: .hostRefused)
            }
            do {
                return try await access.client.createRepo(remote, defaultBranch: branch, token: token)
            } catch ArtifactsAPIError.nameAlreadyExists {
                continue
            }
        }
        throw ArtifactsAPIError.nameAlreadyExists
    }

    private func cloudflareToken() async throws -> String {
        let token: String?
        do { token = try await access.cloudflareToken() } catch {
            throw RepoBootstrapError(reason: "Couldn't read the Cloudflare sign-in: \(error)", kind: .noToken)
        }
        guard let token, !token.isEmpty else {
            throw RepoBootstrapError(reason: "Sign in to Cloudflare at the next Publish Site first.", kind: .noToken)
        }
        return token
    }
}
#endif
