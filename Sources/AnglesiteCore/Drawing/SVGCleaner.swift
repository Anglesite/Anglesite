import Foundation

/// Makes an SVG file safe to have in a site.
///
/// An SVG can hold a script, and a browser runs it when somebody opens the file's own address, with the
/// rights of the owner's site. So a file that comes from outside keeps only what is on a list of the parts
/// that SVG draws with. All else goes: a new way to run code isn't on the list either.
///
/// What stays is as it was, letter for letter, except for the DOCTYPE and the names that it declares.
public enum SVGCleaner {
    /// A kind of thing that was taken out, to tell the owner.
    public enum Removal: Sendable, CaseIterable {
        /// A script.
        case script
        /// Code that runs on a press or when the file opens.
        case handler
        /// A link, a picture, a font or a style that isn't in the file, or a link that runs code.
        case address
        /// Something of a web page, such as a form or a frame.
        case webPage
        /// An animation that changes a link.
        case animation
        /// Something that isn't a part of SVG.
        case unknown
    }

    /// A safe file.
    public struct Result: Sendable, Equatable {
        /// The file.
        public let document: SVGDocument
        /// What was taken out of it, each kind once.
        public let removed: [Removal]
    }

    /// Reads a file and makes it safe.
    ///
    /// - Parameter data: The file's bytes.
    /// - Returns: The file without what isn't safe, and what that was.
    /// - Throws: ``SVGReadError`` when the bytes aren't an SVG file.
    public static func clean(_ data: Data) throws(SVGReadError) -> Result { try clean(SVGDocument(data: data)) }

    /// Makes a file safe.
    ///
    /// - Parameter document: The file.
    /// - Returns: The file without what isn't safe, and what that was.
    /// - Throws: ``SVGReadError/notSVG`` when its `<svg>` element isn't SVG's own.
    public static func clean(_ document: SVGDocument) throws(SVGReadError) -> Result {
        var cleaner = Cleaner(document)
        return try cleaner.clean(document)
    }

    static let svgNamespace = "http://www.w3.org/2000/svg"
    static let xlinkNamespace = "http://www.w3.org/1999/xlink"

    /// The notes that drawing programs add, and the license of the drawing. Browsers do nothing with them.
    private static let noteNamespaces: Set<String> = [
        "http://www.w3.org/1999/02/22-rdf-syntax-ns#", "http://creativecommons.org/ns#", "http://web.resource.org/cc/",
        "http://purl.org/dc/elements/1.1/", "http://purl.org/dc/terms/", "http://www.inkscape.org/namespaces/inkscape",
        "http://sodipodi.sourceforge.net/DTD/sodipodi-0.dtd", "http://www.bohemiancoding.com/sketch/ns", "http://www.serif.com/",
    ]

    /// The elements of [SVG 2](https://www.w3.org/TR/SVG2/eltindex.html), filters and animations that only draw.
    static let drawingElements: Set<String> = [
        "svg", "g", "defs", "symbol", "use", "switch", "view", "title", "desc", "metadata", "style",
        "path", "rect", "circle", "ellipse", "line", "polyline", "polygon", "text", "tspan", "textPath", "image", "marker",
        "linearGradient", "radialGradient", "stop", "pattern", "clipPath", "mask", "filter",
        "feBlend", "feColorMatrix", "feComponentTransfer", "feComposite", "feConvolveMatrix", "feDiffuseLighting",
        "feDisplacementMap", "feDistantLight", "feDropShadow", "feFlood", "feFuncA", "feFuncB", "feFuncG", "feFuncR",
        "feGaussianBlur", "feImage", "feMerge", "feMergeNode", "feMorphology", "feOffset", "fePointLight",
        "feSpecularLighting", "feSpotLight", "feTile", "feTurbulence",
        "animate", "animateMotion", "animateTransform", "mpath", "set",
    ]
    private static let webElements: Set<String> = [
        "foreignObject", "iframe", "object", "embed", "html", "body", "div", "span", "p", "form", "input", "button", "img", "video", "audio", "canvas",
    ]

    private struct Cleaner {
        private var removed = Set<Removal>()
        /// What each prefix stands for, in all places that declare it: one place could hide another.
        private var prefixes: [String: Set<String>] = [:]

