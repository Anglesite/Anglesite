import Foundation

/// A web address, read as a browser reads it: the parser of the WHATWG URL Standard
/// (<https://url.spec.whatwg.org>), which `new URL()` in the template and the Worker also is.
///
/// Foundation's `URL` and `URLComponents` follow RFC 3986 instead. They refuse some addresses that
/// every browser opens (`http:/example.com`, a tab in the middle), accept some that no browser
/// opens (`https://example.com:99999`), and find another host in some (`https:\\example.com`,
/// `http://127.1`). So an address that comes from an owner, an import or another site is read with
/// this type, or with `URL.init(webAddress:relativeTo:)` where the caller needs a Foundation `URL`.
/// An address that the app itself wrote as a constant can use `URL(string:)`.
///
/// Two values are equal when a browser makes the same address of them: the host is in lower case
/// and in its `xn--` form, the default port is gone, and `.` and `..` in the path are resolved.
public struct WebAddress: Sendable, Hashable {
    /// The scheme in lower case, without the colon: `https`.
    public fileprivate(set) var scheme = ""
    /// The user name, percent-encoded. Empty when there is none.
    public fileprivate(set) var username = ""
    /// The password, percent-encoded. Empty when there is none.
    public fileprivate(set) var password = ""
    /// The host as a browser shows it in `hostname`: a domain in lower case and ASCII, an IPv4
    /// address as four decimal numbers, or an IPv6 address in brackets. `nil` when the address has
    /// no authority (`mailto:`), and empty for `file:///`.
    public fileprivate(set) var host: String?
    /// The port, or `nil` when there is none or it is the scheme's default.
    public fileprivate(set) var port: Int?
    /// The path, percent-encoded. It starts with `/` unless ``hasOpaquePath`` is true.
    public fileprivate(set) var path = ""
    /// Whether the path is plain text that can't be split, as in `mailto:a@example.com`.
    public fileprivate(set) var hasOpaquePath = false
    /// The query, percent-encoded and without its `?`.
    public fileprivate(set) var query: String?
    /// The fragment, percent-encoded and without its `#`.
    public fileprivate(set) var fragment: String?

    fileprivate init() {}

    /// Reads `text` as a browser does, or gives `nil` when a browser can't read it.
    ///
    /// - Parameters:
    ///   - text: The address. Spaces at its ends and line breaks in it don't count.
    ///   - base: The address that a relative `text` starts from, such as the page that it is on.
    public init?(_ text: String, relativeTo base: WebAddress? = nil) {
        var parser = WebAddressParser(text, base: base)
        guard let address = parser.parse() else { return nil }
        self = address
    }

    /// Whether this is an `http` or `https` address. Such an address always has a host.
    public var isWeb: Bool { scheme == "https" || scheme == "http" }

    /// The host with its port, when there is one: `localhost:4321`.
    public var hostAndPort: String? {
        host.map { host in port.map { "\(host):\($0)" } ?? host }
    }

    /// The scheme, host and port of an `http` or `https` address, as a browser compares them.
    /// `nil` for every other scheme.
    public var origin: String? {
        guard isWeb, let hostAndPort else { return nil }
        return "\(scheme)://\(hostAndPort)"
    }

    /// Whether `text` leads to the same place on every page that links to it.
    ///
    /// A browser's address bar opens `https:/example.com`, and ``init(_:relativeTo:)`` reads it in the same
    /// way. But in a link on an `https` page it is a path on that page's own site, because `//` is missing.
    /// So check text with this before it is saved for a link as it was typed.
    public static func isAbsolute(_ text: String) -> Bool {
        guard let address = WebAddress(text) else { return false }
        return WebAddress("\(address.scheme)://site.invalid/").map { WebAddress(text, relativeTo: $0) == address } ?? true
    }

    /// A domain name in the one form in which two names can be compared with each other and with ``host``:
    /// in lower case, and with its `xn--` form for letters outside ASCII.
    public static func asciiHost(_ domain: String) -> String {
        WebAddress("https://\(domain)")?.host ?? domain.lowercased()
    }

    /// The whole address as text, which is what `new URL(…).href` gives.
    public var href: String { text { part, _ in part } }

