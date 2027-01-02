import Foundation

/// The text size, line height, shadow and page width tokens of a site's `global.css`.
enum DesignSizeTokens {
    /// The tokens, without `--`.
    static let names = ["font-size-body", "line-height-body", "shadow-sm", "shadow-md", "content-width"]

    /// `value` with a plain `var(--name)` or `var(--name, fallback)` replaced by what it stands
    /// for: the token's value in the file's top-level `:root`, else the fallback. Anything else, or
    /// a name the file doesn't declare and gives no fallback for, comes back as it is.
    ///
    /// The pickers compare a token with their choices, so `var(--ap-measure)` has to become the
    /// `48rem` it means.
    static func resolved(_ value: String, in css: String) -> String {
        let declared = DesignApplyService.rootVars(in: css)
        var current = value
        // A few steps at most, so a token that reads itself can't loop.
        for _ in 0..<5 {
            guard let reference = varReference(current) else { break }
            if let next = declared[reference.name] {
                current = next
            } else if let fallback = reference.fallback {
                current = fallback
            } else {
                break
            }
        }
        return current
    }

    /// The name and fallback of a value that is one `var()` and nothing else.
    private static func varReference(_ value: String) -> (name: String, fallback: String?)? {
        let pattern = #"^var\(\s*--([A-Za-z0-9_-]+)\s*(?:,\s*([\s\S]*?))?\s*\)$"#
        guard let re = try? NSRegularExpression(pattern: pattern),
              let match = re.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)),
              let nameRange = Range(match.range(at: 1), in: value) else { return nil }
        let fallback = Range(match.range(at: 2), in: value).map { String(value[$0]) }
        return (String(value[nameRange]), fallback?.isEmpty == true ? nil : fallback)
    }
}
