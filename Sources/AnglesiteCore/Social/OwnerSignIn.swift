import Foundation

/// The two secrets that the site's Worker needs before any app can sign in to the site (#2707): the
/// key that signs the apps' tokens, and the password that the owner types to approve an app. Without
/// both, `worker.ts` answers every approval with a 503.
///
/// Anglesite makes them, and a publish sends one only when the Worker has none. The Worker's own
/// list of secrets decides that, not this Mac: on a second Mac, or on a site where someone set the
/// secrets by hand, a value made here would sign out every app or end the owner's password.
///
/// A password that the Worker may not have yet has its own entry in the secret store. So a failed
/// publish leaves both the published password and the new one, and the next publish sends the new one.
public enum OwnerSignIn {
    /// The Worker secret that signs the tokens that apps get.
    static let signingKeyName = "TOKEN_SIGNING_KEY"
    /// The Worker secret that holds the owner's password.
    static let passwordName = "INDIEAUTH_OWNER_PASSWORD"

    /// The password that this Mac knows for a site.
    public struct Password: Sendable, Equatable {
        public let value: String
        /// Whether a publish has sent it to the site. The site uses the previous one until then.
        public let isPublished: Bool
    }

    /// The site's password, as this Mac knows it: the new one while it waits for a publish. `nil`
    /// when this Mac has none, which doesn't mean that the site has none.
    public static func password(siteID: String, secretStore: any SecretStore) throws -> Password? {
        if let value = try stored(SecretAccounts.newOwnerPassword(siteID: siteID), in: secretStore) {
            return Password(value: value, isPublished: false)
        }
        return try stored(SecretAccounts.ownerPassword(siteID: siteID), in: secretStore)
            .map { Password(value: $0, isPublished: true) }
    }

    /// Makes a new password, which the next publish sends to the site.
    @discardableResult
    public static func makeNewPassword(siteID: String, secretStore: any SecretStore) throws -> Password {
        let password = Password(value: generatePassword(), isPublished: false)
        try secretStore.write(password.value, account: SecretAccounts.newOwnerPassword(siteID: siteID))
        return password
    }

    /// What a publish must send to a Worker that holds the secrets called `names`: each of the two
    /// that it doesn't have, and a password that the owner made since the last publish. `source` is
    /// where the publish writes its log lines.
    static func secretsToSend(
        siteID: String, workerHas names: Set<String>, secretStore: any SecretStore, source: String
    ) async throws -> [(name: String, value: String)] {
        var secrets: [(name: String, value: String)] = []
        if !names.contains(signingKeyName) {
            secrets.append((signingKeyName, try signingKey(siteID: siteID, secretStore: secretStore)))
        }
        if names.contains(passwordName) {
            // Sign-in works without this Mac's store, so one that can't be read now (a background
            // publish that may not ask for the keychain) must not stop the publish.
            do {
                if let known = try password(siteID: siteID, secretStore: secretStore), !known.isPublished {
                    secrets.append((passwordName, known.value))
                }
            } catch {
                await LogCenter.shared.append(
                    source: source, stream: .stderr,
                    text: "couldn't check for a new site owner password, so the site keeps the one it has: \(error)")
            }
        } else {
            let known = try password(siteID: siteID, secretStore: secretStore)
                ?? makeNewPassword(siteID: siteID, secretStore: secretStore)
            secrets.append((passwordName, known.value))
        }
        return secrets
    }

    /// Records that the site now uses `password`. A newer one that the owner made during the
    /// publish still waits for the next one.
    static func didSend(password: String, siteID: String, secretStore: any SecretStore) throws {
        try secretStore.write(password, account: SecretAccounts.ownerPassword(siteID: siteID))
        let new = SecretAccounts.newOwnerPassword(siteID: siteID)
        if try stored(new, in: secretStore) == password { try secretStore.delete(account: new) }
    }

    /// The site's signing key, made once. A new one signs out every app.
    private static func signingKey(siteID: String, secretStore: any SecretStore) throws -> String {
        let account = SecretAccounts.tokenSigningKey(siteID: siteID)
        if let existing = try stored(account, in: secretStore) { return existing }
        var generator = SystemRandomNumberGenerator()
        let key = Data((0..<32).map { _ in UInt8.random(in: .min ... .max, using: &generator) }).base64EncodedString()
        try secretStore.write(key, account: account)
        return key
    }

    /// Four groups of five characters, about 99 random bits, because the owner may have to type it
    /// on a phone. It has no characters that look alike (`l` and `1`, `o` and `0`).
    static func generatePassword() -> String {
        let characters = Array("abcdefghjkmnpqrstuvwxyz23456789")
        var generator = SystemRandomNumberGenerator()
        return (0..<4).map { _ in
            String((0..<5).map { _ in characters[Int.random(in: characters.indices, using: &generator)] })
        }.joined(separator: "-")
    }

    private static func stored(_ account: String, in secretStore: any SecretStore) throws -> String? {
        guard let value = try secretStore.read(account: account), !value.isEmpty else { return nil }
        return value
    }
}
