import Foundation

/// Keeps a site's links to other sites working (#2807), when the owner has turned that on
/// (``SiteSettings/linkArchiveEnabled``).
///
/// After each publish the site window hands it the links that the site now has (``record(_:)``). While
/// the window is open it then works in the background (``keepRunning()``):
///
/// - **Save.** It asks the Internet Archive to save each new link, unless the archive has a copy from
///   the last `recentCopyDays` days. One request each `savePause`.
/// - **Check.** It visits each link once a week. After `goneChecksNeeded` checks in a row that find
///   the page gone, it looks up the copy nearest to the post's date and writes it to
///   `Source/saved-links.json`. The change publishes itself, like any other edit, and the build then
///   leads visitors to the copy. When one check finds the page again, the entry goes.
///
/// The owner's text never changes, so webmentions still go to the original address.
///
/// Everything here is best effort: a failure goes to the log and is tried again later.
public actor LinkArchiveKeeper {
    /// Time between two saves. The archive takes three a minute from a visitor without an account
    /// (<https://palewi.re/docs/savepagenow/>).
    static let savePause: Duration = .seconds(25)
    /// Time between two lookups.
    static let lookupPause: Duration = .seconds(2)
    /// Time between two passes.
    static let passInterval: Duration = .seconds(60 * 60)
    static let checkInterval: TimeInterval = 7 * 24 * 60 * 60
    static let goneChecksNeeded = 3
    static let recentCopyDays = 30
    /// How often a page that the archive can't save is tried, a day apart.
    static let saveAttempts = 3
    static let saveRetryInterval: TimeInterval = 24 * 60 * 60
    /// When to ask again for a copy of a dead page: after an answer that there is none, and after no
    /// useful answer.
    static let lookupInterval: TimeInterval = 7 * 24 * 60 * 60
    static let lookupRetryInterval: TimeInterval = 24 * 60 * 60
    /// How long to leave the archive alone after it turned a request down.
    static let archiveRest: TimeInterval = 60 * 60

    /// Waits; tests don't.
    public typealias Sleep = @Sendable (Duration) async throws -> Void

    private let sourceDirectory: URL
    private let configDirectory: URL
    private let logSource: String
    private let archive: any WebArchiving
    private let checker: any LinkChecking
    private let commit: SettingsCommitter.Commit?
    private let logCenter: LogCenter
    private let now: @Sendable () -> Date
    private let sleep: Sleep

    private var state: LinkArchiveState
    private var isWorking = false

    /// - Parameters:
    ///   - siteID: The site, for the log.
    ///   - sourceDirectory: The site's `Source/`.
    ///   - configDirectory: The site's `Config/`.
    ///   - archive: Injectable for tests.
    ///   - checker: Injectable for tests.
    ///   - commit: Injectable for tests, as in ``SettingsCommitter``.
    ///   - logCenter: Where the work is logged.
    ///   - now: Injectable for tests.
    ///   - sleep: Injectable for tests; `nil` means `Task.sleep`.
    public init(
        siteID: String, sourceDirectory: URL, configDirectory: URL,
        archive: any WebArchiving = WaybackMachine(), checker: any LinkChecking = HTTPLinkCheck(),
        commit: SettingsCommitter.Commit? = nil, logCenter: LogCenter = .shared,
        now: @escaping @Sendable () -> Date = { Date() }, sleep: Sleep? = nil
    ) {
        self.logSource = "archive:\(siteID)"
        self.sourceDirectory = sourceDirectory
        self.configDirectory = configDirectory
        self.archive = archive
        self.checker = checker
        self.commit = commit
        self.logCenter = logCenter
        self.now = now
        self.sleep = sleep ?? { try await Task.sleep(for: $0) }
        self.state = LinkArchiveState.load(from: configDirectory)
    }

    /// Takes over the links that the site has after a publish.
    public func record(_ links: OutboundLinks) async {
        guard isEnabled else { return }
        state.update(
            from: links, today: Self.day(now()), saved: SavedLinksStore(sourceDirectory: sourceDirectory).load())
        await persist()
    }

    /// Works until the task is cancelled, with a pause between passes.
    public func keepRunning() async {
        while !Task.isCancelled {
            await runPass()
            do { try await sleep(Self.passInterval) } catch { return }
        }
    }

    /// Does what is due now. A call while another one works returns at once: the one that works
    /// takes the newest links.
    public func runPass() async {
        guard !isWorking, isEnabled else { return }
        isWorking = true
        defer { isWorking = false }
        // Before the links are visited: when this Mac is offline every site seems to be gone. The same
        // answer says whether the archive can be asked for copies.
        if hasRequestsToMake, await archive.isUp() {
            await checkLinks()
            await findCopies()
            await writeSavedLinks()
            await saveLinks()
        } else {
            // The owner may have changed the list of sites to leave out.
            await writeSavedLinks()
        }
    }

    // MARK: - What is due

    private var isEnabled: Bool {
        (try? SiteConfigStore.read(from: configDirectory))?.linkArchiveEnabled == true
    }

    /// The sites that the owner leaves out.
    private var excludedSites: [String] {
        (try? SiteConfigStore.read(from: configDirectory))?.linkArchiveExcludedSites ?? []
    }

    private var archiveRests: Bool { state.archiveRestsUntil.map { now() < $0 } ?? false }

    private var hasRequestsToMake: Bool {
        let excluded = excludedSites
        return !linksToCheck(excluding: excluded).isEmpty || nextLookup(excluding: excluded) != nil
            || nextSave(excluding: excluded) != nil
    }

    private func linksToCheck(excluding excluded: [String]) -> [String] {
        state.links.filter { link in
            link.lastCheck.map { now().timeIntervalSince($0) >= Self.checkInterval } ?? true
                && !Self.isExcluded(link.url, by: excluded)
        }.map(\.url)
    }

    private func nextLookup(excluding excluded: [String]) -> LinkArchiveState.Link? {
        guard !archiveRests else { return nil }
        return state.links.first { link in
            link.goneChecks >= Self.goneChecksNeeded && link.copy == nil
                && link.nextLookup.map { now() >= $0 } ?? true && !Self.isExcluded(link.url, by: excluded)
        }
    }

    private func nextSave(excluding excluded: [String]) -> LinkArchiveState.Link? {
        guard !archiveRests else { return nil }
        let due = state.links.filter { link in
            link.savedAt == nil && link.goneChecks == 0 && link.failedSaves < Self.saveAttempts
                && link.lastSaveAttempt.map { now().timeIntervalSince($0) >= Self.saveRetryInterval } ?? true
                && !Self.isExcluded(link.url, by: excluded)
        }
        // One that was never tried goes first, so that pages with trouble don't hold up the others.
        return due.first { $0.lastSaveAttempt == nil } ?? due.first
    }

    /// Whether `url` is on one of `sites` or below it: `example.com` also leaves out
    /// `www.example.com`.
    static func isExcluded(_ url: String, by sites: [String]) -> Bool {
        guard !sites.isEmpty, let host = URL(string: url)?.host?.lowercased() else { return false }
        return sites.contains { host == $0 || host.hasSuffix(".\($0)") }
    }

    /// The site names in what the owner typed, for ``SiteSettings/linkArchiveExcludedSites``: one on
    /// each line or with commas between them, as a name or as a whole address.
    public static func siteNames(in text: String) -> [String] {
        var names: [String] = []
        for part in text.split(whereSeparator: { $0.isWhitespace || $0 == "," || $0 == ";" }) {
            let address = part.contains("://") ? String(part) : "https://\(part)"
            guard var host = URL(string: address)?.host?.lowercased() else { continue }
            if host.hasPrefix("www.") { host.removeFirst(4) }
            if host.contains("."), !names.contains(host) { names.append(host) }
        }
        return names
    }

    // MARK: - Checking

    private func checkLinks() async {
        let excluded = excludedSites
        let due = linksToCheck(excluding: excluded)
        guard !due.isEmpty else { return }
        let results = await checker.check(due)
        for index in state.links.indices {
            guard let result = results[state.links[index].url] else { continue }
            state.links[index].lastCheck = now()
            switch result {
            case .alive:
                state.links[index].goneChecks = 0
                state.links[index].copy = nil
                state.links[index].nextLookup = nil
            case .gone:
                state.links[index].goneChecks += 1
            case .unclear:
                break  // says nothing either way
            }
        }
        await log("checked \(results.count) link(s) to other sites, \(results.values.filter { $0 == .gone }.count) gone")
        await persist()
    }

    /// Looks up a copy for each dead link that has none.
    private func findCopies() async {
        while !Task.isCancelled, let link = nextLookup(excluding: excludedSites) {
            do {
                let copy = try await archive.copy(of: link.url, nearest: link.day)
                update(link) {
                    $0.copy = copy
                    $0.nextLookup = now().addingTimeInterval(Self.lookupInterval)
                }
                await persist()
                await log(copy.map { "\(link.url) is gone; visitors get the copy of \($0.day)" }
                    ?? "\(link.url) is gone, and the Internet Archive has no copy")
                try await sleep(Self.lookupPause)
            } catch let error as WebArchiveError {
                if !error.isAboutAllRequests {
                    update(link) { $0.nextLookup = now().addingTimeInterval(Self.lookupRetryInterval) }
                }
                await rest(after: error)
            } catch {
                return
            }
        }
    }

    /// Brings `Source/saved-links.json` up to date and commits it, so that the change is published.
    private func writeSavedLinks() async {
        // The owner may have turned this off, or left a site out, during the checks. And before the
        // first publish here, the file from another Mac is right.
        guard isEnabled, state.hasList == true else { return }
        let excluded = excludedSites
        let links = state.links.compactMap { link in
            link.copy.flatMap { copy in
                Self.isExcluded(link.url, by: excluded)
                    ? nil : SavedLinksStore.SavedLink(url: link.url, savedURL: copy.url, savedOn: copy.day)
            }
        }
        do {
            guard try SavedLinksStore(sourceDirectory: sourceDirectory).save(links) else { return }
        } catch {
            await log("couldn't write \(SavedLinksStore.relativePath): \(error)", .warn)
            return
        }
        await SettingsCommitter.run(
            [SavedLinksStore.relativePath], in: sourceDirectory,
            message: "anglesite: update saved copies of dead links", commit: commit, logCenter: logCenter)
    }

    // MARK: - Saving

    private func saveLinks() async {
        while !Task.isCancelled, isEnabled, let link = nextSave(excluding: excludedSites) {
            do {
                let pause = try await saveOne(link)
                try await sleep(pause)
            } catch let error as WebArchiveError {
                // Tomorrow again, after the others.
                if !error.isAboutAllRequests { update(link) { $0.lastSaveAttempt = now() } }
                await rest(after: error)
            } catch {
                return
            }
        }
    }

    /// Saves one link, and returns how long to wait before the next one.
    private func saveOne(_ link: LinkArchiveState.Link) async throws -> Duration {
        let copy = try await archive.copy(of: link.url, nearest: Self.day(now()))
        let recent = Self.day(now().addingTimeInterval(-Double(Self.recentCopyDays) * 24 * 60 * 60))
        // Days are written so that they sort.
        let hasRecentCopy = copy.map { $0.day >= recent } ?? false
        let isSaved = if hasRecentCopy { true } else { try await archive.save(link.url) }
        update(link) {
            $0.lastSaveAttempt = now()
            if isSaved { $0.savedAt = now() } else { $0.failedSaves += 1 }
        }
        await persist()
        guard !hasRecentCopy else { return Self.lookupPause }
        if isSaved {
            await log("the Internet Archive saved \(link.url)")
        } else {
            await log("the Internet Archive couldn't save \(link.url)", .warn)
        }
        return Self.savePause
    }

    private func rest(after error: WebArchiveError) async {
        state.archiveRestsUntil = now().addingTimeInterval(Self.archiveRest)
        await log("\(error), so the next request waits an hour", .warn)
        await persist()
    }

    // MARK: - Helpers

    /// Changes what is known about `link`, if a publish didn't take it away during a request.
    private func update(_ link: LinkArchiveState.Link, _ change: (inout LinkArchiveState.Link) -> Void) {
        guard let index = state.links.firstIndex(where: { $0.url == link.url }) else { return }
        change(&state.links[index])
    }

    private func persist() async {
        do {
            try state.save(to: configDirectory)
        } catch {
            await log("couldn't keep the list of links: \(error)", .warn)
        }
    }

    private func log(_ text: String, _ level: ConsoleLevel = .info) async {
        await logCenter.append(source: logSource, level: level, text: text)
    }

    /// `YYYY-MM-DD`, in UTC, as the archive counts days.
    static func day(_ date: Date) -> String {
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = TimeZone(secondsFromGMT: 0) ?? .gmt
        let parts = calendar.dateComponents([.year, .month, .day], from: date)
        func padded(_ value: Int?, _ width: Int) -> String {
            let text = String(value ?? 0)
            return String(repeating: "0", count: max(0, width - text.count)) + text
        }
        return "\(padded(parts.year, 4))-\(padded(parts.month, 2))-\(padded(parts.day, 2))"
    }
}