    /// The same address for the system's own APIs. Foundation refuses or changes a few characters
    /// that the standard leaves as they are, such as `|` in a path, so those are percent-encoded.
    public var url: URL? {
        URL(string: text { part, allowed in Self.escapingForFoundation(part, allowed: allowed) })
    }

    /// Puts the parts together (the standard's URL serializer). `part` gives the last word on the
    /// path, the query and the fragment.
    private func text(_ part: (String, _ allowed: CharacterSet) -> String) -> String {
        var result = scheme + ":"
        if let hostAndPort {
            result += "//"
            if !username.isEmpty || !password.isEmpty {
                result += username + (password.isEmpty ? "" : ":" + password) + "@"
            }
            result += hostAndPort
        } else if !hasOpaquePath, path.hasPrefix("//") {
            // Without this, the path's first segment would be read as a host.
            result += "/."
        }
        result += part(path, .urlPathAllowed)
        if let query { result += "?" + part(query, .urlQueryAllowed) }
        if let fragment { result += "#" + part(fragment, .urlFragmentAllowed) }
        return result
    }

    private static func escapingForFoundation(_ part: String, allowed: CharacterSet) -> String {
        let scalars = Array(part.unicodeScalars)
        var result = String.UnicodeScalarView()
        for (index, scalar) in scalars.enumerated() {
            let isEscape = scalar == "%" && index + 2 < scalars.count
                && scalars[index + 1].isASCIIHexDigit && scalars[index + 2].isASCIIHexDigit
            // `;` is missing from `urlPathAllowed` for the sake of old servers; it is legal there.
            if isEscape || scalar == ";" || (scalar != "%" && allowed.contains(scalar)) {
                result.append(scalar)
            } else {
                for byte in String(scalar).utf8 { result.append(contentsOf: PercentEncoding.escape(byte).unicodeScalars) }
            }
        }
        return String(result)
    }
}

extension WebAddress: CustomStringConvertible {
    public var description: String { href }
}

extension URL {
    /// Reads `text` as a browser does (see ``WebAddress``) and gives the absolute address, or `nil`
    /// when a browser can't read it or when it is blank. Use this instead of `URL(string:relativeTo:)` for text that
    /// comes from an owner, an import or another site.
    ///
    /// The standard resolves blank text to `base` itself. But a blank `href` or a blank value in an answer
    /// says that there is no address, and HTML has the same rule for `<link>` and `<img>`.
    ///
    /// The result is normalized: `HTTPS://Example.com` becomes `https://example.com/`. So don't use it for
    /// a name that only looks like an address and that others compare as text, such as the `id` of an
    /// ActivityPub account.
    ///
    /// - Parameters:
    ///   - text: The address. Spaces at its ends and line breaks in it don't count.
    ///   - base: The address that a relative `text` starts from, such as the page that it is on.
    public init?(webAddress text: String, relativeTo base: URL? = nil) {
        guard text.unicodeScalars.contains(where: { $0.value > 0x20 }) else { return nil }
        var baseAddress: WebAddress?
        if let base {
            guard let read = WebAddress(base.absoluteString) else { return nil }
            baseAddress = read
        }
        guard let url = WebAddress(text, relativeTo: baseAddress)?.url else { return nil }
        self = url
    }
}

/// The standard's "basic URL parser", state by state and with its names, so that the two can be
/// read side by side. The parts that only a setter (`url.host = …`) needs are left out.
private struct WebAddressParser {
    private enum State {
        case schemeStart, scheme, noScheme, specialRelativeOrAuthority, pathOrAuthority
        case relative, relativeSlash, specialAuthoritySlashes, specialAuthorityIgnoreSlashes
        case authority, host, port, file, fileSlash, fileHost
        case pathStart, path, opaquePath, query, fragment
    }

    private let input: [Unicode.Scalar]
    private let base: WebAddress?
    private var address = WebAddress()
    /// The path's segments, while ``WebAddress/hasOpaquePath`` is false.
    private var segments: [String] = []

    init(_ text: String, base: WebAddress?) {
        input = Self.cleaned(text)
        self.base = base
    }

