import Foundation

/// What Siri, Shortcuts, AppleScript and a paired iPhone or iPad can do with a site, and the
/// sentences they show for each outcome. The App Intent structs are thin adapters over this.
///
/// It has no way of its own to publish or check a site: both happen in the site's open window
/// (#2616), so there is one publish sequence, `DeployModel`'s.
///
/// A missing security-scoped grant (MAS) or a not-found site is mapped onto each command's
/// own `.failed` case so callers handle exactly one Result type per operation.
public struct SiteOperations: Sendable {
    private let store: SiteStore
    private let openSites: OpenSitePublisherRegistry
    private let backupCommand: @Sendable () -> BackupCommand

    /// - Parameters:
    ///   - store: Where sites are looked up.
    ///   - openSites: The open windows that publish and check sites. The app passes `.shared`.
    ///   - backupCommand: Makes the command for one backup. Tests pass one with a scripted `git`.
    public init(
        store: SiteStore = .shared, openSites: OpenSitePublisherRegistry,
        backupCommand: @escaping @Sendable () -> BackupCommand = { BackupCommand() }
    ) {
        self.store = store
        self.openSites = openSites
        self.backupCommand = backupCommand
    }

    /// Resolve a site id (as carried by `SiteEntity`) to the registry's `Site`.
    public func site(id: String) async -> SiteStore.Site? {
        await store.find(id: id)
    }

    /// Whether publishing `site` would replace an earlier version its owner went back to (#2604).
    /// `nil` too when the site's folder can't be opened: ``deploy(site:onProgress:)`` then fails
    /// for that same reason, and says so.
    public func earlierVersionOnShow(site: SiteStore.Site) async -> EarlierVersionOnShow? {
        try? await SiteAccess.withScopedAccess(to: site, in: store) { url in
            await EarlierVersionOnShow.read(sourceDirectory: url, configDirectory: site.configDirectory)
        }
    }

    /// What visitors would see differently after a publish of `site` (#2757). `nil` when that can't be
    /// worked out, and when the site's folder can't be opened.
    public func publishChanges(site: SiteStore.Site) async -> PublishChanges? {
        try? await SiteAccess.withScopedAccess(to: site, in: store) { url in
            await PublishChanges.read(sourceDirectory: url, configDirectory: site.configDirectory)
        }
    }

    // MARK: Operations

    /// Publishes the site in its open window (#2616), which has the container a publish is built
    /// in. A site that isn't open is refused with what to do. Never throws, per the type's
    /// one-Result-per-operation contract.
    public func deploy(site: SiteStore.Site, onProgress: ProgressHandler? = nil) async -> DeployCommand.Result {
        await openSites.publish(siteID: site.id, onProgress: onProgress)
            ?? .failed(reason: Self.siteNotOpenReason(siteName: site.name, next: "publish again"), exitCode: nil)
    }

    /// Runs the site's backup inside scoped access; access and lookup failures fold into
    /// `BackupCommand.Result.failed` rather than throwing.
    public func backup(site: SiteStore.Site, onProgress: ProgressHandler? = nil) async -> BackupCommand.Result {
        do {
            return try await SiteAccess.withScopedAccess(to: site, in: store) { url in
                await backupCommand().backup(siteID: site.id, siteDirectory: url, onProgress: onProgress)
            }
        } catch let SiteAccess.AccessError.noGrant(message) {
            return .failed(reason: message, exitCode: nil)
        } catch {
            return .failed(reason: error.localizedDescription, exitCode: nil)
        }
    }

    /// Checks the site in its open window (#2616), as for ``deploy(site:onProgress:)``.
    public func audit(site: SiteStore.Site, onProgress: ProgressHandler? = nil) async -> AuditCommand.Result {
        await openSites.check(siteID: site.id, onProgress: onProgress)
            ?? .failed(
                reason: Self.siteNotOpenReason(siteName: site.name, next: "check it again"),
                exitCode: nil, logTail: [])
    }

    // MARK: Dialog mapping (pure)

    /// Why a site that isn't open can't be published or checked from outside its window (#2616).
    /// `next` is the last step: what to ask for again.
    static func siteNotOpenReason(siteName: String, next: String) -> String {
        "\(siteName) isn't open. Open it in Anglesite, wait for its preview to appear, then \(next)."
    }

