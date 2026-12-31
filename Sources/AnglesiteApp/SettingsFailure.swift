import Foundation
import Security
import AnglesiteCore

/// Owner-facing failure copy for the Settings panes' inline notes (#2292): ACP Agents
/// (`SiriAndAgentsSettingsView`) and Anglesite on iPhone/iPad (`DevicePairingSettingsView`). What
/// happened, what is safe, and the next step; the thrown error goes only in `detail` (Show
/// Details). Both panes reload when they appear (`.task`), so reopening Settings is a retry that
/// works for a failed load.
enum SettingsFailure {
    private static var reopen: String { String(localized: "Close Settings and open it again.") }

    // MARK: ACP Agents

    /// `afterChange`: the load is the reload right after a save or remove that succeeded, so the
    /// saved agents did change and the copy can't say they are unchanged.
    static func loadAgents(_ error: any Error, afterChange: Bool = false) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't load your agents."),
            safe: afterChange ? nil : String(localized: "Your saved agents are unchanged."),
            next: reopen,
            error: error)
    }

    /// The editor sheet closes either way, so the retry is to open it again.
    static func saveAgent(_ name: String, _ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't save the agent “\(name)”."),
            safe: String(localized: "Your other agents are unchanged."),
            next: String(localized: "Click Add Agent… or Edit… to try again."),
            error: error)
    }

    static func removeAgent(_ name: String, _ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't remove the agent “\(name)”."),
            safe: String(localized: "It is still in the list."),
            next: String(localized: "Click Remove to try again."),
            error: error)
    }

    // MARK: Paired devices

    /// `afterChange`: the load is the reload right after a revoke that succeeded, so one device is
    /// no longer paired and the copy can't say they all still are.
    static func loadDevices(_ error: any Error, afterChange: Bool = false) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't load your paired devices."),
            safe: afterChange ? nil : String(localized: "Your devices are still paired."),
            next: reopen,
            error: error)
    }

    /// The switch that lets devices connect couldn't be turned on or off.
    static func deviceConnections(on: Bool, _ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            on ? String(localized: "Anglesite couldn't let your devices connect.")
                : String(localized: "Anglesite couldn't turn off connections from your devices."),
            safe: String(localized: "Your devices are still paired."),
            next: String(localized: "Click the switch to try again."),
            error: error)
    }

    static func revokeDevice(_ name: String, _ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't revoke “\(name)”."),
            safe: String(localized: "The device is still paired."),
            next: String(localized: "Click Revoke to try again."),
            error: error)
    }

    /// The pairing key couldn't be read or made (`error`), or the QR image couldn't be drawn
    /// (`nil`: nothing was thrown, so there is no detail).
    ///
    /// The next step depends on the Keychain status, because reopening Settings is not always a
    /// retry that can work:
    /// - `errSecMissingEntitlement`: this build is not signed with the shared Keychain access
    ///   group (`KeychainStore.sharedPairingAccessGroup`). Every try fails the same way, so the
    ///   copy offers no retry.
    /// - A status that needs the owner (`KeychainStore.Error.requiresUserInteraction`: a locked
    ///   keychain, or a *Deny* on the macOS prompt): reopen, and allow access when macOS asks.
    /// - Anything else: reopen.
    static func pairingCode(_ error: (any Error)?) -> OwnerFacingCopy.Failure {
        let keychainError = error as? KeychainStore.Error
        let next: String
        if keychainError == .unhandled(errSecMissingEntitlement) {
            next = String(localized: "This copy of Anglesite can't pair devices. To pair a device, use Anglesite from the App Store.")
        } else if keychainError?.requiresUserInteraction == true {
            next = String(localized: "Close Settings and open it again. If macOS asks to use your keychain, click Allow.")
        } else {
            next = reopen
        }
        return OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't make a pairing code for this Mac."),
            safe: String(localized: "Devices that are already paired are unchanged."),
            next: next,
            error: error)
    }

    // MARK: Keychain tokens

    /// A token row couldn't read its keychain slot. Reading changes nothing.
    static func readToken(_ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't check for a saved token."),
            safe: String(localized: "Any token you saved is still in your keychain."),
            next: keychainNext(error, otherwise: reopen,
                               allow: String(localized: "Close Settings and open it again. If macOS asks to use your keychain, click Allow.")),
            error: error)
    }

    /// A token row couldn't write its keychain slot. The keychain write either lands or doesn't,
    /// so the token saved before (if any) is still there.
    static func saveToken(_ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't save the token."),
            safe: String(localized: "Any token you saved before is unchanged."),
            next: keychainNext(error, otherwise: String(localized: "Click Save to try again."),
                               allow: String(localized: "Click Save again. If macOS asks to use your keychain, click Allow.")),
            error: error)
    }

    /// A token row couldn't delete its keychain slot.
    static func clearToken(_ error: any Error) -> OwnerFacingCopy.Failure {
        OwnerFacingCopy.failure(
            String(localized: "Anglesite couldn't remove the token."),
            safe: String(localized: "It is still saved."),
            next: keychainNext(error, otherwise: String(localized: "Click Clear to try again."),
                               allow: String(localized: "Click Clear again. If macOS asks to use your keychain, click Allow.")),
            error: error)
    }

    /// The keychain-aware next step: a locked keychain or a Deny on the macOS prompt
    /// (`KeychainStore.Error.requiresUserInteraction`) needs the owner to allow access; anything
    /// else gets the plain retry.
    private static func keychainNext(_ error: any Error, otherwise: String, allow: String) -> String {
        (error as? KeychainStore.Error)?.requiresUserInteraction == true ? allow : otherwise
    }
}