    /// Without the control characters and spaces at both ends, and without every tab and line break.
    private static func cleaned(_ text: String) -> [Unicode.Scalar] {
        let scalars = text.unicodeScalars
        guard let first = scalars.firstIndex(where: { $0.value > 0x20 }),
              let last = scalars.lastIndex(where: { $0.value > 0x20 }) else { return [] }
        return scalars[first...last].filter { $0 != "\t" && $0 != "\n" && $0 != "\r" }
    }

    private var isSpecial: Bool { Self.defaultPort(of: address.scheme) != nil || address.scheme == "file" }

    private static func defaultPort(of scheme: String) -> Int? {
        switch scheme {
        case "http", "ws": 80
        case "https", "wss": 443
        case "ftp": 21
        default: nil
        }
    }

    private func character(_ index: Int) -> Unicode.Scalar? {
        index < input.count ? input[index] : nil
    }

    private func remaining(after index: Int, startsWith text: String) -> Bool {
        input.dropFirst(index + 1).starts(with: text.unicodeScalars)
    }

    private mutating func takeBase(path: Bool = true, query: Bool = true) {
        guard let base else { return }
        address.username = base.username
        address.password = base.password
        address.host = base.host
        address.port = base.port
        if path { segments = Self.segments(of: base) }
        if query { address.query = base.query }
    }

    private static func segments(of address: WebAddress) -> [String] {
        address.path.isEmpty ? [] : address.path.dropFirst().split(separator: "/", omittingEmptySubsequences: false).map(String.init)
    }

