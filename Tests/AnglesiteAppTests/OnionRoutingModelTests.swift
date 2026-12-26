import Foundation
import Testing
import AnglesiteCore
import AnglesiteTestSupport
@testable import AnglesiteAppCore

/// `.timeLimit`: see #1349 — the full `AnglesiteAppTests` target has hung indefinitely under
/// local machine contention (many concurrent `swift test` runs oversubscribing the cooperative
/// thread pool), with this suite one of the observed stall points. A wedged test now fails as an
/// unambiguous time-limit violation instead of hanging the whole run forever.
@Suite(.serialized, .timeLimit(.minutes(1)))
struct OnionRoutingModelTests {
    @MainActor
    @Test("load() ignores blank domain input")
    func loadIgnoresBlankDomain() async throws {
        // `apiToken()` checks this env var before falling back to the real Keychain — claim it set
        // so these tests are deterministic regardless of what's provisioned on the host.
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let reader = StubCloudflareReader()
        let model = OnionRoutingModel(reader: reader, writer: StubCloudflareWriter())
        model.domainInput = "   "
        model.load()
        #expect(model.phase == .idle)
        #expect(reader.resolvedDomain == nil)
    }

    @MainActor
    @Test("load() trims/lowercases the domain and reports the current zone state")
    func loadSucceeds() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let state = CloudflareZoneState(
            dnssecActive: false, sslMode: "flexible", alwaysUseHTTPS: false, hsts: nil,
            caaRecords: [], mxRecords: [], spfRecords: [], dmarcRecords: [], onionRouting: true)
        let reader = StubCloudflareReader(zoneID: "z1", state: state)
        let model = OnionRoutingModel(reader: reader, writer: StubCloudflareWriter())

        model.domainInput = "  Example.com "
        model.load()
        try await waitUntil("the load to finish") { !model.isRunning }

