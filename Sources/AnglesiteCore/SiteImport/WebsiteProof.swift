import Foundation
#if canImport(FoundationNetworking)
import FoundationNetworking
#endif

/// The old website that a site was copied from, page by page (#1615). Everyone can open the pages of a website,
/// so a copy says nothing about who owns it.
public struct CopiedWebsite: Sendable, Codable, Equatable {
    /// The address of its home page.
    public var address: URL
    /// What the owner can put into the title of that page. See ``WebsiteProof``.
    public var code: String
    /// When the owner showed that the website is theirs. `nil` until then.
    public var provenAt: Date?

    public init(address: URL, code: String = WebsiteProof.newCode(), provenAt: Date? = nil) {
        self.address = address
        self.code = code
        self.provenAt = provenAt
    }

    /// The domain as the owner knows it, without `www.`.
    public var name: String {
        let host = address.host?.lowercased() ?? address.absoluteString
        return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
    }
}

/// Finds out whether a copied website belongs to the person who copied it (#1615). Without that, the copy can be
/// edited but not published, because it would put another person's texts and pictures on the internet.
///
/// Either of these is enough:
/// - the domain of the website is active in the owner's Cloudflare account, which needs the sign-in at the
///   company where the domain is registered;
/// - a code is in the head of the old home page: in its title, or in another `meta` element. Only a person who
///   can change the website can put it there. A visitor can write a comment or a post into the page itself, so
///   the rest of the page doesn't count.
public struct WebsiteProof: Sendable {
    public enum Answer: Sendable, Equatable {
        case proven
        /// The home page opens, and it doesn't have the code.
        case codeMissing
        /// The home page can't be read. The text is technical.
        case noAnswer(String)
    }

    /// Whether the domain is active in the Cloudflare account of the owner.
    public typealias DomainCheck = @Sendable (_ domain: String) async throws -> Bool

    private let ownsDomain: DomainCheck
    private let transport: OldWebsite.Transport
    private let logCenter: LogCenter

    /// - Parameters:
    ///   - ownsDomain: Looks in the owner's Cloudflare account.
    ///   - transport: Opens the old home page. ``PageFinder/safeTransport`` when it is `nil`.
    ///   - logCenter: Where the reason for a failure goes.
    public init(ownsDomain: @escaping DomainCheck, transport: OldWebsite.Transport? = nil, logCenter: LogCenter = .shared) {
        self.ownsDomain = ownsDomain
        self.transport = transport ?? PageFinder.safeTransport
        self.logCenter = logCenter
    }

    /// Looks in the Cloudflare account that the app is signed in to, when there is a sign-in.
    public static func inCloudflare(
        tokenSource: @escaping CloudflareDeployTarget.TokenSource, reader: any CloudflareReading = HTTPCloudflareClient()
    ) -> WebsiteProof {
        WebsiteProof(ownsDomain: { domain in
            guard let token = try await tokenSource(), !token.isEmpty else { return false }
            return try await reader.resolveZoneID(domain: domain, apiToken: token) != nil
        })
    }

    /// Looks for a proof in the two places.
    public func check(_ website: CopiedWebsite) async -> Answer {
        do {
            for domain in Self.domains(of: website.address) where try await ownsDomain(domain) { return .proven }
        } catch {
            // The code is enough without Cloudflare.
            await logCenter.append(source: "import", level: .warn, text: "couldn't look for the domain in Cloudflare: \(error)")
        }
        do {
            let (data, answer) = try await transport(OldWebsite.request(website.address), 5 * 1024 * 1024)
            guard let page = answer.url, OldWebsite(url: website.address, host: .other).contains(page.absoluteString) else {
                return .noAnswer("The page is at another address now: \(answer.url?.absoluteString ?? "")")
            }
            try PageFinder.check(data, answer)
            return Self.hasCode(website.code, in: WebText.html(data, response: answer)) ? .proven : .codeMissing
        } catch {
            return .noAnswer("\(error)")
        }
    }

    /// The domain of an address, and each domain that it is a part of. Cloudflare keeps the settings of
    /// `blog.example.com` with those of `example.com`.
    static func domains(of address: URL) -> [String] {
        let parts = (address.host?.lowercased() ?? "").split(separator: ".")
        return parts.count < 2 ? [] : (0...(parts.count - 2)).map { parts[$0...].joined(separator: ".") }
    }

