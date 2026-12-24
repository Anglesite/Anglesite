import Foundation

/// The public address a site's `.site-config` records, corrected for a custom domain that has
/// been confirmed since (#2602).
///
/// A site first published on `workers.dev` has that address in `SITE_URL`. Once its own domain is
/// attached, the domain is the site's address: canonical links, feeds, the sitemap and the Worker's
/// own `SITE_URL` must all use it. Every reader goes through ``published(in:)``, so a site whose
/// file still has the old value is right at its next publish, not the one after.
public enum SiteAddress {
    /// The site's custom domain, once Cloudflare has confirmed it is attached to the site's
    /// Worker: `DOMAIN` when `CF_DOMAIN_ATTACHED` matches it (#1077), else `nil`. A domain the
    /// owner chose but that isn't live yet is never trusted (#1085).
    public static func confirmedDomain(in config: String) -> String? {
        guard let domain = value("DOMAIN", in: config),
              value("CF_DOMAIN_ATTACHED", in: config) == domain else { return nil }
        return domain
    }

    /// The address on a domain that is still attached while the owner changes to another one: the
    /// recorded `SITE_URL`, when it is on the domain `CF_DOMAIN_ATTACHED` names and `DOMAIN` is
    /// already a different one that isn't confirmed. The old domain keeps serving the site until
    /// then, so a publish must not move the site's address back to workers.dev in between.
    static func addressDuringDomainChange(in config: String) -> String? {
        guard value("DOMAIN", in: config) != nil, confirmedDomain(in: config) == nil,
              let attached = value("CF_DOMAIN_ATTACHED", in: config),
              let recorded = value("SITE_URL", in: config), isAddress(recorded, on: attached) else { return nil }
        return recorded
    }

    /// The address the site is published at, or `nil` before its first publish: the confirmed
    /// custom domain when there is one, else the recorded `SITE_URL`.
    ///
    /// A `SITE_URL` already on the confirmed domain, or on its `www.` host, is returned as it is,
    /// so an owner who wrote `https://www.example.com` by hand keeps it.
    public static func published(in config: String) -> String? {
        let recorded = value("SITE_URL", in: config)
        guard let domain = confirmedDomain(in: config) else { return recorded }
        if let recorded, isAddress(recorded, on: domain) { return recorded }
        return "https://\(domain)"
    }

    /// The address of the published site's home page, letter by letter as the site itself writes it:
    /// with the final slash and in lower case (#2667). It is the address to give to other services,
    /// because some compare it as text. `nil` before the first publish.
    public static func homePage(in config: String) -> String? {
        guard let published = published(in: config), published != scaffoldPlaceholder,
              var parts = URLComponents(string: published),
              let scheme = parts.scheme?.lowercased(), scheme == "https" || scheme == "http",
              let host = parts.host?.lowercased(), !host.isEmpty else { return nil }
        parts.scheme = scheme
        parts.host = host
        parts.query = nil
        parts.fragment = nil
        if !parts.path.hasSuffix("/") { parts.path += "/" }
        return parts.string
    }

    /// The `SITE_URL` that a new site has until its first publish.
    private static let scaffoldPlaceholder = "https://example.com"

    /// The address on the site's own domain, or `nil` while the site has only its workers.dev
    /// address: ``published(in:)`` once the domain is confirmed, and the old domain's address while
    /// the owner changes to another one.
    static func onOwnDomain(in config: String) -> String? {
        confirmedDomain(in: config) == nil ? addressDuringDomainChange(in: config) : published(in: config)
    }

    /// The path of a page's URL: the part that stays the same when the site's address changes. The
    /// logs of what a site already sent compare pages by it (#2680).
    static func pagePath(_ page: URL) -> String {
        URLComponents(url: page, resolvingAgainstBaseURL: true)?.percentEncodedPath ?? page.path
    }

    /// The same page on the site's address `base`.
    static func page(_ page: URL, on base: URL) -> URL {
        URL(string: pagePath(page), relativeTo: base)?.absoluteURL ?? page
    }

    /// Whether `address` is on `domain` or its `www.` host.
    private static func isAddress(_ address: String, on domain: String) -> Bool {
        let domain = domain.lowercased()
        guard let host = URL(string: address)?.host?.lowercased() else { return false }
        return host == domain || host == "www.\(domain)"
    }

    private static func value(_ key: String, in config: String) -> String? {
        let value = WebsiteAnalyticsAsset.configValue(key, in: config)?
            .trimmingCharacters(in: .whitespacesAndNewlines)
        return value?.isEmpty == false ? value : nil
    }
}
