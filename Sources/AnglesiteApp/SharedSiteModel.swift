import AnglesiteCore
import AnglesiteSiteModel
import AppKit
import Foundation
import Observation

/// Keeps the open site up to date with what teammates publish, for a site that several people edit.
/// One for each site window.
///
/// The rules are in `SharedSiteSchedule` and `SharedSiteUpdater`. This type shows their status, and
/// tells them about the window: the site, whether the person types, and when the Mac wakes.
@MainActor
@Observable
final class SharedSiteModel {
    /// What the team did. `nil` for a site that only one person edits, which shows nothing about a team.
    private(set) var status: SharedSiteSchedule.Status?
    /// Publish, for this person's own changes.
    var publish = SharedSitePublishModel()
    @ObservationIgnored private var schedule: SharedSiteSchedule?
    @ObservationIgnored private var watcher: (any SiteFileWatching)?
    @ObservationIgnored private var wakeObserver: (any NSObjectProtocol)?
    /// Which site the answers are for: a window can get another site while a check runs.
    @ObservationIgnored private var generation = 0

    /// Off until two people have tested it on two Macs.
    static var isEnabled: Bool {
        ProcessInfo.processInfo.environment["ANGLESITE_SHARED_EDITING"] == "1"
            || UserDefaults.standard.bool(forKey: AppSettings.Key.sharedEditingEnabled)
    }

    /// Starts to get changes, when several people edit the site.
    ///
    /// - Parameters:
    ///   - site: The site of the window.
    ///   - isEditing: Whether the person types, or has text that isn't saved.
    ///   - didChange: Shows the files that changed.
    func start(
        for site: CurrentSite, isEnabled: Bool = SharedSiteModel.isEnabled, isEditing: @escaping @MainActor @Sendable () -> Bool,
        didChange: @escaping @MainActor @Sendable (SharedSiteUpdater.Update) async -> Void
    ) {
        stop()
        guard isEnabled, SharedSiteUpdater.isShared(configDirectory: site.configDirectory) else { return }
        status = SharedSiteSchedule.Status()
        guard !ICloudSyncEligibility.isEligible(package: AnglesitePackage(url: site.packageURL)) else {
            // iCloud would bring this Mac's note of the newest version to another Mac before the files.
            status?.problem = "the site is in iCloud Drive, which can't be used for a site that a team edits"
            return
        }
        let updater = SharedSiteUpdater(
            copy: SharedCopy(directory: site.sourceDirectory), configDirectory: site.configDirectory,
            templateDirectory: TemplateRuntime.resolve().url)
        let generation = generation
        let schedule = SharedSiteSchedule(check: {
            // A window can be open for days, and a sign-in can end after some hours.
            await GitHubOAuthTokenSource.shared.refreshIfNeeded(for: GitHubAppRegistration.anglesite, in: KeychainStore().withoutUserInteraction)
            return try await updater.update(unless: { await isEditing() }, ownerIsPresent: false)
        }, onChange: { [weak self] status, update in
            guard let self, await self.show(status, generation: generation), let update else { return }
            await didChange(update)
        })
        publish.start(
            SharedSitePublisher(updater: updater, check: {
                // Only the current files go out, as one change, so older versions need no check.
                await SourcePublishGate.live.check(
                    siteID: site.id, sourceDirectory: site.sourceDirectory, configDirectory: site.configDirectory,
                    source: "team:\(site.id)", includeHistory: false)
            }), didChange: didChange, watch: {
                // Cloudflare writes its result on GitHub, so a shared copy in another place has none.
                guard let repository = await RepoBootstrap.live().remote(of: site.sourceDirectory), repository.host == .github else { return nil }
                let builds = SharedSiteBuilds(repository: repository, token: { try? KeychainStore().withoutUserInteraction.readGitHubToken() })
                return SharedSiteLiveWatch(
                    sourceDirectory: site.sourceDirectory, configDirectory: site.configDirectory, result: { try await builds.result(of: $0) })
            })
        let watcher = PlatformFileWatcher.make()
        try? watcher.start(root: site.sourceDirectory) { [weak self, root = site.sourceDirectory] batch in
            guard InvisiblePublishCoordinator.isPublishRelevant(batch, sourceDirectory: root) else { return }
            Task { @MainActor in self?.publish.refresh() }
        }
        self.watcher = watcher
        self.schedule = schedule
        wakeObserver = NSWorkspace.shared.notificationCenter.addObserver(
            forName: NSWorkspace.didWakeNotification, object: nil, queue: .main
        ) { [weak self] _ in
            // `queue: .main` makes this block run on the main thread.
            MainActor.assumeIsolated { self?.checkNow() }
        }
        Task { await schedule.start() }
    }

    func stop() {
        generation += 1
        if let wakeObserver { NSWorkspace.shared.notificationCenter.removeObserver(wakeObserver) }
        wakeObserver = nil
        watcher?.stop()
        watcher = nil
        publish.stop()
        if let schedule { Task { await schedule.stop() } }
        schedule = nil
        status = nil
    }

    func checkNow() {
        guard let schedule else { return }
        Task { await schedule.checkNow() }
    }

    /// - Returns: Whether the window still has the same site.
    private func show(_ status: SharedSiteSchedule.Status, generation: Int) -> Bool {
        guard generation == self.generation else { return false }
        // One line for each problem, and not one each minute.
        if let problem = status.problem, problem != self.status?.problem {
            Task { await LogCenter.shared.append(source: "team", level: .warn, text: "couldn't get the team's changes: \(problem)") }
        }
        self.status = status
        return true
    }
}
