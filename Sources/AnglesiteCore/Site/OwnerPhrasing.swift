import Foundation

/// Classifies the raw, tool-phrased failure reasons the site operations produce (`SyncEngine`,
/// `BackupCommand`, `DeployCommand`, `AuditCommand`) into owner-facing kinds, so the primary
/// surface can say what happened to the owner's *site* instead of quoting git, npm, or cf
/// (#1963, decision D1 in `docs/specs/2026-09-08-product-direction-review-decisions.md`).
///
/// The raw reason is never thrown away: ``detail(reason:exitCode:)`` folds it (plus the exit
/// code, when there is one) into a single technical line the app keeps under a "Show Details"
/// disclosure or in the Debug pane for support conversations. This module is deliberately
/// copy-free — `AnglesiteCore` isn't localized, so each kind's owner-facing sentence lives in the
/// app (`OwnerFacingCopy`) where `String(localized:)` puts it in the String Catalog.
///
/// Classification is keyword-based on the reason text the operations emit today; unrecognized
/// reasons fall through to each enum's `unknown` case, which the app renders with a generic
/// sentence and the raw reason under Show Details. Adding a new raw reason shape to an operation
/// should come with a keyword here (and a test in `OwnerPhrasingTests`).
public enum OwnerPhrasing {
    // MARK: - iCloud sync

    /// Why an iCloud sync pull/push stopped, phrased as consequences for the owner's site.
    public enum SyncKind: String, Equatable, Sendable, CaseIterable {
        /// iCloud hasn't finished downloading the site's history yet — transient.
        case waitingForICloud
        /// The site has no saved history yet, so there's nothing to sync.
        case nothingToSync
        /// The site's latest edits aren't in its history yet; sync resumes once they are.
        case unsavedEdits
        /// The site's history is in a state the sync engine won't touch (detached HEAD).
        case historyInUnexpectedState
        /// Changes from another Mac couldn't be combined automatically.
        case couldNotCombineChanges
        /// The copy of the site's history in iCloud is unreadable (malformed/corrupt artifact).
        case cloudCopyUnreadable
        /// Anglesite couldn't write the site's history into iCloud Drive.
        case cloudWriteFailed
        /// Anglesite couldn't read the site's history from iCloud Drive.
        case cloudReadFailed
        /// Anything else.
        case unknown
    }

    /// Maps a `SyncEngine`/`SyncScheduler` failure reason to a ``SyncKind``.
    public static func syncKind(for reason: String) -> SyncKind {
        let r = reason.lowercased()
        if r.contains("waiting for icloud") { return .waitingForICloud }
        if r.contains("no commits yet") || r.contains("nothing to sync") { return .nothingToSync }
        if r.contains("uncommitted changes") || r.contains("snapshot local changes") { return .unsavedEdits }
        if r.contains("detached-head") || r.contains("detached head") || r.contains("check out a branch") {
            return .historyInUnexpectedState
        }
        if r.contains("couldn't push the result") { return .cloudWriteFailed }
        // "no synced history found yet at source.bundle." names the artifact file, so it must
        // be classified before the corrupt-artifact keywords below see "bundle".
        if r.contains("fetch") || r.contains("no synced history") { return .cloudReadFailed }
        if r.contains("conflict") || r.contains("merge") || r.contains("merged")
            || r.contains("fast-forward") || r.contains("divergence") || r.contains("compare local history")
            || r.contains("checkout failed") {
            return .couldNotCombineChanges
        }
        if r.contains("packfile") || r.contains("bundle") || r.contains("signature")
            || r.contains("corrupt") || r.contains("truncated") || r.contains("malformed")
            || r.contains("verification") || r.contains("unsupported") || r.contains("no refs") {
            return .cloudCopyUnreadable
        }
        // "couldn't read the sync artifact"/"couldn't write the sync artifact" (from
        // SyncArtifactError.io, BundleArtifact.swift) are disambiguated at the throw site, not
        // by a shared "read or write" phrase this code would otherwise have to guess between -
        // check the read phrasing first since "write the sync artifact" alone used to also match
        // a *read* failure's wrapper text (a real read failure was misclassified as a write
        // failure until this was reordered/disambiguated - see the #1963 review thread).
        if r.contains("couldn't read the sync artifact") || r.contains("couldn't read") {
            return .cloudReadFailed
        }
        if r.contains("sync directory") || r.contains("write the sync artifact")
            || r.contains("capture this site's history") {
            return .cloudWriteFailed
        }
        return .unknown
    }

    // MARK: - Backup

    /// Why a backup (commit + push to the site's online copy) stopped.
    public enum BackupKind: String, Equatable, Sendable, CaseIterable {
        /// The site has no online backup destination yet (no repository / no `origin`).
        case notConnected
        /// The owner canceled.
        case canceled
        /// The site's changes couldn't be sent to the online backup (`git push`).
        case uploadFailed
        /// The site's changes couldn't be recorded into its history (`git add` / `git commit`).
        case recordFailed
        /// The site's history couldn't be read (`git rev-parse` / `git status`).
        case historyUnreadable
        /// Anything else.
        case unknown
    }

