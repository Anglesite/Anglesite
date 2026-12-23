import Foundation

/// A Cloudflare Artifacts git remote (#1266), taken apart:
/// `https://<account ID>.artifacts.cloudflare.net/git/<namespace>/<repo>.git`.
///
/// Every place that sends a Cloudflare git token goes through this type, so a token only ever
/// goes to a URL that has exactly this shape. The parse is strict for the same reason: https only,
/// a real account ID as the only subdomain, and names that are safe to put in an API path.
public struct ArtifactsRemote: Sendable, Equatable {
    /// What follows the account ID in the host of every Artifacts remote.
    public static let hostSuffix = ".artifacts.cloudflare.net"
    /// The namespace Anglesite keeps its sites in. Artifacts makes a namespace the first time a
    /// repository is created in it, so there is no separate setup step.
    public static let siteNamespace = "anglesite"

    /// The Cloudflare account that owns the repository.
    public let accountID: String
    /// The account's container for the repository.
    public let namespace: String
    /// The repository name, without `.git`.
    public let repo: String

    /// Creates a remote from its parts; `nil` when a part isn't a valid account ID or name.
    public init?(accountID: String, namespace: String = ArtifactsRemote.siteNamespace, repo: String) {
        guard Self.isAccountID(accountID), Self.isName(namespace), Self.isName(repo) else { return nil }
        self.accountID = accountID
        self.namespace = namespace
        self.repo = repo
    }

    /// Parses a git remote URL; `nil` for anything that isn't an Artifacts remote.
    public init?(remoteURL raw: String) {
        guard let url = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines)),
              url.scheme?.lowercased() == "https", url.port == nil || url.port == 443,
              let accountID = Self.accountID(host: url.host ?? "")
        else { return nil }
        let path = url.path.split(separator: "/", omittingEmptySubsequences: true).map(String.init)
        guard path.count == 3, path[0] == "git" else { return nil }
        let repo = path[2].hasSuffix(".git") ? String(path[2].dropLast(4)) : path[2]
        self.init(accountID: accountID, namespace: path[1], repo: repo)
    }

    /// The https URL git uses for this repository.
    public var remoteURL: String {
        "https://\(accountID)\(Self.hostSuffix)/git/\(namespace)/\(repo).git"
    }

    /// The account ID in an Artifacts host name, or `nil` for any other host.
    static func accountID(host: String) -> String? {
        let host = host.lowercased()
        guard host.hasSuffix(hostSuffix) else { return nil }
        let accountID = String(host.dropLast(hostSuffix.count))
        return isAccountID(accountID) ? accountID : nil
    }

    /// True when an http(s) `raw` points at Cloudflare Artifacts at all, in whatever shape. Wider
    /// than `init(remoteURL:)` on purpose: it decides which hosts never get another host's token.
    static func isArtifactsHost(ofRemoteURL raw: String) -> Bool {
        let domain = String(hostSuffix.dropFirst())
        guard var host = URLComponents(string: raw.trimmingCharacters(in: .whitespacesAndNewlines))?.host?.lowercased() else {
            // Foundation can't read it but git might, so the safe answer is the wide one.
            return raw.lowercased().contains(domain)
        }
        if host.hasSuffix(".") { host.removeLast() }
        return host == domain || host.hasSuffix(hostSuffix)
    }

    private static func isAccountID(_ value: String) -> Bool {
        value.utf8.count == 32 && value.utf8.allSatisfy { (48...57).contains($0) || (97...102).contains($0) }
    }

    /// Cloudflare's rule for namespace and repository names: a letter or digit, then letters,
    /// digits, `.`, `_` or `-`.
    private static func isName(_ value: String) -> Bool {
        func isAlphanumeric(_ byte: UInt8) -> Bool {
            (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte)
        }
        guard let first = value.utf8.first, isAlphanumeric(first), value.utf8.count <= 256 else { return false }
        return value.utf8.allSatisfy { isAlphanumeric($0) || $0 == 46 || $0 == 95 || $0 == 45 }
    }
}