        init(_ document: SVGDocument) { collectPrefixes(of: document.root) }

        private mutating func collectPrefixes(of element: SVGElement) {
            for attribute in element.attributes where attribute.name.hasPrefix("xmlns:") {
                prefixes[String(attribute.name.dropFirst("xmlns:".count)), default: []].insert(attribute.value)
            }
            for child in element.elements { collectPrefixes(of: child) }
        }

        mutating func clean(_ document: SVGDocument) throws(SVGReadError) -> Result {
            var document = document
            switch document.root["xmlns"] {
            case nil: document.root["xmlns"] = svgNamespace // SVG that was copied out of a web page
            case svgNamespace: break
            default: throw .notSVG
            }
            let usesXlink = document.source.contains("xlink:")
            clean(&document.root, isRoot: true)
            if usesXlink, prefixes["xlink"] == nil { document.root["xmlns:xlink"] = xlinkNamespace }
            let isComment = { (node: SVGNode) in if case .comment(let source) = node { Self.isPlain(source) } else { false } }
            document.before = Array(document.before.filter(isComment).flatMap { [$0, .text("\n")] })
            document.after = document.after.filter { isComment($0) || $0.isSpace }
            return Result(document: document, removed: Removal.allCases.filter(removed.contains))
        }

        /// Whether a comment has no mark of a tag in it.
        private static func isPlain(_ comment: String) -> Bool {
            !comment.utf8.dropFirst("<!--".utf8.count).dropLast("-->".utf8.count).contains { $0 == UInt8(ascii: "<") || $0 == UInt8(ascii: ">") }
        }

        private mutating func clean(_ element: inout SVGElement, isRoot: Bool = false) {
            for attribute in element.attributes where !keeps(attribute, of: element.name, isRoot: isRoot) { element[attribute.name] = nil }
            var children: [SVGNode] = []
            for child in element.children {
                switch child {
                case .text: children.append(child)
                // In a web page, `<!-->` is a whole comment, and what comes after it is part of the page.
                case .comment(let source): if Self.isPlain(source) { children.append(child) }
                case .instruction: break
                case .element(let child):
                    // A browser reads what is in these as a web page when the drawing is in one.
                    if element.name == "title" || element.name == "desc" { removed.insert(.webPage); continue }
                    if let safe = cleaned(child) { children.append(.element(safe)) }
                }
            }
            element.children = children
        }

        private mutating func cleaned(_ element: SVGElement) -> SVGElement? {
            var element = element
            if let prefix = prefix(of: element.name) {
                guard isNote(prefix) else {
                    removed.insert(.unknown)
                    return nil
                }
            } else if element.name == "script" {
                removed.insert(.script)
                return nil
            } else if element.name == "a" {
                // A picture has no links. The parts in the link stay.
                if element["href"] != nil || element["xlink:href"] != nil { removed.insert(.address) }
                element["href"] = nil
                element["xlink:href"] = nil
                element = element.renamed("g")
            } else if !drawingElements.contains(element.name) {
                removed.insert(webElements.contains(element.name) ? .webPage : .unknown)
                return nil
            }
            // A part that says what it is a part of can say "a web page".
            if let namespace = element["xmlns"], namespace != svgNamespace {
                removed.insert(.webPage)
                return nil
            }
            if element.name.hasPrefix("animate") || element.name == "set" {
                // In a web page, small and capital letters in the name of an attribute are the same.
                let targets = element.attributes.filter { $0.name.lowercased() == "attributename" }
                let target = asciiText(targets.first?.value ?? "").trimmingCharacters(in: .whitespacesAndNewlines).lowercased()
                if targets.count > 1 || targets.first.map({ $0.name != "attributeName" }) == true || target.hasSuffix("href") || target.hasPrefix("on") {
                    removed.insert(.animation)
                    return nil
                }
            }
            if element.name == "style", loadsSomething(element.text) || !element.elements.isEmpty {
                removed.insert(.address)
                return nil
            }
            clean(&element)
            if ["use", "image", "feImage"].contains(element.name), element["href"] == nil, element["xlink:href"] == nil { return nil }
            return element
        }