    /// Maps a `BackupCommand` failure reason to a ``BackupKind``.
    public static func backupKind(for reason: String) -> BackupKind {
        let r = reason.lowercased()
        if r.contains("canceled") || r.contains("cancelled") { return .canceled }
        // The streamed-step labels come first: their stderr tail is appended to the reason and
        // may itself mention `origin` or a branch, which the later keyword groups would misread.
        if r.contains("git push") { return .uploadFailed }
        if r.contains("git commit") || r.contains("git add") { return .recordFailed }
        if r.contains("isn't a git repository") || r.contains("origin") { return .notConnected }
        if r.contains("rev-parse") || r.contains("git status") || r.contains("commit sha")
            || r.contains("current branch") || r.contains("git repository") {
            return .historyUnreadable
        }
        return .unknown
    }

    // MARK: - Publish / audit

    /// Why a publish (deploy) or audit run stopped. Both pipelines share the build step and
    /// its reason shapes, so one enum covers them.
    public enum OperationKind: String, Equatable, Sendable, CaseIterable {
        /// The site's build didn't succeed (`npm run build` non-zero).
        case buildFailed
        /// The build was killed before it finished.
        case buildInterrupted
        /// Cloudflare didn't accept the publish (`cf deploy` non-zero).
        case publishRejected
        /// `cf deploy` exited successfully, but Anglesite couldn't find the deployed URL in its
        /// output to confirm it — the publish likely went through anyway.
        case publishUnconfirmed
        /// The publish was killed before it finished.
        case publishInterrupted
        /// Cloudflare didn't say whether another site has this site's name, before a first publish.
        case nameCheckUnavailable
        /// Anglesite's pre-publish safety check couldn't run at all.
        case safetyCheckUnavailable
        /// The copy of the site that a publish builds couldn't be made or reached on this Mac.
        case siteCopyUnavailable
        /// Cloudflare didn't make or list what the site needs there, such as its database.
        case cloudflareSetupFailed
        /// The site's keys couldn't be read from, or saved in, this Mac's keychain.
        case keysUnavailable
        /// The site's settings couldn't be read or saved on this Mac.
        case settingsUnavailable
        /// Cloudflare can't use the name that the site has there.
        case siteNameUnusable
        /// The site's features can't be published together.
        case featuresConflict
        /// The stored Cloudflare sign-in couldn't be read.
        case cloudflareSignInUnreadable
        /// Nobody is signed in to Cloudflare, or Cloudflare refused the stored sign-in.
        case cloudflareSignInNeeded
        /// The stored Cloudflare sign-in couldn't be renewed now, because Cloudflare didn't answer.
        case cloudflareUnreachable
        /// The owner canceled.
        case canceled
        /// The reason is already owner-phrased (or unrecognized) — show it as-is.
        case unknown

        /// Whether a new Cloudflare sign-in is the way on.
        public var needsCloudflareSignIn: Bool {
            self == .cloudflareSignInNeeded || self == .cloudflareSignInUnreadable
        }
    }

    /// How the reason starts when a `cf` command that sets up the site on Cloudflare failed. What `cf`
    /// printed follows.
    static let cloudflareSetupReason = "couldn't set up this site on Cloudflare: "

    /// The reasons that ``operationKind(for:)`` knows by their start, in lowercase.
    private static let operationKindsByStart: [(start: String, kind: OperationKind)] = [
        ("couldn't check the worker name", .nameCheckUnavailable),
        ("couldn't renew the cloudflare sign-in", .cloudflareUnreachable),
        ("cloudflare refused the saved sign-in", .cloudflareSignInNeeded),
        ("no cloudflare_api_token", .cloudflareSignInNeeded),
        ("anglesite couldn't confirm this site's safety check is intact", .safetyCheckUnavailable),
        ("couldn't get the site's saved history ready to publish", .siteCopyUnavailable),
        ("couldn't exec in the container", .siteCopyUnavailable),
        ("container isn't running", .siteCopyUnavailable),
        ("site build must run in the container runtime", .siteCopyUnavailable),
        ("couldn't copy the site's cloudflare settings into the container", .siteCopyUnavailable),
        (cloudflareSetupReason.lowercased(), .cloudflareSetupFailed),
        ("cf was terminated", .publishInterrupted),
        ("cf created ", .cloudflareSetupFailed),
        ("cf has no d1 database", .cloudflareSetupFailed),
        ("couldn't read cf's list of", .cloudflareSetupFailed),
        ("couldn't read the names of the worker's secrets", .cloudflareSetupFailed),
        ("couldn't look through every kv namespace", .cloudflareSetupFailed),
        ("couldn't prepare activitypub signing key", .keysUnavailable),
        ("couldn't prepare solid-oidc signing key", .keysUnavailable),
        ("couldn't prepare webdav pepper", .keysUnavailable),
        ("couldn't prepare the secrets for signing in", .keysUnavailable),
        ("couldn't prepare emdash's encryption key", .keysUnavailable),
        ("couldn't read this site's settings", .settingsUnavailable),
        ("couldn't save which endpoints this site has", .settingsUnavailable),
        ("couldn't write the worker's configuration", .settingsUnavailable),
        ("couldn't write the emdash worker's configuration", .settingsUnavailable),
        ("invalid worker name", .siteNameUnusable),
        ("invalid r2 bucket name", .siteNameUnusable),
        ("worker route claims are invalid", .featuresConflict),
    ]

