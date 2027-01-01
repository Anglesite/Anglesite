import Foundation

/// An attribute of [HTML microdata](https://html.spec.whatwg.org/multipage/microdata.html).
public enum MicrodataAttribute: String, CaseIterable, Sendable {
    case itemscope, itemtype, itemid, itemprop, itemref
}

/// What the microdata attributes of one element say.
public struct Microdata: Equatable, Sendable {
    /// Whether the element starts an item: a group of properties about one thing.
    public var isItem = false
    /// The addresses of what the item is, such as `https://schema.org/LocalBusiness`.
    public var types: [String] = []
    /// The address that identifies the thing itself, such as a book's `urn:isbn:` number.
    public var id: String?
    /// The names of the properties that the element gives a value to.
    public var properties: [String] = []
    /// The IDs of elements elsewhere on the page whose properties belong to this item too.
    public var references: [String] = []

    public init() {}

    /// Reads the attributes of an element.
    ///
    /// - Parameter block: The element on the page.
    public init(of block: BlockNode) {
        isItem = block.props[MicrodataAttribute.itemscope.rawValue] != nil
        types = Self.tokens(block, .itemtype)
        id = Self.text(block, .itemid)?.trimmingCharacters(in: .whitespacesAndNewlines)
        properties = Self.tokens(block, .itemprop)
        references = Self.tokens(block, .itemref)
    }

    public var isEmpty: Bool { self == Microdata() }

    static func text(_ block: BlockNode, _ attribute: MicrodataAttribute) -> String? {
        switch block.props[attribute.rawValue] {
        case .string(let value): value
        case nil: nil
        case .some: ""
        }
    }

    /// The words of a value that is a list with spaces between, each one once.
    private static func tokens(_ block: BlockNode, _ attribute: MicrodataAttribute) -> [String] {
        var seen: Set<String> = []
        return (text(block, attribute) ?? "").split(whereSeparator: \.isWhitespace).map(String.init)
            .filter { seen.insert($0).inserted }
    }
}

/// The value that a property gets from its element. Which part of the element it comes from depends on
/// the element, not on the owner.
public enum MicrodataValue: Equatable, Sendable {
    /// The element is an item of its own, such as the address of a business.
    case item
    /// The value of the named attribute, or `nil` when the element doesn't have it.
    case attribute(name: String, value: String?)
    /// The words in the element.
    case text(String)
}

/// One attribute that an edit of the microdata sets, or removes when `value` is `nil`.
public struct MicrodataEdit: Equatable, Sendable {
    public let attribute: MicrodataAttribute
    public let value: String?

    public init(_ attribute: MicrodataAttribute, _ value: String?) {
        self.attribute = attribute
        self.value = value
    }
}

extension Microdata {
    /// Ends the item, and takes away what only an item can have.
    public mutating func endItem() {
        (isItem, types, id, references) = (false, [], nil, [])
    }

    /// Makes the element an item of `types`. An address that identifies the thing goes away with its type.
    public mutating func startItem(of types: [String]) {
        if types.isEmpty, !self.types.isEmpty { id = nil }
        (isItem, self.types) = (true, types)
    }

    /// The edits that make `self` of `current`, and none for what stays the same. After each of them the
    /// element still follows the standard: an item starts before its type, and ends after it.
    ///
    /// - Parameter current: The element as it is on the page now.
    /// - Returns: The edits in the order to make them.
    public func edits(from current: BlockNode) -> [MicrodataEdit] {
        let before = Microdata(of: current)

        func edit(_ attribute: MicrodataAttribute, _ new: [String], _ old: [String]) -> MicrodataEdit? {
            if new == old { return nil }
            return MicrodataEdit(attribute, new.isEmpty ? nil : new.joined(separator: " "))
        }
        // An attribute with no value has no form of its own in an edit, and an empty value means the same.
        let scope: MicrodataEdit? = isItem == before.isItem ? nil : MicrodataEdit(.itemscope, isItem ? "" : nil)
        let type = edit(.itemtype, types, before.types)
        let id = edit(.itemid, id.map { [$0] } ?? [], before.id.map { [$0] } ?? [])
        let references = edit(.itemref, references, before.references)
        let properties = edit(.itemprop, properties, before.properties)
        let inOrder = isItem ? [scope, type, id, references, properties] : [id, type, references, scope, properties]
        // The type ends after the address that needs it.
        let typeEnds = type != nil && type?.value == nil
        return (isItem && typeEnds ? [scope, id, type, references, properties] : inOrder).compactMap { $0 }
    }
}

// MARK: - On a page

