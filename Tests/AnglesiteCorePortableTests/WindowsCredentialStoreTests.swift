#if os(Windows)
import Foundation
import Testing
@testable import AnglesiteCore

/// What `SecretStore` promises, with the real Credential Manager. Each test has its own service, so
/// it can't touch the app's entries.
@Suite("WindowsCredentialStore")
final class WindowsCredentialStoreTests {
    private let store = WindowsCredentialStore(service: "io.dwk.anglesite.tests.\(UUID().uuidString)")
    private let accounts = ["alpha", "https://example.com/Feed", "https://example.com/feed", "a^B"]

    deinit { for account in accounts { try? store.delete(account: account) } }

    @Test("an account with no entry reads as nil, and deleting it is no error")
    func missing() throws {
        #expect(try store.read(account: "alpha") == nil)
        try store.delete(account: "alpha")
    }

    @Test("a value comes back, and a second write replaces it")
    func replace() throws {
        try store.write("first é 日本", account: "alpha")
        #expect(try store.read(account: "alpha") == "first é 日本")
        try store.write("second", account: "alpha")
        #expect(try store.read(account: "alpha") == "second")
        try store.delete(account: "alpha")
        #expect(try store.read(account: "alpha") == nil)
    }

    @Test("an empty value deletes the entry")
    func empty() throws {
        try store.write("something", account: "alpha")
        try store.write("", account: "alpha")
        #expect(try store.read(account: "alpha") == nil)
    }

    // Windows holds 2,560 bytes in one entry. `é` is two bytes, so it goes across the border.
    @Test("a value of any length comes back", arguments: [2559, 2560, 2561, 5120, 5121, 9000])
    func long(_ count: Int) throws {
        let value = String(repeating: "x", count: count % 2) + String(repeating: "é", count: count / 2)
        try store.write(value, account: "alpha")
        #expect(try store.read(account: "alpha") == value)
        // A shorter value leaves nothing of the longer one.
        try store.write("short", account: "alpha")
        #expect(try store.read(account: "alpha") == "short")
    }

    @Test("accounts that differ in capital letters only are different accounts")
    func capitals() throws {
        for account in accounts { try store.write("for \(account)", account: account) }
        for account in accounts { #expect(try store.read(account: account) == "for \(account)") }
        try store.delete(account: accounts[1])
        #expect(try store.read(account: accounts[2]) == "for \(accounts[2])")
    }

    @Test("the app gets this store on Windows, and it never asks the user")
    func platform() {
        #expect(PlatformSecretStore.make() is WindowsCredentialStore)
        #expect(store.withoutUserInteraction is WindowsCredentialStore)
    }
}
#endif
