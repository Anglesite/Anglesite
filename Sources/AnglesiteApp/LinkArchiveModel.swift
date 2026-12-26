import AnglesiteCore
import Foundation

/// Runs the open site's ``LinkArchiveKeeper`` (#2807) while its window is open, and hands it the links
/// of each publish. The keeper does nothing unless the owner turned the option on.
@MainActor
final class LinkArchiveModel {
    /// Makes a site's keeper. Injectable for tests.
    typealias MakeKeeper = (CurrentSite) -> LinkArchiveKeeper

    private let makeKeeper: MakeKeeper
    private var siteID: String?
    private var keeper: LinkArchiveKeeper?
    private var work: [Task<Void, Never>] = []

    init(makeKeeper: @escaping MakeKeeper = {
        LinkArchiveKeeper(siteID: $0.id, sourceDirectory: $0.sourceDirectory, configDirectory: $0.configDirectory)
    }) {
        self.makeKeeper = makeKeeper
    }

    /// Starts the work for `site`, in place of any site before it.
    func start(for site: CurrentSite) {
        stop()
        let keeper = makeKeeper(site)
        self.keeper = keeper
        siteID = site.id
        work = [Task(priority: .background) { await keeper.keepRunning() }]
    }

    /// Takes over the links that the site has after a publish, and starts on the new ones at once.
    ///
    /// - Returns: The work, for tests; `nil` when `siteID` isn't the open site any more.
    @discardableResult
    func record(_ links: OutboundLinks, siteID: String) -> Task<Void, Never>? {
        guard siteID == self.siteID, let keeper else { return nil }
        let task = Task(priority: .background) {
            await keeper.record(links)
            await keeper.runPass()
        }
        // The first one is `keepRunning()`. An earlier publish's pass goes on: the keeper has one
        // at a time, and it takes the newest links.
        work.append(task)
        return task
    }

    /// Stops all work. What is done so far is kept, and goes on when the site opens again.
    func stop() {
        for task in work { task.cancel() }
        work = []
        keeper = nil
        siteID = nil
    }
}
