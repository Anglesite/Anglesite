import Foundation
import Testing
@testable import AnglesiteCore

/// #2309: Sign Out removes all of Anglesite's stored Cloudflare access, not only the OAuth sign-in.
@Suite struct CloudflareStoredAccessTests {
    private final class Store: SecretStore, @unchecked Sendable {
        private let lock = NSLock()
        var values: [String: String] = [:]
        var failingAccounts: Set<String> = []
        /// Items that can be deleted but not read or updated, as a keychain access list can do.
        var lockedAccounts: Set<String> = []
        struct Refused: Error {}

        func read(account: String) throws -> String? {
            lock.lock(); defer { lock.unlock() }
            if failingAccounts.contains(account) || lockedAccounts.contains(account) { throw Refused() }
            return values[account]
        }
        func write(_ value: String, account: String) throws {
            lock.lock(); defer { lock.unlock() }
            if failingAccounts.contains(account) || lockedAccounts.contains(account) { throw Refused() }
            if value.isEmpty { values.removeValue(forKey: account) } else { values[account] = value }
        }
        func delete(account: String) throws {
            lock.lock(); defer { lock.unlock() }
            if failingAccounts.contains(account) { throw Refused() }
            values.removeValue(forKey: account)
            lockedAccounts.remove(account)
        }
    }

    private static let credential = CloudflareOAuthCredential(
        accessToken: "access", refreshToken: "refresh", expiresAt: nil,
        tokenEndpoint: URL(string: "https://dash.cloudflare.com/oauth2/token")!)

    private func store(signIn: Bool, legacyToken: Bool) throws -> Store {
        let store = Store()
        if signIn { try store.writeCloudflareOAuthCredential(Self.credential) }
        if legacyToken { try store.writeCloudflareToken("old-token") }
        return store
    }

    @Test(arguments: [(false, false), (true, false), (false, true), (true, true)])
    func readsBothSlots(signIn: Bool, legacyToken: Bool) throws {
        let access = CloudflareStoredAccess.read(from: try store(signIn: signIn, legacyToken: legacyToken))
        #expect(access == CloudflareStoredAccess(hasSignIn: signIn, hasLegacyToken: legacyToken))
        #expect(access.isEmpty == (!signIn && !legacyToken))
    }

    /// The bug in #2309: after Sign Out, an old pasted token kept Cloudflare access.
    @Test func removeAllClearsTheSignInAndTheOldToken() async throws {
        let store = try store(signIn: true, legacyToken: true)
        try await CloudflareStoredAccess.removeAll(from: store, coordinator: CloudflareOAuthRefreshCoordinator())
        #expect(CloudflareStoredAccess.read(from: store).isEmpty)
        #expect(store.values.isEmpty)
    }

    /// An owner with only an old token can remove access from the same place.
    @Test func removeAllClearsAnOldTokenAlone() async throws {
        let store = try store(signIn: false, legacyToken: true)
        try await CloudflareStoredAccess.removeAll(from: store, coordinator: CloudflareOAuthRefreshCoordinator())
        #expect(CloudflareStoredAccess.read(from: store).isEmpty)
    }

