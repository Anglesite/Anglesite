import Foundation

/// What "Show the Page" asks the opened page to find and mark (#2306): the kind of value and the
/// scan's masked excerpt. The scan never gives the app the value itself, so the page searches its
/// own text (`window.anglesite._revealFinding` in `JS/wysiwyg-engine/src/host/reveal-finding.ts`)
/// and keeps the match whose mask equals ``excerpt``. Only the block that holds it comes back.
public struct FindingReveal: Equatable, Sendable {
    /// The kinds the page can search for: values that appear as page text. A secret is usually in
    /// a script, not text, so it has no kind here.
    public enum Kind: String, Sendable {
        case email, phone, ssn
    }

    public let kind: Kind
    public let excerpt: String

    public init(kind: Kind, excerpt: String) {
        self.kind = kind
        self.excerpt = excerpt
    }

    /// The reveal for a blocker, or `nil` when its category isn't page text or the scan reported
    /// no location.
    public init?(category: PreDeployCheck.ScanFailure.Category, location: PreDeployCheck.Location?) {
        guard let location else { return nil }
        switch category {
        case .piiEmail: kind = .email
        case .piiPhone: kind = .phone
        case .piiSSN: kind = .ssn
        default: return nil
        }
        excerpt = location.excerpt
    }

    /// The JavaScript the app evaluates in the page. It returns a JSON string (or `"null"` when
    /// the page bridge isn't there), decoded with ``Result/decode(_:)``. Both arguments are
    /// JSON-encoded, so an excerpt can't break out of the string literal.
    public var script: String {
        "JSON.stringify(window.anglesite?._revealFinding?.(\(Self.jsonString(kind.rawValue)), \(Self.jsonString(excerpt))) ?? null)"
    }

    /// What the page reported. Never the value: only whether it found a match, whether the match's
    /// mask equals the excerpt, and the block that holds it.
    public struct Result: Equatable, Sendable, Decodable {
        public let found: Bool
        public let exact: Bool
        public let blockId: String?

        public init(found: Bool, exact: Bool, blockId: String?) {
            self.found = found
            self.exact = exact
            self.blockId = blockId
        }

        /// Decodes the string ``FindingReveal/script`` evaluates to. `nil` for `"null"` (no page
        /// bridge) or anything malformed.
        public static func decode(_ json: String) -> Result? {
            guard let data = json.data(using: .utf8) else { return nil }
            return try? JSONDecoder().decode(Result.self, from: data)
        }
    }

    private static func jsonString(_ value: String) -> String {
        // A top-level JSON string is valid input for JSONEncoder on every supported platform.
        guard let data = try? JSONEncoder().encode(value), let encoded = String(data: data, encoding: .utf8) else {
            return "\"\""
        }
        return encoded
    }
}

/// A "Show the Page" request from the blocked-publish sheet: the page address, and what to mark
/// on it when the finding is page text (#2306).
public struct BlockedFindingTarget: Equatable, Sendable {
    public let page: String
    public let reveal: FindingReveal?

    public init(page: String, reveal: FindingReveal?) {
        self.page = page
        self.reveal = reveal
    }
}

extension BlockedFindingDestination {
    /// Whether the preview's `path` is the page at `address`, ignoring a trailing slash
    /// (`/contact` and `/contact/` are the same page).
    public static func isSamePage(path: String, address: String) -> Bool {
        func normalized(_ value: String) -> String {
            var trimmed = value
            while trimmed.count > 1, trimmed.hasSuffix("/") { trimmed.removeLast() }
            return trimmed.isEmpty ? "/" : trimmed
        }
        return normalized(path) == normalized(address)
    }
}
