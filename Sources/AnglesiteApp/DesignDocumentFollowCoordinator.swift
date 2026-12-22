import Foundation
import AnglesiteCore

/// Keeps one open site's `global.css` following edits to its `Source/DESIGN.md` (#2555,
/// two-way): owns the file watcher and the ``DesignDocumentFollowSession`` it feeds, for the
/// window's lifetime.
///
/// Same lifecycle shape as `InvisiblePublishCoordinator`: `SiteWindowModel` starts it once a
/// site is open and stops it on close or when another site is replayed into the window. The
/// session reads `DESIGN.md` when it starts, so opening a site never restyles it; Anglesite's own
/// design writes update `global.css` before `DESIGN.md`, so the session finds nothing left to do
/// for them.
@MainActor
final class DesignDocumentFollowCoordinator {
    private var session: DesignDocumentFollowSession?
    private var watcher: (any SiteFileWatching)?

    init() {}

    /// (Re)starts following `site`'s `DESIGN.md`, stopping any earlier site first.
    /// `watcherFactory` is the injection seam for tests.
    ///
    /// - Parameters:
    ///   - site: The open site.
    ///   - onFollow: Called on the main actor after each edit the session acted on.
    ///   - watcherFactory: Makes the file watcher; the platform's own by default.
    func start(
        for site: CurrentSite,
        onFollow: @escaping @MainActor (DesignDocumentFollowOutcome) -> Void,
        watcherFactory: () -> any SiteFileWatching = { PlatformFileWatcher.make() }
    ) {
        stop()
        let session = DesignDocumentFollowSession(sourceDirectory: site.sourceDirectory) { outcome in
            await onFollow(outcome)
        }
        self.session = session
        let watcher = watcherFactory()
        do {
            try watcher.start(root: site.sourceDirectory) { [session, root = site.sourceDirectory] batch in
                guard DesignDocumentFollowSession.mayChangeDesignDocument(batch, sourceDirectory: root) else { return }
                Task { await session.handle(batch) }
            }
            self.watcher = watcher
        } catch {
            Task {
                await LogCenter.shared.append(
                    source: "design:\(site.id)", stream: .stderr,
                    text: "design: couldn't watch DESIGN.md for edits: \(OwnerPhrasing.technicalDetail(for: error))"
                )
            }
        }
    }

    /// Stops the watcher and any follow still waiting. Safe to call when nothing is running.
    func stop() {
        watcher?.stop()
        watcher = nil
        if let session { Task { await session.stop() } }
        session = nil
    }
}
