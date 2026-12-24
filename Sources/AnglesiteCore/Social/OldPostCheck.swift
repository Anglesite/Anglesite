import Foundation

/// Finds the old posts that the check before a publish would stop at (#2693).
///
/// The check reads every page of the site, and one phone number in one old post is enough to stop
/// the owner's whole publish. The owner can't edit an old post, so such a post has to be known, and
/// left out, before it is in the site.
///
/// These are the errors of the template's `scripts/gate-checks.ts` that the text of a post can
/// cause. The check itself stays as it is, and still has the last word.
enum OldPostCheck {
    /// The patterns as they stand in `gate-checks.ts`, with the flag for upper and lower case. A
    /// test finds each of them in that file.
    static let gatePatterns: [(source: String, ignoresCase: Bool)] = [
        // A phone number, and a US social security number.
        (#"\b(?!(?<!tel:)1\d{9}\b)\d{3}[-.]?\d{3}[-.]?\d{4}\b"#, true),
        (#"\b\d{3}-\d{2}-\d{4}\b"#, false),
        // Secrets.
        (#"(?:api[_-]?key|apikey)\s*[:=]\s*["']?[a-zA-Z0-9_-]{20,}"#, true),
        (#"AKIA[0-9A-Z]{16}"#, false),
        (#"-----BEGIN (?:RSA |EC )?PRIVATE KEY-----"#, false),
        // Addresses of an admin page that mustn't be online.
        (#"\/keystatic(?:\/|$)"#, true),
        (#"\/api\/keystatic"#, true),
    ]

    /// An email address that isn't the end of a Fediverse handle. `gate-checks.ts` has code for this.
    private static let email =
        #"(?:(?<![a-zA-Z0-9._%+@-])|(?<=[a-zA-Z0-9._%+-]@))[a-zA-Z0-9._%+-]+@[a-zA-Z0-9.-]+\.[a-zA-Z]{2,}"#

    private static let patterns: [NSRegularExpression] = (gatePatterns + [(email, false)]).compactMap { source, ignoresCase in
        // JavaScript's `\b` and `\d` know only ASCII. Here, a letter such as `é` or `話` right before
        // a number would hide it.
        let word = "[A-Za-z0-9_]"
        let ascii = source.replacingOccurrences(of: #"\d"#, with: "[0-9]")
            .replacingOccurrences(of: #"\b"#, with: "(?:(?<!\(word))(?=\(word))|(?<=\(word))(?!\(word)))")
        return try? NSRegularExpression(pattern: ascii, options: ignoresCase ? .caseInsensitive : [])
    }
    /// What ``OldPostHTML/linkingEmail(_:)`` writes. The check takes such a link for an address that is
    /// there on purpose.
    private static let emailLink = try? NSRegularExpression(pattern: #"<a href="mailto:([^"]+)">\1</a>"#)

    /// Whether a page with `html` on it would stop the publish.
    static func stopsPublish(_ html: String) -> Bool {
        let all = NSRange(html.startIndex..., in: html)
        let text = emailLink?.stringByReplacingMatches(in: html, range: all, withTemplate: " ") ?? html
        let range = NSRange(text.startIndex..., in: text)
        return patterns.contains { $0.firstMatch(in: text, range: range) != nil }
    }
}
