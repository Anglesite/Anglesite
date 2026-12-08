import SwiftUI
import AnglesiteCore

/// Onion Routing zone settings model. Presents a single toggle for `opportunistic_onion`,
/// reads the current status from Cloudflare, and applies changes with the user's API token.
/// Follows the same domain-input / phase pattern as `HardenModel`/`DomainModel` — the site's
/// package display name is not a domain, so the zone is resolved from user-entered input rather
/// than assumed from the site.
@MainActor
@Observable
final class OnionRoutingModel {
    enum Phase: Equatable {
        case idle
        case loading(domain: String)
        case configured(domain: String, enabled: Bool)
        case saving(domain: String)
        /// `message` is the owner's three-part summary (what happened, what is safe, the next
        /// step); `detail` is the technical reason for Show Details, `nil` when there is none
        /// (#2292).
        case error(message: String, detail: String? = nil)
    }

    private(set) var phase: Phase = .idle
    /// The error screen's title: which step failed, in the owner's terms (#2292). Only read
    /// while `phase` is `.error`.
    private(set) var errorTitle = String(localized: "Couldn't Check Onion Routing")
    var sheetPresented: Bool = false
    var domainInput: String = ""

    private let reader: any CloudflareReading
    private let writer: any CloudflareWriting
    private let keychain: any SecretStore
    private var inFlight: Task<Void, Never>?

    init(
        reader: any CloudflareReading = HTTPCloudflareClient(),
        writer: any CloudflareWriting = HTTPCloudflareClient(),
        keychain: any SecretStore = KeychainStore()
    ) {
        self.reader = reader
        self.writer = writer
        self.keychain = keychain
    }

    var isRunning: Bool {
        switch phase {
        case .loading, .saving: return true
        default: return false
        }
    }

    func openSheet() {
        guard !isRunning else { return }
        phase = .idle
        domainInput = ""
        sheetPresented = true
    }

    func dismissSheet() {
        inFlight?.cancel()
        inFlight = nil
        sheetPresented = false
    }

    /// Matches `HardenModel.retryFromFailed()` — returns to the domain-input step without
    /// clearing what the user already typed.
    func retryFromError() {
        guard !isRunning else { return }
        phase = .idle
    }

    func load() {
        let domain = domainInput.trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
        guard !domain.isEmpty, !isRunning else { return }
        phase = .loading(domain: domain)
        inFlight?.cancel()
        inFlight = Task { @MainActor [weak self] in
            await self?.loadOnionRouting(domain: domain)
        }
    }

    func toggle() {
        guard case .configured(let domain, let enabled) = phase else { return }
        guard !isRunning else { return }

        phase = .saving(domain: domain)
        inFlight?.cancel()
        inFlight = Task { @MainActor [weak self] in
            await self?.saveOnionRouting(domain: domain, enabled: !enabled)
        }
    }

    // MARK: - Private

    private func apiToken() async -> String? {
        try? await CloudflareAPICredentials.resolve(secretStore: keychain)
    }

    private func loadOnionRouting(domain: String) async {
        errorTitle = String(localized: "Couldn't Check Onion Routing")
        guard let token = await apiToken() else {
            phase = .error(message: CloudflareTokenMessage.notFoundWithHint)
            return
        }

        do {
            guard let zoneID = try await reader.resolveZoneID(domain: domain, apiToken: token) else {
                phase = Self.zoneNotFound(domain: domain, safe: String(localized: "Nothing was changed."))
                return
            }

            let zoneState = try await reader.zoneState(zoneID: zoneID, domain: domain, apiToken: token)
            phase = .configured(domain: domain, enabled: zoneState.onionRouting)
        } catch {
            phase = Self.failure(
                String(localized: "Anglesite couldn't check the Onion Routing setting for \(domain) on Cloudflare."),
                safe: String(localized: "Nothing was changed."),
                error: error)
        }
    }

    private func saveOnionRouting(domain: String, enabled: Bool) async {
        errorTitle = enabled
            ? String(localized: "Couldn't Turn On Onion Routing")
            : String(localized: "Couldn't Turn Off Onion Routing")
        guard let token = await apiToken() else {
            phase = .error(message: CloudflareTokenMessage.notFoundWithHint)
            return
        }

        do {
            guard let zoneID = try await reader.resolveZoneID(domain: domain, apiToken: token) else {
                phase = Self.zoneNotFound(domain: domain, safe: String(localized: "The setting is unchanged."))
                return
            }

            try await writer.enableOnionRouting(zoneID: zoneID, enabled: enabled, apiToken: token)
            phase = .configured(domain: domain, enabled: enabled)
        } catch {
            phase = Self.failure(
                enabled
                    ? String(localized: "Anglesite couldn't turn on Onion Routing for \(domain).")
                    : String(localized: "Anglesite couldn't turn off Onion Routing for \(domain)."),
                safe: String(localized: "The setting is unchanged."),
                error: error)
        }
    }

    /// No Cloudflare zone matched the typed domain. Nothing was thrown, so the technical hint
    /// (the token's Zone Read permission) goes in `detail` by hand.
    private static func zoneNotFound(domain: String, safe: String) -> Phase {
        .error(
            message: OwnerPhrasing.compose(
                happened: String(localized: "Anglesite couldn't find \(domain) in your Cloudflare account."),
                safe: safe,
                next: String(localized: "Check the spelling of the domain, then try again.")),
            detail: "No Cloudflare zone matched \"\(domain)\". The API token needs Zone Read permission for it.")
    }

    /// A thrown failure in the three-part shape. The next step depends on the cause: a rejected
    /// token is fixed in Settings, anything else is worth another try. The error itself goes
    /// only in `detail` (#2292).
    private static func failure(_ happened: String, safe: String, error: any Error) -> Phase {
        let next: String
        switch error as? CloudflareError {
        case .unauthorized:
            next = String(localized: "Check your Cloudflare API token in Settings → Credentials. It needs permission to edit zone settings. Then try again.")
        case .some:
            next = String(localized: "Try again in a few minutes.")
        case nil:
            next = String(localized: "Check your internet connection, then try again.")
        }
        let failure = OwnerFacingCopy.failure(happened, safe: safe, next: next, error: error)
        return .error(message: failure.summary, detail: failure.detail)
    }
}