extension BlockModel {
    /// The block that holds each block, for the blocks that are in another one.
    private var parents: [BlockId: BlockId] {
        var parents: [BlockId: BlockId] = [:]
        for (id, block) in blocks {
            for child in block.slots.values.joined() { parents[child] = id }
        }
        return parents
    }

    /// The items that the element `id` belongs to: the nearest one around it, and those elsewhere on the
    /// page that refer to it, or to an element around it, by its ID.
    public func microdataItems(holding id: BlockId) -> [BlockId] {
        let parents = parents
        let referring = blocks.values.map { (id: $0.id, microdata: Microdata(of: $0)) }.filter { !$0.microdata.references.isEmpty }
        var items: [BlockId] = []
        var seen: Set<BlockId> = []
        var current: BlockId? = id
        while let here = current, seen.insert(here).inserted, let block = blocks[here] {
            if here != id, Microdata(of: block).isItem {
                items.append(here)
                break
            }
            if case .string(let htmlID)? = block.props["id"] {
                items += referring.filter { $0.id != here && $0.microdata.isItem && $0.microdata.references.contains(htmlID) }
                    .map(\.id).sorted()
            }
            current = parents[here]
        }
        var unique: Set<BlockId> = []
        return items.filter { unique.insert($0).inserted }
    }

    /// The blocks whose properties belong to the item `id`, in the order of the page.
    public func microdataProperties(ofItem id: BlockId) -> [BlockNode] {
        orderedBlocks.filter { block in
            block.id != id && block.props[MicrodataAttribute.itemprop.rawValue] != nil
                && microdataItems(holding: block.id).contains(id)
        }
    }

    /// The value that a property gets from the element `id`.
    public func microdataValue(of id: BlockId) -> MicrodataValue? {
        guard let block = blocks[id] else { return nil }
        func attribute(_ name: String) -> MicrodataValue {
            .attribute(name: name, value: block.props[name].map { WYSIWYGOpTranslator.stringValue($0) ?? "" })
        }
        if Microdata(of: block).isItem { return .item }
        switch block.componentName.lowercased() {
        case "meta": return attribute("content")
        case "audio", "embed", "iframe", "img", "source", "track", "video": return attribute("src")
        case "a", "area", "link": return attribute("href")
        case "object": return attribute("data")
        case "data", "meter": return attribute("value")
        case "time" where block.props["datetime"] != nil: return attribute("datetime")
        default: return .text(words(in: block).split(whereSeparator: \.isWhitespace).joined(separator: " "))
        }
    }

    /// Whether the page makes the element `id` one time for each thing in a list, such as the products of
    /// a shop: an edit of it then changes all of them.
    public func isRepeated(_ id: BlockId) -> Bool {
        let parents = parents
        var seen: Set<BlockId> = []
        var current = parents[id]
        while let here = current, seen.insert(here).inserted, let block = blocks[here] {
            // A block of the page's own code. An element, a component and words each have a name or a text.
            if block.kind == .element, block.componentName.isEmpty, block.richText == nil { return true }
            current = parents[here]
        }
        return false
    }
}

// MARK: - What is wrong

/// A reason why a search engine can't use the microdata of an element, or reads something else in it than
/// the owner means.
public enum MicrodataProblem: Equatable, Hashable, Sendable {
    /// The element has this attribute, but doesn't start an item.
    case needsItem(MicrodataAttribute)
    /// The item has an address of its own, but no type.
    case idNeedsType
    /// The type isn't a whole address, such as `https://schema.org/Person`.
    case typeIsNotAnAddress(String)
    /// The item has types from more than one vocabulary.
    case typesDoNotMatch
    /// No element on the page has this ID.
    case missingReference(String)
    /// The element has properties, but no item holds it.
    case belongsToNoItem
    /// A name that no vocabulary can have: it holds a dot or a colon, and isn't a whole address.
    case invalidProperty(String)
    /// The value is an address, and only elements such as a link or an image give one.
    case needsAddress(String)
    /// The value is words, and an element such as a link gives its address, not its words.
    case givesAddress(String)
    /// The value is a date or a time, and the words in the element aren't one that a program reads.
    case needsDate(String)
    /// The element doesn't have the attribute that the value comes from.
    case noValue(attribute: String)
}

