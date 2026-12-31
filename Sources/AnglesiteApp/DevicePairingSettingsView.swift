import SwiftUI
import AppKit
import AnglesiteCore
import ServiceManagement

/// "Anglesite on iPhone/iPad" Settings pane (#1208 P2 design spec §6 Settings UI) — the owner-facing
/// half of Anywhere-runtime pairing. Shows a QR code that hands a phone this Mac's pairing identity
/// (`{deviceID, publicKey}`), plus the list of already-paired devices with a Revoke action. Mirrors
/// `SiriAndAgentsSettingsView`'s `Form { Section { ... } }` shape and `ForEach`/`Button("Remove")` row
/// pattern (`Sources/AnglesiteApp/SettingsView.swift`) exactly, substituting "Revoke" for "Remove"
/// per the design spec's own wording.
///
/// Unlike `SiriAndAgentsSettingsView.remove(_:)`, revoking a paired device does **not** touch the Keychain:
/// `PairedDevice.pinnedPublicKey` is not a secret (integrity, not confidentiality, is what a pinned
/// key protects — design spec §Pairing and security), so there is nothing to clear beyond the
/// `PairedDeviceStore` record itself.
struct DevicePairingSettingsView: View {
    @State private var qrImage: NSImage?
    @State private var devices: [PairedDevice] = []
    /// The pairing-code failure (#2292), shown in **Pair a Device**: owner copy, raw reason under
    /// Show Details. Kept apart from `devicesFailure` so a device reload can't hide it, and a
    /// QR render can't hide a failed device load.
    @State private var pairingFailure: OwnerFacingCopy.Failure?
    /// A failed device load or revoke (#2292), shown in **Paired Devices**.
    @State private var devicesFailure: OwnerFacingCopy.Failure?

    /// Whether the helper that serves the devices runs (#1432), as macOS says.
    @State private var helperStatus = LoginItemStatus.notRegistered
    /// The helper couldn't be turned on or off. Shown under the switch.
    @State private var helperFailure: OwnerFacingCopy.Failure?

    private let store = PairedDeviceStore.shared()
    private let helper: any LoginItemRegistering = SMAppServiceLoginItem()

