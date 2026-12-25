import AnglesiteCore
import AnglesiteP2P
import Foundation

/// The Mac helper's end of a publish that a paired iPhone or iPad asks for (#1432).
///
/// It doesn't publish. It leaves the request in the `RemotePublishMailbox`, opens the app, which
/// runs Publish Site with all its checks, and sends what the app writes back to the device. When the
/// connection is lost, the app still goes on to the end, as with any publish that has begun.
public actor RemotePublishResponder {
    /// What the device is told when this Mac has no folder that the app and the helper share.
    static let unavailableReason =
        "This copy of Anglesite on your Mac can't publish from another device. Publish from your Mac instead."
    static let alreadyPublishingReason =
        "Your Mac is already publishing this site. Wait for that to finish, then publish again."

    private let siteID: String
    private let mailbox: RemotePublishMailbox?
    private let openApp: @Sendable () async -> Void
    private let send: @Sendable (ControlMessage) async throws -> Void
    private let onLog: @Sendable (String) -> Void
    /// The publish under way: the device's id for it, and the request in the mailbox.
    private var current: (id: String, request: RemotePublishRequest)?

    /// Creates a responder for one session.
    ///
    /// - Parameters:
    ///   - siteID: The session's site. A device can only publish the site that it has open.
    ///   - mailbox: Where the app looks for requests, or `nil` when this build shares no folder with it.
    ///   - openApp: Opens the app if it doesn't run yet.
    ///   - send: Sends one message to the device, on the `control` channel.
    ///   - onLog: Gets a line for the helper's own log.
    public init(
        siteID: String,
        mailbox: RemotePublishMailbox?,
        openApp: @escaping @Sendable () async -> Void,
        send: @escaping @Sendable (ControlMessage) async throws -> Void,
        onLog: @escaping @Sendable (String) -> Void
    ) {
        self.siteID = siteID
        self.mailbox = mailbox
        self.openApp = openApp
        self.send = send
        self.onLog = onLog
    }

    /// Takes one message from the `control` channel, and returns without waiting for the publish.
    ///
    /// - Parameter message: The message, as `ControlHeartbeat` passes it on.
    public func handle(_ message: ControlMessage) async {
        switch message {
        case .deployRequest(let id, let replacesEarlierVersion):
            // The same request again, if a device ever repeats one, is already being answered.
            guard current?.id != id else { return }
            guard current == nil else { return await refuse(id, Self.alreadyPublishingReason) }
            guard let mailbox else { return await refuse(id, Self.unavailableReason) }
            let request = RemotePublishRequest(siteID: siteID, replacesEarlierVersion: replacesEarlierVersion)
            do {
                try mailbox.submit(request)
            } catch {
                onLog("couldn't leave a publish request for the app: \(error)")
                return await refuse(id, Self.unavailableReason)
            }
            current = (id, request)
            onLog("asked the app to publish \(siteID)")
            Task { await self.relay(id: id, request: request, from: mailbox) }
        case .deployStop(let id):
            guard let current, current.id == id else { return }
            mailbox?.requestStop(current.request.id)
        case .hello, .ping, .pong, .deployEvent:
            break
        }
    }

    private func relay(id: String, request: RemotePublishRequest, from mailbox: RemotePublishMailbox) async {
        await openApp()
        for await update in mailbox.updates(for: request.id) {
            do {
                try await send(.deployEvent(id: id, update: update))
            } catch {
                // The app still needs the folder, so it stays.
                onLog("the device is gone; the app goes on with the publish: \(error)")
                current = nil
                return
            }
        }
        mailbox.discard(request.id)
        current = nil
    }

    private func refuse(_ id: String, _ reason: String) async {
        onLog("didn't publish: \(reason)")
        try? await send(.deployEvent(id: id, update: .finished(.notPublished(reason: reason, findings: []))))
    }
}
