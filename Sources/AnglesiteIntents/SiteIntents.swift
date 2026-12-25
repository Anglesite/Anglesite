import AppIntents
import AnglesiteCore

/// The four App Intents. Each is a thin adapter over `SiteOperations` (Core), which holds all
/// the testable Result→dialog logic. No Claude/LLM process is involved — the intents drive the
/// deterministic command actors directly.
///
/// Tests bypass `@Dependency` and `requestConfirmation` through `SiteOperationsOverride.scoped`.
/// `@Dependency` is gated by the AppIntents runtime to its own perform flow — direct
/// `intent.perform()` calls from unit tests would otherwise crash. See `SiteOperationsOverride`.
///
/// macOS 27 — `LongRunningIntent` / `CancellableIntent` / `performBackgroundTask(onCancel:)` —
/// are gated behind `#if compiler(>=6.4)` until GH ships Xcode 27 on the macos-15 runner. On
/// Xcode 26.3 (Swift 6.3) the intents fall back to plain `AppIntent` with inline `await` calls
/// (no extended budget, no Cancel UI). See #128 for cleanup once CI catches up.

/// Deploys a site to production via `SiteOperations`. The only intent that both confirms with
/// the user *and* still runs the pre-deploy security gate — confirmation guards against
/// accidental voice/Shortcut triggers; the scan inside `DeployCommand` guards the content.
public struct DeploySiteIntent: AppIntent {
    /// The verb Siri/Shortcuts display and match against.
    public static let title: LocalizedStringResource = "Publish Site"
    /// One-line explanation shown in the Shortcuts action gallery.
    public static let description = IntentDescription(
        "Publish a site, so that visitors see it as it is now in Anglesite. The site must be open in Anglesite.")
    /// Runs only for someone who can unlock the device, because the change can reach visitors
    /// (#2755). The system's default also runs an intent on a locked device.
    public static let authenticationPolicy: IntentAuthenticationPolicy = .requiresAuthentication

    /// The site to deploy, resolved through ``SiteEntity``'s `defaultQuery`.
    @Parameter(title: "Site", description: "The site to publish.") public var site: SiteEntity
    @Dependency private var ops: any SiteOperationsService

    /// Required by `AppIntent` — the runtime constructs the intent, then fills `@Parameter`s.
    public init() {}

    /// Shortcuts editor sentence: "Publish *site*".
    public static var parameterSummary: some ParameterSummary { Summary("Publish \(\.$site)") }

    /// What to ask before publishing. When the site is showing an earlier version its owner went
    /// back to, the question says that publishing replaces it (#2604).
    static func confirmation(
        for site: SiteStore.Site, siteName: String, ops: any SiteOperationsService
    ) async -> String {
        if let earlier = await ops.earlierVersionOnShow(site: site) {
            return earlier.confirmation(siteName: siteName)
        }
        return "Publish \(siteName)? Visitors will see the site as it is now in Anglesite."
    }