    // One state machine, kept whole because the standard is written as one.
    mutating func parse() -> WebAddress? {
        var state = State.schemeStart
        var buffer: [Unicode.Scalar] = []
        var index = 0
        var atSignSeen = false, insideBrackets = false, passwordTokenSeen = false

        while index <= input.count {
            let c = character(index)
            // What ends an authority: the end of the input, `/`, `?`, `#`, and `\` in a special URL.
            let endsAuthority = c == nil || c == "/" || c == "?" || c == "#" || (c == "\\" && isSpecial)

            switch state {
            case .schemeStart:
                if let c, c.isASCIILetter {
                    buffer.append(c.asciiLowercased)
                    state = .scheme
                } else {
                    state = .noScheme
                    index -= 1
                }

            case .scheme:
                if let c, c.isASCIILetter || c.isASCIIDigit || c == "+" || c == "-" || c == "." {
                    buffer.append(c.asciiLowercased)
                } else if c == ":" {
                    address.scheme = buffer.text
                    buffer.removeAll()
                    if address.scheme == "file" {
                        state = .file
                    } else if isSpecial, base?.scheme == address.scheme {
                        state = .specialRelativeOrAuthority
                    } else if isSpecial {
                        state = .specialAuthoritySlashes
                    } else if remaining(after: index, startsWith: "/") {
                        state = .pathOrAuthority
                        index += 1
                    } else {
                        address.hasOpaquePath = true
                        state = .opaquePath
                    }
                } else {
                    buffer.removeAll()
                    state = .noScheme
                    index = -1
                }

            case .noScheme:
                guard let base, !base.hasOpaquePath || c == "#" else { return nil }
                address.scheme = base.scheme
                if base.hasOpaquePath {
                    address.hasOpaquePath = true
                    address.path = base.path
                    address.query = base.query
                    address.fragment = ""
                    state = .fragment
                } else {
                    state = base.scheme == "file" ? .file : .relative
                    index -= 1
                }

            case .specialRelativeOrAuthority:
                if c == "/", remaining(after: index, startsWith: "/") {
                    state = .specialAuthorityIgnoreSlashes
                    index += 1
                } else {
                    state = .relative
                    index -= 1
                }

            case .pathOrAuthority:
                if c == "/" {
                    state = .authority
                } else {
                    state = .path
                    index -= 1
                }

            case .relative:
                if c == "/" {
                    state = .relativeSlash
                } else if c == "\\", isSpecial {
                    state = .relativeSlash
                } else {
                    takeBase()
                    if c == "?" {
                        address.query = ""
                        state = .query
                    } else if c == "#" {
                        address.fragment = ""
                        state = .fragment
                    } else if c != nil {
                        address.query = nil
                        shortenPath()
                        state = .path
                        index -= 1
                    }
                }

            case .relativeSlash:
                if isSpecial, c == "/" || c == "\\" {
                    state = .specialAuthorityIgnoreSlashes
                } else if c == "/" {
                    state = .authority
                } else {
                    takeBase(path: false, query: false)
                    state = .path
                    index -= 1
                }

            case .specialAuthoritySlashes:
                state = .specialAuthorityIgnoreSlashes
                if c == "/", remaining(after: index, startsWith: "/") { index += 1 } else { index -= 1 }

            case .specialAuthorityIgnoreSlashes:
                if c != "/", c != "\\" {
                    state = .authority
                    index -= 1
                }

            case .authority:
                if c == "@" {
                    // Every `@` but the last one is a part of the user name or the password.
                    var credentials = buffer[...]
                    if atSignSeen { credentials.insert("@", at: 0) }
                    atSignSeen = true
                    if !passwordTokenSeen {
                        let name = credentials.prefix { $0 != ":" }
                        address.username += PercentEncoding.userInfo.encode(name)
                        credentials = credentials.dropFirst(name.count)
                        passwordTokenSeen = !credentials.isEmpty
                        credentials = credentials.dropFirst()
                    }
                    address.password += PercentEncoding.userInfo.encode(credentials)
                    buffer.removeAll()
                } else if endsAuthority {
                    if atSignSeen, buffer.isEmpty { return nil }
                    index -= buffer.count + 1
                    buffer.removeAll()
                    state = .host
                } else if let c {
                    buffer.append(c)
                }

            case .host:
                if c == ":", !insideBrackets {
                    guard !buffer.isEmpty, let host = WebHost.parse(buffer, isOpaque: !isSpecial) else { return nil }
                    address.host = host
                    buffer.removeAll()
                    state = .port
                } else if endsAuthority {
                    index -= 1
                    if isSpecial, buffer.isEmpty { return nil }
                    guard let host = WebHost.parse(buffer, isOpaque: !isSpecial) else { return nil }
                    address.host = host
                    buffer.removeAll()
                    state = .pathStart
                } else if let c {
                    if c == "[" { insideBrackets = true }
                    if c == "]" { insideBrackets = false }
                    buffer.append(c)
                }

            case .port:
                if let c, c.isASCIIDigit {
                    buffer.append(c)
                } else if endsAuthority {
                    if !buffer.isEmpty {
                        // `UInt16` is the standard's own limit: a port above 65535 is a failure.
                        guard let port = UInt16(buffer.text) else { return nil }
                        address.port = Int(port) == Self.defaultPort(of: address.scheme) ? nil : Int(port)
                        buffer.removeAll()
                    }
                    state = .pathStart
                    index -= 1
                } else {
                    return nil
                }

            case .file:
                address.scheme = "file"
                address.host = ""
                if c == "/" || c == "\\" {
                    state = .fileSlash
                } else if let base, base.scheme == "file" {
                    takeBase()
                    if c == "?" {
                        address.query = ""
                        state = .query
                    } else if c == "#" {
                        address.fragment = ""
                        state = .fragment
                    } else if c != nil {
                        address.query = nil
                        if startsWithWindowsDriveLetter(at: index) { segments = [] } else { shortenPath() }
                        state = .path
                        index -= 1
                    }
                } else {
                    state = .path
                    index -= 1
                }

            case .fileSlash:
                if c == "/" || c == "\\" {
                    state = .fileHost
                } else {
                    if let base, base.scheme == "file" {
                        address.host = base.host
                        if !startsWithWindowsDriveLetter(at: index),
                           let first = Self.segments(of: base).first, Self.isNormalizedWindowsDriveLetter(first) {
                            segments.append(first)
                        }
                    }
                    state = .path
                    index -= 1
                }

            case .fileHost:
                if c == nil || c == "/" || c == "\\" || c == "?" || c == "#" {
                    index -= 1
                    if Self.isWindowsDriveLetter(buffer) {
                        // `file://C:/x`: the letter is the path's start, so the buffer stays.
                        state = .path
                    } else if buffer.isEmpty {
                        address.host = ""
                        state = .pathStart
                    } else {
                        guard let host = WebHost.parse(buffer, isOpaque: false) else { return nil }
                        address.host = host == "localhost" ? "" : host
                        buffer.removeAll()
                        state = .pathStart
                    }
                } else if let c {
                    buffer.append(c)
                }

            case .pathStart:
                if isSpecial {
                    state = .path
                    if c != "/", c != "\\" { index -= 1 }
                } else if c == "?" {
                    address.query = ""
                    state = .query
                } else if c == "#" {
                    address.fragment = ""
                    state = .fragment
                } else if c != nil {
                    state = .path
                    if c != "/" { index -= 1 }
                }

            case .path:
                if endsAuthority {
                    let isSlash = c == "/" || (c == "\\" && isSpecial)
                    addSegment(PercentEncoding.path.encode(buffer), isLast: !isSlash)
                    buffer.removeAll()
                    if c == "?" {
                        address.query = ""
                        state = .query
                    } else if c == "#" {
                        address.fragment = ""
                        state = .fragment
                    }
                } else if let c {
                    buffer.append(c)
                }

            case .opaquePath:
                if c == "?" || c == "#" || c == nil {
                    address.path = PercentEncoding.c0Control.encode(buffer)
                    // A space at the end would be lost when the address is read again without the rest.
                    if c != nil, address.path.hasSuffix(" ") { address.path = address.path.dropLast() + "%20" }
                    buffer.removeAll()
                    if c == "?" {
                        address.query = ""
                        state = .query
                    } else if c == "#" {
                        address.fragment = ""
                        state = .fragment
                    }
                } else if let c {
                    buffer.append(c)
                }

            case .query:
                if c == "#" || c == nil {
                    let set = isSpecial ? PercentEncoding.specialQuery : .query
                    address.query = set.encode(buffer)
                    buffer.removeAll()
                    if c == "#" {
                        address.fragment = ""
                        state = .fragment
                    }
                } else if let c {
                    buffer.append(c)
                }

            case .fragment:
                address.fragment = PercentEncoding.fragment.encode(input[min(index, input.count)...])
                index = input.count
            }
            index += 1
        }

        if !address.hasOpaquePath { address.path = segments.map { "/" + $0 }.joined() }
        return address
    }

