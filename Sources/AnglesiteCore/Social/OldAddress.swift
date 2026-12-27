import Foundation

/// The host of an old server, on the owner's own domain, that shows the kept posts at the addresses
/// they always had (#2693): an entry of `Config/old-addresses.json`.
public struct OldAddress: Codable, Sendable, Equatable {
    /// Why the last publish left the host as it was. The next one tries again.
    public enum Problem: String, Codable, Sendable, Error {
        /// The move of the followers still needs the old server at this host.
        case moveNeedsOldServer
        /// No domain on the owner's Cloudflare account holds the host.
        case notOnCloudflare
        /// The host shows another project of the account.
        case usedByAnotherProject
        /// The host is the site's own address.
        case isSiteAddress
        /// Something else went wrong. The publish log has it.
        case notPublished
    }

    public let host: String
    /// The name of the Worker with the files, once one is chosen. It has no code.
    var worker: String?
    /// What the last publish sent, so that the next one can skip the same files.
    var fingerprint: String?
    /// Whether the host shows the posts.
    public internal(set) var isOnline = false
    /// The DNS records that the host had before, such as `A 203.0.113.5`.
    public internal(set) var replacedRecords: [String] = []
    public internal(set) var problem: Problem?

    init(host: String) { self.host = host }
}

/// `Config/old-addresses.json`. An entry is there because the owner asked for it.
struct OldAddressStore: Sendable {
    private let file: CodableFileStore<[OldAddress]>

    init(configDirectory: URL) {
        file = .json(fileURL: configDirectory.appendingPathComponent("old-addresses.json"))
    }

    func load() -> [OldAddress] { (try? file.load()) ?? [] }

    func add(_ host: String) throws {
        let addresses = load()
        guard !addresses.contains(where: { $0.host == host }) else { return }
        try file.save(addresses + [OldAddress(host: host)])
    }

    /// Forgets a host that no publish has changed yet. One that shows the posts stays.
    func cancel(_ host: String) throws {
        try file.save(load().filter { $0.host != host || $0.isOnline })
    }

    /// Forgets a host that the owner gave to something else in Cloudflare.
    func remove(_ host: String) throws {
        try file.save(load().filter { $0.host != host })
    }

    /// Replaces the entry for the same host. One that the owner took back meanwhile stays away, unless
    /// the host shows the posts by now: the app must not lose track of that.
    /// - Returns: Whether the entry is there.
    @discardableResult
    func update(_ address: OldAddress) throws -> Bool {
        var addresses = load()
        if let index = addresses.firstIndex(where: { $0.host == address.host }) {
            addresses[index] = address
        } else if address.isOnline {
            addresses.append(address)
        } else {
            return false
        }
        try file.save(addresses)
        return true
    }
}

/// The files that only the old host has, beside the pages: which old address opens which page, and
/// who the old account is now.
///
/// The host has files and no server, so nothing there answers other servers with `410 Gone`, which
/// they would take as an order to delete their copies of the posts.
struct OldAddressFiles {
    let account: OldPostsRecord
    /// The site's home page.
    let home: URL
    /// The site's own Fediverse account, when it has one.
    let newAccount: (handle: String, actor: URL)?

    /// The files by path. `account` is `nil` when the owner took its posts off the site: the host
    /// then has only a page that says so.
    static func texts(host: String, account: OldPostsRecord?, home: URL, newAccount: (handle: String, actor: URL)?) throws -> [String: String] {
        guard let account else {
            return ["404.html": notFound(home: home, list: false), "_headers": headers(canonical: nil)]
        }
        let files = OldAddressFiles(account: account, home: home, newAccount: newAccount)
        var texts = [
            "404.html": notFound(home: home, list: true),
            "_headers": headers(canonical: "https://\(host)/@\(account.username)/:id"),
            "_redirects": files.redirects,
        ]
        texts[".well-known/webfinger"] = try files.webfinger()
        return texts
    }

    /// Cloudflare takes the first rule that fits. `200` shows the page and keeps the address.
    private var redirects: String {
        let profile = "/@\(account.username)"
        // Some apps write the `@` of an address like this.
        let encoded = "/%40\(account.username)"
        var rules = [
            "\(profile) / 200", "\(encoded) / 200",
            "\(profile)/ \(profile) 301", "\(profile)/with_replies \(profile) 301", "\(profile)/media \(profile) 301",
        ]
        for path in account.postPaths ?? ["/users/\(account.username)/statuses/"] {
            if path.hasSuffix("/statuses/") { rules.append("\(path.dropLast("/statuses/".count)) \(profile) 301") }
            rules.append("\(path):id \(profile)/:id 301")
        }
        rules += [
            "\(profile)/:id /posts/:id 200", "\(encoded)/:id /posts/:id 200",
            // The links on a page are relative, so its address can't end with a slash.
            "\(profile)/:id/ \(profile)/:id 301", "\(encoded)/:id/ \(profile)/:id 301",
        ]
        return rules.joined(separator: "\n") + "\n"
    }

    /// The answer for the old handle. A file gives the same one for every name on the host, and
    /// the host has only this account's posts.
    private func webfinger() throws -> String? {
        guard let newAccount else { return nil }
        let answer: [String: Any] = [
            "subject": "acct:\(newAccount.handle)",
            "links": [["rel": "self", "type": "application/activity+json", "href": newAccount.actor.absoluteString]],
        ]
        return String(decoding: try JSONSerialization.data(withJSONObject: answer, options: [.sortedKeys, .withoutEscapingSlashes]), as: UTF8.self)
    }

    private static func headers(canonical: String?) -> String {
        var text = """
            /*
              Content-Security-Policy: default-src 'none'; img-src 'self'; media-src 'self'; style-src 'self'; base-uri 'none'; form-action 'none'; frame-ancestors 'none'
              Referrer-Policy: strict-origin-when-cross-origin
              X-Content-Type-Options: nosniff
            /.well-known/webfinger
              Access-Control-Allow-Origin: *
              Content-Type: application/jrd+json

            """
        if let canonical { text += "/posts/:id\n  Link: <\(canonical)>; rel=\"canonical\"\n" }
        return text
    }

    private static func notFound(home: URL, list: Bool) -> String {
        """
        <!DOCTYPE html>
        <html lang="en">
        <head>
        <meta charset="utf-8">
        <meta name="viewport" content="width=device-width, initial-scale=1">
        <title>Page not found</title>
        \(list ? "<link rel=\"stylesheet\" href=\"/style.css\">" : "<meta name=\"color-scheme\" content=\"light dark\">")
        </head>
        <body>
        <main>
        <h1>This page isn't here</h1>
        <nav aria-label="Pages">\(list ? "<a href=\"/\">All old posts</a> " : "")<a href="\(OldPostHTML.escape(home.absoluteString))">Home</a></nav>
        </main>
        </body>
        </html>

        """
    }
}