    /// Maps a deploy result onto the sentence Siri/Shortcuts speaks or shows. Pure and static so
    /// intent tests can assert exact strings without running any operation. Worded for the owner
    /// (#2291): publishing, the safety check and the site's address — never Workers, deploys or
    /// zones. Shortcuts has no Details disclosure, so a technical reason isn't added here.
    public static func dialog(forDeploy result: DeployCommand.Result) -> String {
        switch result {
        case .succeeded(let url, _):
            return "Published to \(url.absoluteString)."
        case .blocked(let failures, _):
            return "Publishing stopped: Anglesite's safety check found \(issueCount(failures.count)) to fix first. Open the site in Anglesite to see them."
        case .workerNameConflict(let name):
            return "Publishing stopped: \(nameTakenSentence(name))"
        case .domainConfigDrift(let findings):
            return "Publishing stopped: \(driftSentence(findings.count))"
        case .failed(PublishCancellation.canceledReason, _):
            return "Publishing was canceled. Your live site didn't change."
        case .failed(let reason, _):
            return publishFailedSentence(reason)
        }
    }

    /// Why a publish failed, without the build tools' own words. These are the drawer's sentences
    /// (`OwnerFacingCopy.operation`), so keep the two in step; that copy is localized and lives in
    /// the app. Shortcuts has no Show Details, so a next step is added where the log would help.
    private static func publishFailedSentence(_ reason: String) -> String {
        switch OwnerPhrasing.operationKind(for: reason) {
        case .buildFailed:
            return "Anglesite couldn't build this site. Nothing was published, and your edits are saved. Open the site in Anglesite and choose Publish Site to see why."
        case .buildInterrupted:
            return "Building this site was interrupted. Nothing was published, and your edits are saved. Try again."
        case .publishRejected:
            return "Cloudflare didn't accept this publish. Your site online is unchanged, and your edits are saved. Open the site in Anglesite and choose Publish Site to see why."
        case .publishUnconfirmed:
            return "Anglesite couldn't confirm this publish went through — it may have already succeeded. Check again in a few minutes before trying once more."
        case .publishInterrupted:
            return "Publishing was interrupted. Your edits are saved. Try again in a few minutes."
        case .nameCheckUnavailable:
            return "Anglesite couldn't check if another site on your Cloudflare account has this site's name. Nothing was published, and your edits are saved. Check your internet connection and your Cloudflare sign-in, then publish again."
        case .safetyCheckUnavailable:
            return "Anglesite's safety check couldn't run, so nothing was published. Your edits are saved. Try again. If that doesn't help, close the site and open it again."
        case .siteCopyUnavailable:
            return "Anglesite couldn't get this site ready to build on this Mac. Nothing was published, and your edits are saved. Close the site and open it again. When its preview shows, try again."
        case .cloudflareSetupFailed:
            return "Anglesite couldn't set up what this site needs on Cloudflare. Nothing was published, and your edits are saved. Try again in a few minutes. If that doesn't help, sign in again in Settings ▸ Hosting."
        case .keysUnavailable:
            return "Anglesite couldn't get this site's keys from the Keychain on this Mac. Nothing was published, and your edits are saved. Publish again. If macOS asks to use your keychain, click Allow."
        case .settingsUnavailable:
            return "Anglesite couldn't read or save this site's settings on this Mac. Nothing was published, and your edits are saved. Make sure that this Mac has free storage, then publish again."
        case .siteNameUnusable:
            return "Cloudflare can't use the name that this site has there. Nothing was published, and your edits are saved."
        case .featuresConflict:
            return "Anglesite can't publish this site's features together. Nothing was published, and your edits are saved. Turn off the feature that you turned on last, then publish again."
        case .cloudflareSignInUnreadable:
            return "Anglesite couldn't read your Cloudflare sign-in. Your edits are saved. Sign in again in Settings ▸ Hosting."
        case .cloudflareSignInNeeded:
            return "Anglesite needs you to sign in to Cloudflare. Nothing was published, and your edits are saved. Open the site in Anglesite and choose Publish Site to sign in."
        case .cloudflareUnreachable:
            return "Anglesite couldn't reach Cloudflare. Nothing was published, and your edits are saved. Check your internet connection, then try again."
        case .canceled:
            return "Publishing was canceled."
        case .unknown:
            return "Publishing failed: \(reason)"
        }
    }