    // MARK: The path

    private mutating func addSegment(_ segment: String, isLast: Bool) {
        // `%2e%2e` is the longest way to write `..`.
        let dots = segment.utf8.count > 6 ? "" : segment.lowercased().replacingOccurrences(of: "%2e", with: ".")
        if dots == ".." {
            shortenPath()
            if isLast { segments.append("") }
        } else if dots == "." {
            if isLast { segments.append("") }
        } else {
            var segment = segment
            if address.scheme == "file", segments.isEmpty, Self.isWindowsDriveLetter(segment.unicodeScalars) {
                segment = String(segment.prefix(1)) + ":"
            }
            segments.append(segment)
        }
    }

    private mutating func shortenPath() {
        if address.scheme == "file", segments.count == 1, Self.isNormalizedWindowsDriveLetter(segments[0]) { return }
        _ = segments.popLast()
    }

    private static func isWindowsDriveLetter(_ text: some Collection<Unicode.Scalar>) -> Bool {
        guard text.count == 2, let letter = text.first else { return false }
        let second = text[text.index(after: text.startIndex)]
        return letter.isASCIILetter && (second == ":" || second == "|")
    }

    private static func isNormalizedWindowsDriveLetter(_ text: String) -> Bool {
        isWindowsDriveLetter(text.unicodeScalars) && text.hasSuffix(":")
    }

    private func startsWithWindowsDriveLetter(at index: Int) -> Bool {
        guard index + 1 < input.count, Self.isWindowsDriveLetter(input[index...(index + 1)]) else { return false }
        return character(index + 2).map { $0 == "/" || $0 == "\\" || $0 == "?" || $0 == "#" } ?? true
    }
}

private extension [Unicode.Scalar] {
    var text: String { String(String.UnicodeScalarView(self)) }
}