    /// One slot that can't be cleared doesn't leave the other in place, and the error is reported.
    @Test func removeAllStillClearsTheOtherSlotWhenOneFails() async throws {
        let store = try store(signIn: true, legacyToken: true)
        store.failingAccounts = [SecretAccounts.cloudflareOAuthAccessToken]
        await #expect(throws: Store.Refused.self) {
            try await CloudflareStoredAccess.removeAll(from: store, coordinator: CloudflareOAuthRefreshCoordinator())
        }
        #expect(store.values[SecretAccounts.cloudflareToken] == nil)
    }

    /// The mirror case: the old token can't be cleared, but the sign-in is, and the error is reported.
    @Test func removeAllClearsTheSignInWhenTheOldTokenFails() async throws {
        let store = try store(signIn: true, legacyToken: true)
        store.failingAccounts = [SecretAccounts.cloudflareToken]
        await #expect(throws: Store.Refused.self) {
            try await CloudflareStoredAccess.removeAll(from: store, coordinator: CloudflareOAuthRefreshCoordinator())
        }
        for account in SecretAccounts.cloudflareOAuthSlots { #expect(store.values[account] == nil) }
    }

    /// A later OAuth slot that can't be cleared doesn't stop the others, and what is left keeps
    /// Sign Out available.
    @Test func laterOAuthSlotFailureClearsTheRestAndKeepsSignOutAvailable() async throws {
        let store = try store(signIn: true, legacyToken: false)
        store.failingAccounts = [SecretAccounts.cloudflareOAuthRefreshToken]
        await #expect(throws: Store.Refused.self) {
            try await CloudflareStoredAccess.removeAll(from: store, coordinator: CloudflareOAuthRefreshCoordinator())
        }
        #expect(store.values[SecretAccounts.cloudflareOAuthAccessToken] == nil)
        #expect(store.values[SecretAccounts.cloudflareOAuthTokenEndpoint] == nil)
        #expect(store.values[SecretAccounts.cloudflareOAuthRefreshToken] == "refresh")

        store.failingAccounts = []
        let access = CloudflareStoredAccess.read(from: store)
        #expect(access == CloudflareStoredAccess(hasSignIn: false, hasLegacyToken: false, hasSignInLeftovers: true))
        #expect(!access.isEmpty)
    }

    /// #2340 review: a token refresh already running when the owner signs out must not write the
    /// sign-in back afterwards.
    @Test func refreshInFlightDoesNotSignBackInAfterSignOut() async throws {
        let store = Store()
        try store.writeCloudflareOAuthCredential(CloudflareOAuthCredential(
            accessToken: "expired", refreshToken: "refresh", expiresAt: Date(timeIntervalSince1970: 0),
            tokenEndpoint: URL(string: "https://dash.cloudflare.com/oauth2/token")!))
        let coordinator = CloudflareOAuthRefreshCoordinator()
        let (started, startedContinuation) = AsyncStream<Void>.makeStream()
        let (gate, open) = AsyncStream<Void>.makeStream()
        let source = CloudflareOAuthTokenSource(
            secretStore: store,
            refresh: { _, _ in
                startedContinuation.yield()
                for await _ in gate { break }
                return OAuthToken(accessToken: "new", tokenType: "bearer", expiresIn: 3600, refreshToken: "new-refresh")
            },
            coordinator: coordinator)

        let resolving = Task { try await source.resolve() }
        for await _ in started { break }
        try await CloudflareStoredAccess.removeAll(from: store, coordinator: coordinator)
        open.yield()
        open.finish()

        #expect(try await resolving.value == nil)
        #expect(CloudflareStoredAccess.read(from: store).isEmpty)
    }

    /// Settings can sign in again while the old sign-in is stored. A refresh of the old one that is
    /// already running must not write it back over the new one.
    @Test(arguments: [true, false])
    func refreshInFlightDoesNotReplaceANewSignIn(refreshSucceeds: Bool) async throws {
        let store = Store()
        let endpoint = URL(string: "https://dash.cloudflare.com/oauth2/token")!
        try store.writeCloudflareOAuthCredential(CloudflareOAuthCredential(
            accessToken: "expired", refreshToken: "refresh", expiresAt: Date(timeIntervalSince1970: 0),
            tokenEndpoint: endpoint))
        let coordinator = CloudflareOAuthRefreshCoordinator()
        let (started, startedContinuation) = AsyncStream<Void>.makeStream()
        let (gate, open) = AsyncStream<Void>.makeStream()
        let source = CloudflareOAuthTokenSource(
            secretStore: store,
            refresh: { _, _ in
                startedContinuation.yield()
                for await _ in gate { break }
                guard refreshSucceeds else { throw Store.Refused() }
                return OAuthToken(accessToken: "old", tokenType: "bearer", expiresIn: 3600, refreshToken: "old-refresh")
            },
            coordinator: coordinator)

        let resolving = Task { try await source.resolve() }
        for await _ in started { break }
        try await coordinator.signIn(CloudflareOAuthCredential(
            accessToken: "new", refreshToken: "new-refresh", expiresAt: nil, tokenEndpoint: endpoint), in: store)
        open.yield()
        open.finish()

        // The caller that waited on the old refresh gets the new sign-in, not "signed out".
        #expect(try await resolving.value == "new")
        #expect(store.values[SecretAccounts.cloudflareOAuthAccessToken] == "new")
        #expect(store.values[SecretAccounts.cloudflareOAuthRefreshToken] == "new-refresh")
    }

    /// The messages for a sign-in that can't be read say to sign in again, so that has to work
    /// without Sign Out.
    @Test func newSignInReplacesOneTheKeychainWontUpdate() async throws {
        let store = try store(signIn: true, legacyToken: false)
        store.lockedAccounts = [SecretAccounts.cloudflareOAuthAccessToken]
        try await CloudflareOAuthRefreshCoordinator().signIn(CloudflareOAuthCredential(
            accessToken: "new", refreshToken: nil, expiresAt: nil,
            tokenEndpoint: Self.credential.tokenEndpoint), in: store)
        #expect(try store.readCloudflareOAuthCredential()?.accessToken == "new")
        #expect(store.values[SecretAccounts.cloudflareOAuthRefreshToken] == nil)
    }

    /// A slot that can't be read counts as stored, so Sign Out stays available to clear it.
    @Test func unreadableSlotCountsAsStored() throws {
        let store = Store()
        store.failingAccounts = [SecretAccounts.cloudflareToken]
        #expect(CloudflareStoredAccess.read(from: store)
            == CloudflareStoredAccess(hasSignIn: false, hasLegacyToken: true, readFailed: true))
    }

    @Test func readableSlotsAreNotAReadFailure() throws {
        #expect(!CloudflareStoredAccess.read(from: try store(signIn: true, legacyToken: true)).readFailed)
    }

    @Test func environmentTokenIsDetected() {
        #expect(CloudflareStoredAccess.hasEnvironmentToken(in: ["CLOUDFLARE_API_TOKEN": "tok"]))
        #expect(!CloudflareStoredAccess.hasEnvironmentToken(in: ["CLOUDFLARE_API_TOKEN": "  "]))
        #expect(!CloudflareStoredAccess.hasEnvironmentToken(in: [:]))
    }
}