extension BlockModel {
    /// What is wrong with the microdata of the element `id`, with the rules of the HTML standard.
    ///
    /// - Parameters:
    ///   - id: The element.
    ///   - facts: The page as a browser shows it. Its layout and its blocks can hold an item or an ID that the
    ///     page's own source doesn't have.
    ///   - code: The attributes that the page's code sets. The model has the code and not its value, so nothing
    ///     is said about them.
    public func microdataProblems(
        of id: BlockId, facts: PageFacts = PageFacts(), code: Set<MicrodataAttribute> = []
    ) -> [MicrodataProblem] {
        guard let block = blocks[id] else { return [] }
        let microdata = Microdata(of: block)
        var problems: [MicrodataProblem] = []
        if !microdata.isItem {
            if !code.contains(.itemscope) {
                if !microdata.types.isEmpty { problems.append(.needsItem(.itemtype)) }
                if microdata.id != nil { problems.append(.needsItem(.itemid)) }
                if !microdata.references.isEmpty { problems.append(.needsItem(.itemref)) }
            }
        } else if microdata.id != nil, microdata.types.isEmpty, !code.contains(.itemtype) {
            problems.append(.idNeedsType)
        }
        if !code.contains(.itemtype) {
            let relative = microdata.types.filter { !Self.isWholeAddress($0) }
            problems += relative.map(MicrodataProblem.typeIsNotAnAddress)
            if relative.isEmpty, Set(microdata.types.map(Self.vocabulary)).count > 1 { problems.append(.typesDoNotMatch) }
        }
        if !code.contains(.itemref), !microdata.references.isEmpty, let shown = facts.ids {
            let ids = Set(blocks.values.compactMap { block -> String? in
                if case .string(let value)? = block.props["id"] { value } else { nil }
            }).union(shown)
            problems += microdata.references.filter { !ids.contains($0) }.map(MicrodataProblem.missingReference)
        }
        guard !microdata.properties.isEmpty else { return problems }

        let items = microdataItems(holding: id)
        if items.isEmpty, !facts.held.contains(id) { problems.append(.belongsToNoItem) }
        guard !code.contains(.itemprop) else { return problems }
        problems += microdata.properties.filter { ($0.contains(".") || $0.contains(":")) && !Self.isWholeAddress($0) }
            .map(MicrodataProblem.invalidProperty)
        guard let value = facts.value(of: id, on: self) else { return problems }
        if case .attribute(let name, let text) = value, (text ?? "").isEmpty { problems.append(.noValue(attribute: name)) }

        let types = items.compactMap { blocks[$0] }.flatMap { Microdata(of: $0).types }
        for name in microdata.properties {
            switch (SchemaVocabulary.property(name, of: types)?.value, value) {
            case (.address?, .text): problems.append(.needsAddress(name))
            case (.text?, .attribute("href", let text?)), (.text?, .attribute("src", let text?)):
                // A phone number and an email address are words that a link can hold.
                if !["tel:", "mailto:"].contains(where: text.lowercased().hasPrefix) { problems.append(.givesAddress(name)) }
            case (.date?, .text(let text)) where !Self.isDate(text): problems.append(.needsDate(name))
            case (.date?, .attribute("datetime", let text?)) where !Self.isDate(text): problems.append(.needsDate(name))
            default: break
            }
        }
        return problems
    }

    /// An address that says where it starts: `https:`, or a name such as `urn:isbn:`.
    public static func isWholeAddress(_ text: String) -> Bool {
        guard let scheme = text.firstIndex(of: ":"), text.index(after: scheme) < text.endIndex,
              text[..<scheme].first?.isLetter == true,
              text[..<scheme].allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || "+-.".contains($0)) }),
              !text.contains(where: \.isWhitespace), let url = URL(string: text)
        else { return false }
        return !["http", "https"].contains(text[..<scheme].lowercased()) || url.host?.isEmpty == false
    }

    /// The part of a type's address that all types of its vocabulary have. `http` and `https` name the
    /// same one: schema.org had both.
    private static func vocabulary(_ type: String) -> String {
        let end = type.lastIndex { $0 == "/" || $0 == "#" }
        let base = end.map { String(type[...$0]) } ?? type
        return base.hasPrefix("http:") ? "https:" + base.dropFirst(5) : base
    }

    /// Whether `text` starts with a date or a time as a program writes it: `2027-01-31`, `2027-01-31T19:30`,
    /// `19:30`, or a length of time such as `PT45M`.
    static func isDate(_ text: String) -> Bool {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        let date = #"\d{4,}(-\d{2}(-\d{2})?)?"#
        let time = #"\d{2}:\d{2}(:\d{2}(\.\d+)?)?(Z|[+-]\d{2}:?\d{2})?"#
        let length = #"P(?=.)(\d+Y)?(\d+M)?(\d+W)?(\d+D)?(T(?=\d)(\d+H)?(\d+M)?(\d+(\.\d+)?S)?)?"#
        return text.range(of: "^(\(date)([T ]\(time))?|\(time)|\(length))$", options: .regularExpression) != nil
    }
}
