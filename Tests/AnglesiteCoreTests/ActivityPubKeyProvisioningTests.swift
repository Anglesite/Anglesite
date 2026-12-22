import Foundation
import Testing
@testable import AnglesiteCore

@Suite("ActivityPubKeyProvisioning")
struct ActivityPubKeyProvisioningTests {
    @Test("generates a PKCS#8 private key PEM that openssl accepts as valid")
    func generatesValidPKCS8PrivateKey() throws {
        let store = InMemorySecretStore()
        let secrets = try ActivityPubKeyProvisioning.secrets(siteID: "site-1", secretStore: store)

        #expect(secrets.privateKeyPem.hasPrefix("-----BEGIN PRIVATE KEY-----"))
        #expect(try openSSLConfirmsRSAKey(pem: secrets.privateKeyPem))
    }

    /// Guards the check above, because `openssl rsa -check` can exit 0 for a bad key.
    @Test("openssl rejects a private key with one damaged byte")
    func damagedPrivateKeyIsRejected() throws {
        let secrets = try ActivityPubKeyProvisioning.secrets(siteID: "site-1", secretStore: InMemorySecretStore())
        let body = secrets.privateKeyPem.split(separator: "\n").filter { !$0.hasPrefix("-----") }.joined()
        var der = try #require(Data(base64Encoded: body))
        // The last byte belongs to the CRT coefficient, so the key still parses but no longer adds up.
        der[der.count - 1] ^= 0x01
        let damaged = "-----BEGIN PRIVATE KEY-----\n"
            + der.base64EncodedString(options: [.lineLength64Characters, .endLineWithLineFeed])
            + "\n-----END PRIVATE KEY-----\n"
        // A non-zero exit (thrown) is a rejection too.
        let confirmed = try? openSSLConfirmsRSAKey(pem: damaged)
        #expect(confirmed != true)
    }

    @Test("generates an SPKI public key PEM that openssl accepts as valid")
    func generatesValidSPKIPublicKey() throws {
        let store = InMemorySecretStore()
        let secrets = try ActivityPubKeyProvisioning.secrets(siteID: "site-1", secretStore: store)

        #expect(secrets.publicKeyPem.hasPrefix("-----BEGIN PUBLIC KEY-----"))
        try assertOpenSSLAccepts(pem: secrets.publicKeyPem, arguments: ["pkey", "-pubin", "-inform", "PEM", "-noout"])
    }

    @Test("the derived public key matches the private key (openssl pkey -pubout round-trip)")
    func publicKeyMatchesPrivateKey() throws {
        let store = InMemorySecretStore()
        let secrets = try ActivityPubKeyProvisioning.secrets(siteID: "site-1", secretStore: store)

        let derivedPublicKeyPem = try runOpenSSL(
            arguments: ["pkey", "-inform", "PEM", "-pubout"], stdin: secrets.privateKeyPem
        )
        #expect(derivedPublicKeyPem.trimmingCharacters(in: .whitespacesAndNewlines)
            == secrets.publicKeyPem.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    @Test("generates a non-empty, non-predictable publish token")
    func generatesPublishToken() throws {
        let store = InMemorySecretStore()
        let secrets = try ActivityPubKeyProvisioning.secrets(siteID: "site-1", secretStore: store)
        #expect(secrets.publishToken.count >= 32)
    }

    @Test("is idempotent: a second call for the same site returns the same key material")
    func idempotentAcrossCalls() throws {
        let store = InMemorySecretStore()
        let first = try ActivityPubKeyProvisioning.secrets(siteID: "site-1", secretStore: store)
        let second = try ActivityPubKeyProvisioning.secrets(siteID: "site-1", secretStore: store)
        #expect(first == second)
    }

    @Test("two different sites get independent key material")
    func differentSitesGetIndependentKeys() throws {
        let store = InMemorySecretStore()
        let a = try ActivityPubKeyProvisioning.secrets(siteID: "site-a", secretStore: store)
        let b = try ActivityPubKeyProvisioning.secrets(siteID: "site-b", secretStore: store)
        #expect(a.privateKeyPem != b.privateKeyPem)
        #expect(a.publishToken != b.publishToken)
    }
}

/// In-memory `SecretStore` fake — same shape as any real conformer, just backed by a dictionary
/// instead of the Keychain, so these tests don't touch the real login keychain.
private final class InMemorySecretStore: SecretStore, @unchecked Sendable {
    private let lock = NSLock()
    private var storage: [String: String] = [:]

    func read(account: String) throws -> String? {
        lock.lock(); defer { lock.unlock() }
        return storage[account]
    }

    func write(_ value: String, account: String) throws {
        lock.lock(); defer { lock.unlock() }
        if value.isEmpty { storage.removeValue(forKey: account) } else { storage[account] = value }
    }

    func delete(account: String) throws {
        lock.lock(); defer { lock.unlock() }
        storage.removeValue(forKey: account)
    }
}

/// Shells out to the `openssl` CLI (present on every macOS dev/CI machine this test runs on) to
/// verify generated PEM material is actually well-formed PKCS#8/SPKI — round-tripping through a
/// real, independent ASN.1 parser is a much stronger check than asserting our own wrapping code
/// produced *some* bytes.
private func runOpenSSL(arguments: [String], stdin: String) throws -> String {
    let process = Process()
    process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
    process.arguments = ["openssl"] + arguments
    let inPipe = Pipe(), outPipe = Pipe(), errPipe = Pipe()
    process.standardInput = inPipe
    process.standardOutput = outPipe
    process.standardError = errPipe
    try process.run()
    inPipe.fileHandleForWriting.write(Data(stdin.utf8))
    try inPipe.fileHandleForWriting.close()
    process.waitUntilExit()
    let output = String(data: outPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    let errorOutput = String(data: errPipe.fileHandleForReading.readDataToEndOfFile(), encoding: .utf8) ?? ""
    guard process.terminationStatus == 0 else {
        throw NSError(domain: "openssl", code: Int(process.terminationStatus), userInfo: [
            NSLocalizedDescriptionKey: "openssl \(arguments.joined(separator: " ")) failed: \(errorOutput)"
        ])
    }
    return output
}

/// Whether `openssl` finds the RSA private key's numbers consistent with each other.
///
/// Uses `rsa -check`, not `pkey -check`: macOS's own `/usr/bin/openssl` is LibreSSL, whose `pkey`
/// has no such option, so `pkey` works only where Homebrew's OpenSSL 3 comes first on `PATH`.
/// `rsa -check` can exit 0 for a bad key, so the verdict is its "RSA key ok" line.
private func openSSLConfirmsRSAKey(pem: String) throws -> Bool {
    try runOpenSSL(arguments: ["rsa", "-inform", "PEM", "-noout", "-check"], stdin: pem).contains("RSA key ok")
}

private func assertOpenSSLAccepts(pem: String, arguments: [String]) throws {
    _ = try runOpenSSL(arguments: arguments, stdin: pem)
}
