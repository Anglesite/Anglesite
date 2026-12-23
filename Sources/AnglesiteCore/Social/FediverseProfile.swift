import Foundation

extension DomainConfig {
    /// The text and banner of the site's Fediverse profile (#2671), as `anglesite.json`'s
    /// `fediverse` section. The name, handle and picture have their own settings.
    ///
    /// The Worker serves these through the ``FediverseProfile/variableName`` variable. A site with
    /// no `fediverse` section serves the Worker's own one-line bio, as before.
    public struct Fediverse: Codable, Equatable, Sendable {
        /// One labelled value on the profile, such as `Website` and `https://example.com`.
        public struct Link: Codable, Equatable, Sendable {
            public var name: String
            public var value: String

            public init(name: String, value: String) {
                self.name = name
                self.value = value
            }
        }

        /// The bio, as plain text. A blank line starts a new paragraph.
        public var bio: String?
        /// The banner: a path on the site such as `/fediverse-banner.jpg`, or an `https` address.
        public var banner: String?
        public var links: [Link]?

        public init(bio: String? = nil, banner: String? = nil, links: [Link]? = nil) {
            self.bio = bio
            self.banner = banner
            self.links = links
        }
    }
}

/// Carries ``DomainConfig/Fediverse`` to the composed Worker as one JSON variable (#2671).
///
/// One variable and not three, because a bio has line breaks and quotes that every config format
/// escapes in its own way. Inside JSON they are already plain ASCII escapes.
public enum FediverseProfile {
    /// The Worker variable, read by `worker.ts`'s `resolveApProfile`.
    public static let variableName = "AP_PROFILE"

    /// Cloudflare refuses a variable over 5 KB, and one over the limit would fail the publish.
    static let maximumBytes = 4_800

    /// `profile` as the variable's value, or `nil` when there is nothing to say.
    ///
    /// A profile that doesn't fit loses links from the end, then the bio. Mastodon's own limits
    /// (500 characters and four links) fit unless nearly all of it is emoji.
    public static func variable(for profile: DomainConfig.Fediverse?) -> String? {
        guard let profile else { return nil }
        let bio = trimmed(profile.bio)
        let banner = trimmed(profile.banner)
        var links = (profile.links ?? []).compactMap { link -> [String: String]? in
            guard let name = trimmed(link.name), let value = trimmed(link.value) else { return nil }
            return ["name": name, "value": value]
        }
        var includesBio = true
        while true {
            var fields: [String: Any] = [:]
            if includesBio, let bio { fields["summary"] = bio }
            if let banner { fields["image"] = banner }
            if !links.isEmpty { fields["fields"] = links }
            guard !fields.isEmpty,
                  let data = try? JSONSerialization.data(
                    withJSONObject: fields, options: [.sortedKeys, .withoutEscapingSlashes])
            else { return nil }
            if data.count <= maximumBytes { return String(decoding: data, as: UTF8.self) }
            if links.isEmpty {
                guard includesBio, bio != nil else { return nil }
                includesBio = false
            } else {
                links.removeLast()
            }
        }
    }

    /// The profile declared for the site at `siteDirectory`, ready to publish.
    public static func variable(siteDirectory: URL) -> String? {
        variable(for: (try? DomainConfigStore(sourceDirectory: siteDirectory).load())?.fediverse)
    }

    /// `text` without the ends' white space and without control characters other than line breaks,
    /// which TOML can't hold; `nil` when nothing is left.
    private static func trimmed(_ text: String?) -> String? {
        guard let text else { return nil }
        let kept = text.replacingOccurrences(of: "\r\n", with: "\n").unicodeScalars.filter {
            $0 == "\n" || $0.properties.generalCategory != .control
        }
        let result = String(String.UnicodeScalarView(kept)).trimmingCharacters(in: .whitespacesAndNewlines)
        return result.isEmpty ? nil : result
    }
}