    /// Resolves the site, confirms, and runs the deploy — long-running and cancellable on
    /// Xcode 27 (see the file-level note), inline otherwise.
    ///
    /// Returns the site as a value (like ``AuditSiteIntent``) so an agent/Shortcut can chain
    /// deploy→backup or audit→deploy→backup. The MCP bridge surfaces this as a typed output.
    public func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<SiteEntity> {
        let scoped = SiteOperationsOverride.scoped
        let ops = scoped ?? self.ops
        guard let resolved = await ops.site(id: site.id) else {
            return .result(value: site, dialog: "Couldn't find \(site.displayName).")
        }
        // Test scope skips the confirmation prompt (no UI surface).
        if scoped == nil {
            // Deploy is outward-facing (pushes to production), so confirm before running. The
            // pre-deploy security scan still gates inside DeployCommand — confirmation is an
            // additional guard against accidental voice/Shortcut triggers, not a replacement.
            let question = await Self.confirmation(for: resolved, siteName: site.displayName, ops: ops)
            try await requestConfirmation(dialog: IntentDialog(stringLiteral: question))
        }
        // Deploys (build + upload) routinely exceed the default budget. On Xcode 27 we run via
        // `performBackgroundTask(onCancel:)` so the system can offer Cancel and we get extended
        // execution time. On Xcode 26.3 those APIs don't exist; fall back to inline await — the
        // deploy will run but isn't cancellable from the system UI.
        let result: DeployCommand.Result
        if scoped != nil {
            result = await ops.deploy(site: resolved)
        } else {
            #if compiler(>=6.4)
            let onProgress = IntentProgressAdapter.handler(for: self.progress)
            result = try await performBackgroundTask {
                await ops.deploy(site: resolved, onProgress: onProgress)
            } onCancel: { _ in }  // task cancellation propagates automatically through structured concurrency; no extra cleanup needed
            #else
            result = await ops.deploy(site: resolved)
            #endif
        }
        // The result says whether a Cancel took effect. `Task.isCancelled` can't: a Cancel that
        // comes once the upload has started doesn't stop the publish (#2616).
        return .result(value: site, dialog: IntentDialog(stringLiteral: SiteOperations.dialog(forDeploy: result)))
    }
}

/// Commits and pushes a site backup via `SiteOperations`. No confirmation — backup is additive
/// (snapshot to a draft branch, `.createsContent` in ``AnglesiteOperations``), so prompting
/// would only train users to click through.
public struct BackupSiteIntent: AppIntent {
    /// The verb Siri/Shortcuts display and match against.
    public static let title: LocalizedStringResource = "Back Up Site"
    /// One-line explanation shown in the Shortcuts action gallery.
    public static let description = IntentDescription(
        "Save a copy of a site to your backup. The copy includes your drafts, and other people can read them if the backup is public.")

    /// The site to back up, resolved through ``SiteEntity``'s `defaultQuery`.
    @Parameter(title: "Site", description: "The site to back up.") public var site: SiteEntity
    @Dependency private var ops: any SiteOperationsService

    /// Required by `AppIntent` — the runtime constructs the intent, then fills `@Parameter`s.
    public init() {}

    /// Shortcuts editor sentence: "Back up *site*".
    public static var parameterSummary: some ParameterSummary { Summary("Back up \(\.$site)") }

    /// Resolves the site and runs the backup — long-running and cancellable on Xcode 27 (a git
    /// push on a slow connection can exceed the default budget), inline otherwise.
    ///
    /// Returns the site as a value (like Audit/Deploy) so an agent/Shortcut can chain backup
    /// into a follow-up site operation. The MCP bridge surfaces this as a typed output.
    public func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<SiteEntity> {
        let scoped = SiteOperationsOverride.scoped
        let ops = scoped ?? self.ops
        guard let resolved = await ops.site(id: site.id) else {
            return .result(value: site, dialog: "Couldn't find \(site.displayName).")
        }
        // git push on a slow connection or large repo can exceed the default budget. Same
        // long-running + cancellable adoption as deploy/audit on Xcode 27; fallback on 26.3.
        let result: BackupCommand.Result
        if scoped != nil {
            result = await ops.backup(site: resolved)
        } else {
            #if compiler(>=6.4)
            let onProgress = IntentProgressAdapter.handler(for: self.progress)
            result = try await performBackgroundTask {
                await ops.backup(site: resolved, onProgress: onProgress)
            } onCancel: { _ in }  // task cancellation propagates automatically through structured concurrency; no extra cleanup needed
            #else
            result = await ops.backup(site: resolved)
            #endif
        }
        if Task.isCancelled {
            return .result(value: site, dialog: IntentDialog(stringLiteral: SiteOperations.canceledDialog(operation: "backup", siteName: site.displayName)))
        }
        return .result(value: site, dialog: IntentDialog(stringLiteral: SiteOperations.dialog(forBackup: result)))
    }
}

