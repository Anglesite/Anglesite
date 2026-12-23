import Foundation
#if canImport(Darwin)
import SwiftGit2
#endif

/// One-tap "Publish to GitHub", or a private copy in the owner's Cloudflare account (#1266). Owns the git-side preflight (detect remote, init, commit) and
/// delegates the create-remote-and-push step to a `RepoProvider`. See #68 / the design doc.
///
/// The git `origin` is the source of truth for published state — `remote(of:)` reads it; nothing
/// is persisted app-side. On Darwin, the preflight (`remote(of:)`, `ensureCommittable`) *and* the
/// create-remote-and-push step run in-process — `/usr/bin/git` cannot execute at all under App
/// Sandbox (#640/#654), and MAS users generally won't have `gh` installed either. `.live()` picks
/// `HTTPRepoProvider` (REST API + SwiftGit2 `addRemote`/`push`, #654) on Darwin and `GHRepoProvider`
/// (subprocess `gh`/`git`) elsewhere, where there's no sandbox to route around.
/// `RepoCommandRunner` remains the seam `GHRepoProvider` and the off-Darwin preflight fallback use.
public actor RepoBootstrap {
    /// The publish pipeline's phases, in execution order — carried by
    /// ``RepoBootstrap/Event/progress(step:message:)`` so the UI can show which stage is running
    /// rather than an opaque spinner.
    public enum Step: Sendable, Equatable {
        /// Reading `origin` to detect an already-published site (the idempotence check).
        case checkingRemote
        /// Creating a git repository in a directory that isn't one yet.
        case initializing
        /// Staging the working tree and creating the initial commit.
        case committing
        /// Running the source push gate (#1959) — app-owned script integrity, then the source
        /// scan — against the commit that is about to be pushed.
        case scanning
        /// Creating the repository on the host via the `RepoProvider`.
        case creatingRepo
        /// Wiring `origin` and pushing the local history up.
        case pushing
    }

    /// One update from the `publish` stream. Terminal events are ``published(_:)``,
    /// ``needsAuth``, ``blocked(failures:warnings:)``, and ``failed(reason:kind:)`` — the stream
    /// finishes right after emitting one.
    public enum Event: Sendable, Equatable {
        /// A stage started (or completed, for `.pushing`); `message` is user-facing progress text.
        case progress(step: Step, message: String)
        /// Provider has no credentials. The UI presents a GitHub token prompt, then retries `publish`
        /// (for Cloudflare it says to sign in again).
        case needsAuth
        /// The site is on its host — either just pushed, or detected as already published (in which
        /// case no other event precedes it).
        case published(RemoteRepo)
        /// The pipeline stopped. `reason` is the full text for Show Details (a `RepoBootstrapError`'s
        /// reason when the failure was anticipated, a raw error description otherwise); `kind`
        /// is what the owner copy uses (#2292).
        case failed(reason: String, kind: RepoPublishFailureKind = .other)
        /// The source push gate (`SourcePublishGate`, #1959) refused the push — the site's safety
        /// check had been changed, or the source scan found something that must not leave the
        /// Mac. Terminal; the local commit stays. Carries the deploy sheet's structures so the UI
        /// shares one presentation, with no override.
        case blocked(failures: [PreDeployCheck.ScanFailure], warnings: [PreDeployCheck.ScanWarning])
    }

    /// Where `provider` creates repositories.
    private let host: RepoHost
    private let provider: RepoProvider
    private let run: RepoCommandRunner
    private let gate: SourcePublishGate
    private let snapshots: SnapshotBackup.Operations
    private let env = URL(fileURLWithPath: "/usr/bin/env")

    /// Injection seam for tests: pass a fake ``RepoProvider`` and ``RepoCommandRunner`` to drive
    /// the pipeline without touching GitHub or spawning processes. Production wiring comes from
    /// ``live(host:supervisor:logCenter:)``. `gate` runs before the first push (#1959); its default,
    /// `SourcePublishGate.live`, scans in the site's registered runtime and refuses the push when
    /// there is none — there is no "no gate" value. `snapshots` sends the current files only
    /// when the owner chose that (#2350); tests inject fakes.
    public init(
        provider: RepoProvider, host: RepoHost = .github, run: @escaping RepoCommandRunner, gate: SourcePublishGate = .live,
        snapshots: SnapshotBackup.Operations = .live
    ) {
        self.provider = provider
        self.host = host
        self.run = run
        self.gate = gate
        self.snapshots = snapshots
    }

    #if canImport(Darwin)
    /// Reads `origin` via SwiftGit2 (in-process libgit2); nil if there's no remote or `source`
    /// isn't a git repo.
    public func remote(of source: URL) async -> RemoteRepo? {
        SwiftGit2Bootstrap.ensureInitialized
        guard case .success(let repo) = Repository.at(source) else { return nil }
        guard case .success(let remote) = repo.remote(named: "origin") else { return nil }
        return RemoteRepo.parse(remoteURL: remote.URL)
    }

    /// `Repository.create` if needed, then commit if there are no commits or a dirty tree. Throws
    /// on git error. Stages by walking `status(options: [.includeUntracked])` and calling
    /// `add(path:)`/`remove(path:)` per entry — the `git add -A` equivalent; SwiftGit2 has no
    /// bulk `addAll` at the pinned revision (it lands with `push`/`addRemote` in #659).
    func ensureCommittable(
        source: URL,
        signatureFallback: Signature? = nil,
        emit: @Sendable (Event) -> Void
    ) async throws {
        SwiftGit2Bootstrap.ensureInitialized
        let repo: Repository
        switch Repository.at(source) {
        case .success(let existing):
            repo = existing
        case .failure:
            emit(.progress(step: .initializing, message: "Initializing git repository…"))
            switch Repository.create(at: source) {
            case .success(let created):
                repo = created
            case .failure(let error):
                throw RepoBootstrapError(reason: "git init failed.\n\(error.localizedDescription)", kind: .historyFailed)
            }
        }

        let noCommits: Bool
        if case .failure = repo.HEAD() { noCommits = true } else { noCommits = false }

        // .recurseUntrackedDirs: without it, libgit2 reports a whole new directory as a single
        // untracked entry rather than walking into it — a .env-secret nested inside a new
        // directory (e.g. config/.env.local) would be invisible to both the check below and the
        // staging loop, silently committing it.
        guard case .success(let entries) = repo.status(options: [.includeUntracked, .recurseUntrackedDirs]) else {
            throw RepoBootstrapError(reason: "Couldn't read git status.", kind: .historyFailed)
        }
        let dirty = !entries.isEmpty
        guard noCommits || dirty else { return }
        // A git-init'd-but-truly-empty directory (no commits, nothing to stage) must fail loudly
        // rather than create a content-less root commit — matching the old subprocess `git commit`
        // path, which reliably failed with "nothing to commit" in this case. Silently proceeding
        // would create a real (but empty) GitHub repository where publish previously refused.
        guard dirty else {
            throw RepoBootstrapError(reason: "Nothing to commit — the site directory is empty.", kind: .emptySite)
        }

        // Refuse to stage likely-secret files. Staging everything would otherwise sweep
        // .env/.env.local etc. into the repo; "private by default" doesn't protect a repo later
        // made public or visible org-wide, and secrets persist in history even after a force-push.
        let secrets = Self.dotenvFiles(inStatus: entries, sourceDirectory: source)
        guard secrets.isEmpty else {
            throw RepoBootstrapError(reason: "Refusing to publish: \(secrets.joined(separator: ", ")) "
                + "would be committed. Add \(secrets.count == 1 ? "it" : "them") to .gitignore first.", kind: .secretFiles)
        }

        emit(.progress(step: .committing, message: "Committing your site…"))
        for entry in entries {
            if entry.status.contains(.workTreeDeleted), let path = Self.statusPath(entry) {
                if case .failure(let error) = repo.remove(path: path) {
                    throw RepoBootstrapError(reason: "git rm failed for \(path).\n\(error.localizedDescription)", kind: .historyFailed)
                }
            } else if let path = Self.statusPath(entry) {
                if case .failure(let error) = repo.add(path: path) {
                    throw RepoBootstrapError(reason: "git add failed for \(path).\n\(error.localizedDescription)", kind: .historyFailed)
                }
            }
        }
        let signature: Signature
        if case .success(let configuredSignature) = repo.defaultSignature() {
            signature = configuredSignature
        } else if let signatureFallback {
            // Logged, not silent — same reasoning as `GitIdentity.signature(for:)`: substituting an
            // identity changes what lands in the user's git history, and that's just as true of a
            // new site's very first commit as of any later one (PR #983 review).
            await GitIdentity.logSubstitution(signatureFallback)
            signature = signatureFallback
        } else {
            throw RepoBootstrapError(reason: "No git identity configured (user.name/user.email).", kind: .noIdentity)
        }
        guard case .success = repo.commit(message: "Initial commit", signature: signature) else {
            throw RepoBootstrapError(reason: "git commit failed.", kind: .historyFailed)
        }
    }

    /// The path a `StatusEntry` refers to: the working-tree delta's path when present (covers
    /// untracked/modified/deleted), falling back to the index delta's path for entries that are
    /// staged but otherwise unchanged in the working tree.
    private static func statusPath(_ entry: StatusEntry) -> String? {
        entry.indexToWorkDir?.newFile?.path ?? entry.indexToWorkDir?.oldFile?.path
            ?? entry.headToIndex?.newFile?.path
    }

    /// Paths among `status(options:)` entries whose filename is a dotenv secret (`.env` or
    /// `.env.<anything>`), except a names-only `.env.schema` (``EnvSchemaFile``).
    static func dotenvFiles(inStatus entries: [StatusEntry], sourceDirectory: URL) -> [String] {
        entries.compactMap { entry -> String? in
            guard let path = statusPath(entry) else { return nil }
            let name = (path as NSString).lastPathComponent
            guard name == ".env" || name.hasPrefix(".env.") else { return nil }
            return EnvSchemaFile.isCommittable(path, sourceDirectory: sourceDirectory) ? nil : path
        }
    }
    #else
    /// Reads `origin`; nil if there's no remote or `source` isn't a git repo. Off-Darwin there's
    /// no App Sandbox to route around, so plain subprocess git remains correct here.
    public func remote(of source: URL) async -> RemoteRepo? {
        guard let r = try? await run(env, ["git", "remote", "get-url", "origin"], source),
              r.exitCode == 0 else { return nil }
        return RemoteRepo.parse(remoteURL: r.stdout)
    }

    /// `git init` if needed, then commit if there are no commits or a dirty tree. Throws on git error.
    func ensureCommittable(source: URL, emit: @Sendable (Event) -> Void) async throws {
        let inside = try? await run(env, ["git", "rev-parse", "--is-inside-work-tree"], source)
        if inside?.exitCode != 0 {
            emit(.progress(step: .initializing, message: "Initializing git repository…"))
            let initR = try await run(env, ["git", "init"], source)
            guard initR.exitCode == 0 else { throw RepoBootstrapError(reason: "git init failed.\n\(initR.stderr)", kind: .historyFailed) }
        }

        let head = try? await run(env, ["git", "rev-parse", "HEAD"], source)
        let status = try await run(env, ["git", "status", "--porcelain"], source)
        let noCommits = head?.exitCode != 0
        let dirty = !status.stdout.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        guard noCommits || dirty else { return }

        // Refuse to stage likely-secret files. `git add -A` would otherwise sweep .env/.env.local
        // etc. into the repo; "private by default" doesn't protect a repo later made public or
        // visible org-wide, and secrets persist in history even after a force-push.
        let secrets = Self.dotenvFiles(inPorcelain: status.stdout, sourceDirectory: source)
        guard secrets.isEmpty else {
            throw RepoBootstrapError(reason: "Refusing to publish: \(secrets.joined(separator: ", ")) "
                + "would be committed. Add \(secrets.count == 1 ? "it" : "them") to .gitignore first.", kind: .secretFiles)
        }

        emit(.progress(step: .committing, message: "Committing your site…"))
        let add = try await run(env, ["git", "add", "-A"], source)
        guard add.exitCode == 0 else { throw RepoBootstrapError(reason: "git add failed.\n\(add.stderr)", kind: .historyFailed) }
        let commit = try await run(env, ["git", "commit", "-m", "Initial commit"], source)
        guard commit.exitCode == 0 else { throw RepoBootstrapError(reason: "git commit failed.\n\(commit.stderr)", kind: .historyFailed) }
    }

    /// Paths in `git status --porcelain` output whose filename is a dotenv secret (`.env` or
    /// `.env.<anything>`), except a names-only `.env.schema` (``EnvSchemaFile``). Porcelain v1
    /// lines are `XY <path>` (or `XY <old> -> <new>` for renames).
    static func dotenvFiles(inPorcelain porcelain: String, sourceDirectory: URL) -> [String] {
        porcelain.split(whereSeparator: \.isNewline).compactMap { line in
            guard line.count > 3 else { return nil }
            let entry = String(line.dropFirst(3))                       // strip the 2 status cols + space
            let path = entry.components(separatedBy: " -> ").last ?? entry   // rename → use the new path
            let name = (path as NSString).lastPathComponent
            guard name == ".env" || name.hasPrefix(".env.") else { return nil }
            return EnvSchemaFile.isCommittable(path, sourceDirectory: sourceDirectory) ? nil : path
        }
    }
    #endif

    /// Local git init+commit only — no GitHub involved. Reuses the same staging/secret-file/
    /// identity checks as `publish`'s preflight. Entry point for the new-site scaffold, which
    /// must land a real initial commit before the site can be cloned into a container runtime
    /// (an empty, commit-less repo fails `git checkout HEAD`) — see CLAUDE.md's "Git is the
    /// source of truth" (#72).
    public func commitAll(source: URL) async throws {
        #if canImport(Darwin)
        // Preserve the user's configured identity when libgit2 can resolve one. The app identity
        // is only a fallback: a sandboxed build cannot necessarily read ~/.gitconfig even when
        // Terminal can, and a commit-less new site cannot be cloned into the container runtime.
        try await ensureCommittable(source: source, signatureFallback: GitIdentity.appFallback, emit: { _ in })
        #else
        try await ensureCommittable(source: source, emit: { _ in })
        #endif
    }

    /// Detect → (auth) → ensure committable → gate → create + push. Streams progress; settles to
    /// `.published` / `.needsAuth` / `.blocked` / `.failed`. Idempotent: an already-published site
    /// yields `.published(existing)` with no side effects. `siteID` keys the gate's runtime lookup
    /// (#1959) — the scan runs in the site's container, on the commit `ensureCommittable` just
    /// made, so what's scanned is exactly what would be pushed.
    ///
    /// `snapshot: true` (#2350) sends the current files only, as one commit, so earlier commits
    /// that held an environment file never leave the Mac. The gate then skips its history check.
    public nonisolated func publish(
        siteID: String, source: URL, repoName: String, isPrivate: Bool, snapshot: Bool = false
    ) -> AsyncStream<Event> {
        AsyncStream { continuation in
            let task = Task {
                let emit: @Sendable (Event) -> Void = { continuation.yield($0) }

                emit(.progress(step: .checkingRemote, message: "Checking for an existing remote…"))
                if let existing = await self.remote(of: source) {
                    emit(.published(existing)); continuation.finish(); return
                }

                if await self.provider.isAuthenticated() == false {
                    emit(.needsAuth); continuation.finish(); return
                }

                do {
                    try await self.ensureCommittable(source: source, emit: emit)
                    emit(.progress(step: .scanning, message: "Checking your site before it leaves this Mac…"))
                    switch await self.gate.check(
                        siteID: siteID, sourceDirectory: source, configDirectory: nil, source: "publish:\(siteID)",
                        includeHistory: !snapshot
                    ) {
                    case .passed:
                        break
                    case .blocked(let failures, let warnings):
                        emit(.blocked(failures: failures, warnings: warnings)); continuation.finish(); return
                    case .error(let reason):
                        emit(.failed(reason: reason, kind: .safetyCheckUnavailable)); continuation.finish(); return
                    case .siteNotRunning:
                        emit(.failed(reason: SourcePublishGate.siteNotRunningReason, kind: .siteNotRunning))
                        continuation.finish(); return
                    }
                    emit(.progress(step: .creatingRepo, message: self.host == .github
                        ? "Creating private repository on GitHub…" : "Making a private copy in your Cloudflare account…"))
                    // Sanitize the display name: callers pass human names ("My Cool Site!"); GitHub
                    // repo names must be URL-safe slugs, so derive one via SiteSlug.
                    let slug = SiteSlug.derive(from: repoName)
                    let created: RemoteRepo
                    if snapshot {
                        created = try await self.publishSnapshot(siteID: siteID, slug: slug, isPrivate: isPrivate, source: source)
                    } else {
                        created = try await self.provider.createAndPush(name: slug, isPrivate: isPrivate, source: source)
                    }
                    emit(.progress(step: .pushing, message: self.host == .github
                        ? "Pushed to \(created.url.absoluteString)" : "Your site's files are in your Cloudflare account"))
                    emit(.published(created))
                } catch let err as RepoBootstrapError {
                    emit(.failed(reason: err.reason, kind: err.kind))
                } catch {
                    emit(.failed(reason: "\(error)", kind: .other))
                }
                continuation.finish()
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    /// Creates the repository, then sends one snapshot commit of the current files (#2350).
    private func publishSnapshot(siteID: String, slug: String, isPrivate: Bool, source: URL) async throws -> RemoteRepo {
        guard let branch = await snapshots.currentBranch(source) else {
            throw RepoBootstrapError(reason: "Anglesite couldn't tell which version of this site to publish.")
        }
        let created = try await provider.create(name: slug, isPrivate: isPrivate, source: source)
        let log = "publish:\(siteID)"
        // The repository now exists and `origin` points at it, so a second "Publish to GitHub"
        // reports it as published. Say how to send the site instead (#2384 review); Back Up
        // refuses `main`, so only suggest it elsewhere.
        // Cloudflare's empty repository is taken back, so nothing is left to finish; when that
        // fails, `origin` is gone all the same and Back Up has nowhere to send it (#1266).
        func failure(_ reason: String) async -> RepoBootstrapError {
            if await provider.undoCreate(created, source: source) {
                return RepoBootstrapError(reason: "Couldn't send the site: \(reason)", kind: .notSent)
            }
            if host == .cloudflareArtifacts {
                return RepoBootstrapError(
                    reason: "Created \(created.url.absoluteString), but couldn't send the site: \(reason)",
                    kind: .createdNotPushed)
            }
            let next = branch == "main" ? "" : " Back Up sends it there."
            return RepoBootstrapError(
                reason: "Created \(created.url.absoluteString), but couldn't send the site: \(reason)"
                    + (reason.hasSuffix(".") ? "" : ".") + next)
        }
        if case .failed(let reason) = await snapshots.prepare(source, branch, log) { throw await failure(reason) }
        let subject = "Publish \(ISO8601DateFormatter().string(from: Date()))"
        if case .failed(let reason) = await snapshots.push(source, branch, subject, log) { throw await failure(reason) }
        return created
    }

    /// Production wiring. On Darwin, repo creation + push run in-process via `HTTPRepoProvider`
    /// (#654) — `runner` still exists for the off-Darwin `RepoProvider`/preflight fallback, so it's
    /// always built. Off-Darwin, `git`/`gh` run through `ProcessSupervisor.shared.run`, which
    /// streams their output into `logCenter` under `repo-bootstrap` itself (#1966) — per
    /// CLAUDE.md "logs are sacred", every spawned subprocess must reach the debug pane.
    ///
    /// `host` picks where a new repository goes. GitHub is the default; Cloudflare (#1266) is a
    /// choice the UI offers only when `ArtifactsGitAccess.isAvailable()` says it will work, and only
    /// on Darwin — elsewhere the provider reports that it isn't signed in.
    public static func live(
        host: RepoHost = .github, supervisor: ProcessSupervisor = .shared, logCenter: LogCenter = .shared
    ) -> RepoBootstrap {
        let runner: RepoCommandRunner = { executable, args, cwd in
            try await supervisor.run(
                source: "repo-bootstrap", executable: executable, arguments: args,
                currentDirectoryURL: cwd, logCenter: logCenter)
        }
        #if canImport(Darwin)
        switch host {
        case .github: return RepoBootstrap(provider: HTTPRepoProvider(), run: runner)
        case .cloudflareArtifacts: return RepoBootstrap(provider: ArtifactsRepoProvider(), host: host, run: runner)
        }
        #else
        switch host {
        case .github: return RepoBootstrap(provider: GHRepoProvider(run: runner), run: runner)
        case .cloudflareArtifacts: return RepoBootstrap(provider: UnavailableRepoProvider(), host: host, run: runner)
        }
        #endif
    }
}

#if !canImport(Darwin)
/// Stands in for a host this platform has no provider for yet: never signed in, creates nothing.
struct UnavailableRepoProvider: RepoProvider {
    func isAuthenticated() async -> Bool { false }
    func createAndPush(name: String, isPrivate: Bool, source: URL) async throws -> RemoteRepo {
        throw RepoBootstrapError(reason: "This isn't available on this platform yet.")
    }
    func create(name: String, isPrivate: Bool, source: URL) async throws -> RemoteRepo {
        throw RepoBootstrapError(reason: "This isn't available on this platform yet.")
    }
}
#endif
