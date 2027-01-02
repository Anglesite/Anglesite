import Foundation

/// The `robots.txt` of an old website, read as RFC 9309 says: which pages it asks a program not to open
/// (#1615). <https://datatracker.ietf.org/doc/html/rfc9309>
public struct RobotsRules: Sendable, Equatable {
    /// The name that Anglesite looks for in the file, and has in its requests.
    public static let product = "Anglesite"

    private struct Rule: Sendable, Equatable {
        var path: String
        var isAllowed: Bool
    }

    private var rules: [Rule] = []
    /// The seconds that the site asks for between two requests. This isn't in the standard, but many files
    /// have it.
    public private(set) var delay: TimeInterval?
    /// The addresses of the site maps.
    public private(set) var siteMaps: [String] = []

    /// A site without the file, which asks for nothing.
    public init() {}

    /// Reads the file.
    ///
    /// - Parameters:
    ///   - text: The file. The standard asks a program to read at least 500 KB of it, and no more is read here.
    ///   - product: The name to look for.
    public init(_ text: String, product: String = RobotsRules.product) {
        struct Group {
            var names: [String] = []
            var rules: [Rule] = []
            var delay: TimeInterval?
            var isOpen = true
        }
        var groups: [Group] = []
        // Scalars, because "\r\n" is one character.
        for line in text.unicodeScalars.prefix(512 * 1024).split(whereSeparator: { $0 == "\n" || $0 == "\r" }) {
            let words = line.prefix { $0 != "#" }
            guard let colon = words.firstIndex(of: ":") else { continue }
            func trimmed(_ part: Substring.UnicodeScalarView) -> String {
                String(part).trimmingCharacters(in: .whitespaces.union(CharacterSet(charactersIn: "\u{FEFF}")))
            }
            let name = trimmed(words[..<colon]).lowercased()
            let value = trimmed(words[words.index(after: colon)...])
            switch name {
            case "user-agent":
                // The lines that follow each other name the programs of one group.
                if groups.last?.isOpen != true { groups.append(Group()) }
                groups[groups.count - 1].names.append(
                    value == "*" ? "*" : value.prefix { $0.isASCII && ($0.isLetter || $0 == "-" || $0 == "_") }.lowercased())
            case "allow", "disallow":
                guard !groups.isEmpty else { continue }
                groups[groups.count - 1].isOpen = false
                // An empty rule has no effect.
                if !value.isEmpty { groups[groups.count - 1].rules.append(Rule(path: Self.normalized(value), isAllowed: name == "allow")) }
            case "crawl-delay":
                guard !groups.isEmpty else { continue }
                groups[groups.count - 1].isOpen = false
                if let seconds = TimeInterval(value), seconds.isFinite, seconds >= 0 { groups[groups.count - 1].delay = seconds }
            case "sitemap":
                if !value.isEmpty { siteMaps.append(value) }
            default:
                continue
            }
        }
        // Each group with the name counts, and only without one the groups for all programs.
        let own = groups.filter { $0.names.contains(product.lowercased()) }
        let used = own.isEmpty ? groups.filter { $0.names.contains("*") } : own
        rules = used.flatMap(\.rules)
        delay = used.compactMap(\.delay).max()
    }

    /// Whether the site lets Anglesite open `url`. The longest rule that fits decides, and `allow` between
    /// two that are as long.
    public func allows(_ url: URL) -> Bool {
        guard let address = WebAddress(url.absoluteString) else { return false }
        let path = Self.normalized(address.path + (address.query.map { "?\($0)" } ?? ""))
        if path == "/robots.txt" { return true }
        let fitting = rules.filter { Self.fits(path, $0.path) }
        guard let longest = fitting.map(\.path.utf8.count).max() else { return true }
        return fitting.contains { $0.isAllowed && $0.path.utf8.count == longest }
    }

    /// Whether `path` starts with the rule, where `*` is any text and a `$` at the end is the end.
    private static func fits(_ path: String, _ rule: String) -> Bool {
        let isWhole = rule.hasSuffix("$")
        let parts = (isWhole ? rule.dropLast() : rule[...]).split(separator: "*", omittingEmptySubsequences: false).map { Array($0.utf8) }
        var rest = Array(path.utf8)[...]
        for (index, part) in parts.enumerated() {
            if isWhole, index == parts.count - 1 {
                // The first part also has to be at the start.
                return index == 0 ? rest.elementsEqual(part) : rest.count >= part.count && rest.suffix(part.count).elementsEqual(part)
            }
            if index == 0 {
                guard rest.starts(with: part) else { return false }
                rest = rest.dropFirst(part.count)
            } else if !part.isEmpty {
                guard let found = rest.indices.first(where: { rest[$0...].starts(with: part) }) else { return false }
                rest = rest[(found + part.count)...]
            }
        }
        return true
    }

    /// The one way in which a path and a rule can be compared: letters that an address can have as they
    /// are aren't escaped, and every other byte is.
    private static func normalized(_ path: String) -> String {
        let bytes = Array(path.utf8)
        var result = ""
        var index = 0
        while index < bytes.count {
            let byte = bytes[index]
            if byte == UInt8(ascii: "%"), index + 2 < bytes.count,
               let value = UInt8(String(decoding: bytes[(index + 1)...(index + 2)], as: UTF8.self), radix: 16) {
                let isPlain = value < 0x80 && (Character(UnicodeScalar(value)).isLetter || Character(UnicodeScalar(value)).isNumber
                    || "-._~".utf8.contains(value))
                result += isPlain ? String(UnicodeScalar(value)) : PercentEncoding.escape(value)
                index += 3
            } else {
                result += byte > 0x20 && byte < 0x7F ? String(UnicodeScalar(byte)) : PercentEncoding.escape(byte)
                index += 1
            }
        }
        return result
    }
}