        #expect(reader.resolvedDomain == "example.com")
        #expect(model.phase == .configured(domain: "example.com", enabled: true))
    }

    @MainActor
    @Test("load() surfaces a clear error when the zone isn't found")
    func loadZoneNotFound() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let reader = StubCloudflareReader(zoneID: nil)
        let model = OnionRoutingModel(reader: reader, writer: StubCloudflareWriter())

        model.domainInput = "missing.com"
        model.load()
        try await waitUntil("the load to finish") { !model.isRunning }

        guard case .error(let title, let message, let detail) = model.phase else {
            Issue.record("expected .error phase, got \(model.phase)")
            return
        }
        // Three-part owner copy; the token-permission hint stays under Show Details (#2292).
        #expect(title == "Couldn't Check Onion Routing")
        #expect(message == "Anglesite can't find missing.com in your Cloudflare account. Nothing was changed. Check the spelling. If the address is new, add it to Cloudflare first. If it's in another Cloudflare account, sign out of Cloudflare in Settings, then sign in to that account at the next Publish Site.")
        #expect(detail == OwnerFacingCopy.addressNotOnAccount("missing.com").detail)
    }

    @MainActor
    @Test("a rejected token on save names the setting, says it's unchanged, and points at Settings")
    func toggleUnauthorized() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let writer = StubCloudflareWriter()
        writer.errorToThrow = .unauthorized
        let model = OnionRoutingModel(reader: StubCloudflareReader(zoneID: "z1"), writer: writer)

        model.domainInput = "example.com"
        model.load()
        try await waitUntil("the load to finish") { !model.isRunning }
        model.toggle()
        try await waitUntil("the toggle to finish") { !model.isRunning }

        guard case .error(let title, let message, let detail) = model.phase else {
            Issue.record("expected .error phase, got \(model.phase)")
            return
        }
        #expect(title == "Couldn't Turn On Onion Routing")
        #expect(message == "Anglesite couldn't turn on Onion Routing for example.com. The setting is unchanged. Your Cloudflare sign-in doesn't allow this. Sign out of Cloudflare in Settings, sign in again at the next Publish Site, then try again.")
        #expect(detail?.contains("unauthorized") == true)
    }

    @MainActor
    @Test("a Cloudflare HTTP failure on save keeps the status code under Show Details only")
    func toggleHTTPFailure() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let writer = StubCloudflareWriter()
        writer.errorToThrow = .http(status: 503)
        let model = OnionRoutingModel(reader: StubCloudflareReader(zoneID: "z1"), writer: writer)

        model.domainInput = "example.com"
        model.load()
        try await waitUntil("the load to finish") { !model.isRunning }
        model.toggle()
        try await waitUntil("the toggle to finish") { !model.isRunning }

        guard case .error(_, let message, let detail) = model.phase else {
            Issue.record("expected .error phase, got \(model.phase)")
            return
        }
        #expect(message == "Anglesite couldn't turn on Onion Routing for example.com. The setting is unchanged. Try again in a few minutes.")
        #expect(!message.contains("503"))
        #expect(detail?.contains("503") == true)
    }

    @MainActor
    @Test("toggle() flips the loaded setting and writes through the zone that was resolved")
    func toggleFlipsAndWrites() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let state = CloudflareZoneState(
            dnssecActive: false, sslMode: "flexible", alwaysUseHTTPS: false, hsts: nil,
            caaRecords: [], mxRecords: [], spfRecords: [], dmarcRecords: [], onionRouting: false)
        let reader = StubCloudflareReader(zoneID: "z1", state: state)
        let writer = StubCloudflareWriter()
        let model = OnionRoutingModel(reader: reader, writer: writer)

        model.domainInput = "example.com"
        model.load()
        try await waitUntil("the load to finish") { !model.isRunning }

        model.toggle()
        try await waitUntil("the toggle to finish") { !model.isRunning }

        #expect(writer.lastOnionRoutingZoneID == "z1")
        #expect(writer.lastOnionRoutingEnabled == true)
        #expect(model.phase == .configured(domain: "example.com", enabled: true))
    }

    @MainActor
    @Test("a connection failure while checking names the check and points at the connection")
    func loadTransportFailure() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let reader = StubCloudflareReader(zoneID: "z1")
        reader.resolveZoneIDError = URLError(.notConnectedToInternet)
        let model = OnionRoutingModel(reader: reader, writer: StubCloudflareWriter())

        model.domainInput = "example.com"
        model.load()
        try await waitUntil("the load to finish") { !model.isRunning }

        guard case .error(let title, let message, let detail) = model.phase else {
            Issue.record("expected .error phase, got \(model.phase)")
            return
        }
        #expect(title == "Couldn't Check Onion Routing")
        #expect(message == "Anglesite couldn't check the Onion Routing setting for example.com on Cloudflare. Nothing was changed. Check your internet connection, then try again.")
        #expect(detail != nil)
    }

    /// `.api` is Cloudflare refusing the request (`success: false`): retrying fails the same way,
    /// so the copy points at Cloudflare's reason, not at "try again in a few minutes" (#2332
    /// review). Starts from an enabled zone to cover the turn-off wording too.
    @MainActor
    @Test("a Cloudflare refusal while turning off points at Cloudflare's reason")
    func toggleOffAPIRefusal() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let state = CloudflareZoneState(
            dnssecActive: false, sslMode: "flexible", alwaysUseHTTPS: false, hsts: nil,
            caaRecords: [], mxRecords: [], spfRecords: [], dmarcRecords: [], onionRouting: true)
        let writer = StubCloudflareWriter()
        writer.errorToThrow = .api(message: "This setting is not available on this zone.")
        let model = OnionRoutingModel(reader: StubCloudflareReader(zoneID: "z1", state: state), writer: writer)

        model.domainInput = "example.com"
        model.load()
        try await waitUntil("the load to finish") { !model.isRunning }
        model.toggle()
        try await waitUntil("the toggle to finish") { !model.isRunning }

        guard case .error(let title, let message, let detail) = model.phase else {
            Issue.record("expected .error phase, got \(model.phase)")
            return
        }
        #expect(title == "Couldn't Turn Off Onion Routing")
        #expect(message == "Anglesite couldn't turn off Onion Routing for example.com. The setting is unchanged. Cloudflare refused the request. Show Details has Cloudflare's reason.")
        #expect(detail?.contains("not available on this zone") == true)
    }

    /// With no Cloudflare credential, Anglesite doesn't try. The message still says what is safe
    /// and where to add one (#2332 review). The token is present for the load and gone for the
    /// save, so this covers the save path's message.
    @MainActor
    @Test("turning on with no Cloudflare sign-in says the setting is unchanged and where to sign in")
    func toggleWithoutToken() async throws {
        let model = OnionRoutingModel(
            reader: StubCloudflareReader(zoneID: "z1"), writer: StubCloudflareWriter(),
            keychain: InMemorySecretStore())

        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        model.domainInput = "example.com"
        model.load()
        try await waitUntil("the load to finish") { !model.isRunning }
        cfToken.release()

        let cleared = await CloudflareAPITokenTestEnvironment.shared.claimClear()
        defer { cleared.release() }
        model.toggle()
        try await waitUntil("the toggle to finish") { !model.isRunning }

        #expect(model.phase == .error(
            title: "Couldn't Turn On Onion Routing",
            message: "You aren't signed in to Cloudflare. The setting is unchanged. Choose Publish Site to sign in and publish your site, then try again."))
    }

    @MainActor
    @Test("toggle() is a no-op before a zone has been loaded")
    func toggleNoopWhenIdle() async throws {
        let cfToken = await CloudflareAPITokenTestEnvironment.shared.claimSet()
        defer { cfToken.release() }
        let writer = StubCloudflareWriter()
        let model = OnionRoutingModel(reader: StubCloudflareReader(), writer: writer)

        model.toggle()
        try await waitUntil("the toggle to finish") { !model.isRunning }

        #expect(writer.lastOnionRoutingEnabled == nil)
        #expect(model.phase == .idle)
    }

    @MainActor
    @Test("openSheet() resets phase and clears any previously entered domain")
    func openSheetResets() {
        // No CloudflareAPITokenTestEnvironment claim needed: openSheet() never calls apiToken().
        let model = OnionRoutingModel(reader: StubCloudflareReader(), writer: StubCloudflareWriter())
        model.domainInput = "leftover.com"

        model.openSheet()

        #expect(model.sheetPresented == true)
        #expect(model.domainInput == "")
        #expect(model.phase == .idle)
    }

    @MainActor
    @Test("dismissSheet() clears the presented flag")
    func dismissSheetClearsPresented() {
        // No CloudflareAPITokenTestEnvironment claim needed: neither method calls apiToken().
        let model = OnionRoutingModel(reader: StubCloudflareReader(), writer: StubCloudflareWriter())
        model.openSheet()

        model.dismissSheet()

        #expect(model.sheetPresented == false)
    }
}