/// Runs the site audit via `SiteOperations` and speaks the findings. Read-only (build +
/// runners, nothing persisted), so no confirmation gate.
public struct AuditSiteIntent: AppIntent {
    /// The verb Siri/Shortcuts display and match against — "Check", not "Audit", per the
    /// app's plain-language UX (audiences here are site owners, not engineers).
    public static let title: LocalizedStringResource = "Check Site"
    /// One-line explanation shown in the Shortcuts action gallery.
    public static let description = IntentDescription("Check a site for problems. The site must be open in Anglesite.")

    /// The site to check, resolved through ``SiteEntity``'s `defaultQuery`.
    @Parameter(title: "Site", description: "The site to check.") public var site: SiteEntity
    @Dependency private var ops: any SiteOperationsService

    /// Required by `AppIntent` — the runtime constructs the intent, then fills `@Parameter`s.
    public init() {}

    /// Shortcuts editor sentence: "Check *site*".
    public static var parameterSummary: some ParameterSummary { Summary("Check \(\.$site)") }

    /// Resolves the site and runs the audit — long-running and cancellable on Xcode 27 (a full
    /// audit builds the site first), inline otherwise.
    ///
    /// Returns the site as a value so a Shortcut can pipe it straight into Deploy (audit→deploy).
    public func perform() async throws -> some IntentResult & ProvidesDialog & ReturnsValue<SiteEntity> {
        let scoped = SiteOperationsOverride.scoped
        let ops = scoped ?? self.ops
        guard let resolved = await ops.site(id: site.id) else {
            return .result(value: site, dialog: "Couldn't find \(site.displayName).")
        }
        // A full audit (build + runners) can exceed the default budget. Same long-running +
        // cancellable adoption as deploy/backup on Xcode 27; fallback on 26.3.
        let result: AuditCommand.Result
        if scoped != nil {
            result = await ops.audit(site: resolved)
        } else {
            #if compiler(>=6.4)
            let onProgress = IntentProgressAdapter.handler(for: self.progress)
            result = try await performBackgroundTask {
                await ops.audit(site: resolved, onProgress: onProgress)
            } onCancel: { _ in }  // task cancellation propagates automatically through structured concurrency; no extra cleanup needed
            #else
            result = await ops.audit(site: resolved)
            #endif
        }
        if Task.isCancelled {
            return .result(value: site, dialog: IntentDialog(stringLiteral: SiteOperations.canceledDialog(operation: "check", siteName: site.displayName)))
        }
        return .result(value: site, dialog: IntentDialog(stringLiteral: SiteOperations.dialog(forAudit: result)))
    }
}

/// `OpenIntent` (not just `AppIntent`) so Spotlight's semantic-index hits on `SiteEntity` know
/// which verb to run when the user clicks a result. The `OpenIntent` protocol requires the
/// entity parameter to be named `target` — that contract is also why Shortcuts can chain
/// "find a site" → "open that site" by piping the resolved entity straight in.
public struct OpenSiteIntent: OpenIntent {
    /// The verb Siri/Shortcuts display and match against.
    public static let title: LocalizedStringResource = "Open Site"
    /// One-line explanation shown in the Shortcuts action gallery.
    public static let description = IntentDescription("Open a site window in Anglesite.")
    /// `true` because opening a window is the whole point — a background invocation with no
    /// foregrounded app would succeed invisibly.
    public static let openAppWhenRun = true

    /// The site to open. Named `target` because the `OpenIntent` protocol requires it — that
    /// contract is what lets Spotlight/Shortcuts pipe a resolved entity in (see the type doc).
    @Parameter(title: "Site", description: "The site to open.") public var target: SiteEntity

    /// Required by `AppIntent` — the runtime constructs the intent, then fills `@Parameter`s.
    public init() {}

    /// Shortcuts editor sentence: "Open *site*".
    public static var parameterSummary: some ParameterSummary { Summary("Open \(\.$target)") }

