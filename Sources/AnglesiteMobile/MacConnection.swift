import AnglesiteCore
import AnglesiteIOS
import AnglesiteP2P
import CloudKit
import UIKit

/// Builds the runtime that reaches the owner's Mac (#1208 P4, #1432).
@MainActor
enum MacConnection {
    /// The pairing that this device last announced itself for.
    private nonisolated static let announcedPairingKey = "anglesite.announcedPairing"

    static func makeRuntime() -> any SiteRuntime {
        guard DeviceConnections.areAvailable else { return PendingP2PSiteRuntime() }
        let container = CKContainer(identifier: AppSettings.ubiquityContainerIdentifier)
        let displayName = UIDevice.current.name
        return P2PSiteRuntime(connector: PairedMacConnector(
            pairedMac: { try PairedDeviceStore().load().max { $0.pairedAt < $1.pairedAt } },
            identity: { try RemoteDeviceIdentity.load(from: PlatformSecretStore.make(), displayName: displayName) },
            announce: { mac, identity in
                // Once for each pairing. The Mac takes an announcement that is newer than a Revoke for
                // a new pairing, so announcing at each session would undo the Revoke.
                let pairing = mac.id.uuidString
                guard UserDefaults.standard.string(forKey: announcedPairingKey) != pairing else { return }
                try await CloudKitPairingService(container: container).announce(
                    deviceID: identity.deviceID, publicKeyData: identity.key.publicKeyData,
                    displayName: identity.displayName, macPublicKey: mac.pinnedPublicKey)
                UserDefaults.standard.set(pairing, forKey: announcedPairingKey)
            },
            requests: CloudKitSessionRequests(container: container),
            openSignaling: { CloudKitSignalingChannel(container: container, sessionID: $0, sender: "device") },
            openPeer: {
                try await WebRTCPeer.connect(role: .offerer, signaling: $0, iceServers: WebRTCPeer.publicSTUNServers)
            }))
    }
}