    var body: some View {
        Form {
            if DeviceConnections.areAvailable {
                Section("Connections") {
                    Toggle("Let your devices connect to this Mac", isOn: Binding(
                        get: { helperStatus == .enabled || helperStatus == .requiresApproval },
                        set: { setHelper(on: $0) }))
                    Text("A part of Anglesite then runs in the background whenever you're logged in. You can see and publish your sites from a paired iPhone or iPad while this Mac is on and awake, even when Anglesite is closed.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                    if helperStatus == .requiresApproval {
                        Text("macOS doesn't let it run yet. Turn on Anglesite under Login Items in System Settings.")
                            .font(.caption)
                        Button("Open Login Items…") { SMAppService.openSystemSettingsLoginItems() }
                    }
                    if let helperFailure {
                        FailureNote(failure: helperFailure)
                    }
                }
            }

            Section("Pair a Device") {
                HStack {
                    Spacer()
                    Group {
                        if let qrImage {
                            Image(nsImage: qrImage)
                                .interpolation(.none)
                                .resizable()
                                .frame(width: 180, height: 180)
                                .accessibilityLabel("Pairing QR code")
                        } else if pairingFailure == nil {
                            // No spinner once the code has failed: it would never finish.
                            ProgressView()
                                .frame(width: 180, height: 180)
                        }
                    }
                    Spacer()
                }
                Text("Open the Anglesite app on your iPhone or iPad and scan this code to pair it with this Mac. The code carries this Mac's device ID and public key — nothing leaves your iCloud account.")
                    .font(.caption)
                    .foregroundStyle(.secondary)
                if let pairingFailure {
                    FailureNote(failure: pairingFailure)
                }
            }

            Section("Paired Devices") {
                // After a failed load the list is empty but the devices are still paired, so the
                // failure note speaks instead of the empty-state text.
                if devices.isEmpty, devicesFailure == nil {
                    Text("No devices paired yet.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                }
                ForEach(devices) { device in
                    LabeledContent(device.displayName) {
                        HStack(spacing: 8) {
                            Text(lastConnectedSummary(device))
                                .font(.caption)
                                .foregroundStyle(.secondary)
                            Button("Revoke") { revoke(device) }
                        }
                    }
                }
                if let devicesFailure {
                    FailureNote(failure: devicesFailure)
                }
            }
        }
        .formStyle(.grouped)
        .padding()
        // Regenerated in-memory only, once per Settings-window session — never written to disk —
        // matching the design spec's "generated fresh each time the pane appears, not persisted".
        .task {
            helperStatus = helper.status()
            reloadDevices()
            generateQRCode()
        }
    }

    private func setHelper(on: Bool) {
        do {
            if on { try helper.register() } else { try helper.unregister() }
            helperFailure = nil
        } catch {
            helperFailure = SettingsFailure.deviceConnections(on: on, error)
        }
        helperStatus = helper.status()
        // Registering throws when macOS wants the owner's approval first. That isn't a failure: the
        // section says what to do.
        if helperStatus == .requiresApproval { helperFailure = nil }
    }

    private func lastConnectedSummary(_ device: PairedDevice) -> String {
        guard let lastConnectedAt = device.lastConnectedAt else { return "Never connected" }
        return lastConnectedAt.formatted(date: .abbreviated, time: .shortened)
    }

    /// `afterChange`: this reload follows a revoke that succeeded (see
    /// `SettingsFailure.loadDevices`).
    private func reloadDevices(afterChange: Bool = false) {
        do {
            devices = try store.load()
            devicesFailure = nil
        } catch {
            devicesFailure = SettingsFailure.loadDevices(error, afterChange: afterChange)
        }
    }

    private func revoke(_ device: PairedDevice) {
        do {
            try store.remove(id: device.id)
            reloadDevices(afterChange: true)
        } catch {
            devicesFailure = SettingsFailure.revokeDevice(device.displayName, error)
        }
    }

    /// Builds this Mac's pairing QR code: reads (or generates and Keychain-persists, on first use)
    /// this device's `DevicePairingKeyPair`, then encodes `{deviceID, publicKey}` — the same field
    /// names `DeviceAnnounceRecord` uses — as the QR payload.
    private func generateQRCode() {
        do {
            // #1208 P2: read the pairing key through the *shared* access group, so the key this
            // QR publishes is the same one the `AnglesiteRemote` helper signs signaling payloads
            // with. This call site and the helper's `helperSigningKey()` must stay in step — one
            // side alone only relocates the mismatch.
            //
            // On a build whose entitlements omit the group, SecItem rejects the call
            // (`errSecMissingEntitlement`) and the `catch` below surfaces it rather than silently
            // falling back to a per-bundle key that pairing could never verify. That is the case
            // for the DEFAULT Debug build: `keychain-access-groups` needs a provisioning profile
            // to sign, so `Resources/Anglesite-Debug.entitlements` deliberately omits it to keep
            // the no-Apple-account build working. A local Debug run that needs the real behavior
            // opts into `Resources/Anglesite-Debug-iCloud.entitlements` (plus the helper's
            // `-Debug-Keychain` file) via `xcconfig/Signing-Debug.local.xcconfig`.
            let keychain = KeychainStore(accessGroup: KeychainStore.sharedPairingAccessGroup)
            let keyPair: DevicePairingKeyPair
            if let existing = try keychain.readDevicePairingKeyPair() {
                keyPair = existing
            } else {
                let fresh = DevicePairingKeyPair()
                try keychain.writeDevicePairingKeyPair(fresh)
                keyPair = fresh
            }

            let payload = DevicePairingPayload(deviceID: Self.ownDeviceID(), publicKey: keyPair.publicKeyData)
            let payloadData = try payload.encodedJSON()
            guard let image = Self.qrCodeImage(from: payloadData) else {
                pairingFailure = SettingsFailure.pairingCode(nil)
                return
            }
            qrImage = image
            pairingFailure = nil
        } catch {
            pairingFailure = SettingsFailure.pairingCode(error)
        }
    }

    /// This Mac's own stable device identifier — the opaque string a peer addresses this Mac's
    /// `DeviceAnnounceRecord` by once Task 9 wires up the real CloudKit announce. Generated once
    /// and persisted directly in `UserDefaults.standard` (not routed through `AppSettings`, which
    /// is out of scope for this Settings-UI-only task) rather than regenerated per QR render —
    /// unlike the QR image itself, this identifier must stay the same across app relaunches so a
    /// previously scanned QR (or a re-announce) still resolves to this Mac.
    private static func ownDeviceID() -> String {
        let defaults = UserDefaults.standard
        if let existing = defaults.string(forKey: ownDeviceIDDefaultsKey), !existing.isEmpty {
            return existing
        }
        let fresh = UUID().uuidString
        defaults.set(fresh, forKey: ownDeviceIDDefaultsKey)
        return fresh
    }

    private static let ownDeviceIDDefaultsKey = "anglesite.pairingOwnDeviceID"

    /// Renders `data` as a plain black-on-white QR code at "M" error correction, through the same
    /// Core Image encoder and renderer branded QR codes use (#2556), with the standard 4-module
    /// quiet zone, sized so it reads clearly at the 180×180 display size above.
    private static func qrCodeImage(from data: Data) -> NSImage? {
        let style = QRCodeStyle()
        guard let matrix = try? CoreImageQRCodeEncoder().matrix(
            for: String(decoding: data, as: UTF8.self), correction: .medium),
              let image = QRCodeRasterRenderer.image(
                layout: QRCodeLayout.make(matrix: matrix, style: style, hasLogoImage: false),
                style: style, pixelsPerModule: 8)
        else { return nil }
        return NSImage(cgImage: image, size: NSSize(width: image.width / 2, height: image.height / 2))
    }
}

#Preview {
    DevicePairingSettingsView()
}
