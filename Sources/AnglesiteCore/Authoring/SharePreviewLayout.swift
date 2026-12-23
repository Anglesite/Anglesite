import Foundation

/// A place whose link card the page inspector's "Shared as" section can imitate (#1995).
///
/// Only places whose rules can be checked are here, because a wrong preview teaches the owner
/// something false: Mastodon and Bluesky publish the code that draws their cards, and Apple
/// documents Messages'. Slack and LinkedIn publish no such rules, so ``general`` stands for them.
public enum SharePreviewNetwork: String, CaseIterable, Sendable {
    /// Every field of the card, in no one network's style.
    case general
    /// Mastodon's web app: `features/status/components/card.tsx`, read December 2026.
    case mastodon
    /// Bluesky's app: `components/Post/Embed/ExternalEmbed/index.tsx`, read December 2026.
    case bluesky
    /// Messages on Apple platforms: Technical Note TN3156, read December 2026.
    case messages
}

/// How one network arranges a ``SharePreviewCard``: which of its texts it shows, in which order,
/// cut to how many lines, and what it does with the picture. The inspector draws exactly this.
public struct SharePreviewLayout: Sendable, Equatable {
    /// A picture's size in pixels.
    public struct PictureSize: Sendable, Equatable {
        /// Pixels across.
        public var width: Int
        /// Pixels down.
        public var height: Int

        /// Creates a size from its two sides.
        public init(width: Int, height: Int) {
            self.width = width
            self.height = height
        }
    }

    /// What stands above or beside the text.
    public enum Picture: Sendable, Equatable {
        /// The page's picture across the whole card, cropped to `aspectRatio` (width over
        /// height), or in its own shape when that is `nil`.
        case banner(aspectRatio: Double?)
        /// The page's picture, cropped to a small square beside the text.
        case thumbnail
        /// A small symbol beside the text, because the page has no usable picture.
        case icon
        /// Text only.
        case none
    }

    /// One line of text on the card.
    public struct Line: Sendable, Equatable {
        /// Which of the card's texts this is, so the view can style it.
        public enum Role: Sendable, Equatable {
            /// The page's title.
            case title
            /// The page's description.
            case description
            /// The site's name or domain.
            case site
        }

        /// Which of the card's texts this is.
        public var role: Role
        /// The text, or `nil` when the page has none; the view then says so.
        public var text: String?
        /// How many lines the network shows before it cuts the text off.
        public var lineLimit: Int

        /// Creates a line.
        public init(_ role: Role, _ text: String?, lineLimit: Int) {
            self.role = role
            self.text = text
            self.lineLimit = lineLimit
        }
    }

    /// What stands above or beside the text.
    public var picture: Picture
    /// The texts, top to bottom.
    public var lines: [Line]

    /// Creates a layout.
    public init(picture: Picture, lines: [Line]) {
        self.picture = picture
        self.lines = lines
    }
}

extension SharePreviewCard {
    /// The width-to-height ratio of a large link card: 1200 × 630 pixels.
    public static let largeCardRatio = 1200.0 / 630.0
    /// Below this width Messages may ignore a picture or show it as an icon (TN3156).
    static let messagesMinimumPictureWidth = 150

    /// This card as `network` arranges it.
    ///
    /// - Parameters:
    ///   - network: Whose rules to follow.
    ///   - pictureSize: The size of the picture at ``imageURL``, once it has loaded. Until then,
    ///     or when it can't be read, a page with a picture is taken to have a large one.
    /// - Returns: The arrangement for the inspector to draw.
    public func layout(
        for network: SharePreviewNetwork,
        pictureSize: SharePreviewLayout.PictureSize? = nil
    ) -> SharePreviewLayout {
        let hasPicture = imageURL != nil
        switch network {
        case .general:
            return SharePreviewLayout(
                picture: hasPicture ? .banner(aspectRatio: Self.largeCardRatio) : .none,
                lines: [
                    .init(.title, title, lineLimit: 3),
                    .init(.description, description, lineLimit: 3),
                    .init(.site, domain, lineLimit: 1),
                ])
        case .mastodon:
            // A picture wider than it is high goes across the card; any other is a square beside
            // the text, where the title also gets one line and not two.
            let isWide = hasPicture && pictureSize.map { $0.width > $0.height } ?? true
            return SharePreviewLayout(
                picture: !hasPicture ? .icon : isWide ? .banner(aspectRatio: 1.91) : .thumbnail,
                lines: [
                    .init(.site, siteName ?? domain, lineLimit: 1),
                    .init(.title, title, lineLimit: isWide ? 2 : 1),
                    .init(.description, description, lineLimit: 1),
                ])
        case .bluesky:
            return SharePreviewLayout(
                picture: hasPicture ? .banner(aspectRatio: Self.largeCardRatio) : .none,
                lines: [
                    .init(.title, title, lineLimit: 3),
                    .init(.description, description, lineLimit: hasPicture ? 2 : 4),
                    .init(.site, domain, lineLimit: 1),
                ])
        case .messages:
            // No description: Messages shows one only for a post on a social network service.
            let isUsable = hasPicture && pictureSize.map { $0.width >= Self.messagesMinimumPictureWidth } ?? true
            return SharePreviewLayout(
                picture: isUsable ? .banner(aspectRatio: nil) : .icon,
                lines: [
                    .init(.title, title, lineLimit: 3),
                    .init(.site, domain, lineLimit: 1),
                ])
        }
    }
}
