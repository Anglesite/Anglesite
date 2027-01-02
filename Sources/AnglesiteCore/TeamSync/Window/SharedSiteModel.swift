import AnglesiteSiteModel
import Foundation
import Observation

/// Keeps the open site up to date with what teammates publish, for a site that several people edit.
/// One for each site window.
///
/// The rules are in ``SharedSiteSchedule`` and ``SharedSiteUpdater``. This type shows their status, and
/// tells them about the window: the site, whether the person types, and when the computer wakes.
@MainActor
@Observable
public final class SharedSiteModel {
    /// What the team did. `nil` for a site that only one person edits, which shows nothing about a team.
    public private(set) var status: SharedSiteSchedule.Status?
    /// Publish, for this person's own changes.
    public let publish: SharedSitePublishModel
    @ObservationIgnored private var schedule: SharedSiteSchedule?
    @ObservationIgnored private var watcher: (any SiteFileWatching)?
    /// Calls its closure each time the computer wakes, and gives back what ends that.
    private let observeWake: (@escaping @MainActor @Sendable () -> Void) -> () -> Void
    @ObservationIgnored private var endWake: (() -> Void)?
    /// Which site the answers are for: a window can get another site while a check runs.
    @ObservationIgnored private var generation = 0

    /// - Parameters:
    ///   - publish: Publish, with the words of the app.
    ///   - observeWake: Calls its closure each time the computer wakes, and gives back what ends that. An
    ///     app that can't know it gets the changes with the next regular check.
    public init(
        publish: SharedSitePublishModel, observeWake: @escaping (@escaping @MainActor @Sendable () -> Void) -> () -> Void = { _ in {} }
    ) {
        self.publish = publish
        self.observeWake = observeWake
    }

    /// Starts to get changes, when several people edit the site.
    ///
    /// - Parameters:
    ///   - siteID: The site of the window.
    ///   - package: Its package.
    ///   - templateDirectory: The app's template, which says what files the app maintains.
    ///   - appVersion: The version of this app.
    ///   - isEditing: Whether the person types, or has text that isn't saved.
    ///   - didChange: Shows the files that changed.
    public func start(
        siteID: String, package: AnglesitePackage, templateDirectory: URL?, appVersion: String? = AppVersion.current(),
        isEditing: @escaping @MainActor @Sendable () -> Bool,
        didChange: @escaping @MainActor @Sendable (SharedSiteUpdater.Update) async -> Void
    ) {
        stop()
        let source = package.sourceURL, config = package.configURL
        guard SharedSiteUpdater.isShared(configDirectory: config) else { return }
        status = SharedSiteSchedule.Status()
        guard !CloudFolder.contains(package.url) else {
            // iCloud would bring this Mac's note of the newest version to another Mac before the files.
            status?.problem = "the site is in iCloud Drive or OneDrive, which can't be used for a site that a team edits"
            return
        }
        let updater = SharedSiteUpdater(
            copy: SharedCopy(directory: source), configDirectory: config, templateDirectory: templateDirectory, appVersion: appVersion)
        let generation = generation
        let schedule = SharedSiteSchedule(check: {
            // A window can be open for days, and a sign-in can end after some hours.
            await GitHubOAuthTokenSource.shared.refreshIfNeeded(for: GitHubAppRegistration.anglesite, in: PlatformSecretStore.make().withoutUserInteraction)
            return try await updater.update(unless: { await isEditing() }, ownerIsPresent: false)
        }, onChange: { [weak self] status, update in
            guard let self, await self.show(status, generation: generation), let update else { return }
            await didChange(update)
        })
        let gate = SourcePublishGate(templateDirectory: { templateDirectory }, runtime: SourcePublishGate.registryProvider(.shared))
        publish.start(
            SharedSitePublisher(updater: updater, check: {
                // Only the current files go out, as one change, so older versions need no check.
                await gate.check(
                    siteID: siteID, sourceDirectory: source, configDirectory: config,
                    source: "team:\(siteID)", includeHistory: false)
            }), didChange: didChange, watch: {
                // Cloudflare writes its result on GitHub, so a shared copy in another place has none.
                guard let repository = await RepoBootstrap.live().remote(of: source), repository.host == .github else { return nil }
                let builds = SharedSiteBuilds(repository: repository, token: { try? PlatformSecretStore.make().withoutUserInteraction.readGitHubToken() })
                return SharedSiteLiveWatch(
                    sourceDirectory: source, configDirectory: config, result: { try await builds.result(of: $0) })
            })
        let watcher = PlatformFileWatcher.make()
        try? watcher.start(root: source) { [weak self] batch in
            guard batch.changesSite(in: source) else { return }
            Task { @MainActor in self?.publish.refresh() }
        }
        self.watcher = watcher
        self.schedule = schedule
        endWake = observeWake { [weak self] in self?.checkNow() }
        Task { await schedule.start() }
    }

    /// The window closes, or shows another site.
    public func stop() {
        generation += 1
        endWake?()
        endWake = nil
        watcher?.stop()
        watcher = nil
        publish.stop()
        if let schedule { Task { await schedule.stop() } }
        schedule = nil
        status = nil
    }

    /// Gets the changes now.
    public func checkNow() {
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
