import AnglesiteCore
import Foundation

/// A device's request to open one site on a paired Mac (#1432): what wakes the Mac's helper.
///
/// It lies in the owner's private iCloud database until the Mac takes it. The device signs it with
/// the key that the Mac pinned at pairing, so a record that something else wrote starts nothing.
public struct RemoteSessionRequest: Sendable, Equatable {
    /// Names the session. Both ends exchange their signaling envelopes under it.
    public let sessionID: String
    /// The device that asks, as the Mac's list of paired devices names it.
    public let deviceID: String
    /// The public key of the Mac that is asked. An owner can have more than one Mac on one account.
    public let macPublicKey: Data
    /// The site's stable package UUID.
    public let siteID: String
    /// When the device asked, in whole milliseconds, which is what iCloud keeps of a date.
    public let createdAt: Date
    /// The device's signature over everything above.
    public let signature: Data

    /// Creates a request from its parts, as read from iCloud. ``isSigned(by:)`` says whether it holds.
    public init(
        sessionID: String, deviceID: String, macPublicKey: Data, siteID: String, createdAt: Date, signature: Data
    ) {
        self.sessionID = sessionID
        self.deviceID = deviceID
        self.macPublicKey = macPublicKey
        self.siteID = siteID
        self.createdAt = createdAt
        self.signature = signature
    }

    /// Makes and signs a new request.
    ///
    /// - Parameters:
    ///   - siteID: The site's stable package UUID.
    ///   - deviceID: This device's identifier.
    ///   - macPublicKey: The key that this device pinned for the Mac.
    ///   - key: This device's own pairing key.
    ///   - now: When it asks.
    /// - Throws: An error if the key can't sign.
    public static func signed(
        siteID: String, deviceID: String, macPublicKey: Data, with key: DevicePairingKeyPair, now: Date = Date()
    ) throws -> RemoteSessionRequest {
        let sessionID = UUID().uuidString
        let createdAt = Date(timeIntervalSince1970: (now.timeIntervalSince1970 * 1000).rounded() / 1000)
        let payload = signedPayload(
            sessionID: sessionID, deviceID: deviceID, macPublicKey: macPublicKey, siteID: siteID, createdAt: createdAt)
        return RemoteSessionRequest(
            sessionID: sessionID, deviceID: deviceID, macPublicKey: macPublicKey, siteID: siteID,
            createdAt: createdAt, signature: try key.sign(payload))
    }

    /// Whether the owner of `publicKey` signed exactly this request.
    public func isSigned(by publicKey: Data) -> Bool {
        DevicePairingKeyPair.verify(
            signature: signature,
            for: Self.signedPayload(
                sessionID: sessionID, deviceID: deviceID, macPublicKey: macPublicKey, siteID: siteID,
                createdAt: createdAt),
            publicKeyData: publicKey)
    }

    /// The signed bytes: a JSON array, so that no part can run over into the next.
    private static func signedPayload(
        sessionID: String, deviceID: String, macPublicKey: Data, siteID: String, createdAt: Date
    ) -> Data {
        let milliseconds = Int64((createdAt.timeIntervalSince1970 * 1000).rounded())
        let parts = [
            "anglesite-session-request-1", sessionID, deviceID, macPublicKey.base64EncodedString(), siteID,
            String(milliseconds),
        ]
        // Encoding an array of strings can't fail.
        return (try? JSONEncoder().encode(parts)) ?? Data()
    }
}

/// Where a device leaves a ``RemoteSessionRequest``. ``CloudKitSessionRequests`` in production.
public protocol RemoteSessionRequestPosting: Sendable {
    /// Leaves `request` for the Mac.
    func post(_ request: RemoteSessionRequest) async throws
    /// Whether the request still lies there, so no Mac took it yet.
    func isWaiting(sessionID: String) async throws -> Bool
    /// Removes a request. Nothing happens if it is gone already.
    func withdraw(sessionID: String) async
}
