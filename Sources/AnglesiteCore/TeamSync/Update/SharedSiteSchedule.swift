import Foundation

/// Decides when an open site gets what teammates published: when its window opens, when the computer
/// wakes, and once a minute. While the person types it waits, and tries again after some seconds.
public actor SharedSiteSchedule {
    /// What the person sees about the team.
    public struct Status: Sendable, Equatable {
        /// When the shared copy was last read. `nil` before the first time.
        public var checkedAt: Date?
        /// The newest publish of a teammate since the window opened.
        public var newest: SharedCopyPublish?
        /// What ``newest`` changed.
        public var subject: Subject?
        /// The files where two people changed the same text, which is a question for the next publish.
        public var openPaths: [String] = []
        /// Whether a teammate has a newer app.
        public var needsNewerApp = false
        /// Whether changes wait until the person stops typing.
        public var isWaiting = false
        /// Why the last try failed, for a Details disclosure. Often the computer is only offline.
        public var problem: String?

        public init() {}
    }

    /// What a publish changed, in a form that a short sentence can name.
    public enum Subject: Sendable, Equatable {
        /// One page or post, by the name of its file.
        case page(String)
        case pages(Int)
        /// Something else, such as colors or a menu.
        case site

        init(paths: [String]) {
            let pages = paths.compactMap(Self.pageName)
            self = pages.count > 1 ? .pages(pages.count) : pages.first.map { .page($0) } ?? .site
        }

        /// The name of a page or a post by its file, such as "Our rides" for
        /// `src/pages/our-rides/index.astro`. `nil` for a file that isn't one page.
        static func pageName(of path: String) -> String? {
            let type = path.split(separator: ".").last.map { $0.lowercased() } ?? ""
            guard ["src/pages/", "src/content/"].contains(where: { path.hasPrefix($0) }),
                  ["astro", "md", "mdx", "mdoc", "html"].contains(type), !path.contains("[") else { return nil }
            var parts = path.split(separator: "/").dropFirst(2).map(String.init)
            let file = parts.removeLast()
            let base = String(file.prefix(upTo: file.lastIndex(of: ".") ?? file.endIndex))
            let words = (base == "index" ? parts.last ?? "home" : base).replacingOccurrences(of: "-", with: " ")
            return words.prefix(1).uppercased() + words.dropFirst()
        }
    }

    private let check: @Sendable () async throws -> SharedSiteUpdater.Update?
    private let onChange: @Sendable (Status, SharedSiteUpdater.Update?) async -> Void
    private let now: @Sendable () -> Date
    private let sleep: @Sendable (Duration) async throws -> Void

    private var status = Status()
    private var running: Task<Void, Never>?
    /// The checks that come again and again. Tests wait for its end.
    private(set) var loop: Task<Void, Never>?

    /// - Parameters:
    ///   - check: Gets the changes, as ``SharedSiteUpdater/update(unless:ownerIsPresent:)``.
    ///   - now: The time. Injectable for tests.
    ///   - sleep: Waits. Injectable for tests.
    ///   - onChange: Gets the status after each try, and what changed in the site's files if something did.
    public init(
        check: @escaping @Sendable () async throws -> SharedSiteUpdater.Update?,
        now: @escaping @Sendable () -> Date = { Date.now },
        sleep: @escaping @Sendable (Duration) async throws -> Void = { try await Task.sleep(for: $0) },
        onChange: @escaping @Sendable (Status, SharedSiteUpdater.Update?) async -> Void
    ) {
        self.check = check
        self.now = now
        self.sleep = sleep
        self.onChange = onChange
    }

    /// Checks now and then again and again, until ``stop()``.
    public func start() {
        guard loop == nil else { return }
        loop = Task { [weak self, sleep] in
            while !Task.isCancelled {
                guard let pause = await self?.checkAndPause() else { return }
                do { try await sleep(pause) } catch { return }
            }
        }
    }

    /// Ends the schedule. A check that changes files now still ends as it should.
    public func stop() {
        loop?.cancel()
        loop = nil
    }

    /// Checks now, for example after the computer wakes or before a publish. Two calls at one time are one check.
    public func checkNow() async {
        if let running { return await running.value }
        // Its own task, so that the end of the window can't stop it between two files.
        let task = Task { await run() }
        running = task
        await task.value
    }

    private func checkAndPause() async -> Duration {
        await checkNow()
        return status.isWaiting ? .seconds(5) : .seconds(60)
    }

    private func run() async {
        defer { running = nil }
        var update: SharedSiteUpdater.Update?
        do {
            update = try await check()
            status.isWaiting = update == nil
            status.checkedAt = now()
            status.problem = nil
        } catch {
            status.problem = (error as? SharedCopyFailure)?.reason ?? error.localizedDescription
        }
        if let update {
            status.openPaths = update.openPaths
            status.needsNewerApp = update.needsNewerApp
            if let newest = update.publishes.first {
                status.newest = newest
                status.subject = Subject(paths: update.newestPaths)
            }
        }
        await onChange(status, update?.paths.isEmpty == false ? update : nil)
    }
}
