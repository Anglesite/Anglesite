import Foundation
import Synchronization

/// How a publish or a site check that starts outside a site's window (Siri, Shortcuts, AppleScript)
/// reaches the window that can run it (#2616).
///
/// Both build the site in its container, and only an open site window has one. So the window
/// registers here while its site is open, and ``SiteOperations/deploy(site:onProgress:)`` and
/// ``SiteOperations/audit(site:onProgress:)`` ask it to publish or check. The work then takes the
/// same steps, with the same settings, as the window's own command, and can't run at the same
/// time as one. A site with no registration isn't open, and the caller says so. Mirrors
/// `SourcePublishGateRegistry`, which does this for a backup's scan.
public final class OpenSitePublisherRegistry: Sendable {
    /// Publishes the open site and returns the outcome, or `nil` when the window no longer shows
    /// that site.
    public typealias Publisher = @Sendable (_ onProgress: ProgressHandler?) async -> DeployCommand.Result?
    /// Checks the open site and returns the outcome, or `nil` when the window no longer shows
    /// that site.
    public typealias Checker = @Sendable (_ onProgress: ProgressHandler?) async -> AuditCommand.Result?

    /// One ``register(_:checker:for:)`` call, for its ``unregister(_:)``. A window that closes
    /// late can't remove the registration of a newer window for the same site.
    public struct Registration: Sendable, Equatable {
        fileprivate let siteID: String
        fileprivate let number: UInt64
    }

    /// The registry that the app's windows and its Siri, Shortcuts and AppleScript commands share.
    public static let shared = OpenSitePublisherRegistry()

    /// What the lock guards.
    private struct Table {
        var windows: [String: (registration: Registration, publisher: Publisher, checker: Checker)] = [:]
        var lastNumber: UInt64 = 0
    }

    private let table = Mutex(Table())

    /// Creates an empty registry, for tests. The app uses ``shared``.
    public init() {}

    /// Makes `publisher` and `checker` the way to publish and check `siteID`, replacing any
    /// earlier ones.
    public func register(
        _ publisher: @escaping Publisher, checker: @escaping Checker = { _ in nil }, for siteID: String
    ) -> Registration {
        table.withLock { table in
            table.lastNumber += 1
            let registration = Registration(siteID: siteID, number: table.lastNumber)
            table.windows[siteID] = (registration, publisher, checker)
            return registration
        }
    }

    /// Removes what `registration` names, unless a newer one replaced it.
    public func unregister(_ registration: Registration) {
        table.withLock { table in
            guard table.windows[registration.siteID]?.registration == registration else { return }
            table.windows[registration.siteID] = nil
        }
    }

    /// Publishes `siteID` through its open window, or returns `nil` when the site isn't open.
    public func publish(siteID: String, onProgress: ProgressHandler?) async -> DeployCommand.Result? {
        let publisher = table.withLock { $0.windows[siteID]?.publisher }
        return await publisher?(onProgress)
    }

    /// Checks `siteID` through its open window, or returns `nil` when the site isn't open.
    public func check(siteID: String, onProgress: ProgressHandler?) async -> AuditCommand.Result? {
        let checker = table.withLock { $0.windows[siteID]?.checker }
        return await checker?(onProgress)
    }
}
