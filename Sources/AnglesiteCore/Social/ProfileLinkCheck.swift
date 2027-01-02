import Foundation

/// The links on the site's Fediverse profile, and what each still needs before Mastodon can mark it
/// as verified (#2695).
///
/// Mastodon marks a link when the page that it leads to has a `rel="me"` link back to the profile's
/// address, compared as text. If no link matches, it asks for the *first* one on the page, and
/// accepts it when the answer redirects to exactly the profile's address
/// ([`VerifyLinkService`](https://github.com/mastodon/mastodon/blob/main/app/services/verify_link_service.rb)).
/// Gravatar takes the final slash off the address that the owner enters, so it can match only in the
/// second way, through the site's other address (`www.`).
public enum ProfileLinkCheck {
    /// What to tell the owner about one link.
    public enum Advice: Equatable, Sendable {
        /// Nothing: Anglesite knows of no obstacle at that service.
        case nothing
        /// A Gravatar page, while the site's other address is being asked.
        case gravatarChecking
        /// A Gravatar page that can match: the owner enters `address`, which leads to `homePage`.
        case gravatarSteps(address: String, homePage: String)
        /// A Gravatar page that could match if `host` redirected to `homePage`.
        case gravatarNeedsRedirect(host: String, homePage: String)
        /// A Gravatar page, and `host` couldn't be asked.
        case gravatarUnknown(host: String)
        /// A Gravatar page of a site that has no other address, such as one on `workers.dev`.
        case gravatarCannotMatch
        /// A Keybase page. Its proof of a site holds only the domain, and its first link isn't the site.
        case keybaseCannotMatch
    }

    /// One link of the profile.
    public struct Row: Identifiable, Equatable, Sendable {
        /// The link's place in the profile. Two links can have one name.
        public let id: Int
        public let name: String
        public let value: String
        public let advice: Advice
    }

    /// The links in the site's `anglesite.json` that are web addresses. The template's
    /// `src/lib/profile-links.ts` puts the same ones on the home page.
    public static func links(sourceDirectory: URL) -> [DomainConfig.Fediverse.Link] {
        let config = try? DomainConfigStore(sourceDirectory: sourceDirectory).load()
        return (config?.fediverse?.links ?? []).filter { host(of: $0.value) != nil }
    }

    /// Whether the site's layout puts the links on the home page, as the template's does. Without the
    /// template's line the layout is the owner's own in this respect.
    public static func homePageHasLinks(sourceDirectory: URL) -> Bool {
        let layout = sourceDirectory.appendingPathComponent("src/layouts/BaseLayout.astro")
        return (try? String(contentsOf: layout, encoding: .utf8))?.contains("relMeLinks(") == true
    }

    /// The rows for `links`.
    /// - Parameters:
    ///   - links: The site's profile links (``links(sourceDirectory:)``).
    ///   - homePage: ``SiteAddress/homePage(in:)``. Before the first publish there is nothing for
    ///     another service to check, so there is no advice.
    ///   - answer: Where ``addressToAsk(links:homePage:)`` leads, or `nil` while it is asked.
    public static func rows(
        links: [DomainConfig.Fediverse.Link], homePage: String?, answer: RedirectAnswer?
    ) -> [Row] {
        links.enumerated().map { index, link in
            Row(id: index, name: link.name, value: link.value.trimmingCharacters(in: .whitespacesAndNewlines),
                advice: homePage.map { advice(for: link, homePage: $0, answer: answer) } ?? .nothing)
        }
    }

    /// The address to ask before the rows are final, or `nil` when no link depends on one.
    public static func addressToAsk(links: [DomainConfig.Fediverse.Link], homePage: String?) -> String? {
        guard let homePage, links.contains(where: isGravatar) else { return nil }
        return otherAddress(of: homePage)
    }

    private static func advice(
        for link: DomainConfig.Fediverse.Link, homePage: String, answer: RedirectAnswer?
    ) -> Advice {
        if isOn("keybase.io", link) { return .keybaseCannotMatch }
        guard isGravatar(link) else { return .nothing }
        guard let other = otherAddress(of: homePage), let host = host(of: other) else { return .gravatarCannotMatch }
        switch answer {
        case nil: return .gravatarChecking
        case .unknown: return .gravatarUnknown(host: host)
        // Letter by letter, with the slash, as Mastodon compares it.
        case .leads(to: homePage): return .gravatarSteps(address: other, homePage: homePage)
        case .leads, .staysThere: return .gravatarNeedsRedirect(host: host, homePage: homePage)
        }
    }

    /// The site's other address: with `www.` if `homePage` has none, else without it. `nil` for an
    /// address that has no such partner: one below a folder, or on a provider's own domain.
    static func otherAddress(of homePage: String) -> String? {
        guard var parts = URLComponents(string: homePage), parts.scheme == "https", parts.path == "/",
              parts.port == nil, let host = parts.host, host.contains("."),
              !providerDomains.contains(where: host.hasSuffix) else { return nil }
        parts.host = host.hasPrefix("www.") ? String(host.dropFirst(4)) : "www.\(host)"
        return parts.string
    }

    private static let providerDomains = [".workers.dev", ".pages.dev", ".github.io"]

    private static func isGravatar(_ link: DomainConfig.Fediverse.Link) -> Bool { isOn("gravatar.com", link) }

    private static func isOn(_ domain: String, _ link: DomainConfig.Fediverse.Link) -> Bool {
        host(of: link.value).map { $0 == domain || $0.hasSuffix(".\(domain)") } ?? false
    }

    /// The host of a web address, in lower case; `nil` for anything else.
    private static func host(of value: String) -> String? {
        guard let address = WebAddress(value), address.isWeb, address.username.isEmpty, address.password.isEmpty
        else { return nil }
        return address.host
    }
}