    /// Maps a `DeployCommand`/`AuditCommand` failure reason to an ``OperationKind``.
    public static func operationKind(for reason: String) -> OperationKind {
        let r = reason.lowercased()
        // First, because the site's name and the words of other tools follow these starts, and can
        // hold any of the words below.
        if let known = operationKindsByStart.first(where: { r.hasPrefix($0.start) }) { return known.kind }
        if r.contains("canceled") || r.contains("cancelled") { return .canceled }
        if r.contains("cloudflare api token") { return .cloudflareSignInUnreadable }
        if r.contains("pre-deploy scan") || r.contains("pre-deploy check") { return .safetyCheckUnavailable }
        if r.contains("cf deploy") {
            if r.contains("terminated") { return .publishInterrupted }
            // "cf deploy exited successfully (code 0), but no deployed URL could be found in its
            // output — the deploy likely succeeded; check the deploy log for the URL"
            // (CloudflareDeployTarget.swift) is a `.failed` outcome, but it isn't a rejection —
            // its own exit code says the publish went through. Classifying it as
            // `.publishRejected` told owners "Cloudflare didn't accept this publish" when the
            // opposite was true (#1963 review).
            if r.contains("likely succeeded") { return .publishUnconfirmed }
            return .publishRejected
        }
        if r.contains("build was terminated") { return .buildInterrupted }
        if r.contains("npm run build") || r.contains("build failed") { return .buildFailed }
        return .unknown
    }

    // MARK: - Details

    /// The technical line kept for support: the raw reason, plus the exit code when the
    /// operation had one and the reason doesn't already spell it out. Never shown on the
    /// primary surface — it belongs under a "Show Details" disclosure or in the Debug pane.
    public static func detail(reason: String, exitCode: Int32?) -> String {
        let trimmed = reason.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let exitCode else { return trimmed }
        // Command-produced reasons often already carry the code ("npm run build failed (exit 1)",
        // "cf deploy exited with code 1") — appending it again produced "(exit N) (exit N)" once.
        if trimmed.contains("exit \(exitCode)") || trimmed.contains("code \(exitCode)") { return trimmed }
        return trimmed.isEmpty ? "exit code \(exitCode)" : "\(trimmed) (exit code \(exitCode))"
    }

    // MARK: - Three-part failure message (#2292)

    /// Joins the three parts of an owner-facing failure message into one paragraph: what
    /// happened, what is safe, and the one next step (Meridian, "When something goes wrong").
    /// Example: "Anglesite couldn't publish your changes. Your edits are saved. Try again in a
    /// few minutes." Empty or blank parts are left out, so a caller can omit the parts it can't
    /// state truthfully. The parts are owner copy that the app localizes; this only joins them.
    public static func compose(happened: String, safe: String? = nil, next: String? = nil) -> String {
        [happened, safe, next]
            .compactMap { $0?.trimmingCharacters(in: .whitespacesAndNewlines) }
            .filter { !$0.isEmpty }
            .joined(separator: " ")
    }

    /// The technical text for `error`, for a Show Details disclosure or the Debug pane — never
    /// for the primary message. It keeps `localizedDescription` (which can name file paths,
    /// codes, or tools) and adds the error's type and case when the description doesn't
    /// already say them, because a bare Swift error's description is only "The operation
    /// couldn't be completed."
    public static func technicalDetail(for error: any Error) -> String {
        let described = error.localizedDescription.trimmingCharacters(in: .whitespacesAndNewlines)
        let reflected = String(reflecting: error).trimmingCharacters(in: .whitespacesAndNewlines)
        if reflected.isEmpty || described.contains(reflected) { return described }
        if described.isEmpty { return reflected }
        return "\(described)\n\(reflected)"
    }

    // MARK: - Backup destination

    /// A short label for where a backup went, from the `origin` remote URL: the host the owner
    /// signed in to ("GitHub"), not the URL (`https://github.com/me/site.git`) or the git
    /// remote/branch pair. Unrecognized hosts fall back to their hostname; an unparseable
    /// remote (SSH shorthand, local path) falls back to the raw string.
    public static func backupDestinationLabel(remote: String) -> String {
        let trimmed = remote.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return trimmed }
        let host: String?
        if let url = URL(string: trimmed), let h = url.host, !h.isEmpty {
            host = h
        } else if let at = trimmed.firstIndex(of: "@"), let colon = trimmed[at...].firstIndex(of: ":") {
            // git@github.com:me/site.git
            host = String(trimmed[trimmed.index(after: at)..<colon])
        } else {
            host = nil
        }
        guard let host else { return trimmed }
        let lowered = host.lowercased()
        if lowered == "github.com" || lowered.hasSuffix(".github.com") { return "GitHub" }
        if lowered == "gitlab.com" || lowered.hasSuffix(".gitlab.com") { return "GitLab" }
        if lowered == "codeberg.org" { return "Codeberg" }
        return host
    }
}