    /// Routes the request through ``WindowRouter`` because an intent can't call SwiftUI's
    /// `openWindow`; the router opens/focuses the window through one that the app gave it.
    /// `@MainActor` since the router is.
    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        WindowRouter.shared.requestOpen(siteID: target.id)
        return .result(dialog: "Opening \(target.displayName).")
    }
}

#if os(macOS)
/// Opens a page from a Spotlight result. Apple asks for one `OpenIntent` for each type of entity in
/// the index (#2758). The site's window shows the page as a click in its sidebar does.
public struct OpenPageIntent: OpenIntent {
    /// The verb Siri/Shortcuts display and match against.
    public static let title: LocalizedStringResource = "Open Page"
    /// One-line explanation shown in the Shortcuts action gallery.
    public static let description = IntentDescription("Open a page of a site in Anglesite.")
    /// `true` for the same reason as ``OpenSiteIntent/openAppWhenRun``.
    public static let openAppWhenRun = true

    /// The page to open. The `OpenIntent` protocol requires the name `target`.
    @Parameter(title: "Page", description: "The page to open.") public var target: PageEntity

    /// Required by `AppIntent` — the runtime constructs the intent, then fills `@Parameter`s.
    public init() {}

    /// Shortcuts editor sentence: "Open *page*".
    public static var parameterSummary: some ParameterSummary { Summary("Open \(\.$target)") }

    /// Asks for the site's window with the page's route, like ``PreviewSiteIntent``.
    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        WindowRouter.shared.requestOpen(siteID: target.siteID, route: target.route)
        return .result(dialog: "Opening \(target.displayName).")
    }
}

/// Opens a post, or a draft, from a Spotlight result. See ``OpenPageIntent``.
public struct OpenPostIntent: OpenIntent {
    /// The verb Siri/Shortcuts display and match against.
    public static let title: LocalizedStringResource = "Open Post"
    /// One-line explanation shown in the Shortcuts action gallery.
    public static let description = IntentDescription("Open a post or a draft of a site in Anglesite.")
    /// `true` for the same reason as ``OpenSiteIntent/openAppWhenRun``.
    public static let openAppWhenRun = true

    /// The post to open. The `OpenIntent` protocol requires the name `target`.
    @Parameter(title: "Post", description: "The post to open.") public var target: PostEntity
    @Dependency private var graph: SiteContentGraph

    /// Required by `AppIntent` — the runtime constructs the intent, then fills `@Parameter`s.
    public init() {}

    /// Shortcuts editor sentence: "Open *post*".
    public static var parameterSummary: some ParameterSummary { Summary("Open \(\.$target)") }

    /// Asks for the site's window with the post's route, which the graph knows: a site can serve a
    /// collection from an address of its own (#2675). A post that is gone by now opens its site.
    @MainActor
    public func perform() async throws -> some IntentResult & ProvidesDialog {
        let post = await (ContentGraphOverride.scoped ?? graph).post(id: target.id)
        WindowRouter.shared.requestOpen(siteID: target.siteID, route: post.map(postRoute(for:)))
        return .result(dialog: "Opening \(target.displayName).")
    }
}
#endif

// `LongRunningIntent` (→ `ProgressReportingIntent` → `AppIntent`) tells the system this work
// can exceed the default intent execution budget, so a real deploy/audit/backup invoked from
// Siri or a background Shortcut isn't killed mid-run. `CancellableIntent` lets the system
// offer a Cancel affordance; cancellation propagates into the operation task, whose command
// actor SIGTERMs the running build/cf/git so it actually stops (see DeployCommand,
// AuditCommand, BackupCommand). Both protocols are marker-only — no required methods —
// so empty conditional conformance extensions are sufficient. Gated until #128 lands.
#if compiler(>=6.4)
extension DeploySiteIntent: LongRunningIntent, CancellableIntent {}
extension BackupSiteIntent: LongRunningIntent, CancellableIntent {}
extension AuditSiteIntent: LongRunningIntent, CancellableIntent {}
#endif
