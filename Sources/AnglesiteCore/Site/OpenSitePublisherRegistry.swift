import Foundation

/// How a publish that starts outside a site's window (Siri, Shortcuts, AppleScript) reaches the
/// window that can run it (#2616).
///
/// A publish builds the site in its container, and only an open site window has one. So the window
/// registers a publisher here while its site is open, and ``SiteOperations/deploy(site:onProgress:)``
/// asks it to publish. The publish then takes the same steps, with the same settings, as Publish
/// Site, and can't run at the same time as one. A site with no publisher isn't open, and the
/// caller says so. Mirrors `SourcePublishGateRegistry`, which does this for a backup's scan.
public final class OpenSitePublisherRegistry: @unchecked Sendable {
    /// Publishes the open site and returns the outcome, or `nil` when the window no longer shows
    /// that site.
    public typealias Publisher = @Sendable (_ onProgress: ProgressHandler?) async -> DeployCommand.Result?

    /// One ``register(_:for:)`` call, for its ``unregister(_:)``. A window that closes late can't
    /// remove the publisher of a newer window for the same site.
    public struct Registration: Sendable, Equatable {
        fileprivate let siteID: String
        fileprivate let number: UInt64
    }

    /// The registry that the app's windows and its Siri, Shortcuts and AppleScript commands share.
    public static let shared = OpenSitePublisherRegistry()

    private let lock = NSLock()
    private var publishers: [String: (registration: Registration, publisher: Publisher)] = [:]
    private var lastNumber: UInt64 = 0

    /// Creates an empty registry, for tests. The app uses ``shared``.
    public init() {}

    /// Makes `publisher` the way to publish `siteID`, replacing any earlier one.
    public func register(_ publisher: @escaping Publisher, for siteID: String) -> Registration {
        lock.withLock {
            lastNumber += 1
            let registration = Registration(siteID: siteID, number: lastNumber)
            publishers[siteID] = (registration, publisher)
            return registration
        }
    }

    /// Removes the publisher that `registration` names, unless a newer one replaced it.
    public func unregister(_ registration: Registration) {
        lock.withLock {
            guard publishers[registration.siteID]?.registration == registration else { return }
            publishers[registration.siteID] = nil
        }
    }

    /// Publishes `siteID` through its open window, or returns `nil` when the site isn't open.
    public func publish(siteID: String, onProgress: ProgressHandler?) async -> DeployCommand.Result? {
        let publisher = lock.withLock { publishers[siteID]?.publisher }
        return await publisher?(onProgress)
    }
}
