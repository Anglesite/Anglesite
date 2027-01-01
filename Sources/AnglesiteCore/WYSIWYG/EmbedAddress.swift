import Foundation

/// The address of a live service for the site's Embed block (#2944), read from what the owner pasted:
/// the address itself, or the service's embed code.
///
/// Only the address of the frame is kept, and its title when the code has one. The rest of an embed code
/// (sizes, styles, permissions, event handlers) never reaches the page: the block sets its own.
/// `src/lib/embed-frame.ts` in the template applies the same rules when the site is built, so keep the two
/// and their tests in step.
public struct EmbedAddress: Equatable, Sendable {
    /// The address to show in the frame. Always `https`.
    public let url: URL
    /// The host the owner allows, in lower case, such as `calendar.example.com`.
    public let host: String
    /// The frame's title in the pasted code.
    public let title: String?

    /// Why the pasted text has no address to show.
    public enum Problem: Error, Equatable, Sendable {
        /// Not an address, and no embed code either.
        case notAnAddress
        /// Not `https`, so a browser would block it on the site.
        case notSecure
        /// The code runs the service's own program on the page and has no frame. The block doesn't take it.
        case scriptOnly
        /// A page of this same site.
        case ownSite
    }

    /// Reads `text`. `siteHost` is the site's own host, which can't be in the frame: a page from the same
    /// site could take the frame's protection off.
    public static func parse(_ text: String, siteHost: String? = nil) -> Result<EmbedAddress, Problem> {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        var address = text
        var title: String?
        if text.contains("<") {
            guard let frame = tag("iframe", in: text), let source = attribute("src", in: frame) else {
                return .failure(tag("script", in: text) == nil ? .notAnAddress : .scriptOnly)
            }
            address = source.trimmingCharacters(in: .whitespacesAndNewlines)
            title = attribute("title", in: frame)?.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        if address.hasPrefix("//") { address = "https:" + address }
        // `calendar.example.com/embed`, as a browser's address bar takes it.
        if !address.contains("://"), let first = address.split(separator: "/").first, isHost(first.lowercased()) {
            address = "https://" + address
        }
        guard !address.contains(where: { $0.isWhitespace || $0 == "\\" }), let read = WebAddress(address),
              let url = read.url, let host = read.host, isHost(host) else {
            return .failure(.notAnAddress)
        }
        guard read.scheme == "https" else { return .failure(read.scheme == "http" ? .notSecure : .notAnAddress) }
        guard read.port == nil, read.username.isEmpty, read.password.isEmpty else { return .failure(.notAnAddress) }
        guard host != siteHost.map(WebAddress.asciiHost) else { return .failure(.ownSite) }
        return .success(EmbedAddress(url: url, host: host, title: title.flatMap { $0.isEmpty ? nil : $0 }))
    }

    /// A DNS name with a top-level domain: no IP address, port, wildcard or `localhost`. The name goes into
    /// the site's security policy, where any other character could start something new.
    public static func isHost(_ host: String) -> Bool {
        let labels = host.split(separator: ".", omittingEmptySubsequences: false)
        guard host.utf8.count <= 253, labels.count >= 2, labels.allSatisfy(isLabel) else { return false }
        guard let last = labels.last, last.utf8.count >= 2, let first = last.utf8.first else { return false }
        return isLetter(first)
    }

    private static func isLabel(_ label: Substring) -> Bool {
        guard (1...63).contains(label.utf8.count), label.first != "-", label.last != "-" else { return false }
        return label.utf8.allSatisfy { isLetter($0) || isDigit($0) || $0 == UInt8(ascii: "-") }
    }

    private static func isLetter(_ byte: UInt8) -> Bool { byte >= UInt8(ascii: "a") && byte <= UInt8(ascii: "z") }
    private static func isDigit(_ byte: UInt8) -> Bool { byte >= UInt8(ascii: "0") && byte <= UInt8(ascii: "9") }

    // MARK: - Reading an embed code

    /// The first opening tag `name` in `html`, from after its name to before its `>`. A `>` in a quoted
    /// value isn't the end of the tag.
    private static func tag(_ name: String, in html: String) -> Substring? {
        var from = html.startIndex
        while let open = html.range(of: "<\(name)", options: .caseInsensitive, range: from..<html.endIndex) {
            from = open.upperBound
            guard let next = html[from...].first, next.isWhitespace || next == ">" || next == "/" else { continue }
            var quote: Character?
            for index in html[from...].indices {
                let character = html[index]
                if let current = quote {
                    if character == current { quote = nil }
                } else if character == "\"" || character == "'" {
                    quote = character
                } else if character == ">" {
                    return html[from..<index]
                }
            }
            return nil
        }
        return nil
    }

    /// The value of the first attribute `name` in a tag's text, with its character references decoded.
    private static func attribute(_ name: String, in tag: Substring) -> String? {
        var rest = tag
        while true {
            rest = rest.drop { $0.isWhitespace || $0 == "/" }
            guard !rest.isEmpty else { return nil }
            let key = rest.prefix { !$0.isWhitespace && $0 != "=" && $0 != "/" }
            rest = rest.dropFirst(max(key.count, 1)).drop(while: \.isWhitespace)
            var value: Substring = ""
            if rest.first == "=" {
                rest = rest.dropFirst().drop(while: \.isWhitespace)
                if let quote = rest.first, quote == "\"" || quote == "'" {
                    value = rest.dropFirst().prefix { $0 != quote }
                    rest = rest.dropFirst(value.count + 2)
                } else {
                    value = rest.prefix { !$0.isWhitespace }
                    rest = rest.dropFirst(value.count)
                }
            }
            if key.lowercased() == name { return decodeHTMLEntities(String(value)) }
        }
    }
}

/// What the owner pasted in an Embed block (#2944) and the page doesn't have yet.
public enum PendingEmbed: Equatable, Sendable {
    /// The app asks the service whether other sites can show the page. Holds the pasted text.
    case checking(String)
    /// The owner is asked whether the site may show the service.
    case question(EmbedAddress)

    /// What the address field shows meanwhile.
    public var text: String {
        switch self {
        case .checking(let text): text
        case .question(let address): address.url.absoluteString
        }
    }
}