    /// Backup counterpart to `dialog(forDeploy:)` — pure result-to-sentence mapping. Names the
    /// destination as the owner knows it ("GitHub"), never the commit or the remote URL.
    public static func dialog(forBackup result: BackupCommand.Result) -> String {
        switch result {
        case .succeeded(_, _, let remote):
            return "Backed up to \(OwnerPhrasing.backupDestinationLabel(remote: remote))."
        case .noChanges:
            return "No changes to back up."
        case .blocked(let failures, _):
            let count = failures.count
            let noun = count == 1 ? "issue" : "issues"
            return "Backup stopped by Anglesite's safety check (\(count) \(noun) to fix before this site can leave your Mac). Open the site in Anglesite to see them."
        case .failed(let reason, _):
            return "Backup failed: \(reason)"
        }
    }

    /// Audit counterpart to `dialog(forDeploy:)` — says how many problems there are and how many
    /// are important, and names the checks that couldn't run, so a check that didn't happen never
    /// sounds clean.
    public static func dialog(forAudit result: AuditCommand.Result) -> String {
        switch result {
        case .succeeded(let report, _) where report.runnersExecuted.isEmpty && !report.runnersSkipped.isEmpty:
            return "Anglesite couldn't check this site: none of the checks could run. Open the site in Anglesite and choose Audit to see why."
        case .succeeded(let report, _):
            return [checkSummary(report), report.skippedSummary].compactMap { $0 }.joined(separator: " ")
        case .failed(AuditCommand.buildFailedReason, _, _):
            return "Anglesite couldn't check this site, because it didn't build. Open it in Anglesite and choose Audit to see why."
        case .failed(let reason, _, _):
            return "Anglesite couldn't check this site: \(reason)"
        }
    }

    /// "Anglesite found 3 problems. 1 is important." An `.info` finding is a suggestion, so it
    /// doesn't count as a problem.
    private static func checkSummary(_ report: AuditReport) -> String {
        func count(_ severity: AuditReport.Finding.Severity) -> Int {
            report.findings.filter { $0.severity == severity }.count
        }
        let important = count(.critical)
        let problems = important + count(.warning)
        let suggestions = count(.info)
        var sentences: [String] = []
        switch (problems, important) {
        case (0, _):
            sentences.append(report.runnersSkipped.isEmpty
                ? "Anglesite found no problems." : "Anglesite found no problems in the checks that ran.")
        case (1, 1):
            sentences.append("Anglesite found 1 important problem.")
        default:
            sentences.append("Anglesite found \(problems) problem\(problems == 1 ? "" : "s").")
            if important > 0 { sentences.append("\(important) \(important == 1 ? "is" : "are") important.") }
        }
        if suggestions > 0 {
            sentences.append("It also has \(suggestions) suggestion\(suggestions == 1 ? "" : "s").")
        }
        return sentences.joined(separator: " ")
    }

    /// "1 issue" / "3 issues".
    private static func issueCount(_ count: Int) -> String {
        "\(count) \(count == 1 ? "issue" : "issues")"
    }

    /// A first-publish name clash, as Shortcuts says it (#2291). On the next publish started in the
    /// app, it asks when the other site can be this one (#2685), and otherwise picks a free name.
    private static func nameTakenSentence(_ name: String) -> String {
        "a site on your Cloudflare account already uses the name “\(name)”. Publish the site once from Anglesite: it asks you when that can be this same site, and otherwise Anglesite will choose a free name."
    }

    /// Declared-vs-live address settings drift (#1173), in the owner's terms.
    private static func driftSentence(_ count: Int) -> String {
        let agreement = count == 1 ? "setting on Cloudflare doesn't" : "settings on Cloudflare don't"
        return "\(count) of your address's \(agreement) match what this site expects. Open the site in Anglesite to review them."
    }

    public static func canceledDialog(operation: String, siteName: String) -> String {
        "Canceled the \(operation) of \(siteName)."
    }
}
