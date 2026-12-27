import Testing
import Foundation
import Security
import AnglesiteCore
@testable import AnglesiteAppCore

/// The Settings panes' inline failure copy (#2292): each summary names what happened, what is
/// safe, and a next step, and never quotes the thrown error, which stays in `detail`.
@Suite("SettingsFailure (#2292)")
struct SettingsFailureTests {
    private struct Boom: LocalizedError {
        var errorDescription: String? { "The file “acp-agents.json” couldn’t be opened." }
    }

    @Test("agent failures keep the raw reason for Show Details only")
    func agentCopy() {
        let load = SettingsFailure.loadAgents(Boom())
        #expect(load.summary
            == "Anglesite couldn't load your agents. Your saved agents are unchanged. Close Settings and open it again.")
        #expect(!load.summary.contains("acp-agents.json"))
        #expect(load.detail?.contains("acp-agents.json") == true)

        #expect(SettingsFailure.saveAgent("Helper", Boom()).summary
            == "Anglesite couldn't save the agent “Helper”. Your other agents are unchanged. Click Add Agent… or Edit… to try again.")
        #expect(SettingsFailure.removeAgent("Helper", Boom()).summary
            == "Anglesite couldn't remove the agent “Helper”. It is still in the list. Click Remove to try again.")
    }

    @Test("device failures say the devices are still paired")
    func deviceCopy() {
        #expect(SettingsFailure.loadDevices(Boom()).summary
            == "Anglesite couldn't load your paired devices. Your devices are still paired. Close Settings and open it again.")
        #expect(SettingsFailure.revokeDevice("iPhone", Boom()).summary
            == "Anglesite couldn't revoke “iPhone”. The device is still paired. Click Revoke to try again.")
        #expect(SettingsFailure.deviceConnections(on: true, Boom()).summary
            == "Anglesite couldn't let your devices connect. Your devices are still paired. Click the switch to try again.")
        #expect(SettingsFailure.deviceConnections(on: false, Boom()).summary
            == "Anglesite couldn't turn off connections from your devices. Your devices are still paired. Click the switch to try again.")
    }

    @Test("a pairing-code failure has detail only when something was thrown")
    func pairingCodeCopy() {
        let thrown = SettingsFailure.pairingCode(Boom())
        #expect(thrown.summary
            == "Anglesite couldn't make a pairing code for this Mac. Devices that are already paired are unchanged. Close Settings and open it again.")
        #expect(thrown.detail != nil)
        #expect(SettingsFailure.pairingCode(nil).detail == nil)
    }

    @Test("a reload after a change that succeeded doesn't claim nothing changed")
    func loadAfterChange() {
        #expect(SettingsFailure.loadAgents(Boom(), afterChange: true).summary
            == "Anglesite couldn't load your agents. Close Settings and open it again.")
        #expect(SettingsFailure.loadDevices(Boom(), afterChange: true).summary
            == "Anglesite couldn't load your paired devices. Close Settings and open it again.")
    }

    @Test("a build without the shared Keychain group gets no retry it can't win")
    func pairingCodeMissingEntitlement() {
        let failure = SettingsFailure.pairingCode(KeychainStore.Error.unhandled(errSecMissingEntitlement))
        #expect(failure.summary
            == "Anglesite couldn't make a pairing code for this Mac. Devices that are already paired are unchanged. This copy of Anglesite can't pair devices. To pair a device, use Anglesite from the App Store.")
        #expect(!failure.summary.contains("Close Settings"))
        #expect(failure.detail != nil)
    }

    @Test("a locked or denied keychain asks the owner to allow access")
    func pairingCodeNeedsUser() {
        for status in [errSecInteractionNotAllowed, errSecAuthFailed, errSecUserCanceled] {
            #expect(SettingsFailure.pairingCode(KeychainStore.Error.unhandled(status)).summary
                == "Anglesite couldn't make a pairing code for this Mac. Devices that are already paired are unchanged. Close Settings and open it again. If macOS asks to use your keychain, click Allow.")
        }
    }

    @Test("keychain token rows: read, save and clear copy, with the raw status only in details")
    func tokenCopy() {
        let raw = KeychainStore.Error.unhandled(errSecDuplicateItem)

        let read = SettingsFailure.readToken(raw)
        #expect(read.summary
            == "Anglesite couldn't check for a saved token. Any token you saved is still in your keychain. Close Settings and open it again.")

        let save = SettingsFailure.saveToken(raw)
        #expect(save.summary
            == "Anglesite couldn't save the token. Any token you saved before is unchanged. Click Save to try again.")

        let clear = SettingsFailure.clearToken(raw)
        #expect(clear.summary
            == "Anglesite couldn't remove the token. It is still saved. Click Clear to try again.")

        for failure in [read, save, clear] {
            #expect(!failure.summary.contains("unhandled"))
            #expect(!failure.summary.contains("-25299"))
            // The raw status (errSecDuplicateItem) is kept for Show Details.
            #expect(failure.detail?.contains("-25299") == true)
        }
    }

    @Test("a keychain error that doesn't need the owner gets the plain retry")
    func tokenCopyInvalidUTF8() {
        let error = KeychainStore.Error.invalidUTF8
        #expect(SettingsFailure.readToken(error).summary.hasSuffix("Close Settings and open it again."))
        #expect(SettingsFailure.saveToken(error).summary.hasSuffix("Click Save to try again."))
        #expect(SettingsFailure.clearToken(error).summary.hasSuffix("Click Clear to try again."))
        #expect(SettingsFailure.readToken(error).detail?.contains("invalidUTF8") == true)
    }

    @Test("keychain token rows ask the owner to allow access when macOS needs them")
    func tokenCopyNeedsUser() {
        let denied = KeychainStore.Error.unhandled(errSecUserCanceled)
        #expect(SettingsFailure.readToken(denied).summary.hasSuffix(
            "Close Settings and open it again. If macOS asks to use your keychain, click Allow."))
        #expect(SettingsFailure.saveToken(denied).summary.hasSuffix(
            "Click Save again. If macOS asks to use your keychain, click Allow."))
        #expect(SettingsFailure.clearToken(denied).summary.hasSuffix(
            "Click Clear again. If macOS asks to use your keychain, click Allow."))
    }
}