    /// Whether `code` is in the title or in a `meta` element of the head of a page.
    static func hasCode(_ code: String, in html: String) -> Bool {
        // The head ends at the first element that can't be in it, also when no tag says so. What comes after
        // it can be from a visitor: a picture, for example, can have a `title` element of its own.
        let (void, hidden): (Set, Set) = (["html", "head", "base", "link", "!doctype", "?xml"], ["script", "style", "noscript", "template"])
        var (place, end): (Substring, String?) = ("", nil)
        for part in html.split(separator: "<") {
            if let close = end {
                // In a comment, in a script, in the title, or in a `meta` element with "<" in its text.
                let isEnd = close.hasPrefix("/") ? part.lowercased().hasPrefix(close) : part.contains(close)
                if !isEnd || close == ">" { place += part }
                guard isEnd else { continue }
            } else {
                let name = part.prefix { !$0.isWhitespace && $0 != ">" }.lowercased()
                place = part
                switch name {
                case _ where name.hasPrefix("!--"): end = "-->"
                case "title": end = "/title"
                case "meta": end = ">"
                case _ where hidden.contains(name): end = "/" + name
                case "/head": return false
                case _ where void.contains(name) || name.isEmpty || name.hasPrefix("/"): continue
                default: return false
                }
                // A comment and a `meta` element can end in the same part.
                guard let close = end, !close.hasPrefix("/"), part.contains(close) else { continue }
            }
            end = nil
            // What comes after the element isn't a part of it.
            if place.prefix(4).lowercased() == "meta" { place = place.prefix(through: place.lastIndex(of: ">") ?? place.startIndex) }
            else if place.prefix(5).lowercased() != "title" { continue }
            if place.localizedCaseInsensitiveContains(code) { return true }
        }
        return false
    }

    /// A new code, without the letters and digits that look alike.
    public static func newCode() -> String {
        "anglesite-" + String((0..<10).map { _ in "abcdefghjkmnpqrstuvwxyz23456789".randomElement() ?? "a" })
    }

    // MARK: The site

    /// The website that the site with this `Config/` was copied from, when nobody showed yet who owns it.
    ///
    /// - Parameter configDirectory: The site's `Config/`. This reads a small file.
    public static func missing(configDirectory: URL) -> CopiedWebsite? {
        guard let copied = (try? SiteConfigStore.read(from: configDirectory))?.copiedWebsite, copied.provenAt == nil else { return nil }
        return copied
    }

    /// The line of `.site-config` with the address of the old website. It stays with the site's own files, so an
    /// export that somebody imports again is still a copy.
    static let configKey = "COPIED_FROM"

    /// Says in the site's settings and files that the site is a copy.
    public static func mark(_ website: CopiedWebsite, sourceDirectory: URL, configDirectory: URL) throws {
        try SiteConfigStore.update(in: configDirectory) { $0.copiedWebsite = website }
        let file = sourceDirectory.appendingPathComponent(WebsiteAnalyticsAsset.configRelativePath)
        let text = (try? String(contentsOf: file, encoding: .utf8)) ?? ""
        try SiteConfigFile.upsert([(configKey, website.address.absoluteString)], into: text).write(to: file, atomically: true, encoding: .utf8)
    }

    /// Gives the settings of a site that was made from a folder the mark that the folder has. The proof isn't in
    /// the folder, so the question comes again.
    static func takeMark(from sourceDirectory: URL, configDirectory: URL) throws {
        let file = sourceDirectory.appendingPathComponent(WebsiteAnalyticsAsset.configRelativePath)
        guard let text = try? String(contentsOf: file, encoding: .utf8),
              let address = SiteConfigFile.value(forKey: configKey, in: text).flatMap({ URL(webAddress: $0) }) else { return }
        try SiteConfigStore.update(in: configDirectory) { settings in
            if settings.copiedWebsite == nil { settings.copiedWebsite = CopiedWebsite(address: address) }
        }
    }

    /// Why a site can't be published yet, or `nil` when it can. It is asked where every publish and every shared
    /// draft begins.
    static func refusalOfPublish(configDirectory: URL) -> String? {
        do {
            guard let copied = try SiteConfigStore.read(from: configDirectory).copiedWebsite, copied.provenAt == nil else { return nil }
        } catch {
            return "Anglesite couldn't read the settings of this site. Close the site, open it again, then publish again."
        }
        return "This site is a copy of another website. Choose Publish Site in Anglesite to show that the website is yours."
    }

    /// Saves that the website is the owner's.
    public static func record(configDirectory: URL, now: Date = Date()) async throws {
        try await SiteConfigStore(configDirectory: configDirectory).update { @Sendable in $0.copiedWebsite?.provenAt = now }
    }
}