        private mutating func keeps(_ attribute: SVGElement.Attribute, of element: String, isRoot: Bool) -> Bool {
            let name = attribute.name.lowercased()
            if name.hasPrefix("on") {
                removed.insert(.handler)
                return false
            }
            if name == "xmlns" { return true } // checked with its element
            if let prefix = prefix(of: attribute.name) {
                switch prefix {
                case "xmlns":
                    let declared = String(attribute.name.dropFirst("xmlns:".count))
                    return declared == "xlink" ? attribute.value == xlinkNamespace : isNote(declared)
                case "xml": if name == "xml:base" { return false }
                case "xlink": if prefixes["xlink"].map({ $0 != [xlinkNamespace] }) == true { return false }
                default: return isNote(prefix)
                }
            }
            let isLink = name == "href" || name == "xlink:href" || name == "src"
            guard isLink ? isInFile(attribute.value, allowsPicture: element == "image" || element == "feImage") : !loadsSomething(attribute.value) else {
                removed.insert(.address)
                return false
            }
            return true
        }

        private func prefix(of name: String) -> String? { name.firstIndex(of: ":").map { String(name[..<$0]) } }

        private func isNote(_ prefix: String) -> Bool {
            prefixes[prefix].map { !$0.isEmpty && $0.isSubset(of: noteNamespaces) } ?? false
        }
    }

    /// Whether an address is a part of the same file, or a picture that is in the address itself.
    private static func isInFile(_ address: String, allowsPicture: Bool) -> Bool {
        let address = asciiText(address).trimmingCharacters(in: .whitespacesAndNewlines)
        return address.hasPrefix("#") || allowsPicture && address.contains(#/^(?i:data:image\/(?:png|jpeg|jpg|gif|webp);base64,)/#)
    }

    /// The text with each character that isn't ASCII as `x`, and each line end as `\n`. The marks that a
    /// browser looks for are all ASCII. Swift compares whole characters as a person sees them, and there a
    /// `(` with an accent after it isn't a `(`.
    private static func asciiText(_ text: String) -> String {
        var ascii: [UInt8] = []
        var isAfterReturn = false
        for scalar in text.unicodeScalars {
            if !(isAfterReturn && scalar == "\n") { ascii.append(scalar == "\r" ? 0x0A : scalar.isASCII ? UInt8(scalar.value) : UInt8(ascii: "x")) }
            isAfterReturn = scalar == "\r"
        }
        return String(decoding: ascii, as: UTF8.self)
    }

    /// Whether CSS gets something that isn't in the file. An escaped letter can hide a word from a search,
    /// so the letters are put back first.
    ///
    /// The text is searched with its comments and without them, and what is between quotation marks counts
    /// too. To tell these apart, this would have to read CSS exactly as each browser does, and a mistake
    /// there would let an address through.
    static func loadsSomething(_ css: String) -> Bool {
        let css = asciiText(css)
        guard css.contains(#/[(@\\]/#) else { return false }
        let plain = asciiText(css.replacing(#/\\(?:(?<code>[0-9A-Fa-f]{1,6})\s?|(?<letter>[\s\S]))/#) { match in
            if let letter = match.output.letter { return String(letter) }
            return match.output.code.flatMap { UInt32($0, radix: 16) }.flatMap(Unicode.Scalar.init).map(String.init) ?? ""
        }).lowercased()
        return hasAddress(plain) || hasAddress(plain.replacing(#/\/\*[\s\S]*?\*\//#, with: ""))
    }

    private static func hasAddress(_ plain: String) -> Bool {
        if plain.contains(#/@import|image-set\(|(?:^|[^\w\-])(?:src|image)\(|expression\(|javascript:/#) { return true }
        return plain.matches(of: #/url\(\s*["']?(?<address>[^"')]*)/#).contains { match in
            let address = match.output.address
            return !address.hasPrefix("#") && !address.contains(#/^data:(?:image\/(?:png|jpeg|jpg|gif|webp)|font\/[\w\-+.]+|application\/(?:x-)?font[\w\-+.]*)[;,]/#)
        }
    }
}
