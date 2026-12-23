import Foundation

/// What a link to a page would look like if pasted into Mastodon, Bluesky, Slack, iMessage, or
/// LinkedIn — the fields the networks' cards are made of (title, description, domain, optional
/// image and site name). ``layout(for:pictureSize:)`` says which of them one network shows, and
/// how. A pure, `Sendable` value so `PageInspectorView`'s "Shared as" section
/// stays a thin renderer over it: `CLAUDE.md` ▸ Build records that hosted app-target logic
/// needing CI coverage belongs in a testable `AnglesiteCore` type (the `DeployModel`/
/// `TokenOnboarding` precedent).
public struct SharePreviewCard: Sendable, Equatable {
    /// `LinkMetadata.title`, unaltered — nil means the page truly has none, which the "Shared
    /// as" section renders as an explicit placeholder rather than inventing text.
    public var title: String?
    public var description: String?
    /// Absolute http(s) only — a page with no usable `og:image` gets no card image, never
    /// substitute artwork (matches `LinkMetadataParser`'s documented "no `<img>` guessing" rule).
    public var imageURL: URL?
    /// `LinkMetadata.siteName`, unaltered. Mastodon shows it in place of the domain.
    public var siteName: String?
    /// The page URL's host, with its port when it has one (the dev-server preview URL always
    /// does) — the domain an owner would actually recognize this card by.
    public var domain: String

    public init(title: String?, description: String?, imageURL: URL?, siteName: String? = nil, domain: String) {
        self.title = title
        self.description = description
        self.imageURL = imageURL
        self.siteName = siteName
        self.domain = domain
    }

    /// Builds the card a viewer would see if `pageURL` were shared, from metadata scraped off
    /// that page. `imageURL` reuses `LinkMetadataFetcher.resolvedImageURL` — the same
    /// relative-resolution and http(s)-only gate a live fetch already applies — rather than
    /// re-implementing it: a value already resolved by the fetcher round-trips unchanged, and a
    /// relative value handed in directly (as in tests, which construct `LinkMetadata` without
    /// fetching) resolves against `pageURL` the same way.
    ///
    /// - Parameters:
    ///   - metadata: Scraped page metadata, typically from ``LinkMetadataFetcher/fetch(url:)``.
    ///   - pageURL: The page's own URL — resolves a relative `imageURL` and derives ``domain``.
    /// - Returns: The card, with every field left `nil` (or, for ``domain``, derived from
    ///   `pageURL` alone) rather than substituted when `metadata` doesn't carry it.
    public static func make(from metadata: LinkMetadata, pageURL: URL) -> SharePreviewCard {
        let resolvedImage = LinkMetadataFetcher.resolvedImageURL(metadata.imageURL, relativeTo: pageURL)
        return SharePreviewCard(
            title: metadata.title,
            description: metadata.description,
            imageURL: resolvedImage.flatMap { previewedImageURL($0, metadata: metadata, pageURL: pageURL) },
            siteName: metadata.siteName,
            domain: displayDomain(for: pageURL)
        )
    }

    /// `image`, moved to the server that `pageURL` came from when the page says it is the site's
    /// own. The template writes `og:image` with the published site's address, where a picture
    /// that was only just added doesn't exist yet; the preview server has it at the same path.
    static func previewedImageURL(_ image: String, metadata: LinkMetadata, pageURL: URL) -> URL? {
        guard let imageURL = URL(string: image), var parts = URLComponents(url: imageURL, resolvingAgainstBaseURL: false)
        else { return nil }
        guard let address = metadata.pageAddress.flatMap({ URL(string: $0) }),
              address.host != nil, address.scheme?.lowercased() == imageURL.scheme?.lowercased(),
              address.host?.lowercased() == imageURL.host?.lowercased(), address.port == imageURL.port
        else { return imageURL }
        parts.scheme = pageURL.scheme
        parts.host = pageURL.host
        parts.port = pageURL.port
        return parts.url ?? imageURL
    }

    static func displayDomain(for pageURL: URL) -> String {
        guard let host = pageURL.host else { return pageURL.absoluteString }
        guard let port = pageURL.port else { return host }
        return "\(host):\(port)"
    }
}
