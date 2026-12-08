import Foundation
import Testing
@testable import AnglesiteCore

/// #2309: Sign Out removes all of Anglesite's stored Cloudflare access, not only the OAuth sign-in.
@Suite struct CloudflareStoredAccessTests {
    private final class Store: SecretStore, @unchecked Sendable {
        private let lock = NSLock()
        var values: [String: String] = [:]
        var failingAccounts: Set<String> = []
        struct Refused: Error {}

        func read(account: String) throws -> String? {
            lock.lock(); defer { lock.unlock() }
            if failingAccounts.contains(account) { throw Refused() }
            return values[account]
        }
        func write(_ value: String, account: String) throws {
            lock.lock(); defer { lock.unlock() }
            if failingAccounts.contains(account) { throw Refused() }
            if value.isEmpty { values.removeValue(forKey: account) } else { values[account] = value }
        }
        func delete(account: String) throws {
            lock.lock(); defer { lock.unlock() }
            if failingAccounts.contains(account) { throw Refused() }
            values.removeValue(forKey: account)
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
    @Test func removeAllClearsTheSignInAndTheOldToken() throws {
        let store = try store(signIn: true, legacyToken: true)
        try CloudflareStoredAccess.removeAll(from: store)
        #expect(CloudflareStoredAccess.read(from: store).isEmpty)
        #expect(store.values.isEmpty)
    }

    /// An owner with only an old token can remove access from the same place.
    @Test func removeAllClearsAnOldTokenAlone() throws {
        let store = try store(signIn: false, legacyToken: true)
        try CloudflareStoredAccess.removeAll(from: store)
        #expect(CloudflareStoredAccess.read(from: store).isEmpty)
    }

    /// One slot that can't be cleared doesn't leave the other in place, and the error is reported.
    @Test func removeAllStillClearsTheOtherSlotWhenOneFails() throws {
        let store = try store(signIn: true, legacyToken: true)
        store.failingAccounts = [SecretAccounts.cloudflareOAuthAccessToken]
        #expect(throws: Store.Refused.self) { try CloudflareStoredAccess.removeAll(from: store) }
        #expect(store.values[SecretAccounts.cloudflareToken] == nil)
    }

    /// A slot that can't be read counts as stored, so Sign Out stays available to clear it.
    @Test func unreadableSlotCountsAsStored() throws {
        let store = Store()
        store.failingAccounts = [SecretAccounts.cloudflareToken]
        #expect(CloudflareStoredAccess.read(from: store) == CloudflareStoredAccess(hasSignIn: false, hasLegacyToken: true))
    }
}
