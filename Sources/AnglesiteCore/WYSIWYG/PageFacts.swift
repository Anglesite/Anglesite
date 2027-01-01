import Foundation

/// What the page says when a browser shows it: the values that the page's code makes, and what the page already
/// tells search engines as JSON-LD. The site's layouts write JSON-LD for posts, events, reviews, the résumé and
/// the business details. Microdata that says something else about the same thing makes search engines trust
/// neither of them.
public struct PageFacts: Equatable, Sendable {
    /// One thing that the page describes, such as the business.
    struct Thing: Equatable, Sendable {
        var types: [String] = []
        var texts: [String: [String]] = [:]
        var things: [String: [Thing]] = [:]
    }

    let things: [Thing]
    private let values: [BlockId: String]
    /// The IDs that an item refers to and that are on the page. `nil` when the page wasn't read.
    let ids: Set<String>?
    /// The elements that are in an item, also in one of the layout or of a block.
    let held: Set<BlockId>

    /// A fact that the microdata and the JSON-LD of a page give differently.
    public struct Difference: Equatable, Hashable, Sendable {
        /// The element that gives the value in the microdata.
        public let block: BlockId
        /// The name of the property.
        public let property: String
        /// The value in the JSON-LD.
        public let value: String
    }

    /// Reads the text of each JSON-LD script of a page. One that isn't JSON says nothing.
    ///
    /// - Parameters:
    ///   - scripts: The text of each `<script type="application/ld+json">`, in any order.
    ///   - values: What the elements that are on the page one time give as the value of a property.
    ///   - ids: The IDs that an item refers to and that are on the page. `nil` when the page wasn't read.
    ///   - held: The elements that are in an item, also in one that the page's own source doesn't have.
    public init(
        scripts: [String] = [], values: [BlockId: String] = [:], ids: Set<String>? = nil, held: Set<BlockId> = []
    ) {
        (self.values, self.ids, self.held) = (values, ids, held)
        things = scripts.flatMap { script -> [Thing] in
            (try? JSONSerialization.jsonObject(with: Data(script.utf8))).map(Self.things) ?? []
        }
    }

    private static func things(in json: Any) -> [Thing] {
        if let list = json as? [Any] { return list.flatMap(things) }
        guard let object = json as? [String: Any] else { return [] }
        if let graph = object["@graph"] { return things(in: graph) }
        return [thing(object)]
    }

    private static func thing(_ object: [String: Any]) -> Thing {
        var thing = Thing()
        for (name, value) in object {
            let values = value as? [Any] ?? [value]
            if name == "@type" {
                thing.types = values.compactMap { $0 as? String }
            } else if !name.hasPrefix("@") {
                let texts = values.compactMap { value -> String? in
                    if let text = value as? String { return text }
                    return (value as? NSNumber)?.stringValue
                }
                let things = values.compactMap { $0 as? [String: Any] }.map(Self.thing)
                if !texts.isEmpty { thing.texts[name] = texts }
                if !things.isEmpty { thing.things[name] = things }
            }
        }
        return thing
    }
}

// MARK: - Values

extension PageFacts {
    /// The value that a property gets from the element `id`: the one on the page, where it was read. The page's
    /// source alone doesn't tell words from code that makes words.
    ///
    /// - Returns: `nil` also for an element that the page repeats, because each one has its own value.
    public func value(of id: BlockId, on model: BlockModel) -> MicrodataValue? {
        let written = model.microdataValue(of: id)
        switch (written, values[id]) {
        case (.attribute(let name, _), let value?): return .attribute(name: name, value: value)
        case (.text, let value?):
            return .text(value.split(whereSeparator: \.isWhitespace).joined(separator: " "))
        case (.attribute, nil), (.text, nil): return model.isRepeated(id) ? nil : written
        default: return written
        }
    }
}

// MARK: - Comparison

extension PageFacts {
    /// The properties that are compared. Each has one right value, and two correct ways to write it look the
    /// same after ``isSame(_:_:property:)``. The others can differ with no contradiction: another picture,
    /// "CA" and "California", or hours in words.
    private static let compared: Set<String> = [
        "name", "legalName", "headline", "telephone", "email", "streetAddress", "addressLocality", "postalCode",
        "startDate", "endDate", "datePublished", "dateModified", "price", "priceCurrency", "ratingValue", "isbn", "sku",
    ]

    /// The types that a page is about: two of them on one page are the same thing, also when their names
    /// differ. A page can list more than one event or product, and those need the same name.
    private static let onePerPage: Set<String> = ["LocalBusiness", "Organization", "Article"]

    /// What to say about the selected element `id`. An item on its own has all of its differences, and another
    /// element has those of its own value.
    ///
    /// - Parameters:
    ///   - id: The element that is selected.
    ///   - model: The page.
    /// - Returns: `nil` when the JSON-LD says nothing about it, and an empty list when the page says the same
    ///   about this thing two times.
    public func differences(for id: BlockId, on model: BlockModel) -> [Difference]? {
        guard let block = model.blocks[id] else { return nil }
        let holders = model.microdataItems(holding: id)
        if holders.isEmpty { return Microdata(of: block).isItem ? differences(fromItem: id, on: model) : nil }

        var found: [Difference] = []
        var seen: Set<BlockId> = []
        var open = holders
        while let item = open.popLast() {
            guard seen.insert(item).inserted else { continue }
            let outer = model.microdataItems(holding: item)
            if outer.isEmpty {
                found += (differences(fromItem: item, on: model) ?? []).filter { $0.block == id && !found.contains($0) }
            }
            open += outer
        }
        return found.isEmpty ? nil : found
    }

    /// Whether the JSON-LD describes the same thing as the item `id`, and where the two differ. `nil` when it
    /// says nothing about that thing.
    ///
    /// - Parameters:
    ///   - id: The element that is the item.
    ///   - model: The page.
    /// - Returns: The differences, or an empty list when the two say the same.
    func differences(fromItem id: BlockId, on model: BlockModel) -> [Difference]? {
        guard let item = model.blocks[id] else { return nil }
        let types = Microdata(of: item).types.compactMap(SchemaVocabulary.typeName)
        let fitting = things.filter { $0.types.contains { other in types.contains { Self.isRelated($0, other) } } }
        guard !fitting.isEmpty else { return nil }

        let properties = self.properties(ofItem: id, on: model)
        let names = (properties["name"] ?? []) + (properties["headline"] ?? [])
        let named = fitting.first { thing in
            let others = (thing.texts["name"] ?? []) + (thing.texts["headline"] ?? [])
            return names.contains { name in others.contains { Self.isSame(name.value, $0, property: "name") } }
        }
        guard let thing = named ?? (fitting.count == 1 && Self.isOnePerPage(types, on: model) ? fitting[0] : nil)
        else { return nil }
        return differences(from: thing, properties, on: model, depth: 0)
    }

    private typealias Properties = [String: [(block: BlockId, value: String)]]

    private func properties(ofItem id: BlockId, on model: BlockModel) -> Properties {
        var properties: Properties = [:]
        for block in model.microdataProperties(ofItem: id) {
            let value: String
            switch self.value(of: block.id, on: model) {
            case .text(let text): value = text
            case .attribute(_, let text): value = text ?? ""
            case .item: value = "" // its own properties are compared
            case nil: continue
            }
            for name in Microdata(of: block).properties { properties[name, default: []].append((block.id, value)) }
        }
        return properties
    }

    private func differences(
        from thing: Thing, _ properties: Properties, on model: BlockModel, depth: Int
    ) -> [Difference] {
        properties.sorted { $0.key < $1.key }.flatMap { name, values -> [Difference] in
            if let inner = thing.things[name]?.first, depth < 4 {
                return values.filter { model.microdataValue(of: $0.block) == .item }.flatMap { value in
                    differences(from: inner, self.properties(ofItem: value.block, on: model), on: model, depth: depth + 1)
                }
            }
            guard Self.compared.contains(name), let others = thing.texts[name], let first = others.first else { return [] }
            let isThere = values.contains { value in others.contains { Self.isSame(value.value, $0, property: name) } }
            return isThere ? [] : values.filter { !$0.value.isEmpty }
                .map { Difference(block: $0.block, property: name, value: first) }
        }
    }

    /// Whether two types can describe one thing: they are the same, or one is a more general kind of the other.
    private static func isRelated(_ type: String, _ other: String) -> Bool {
        SchemaVocabulary.generalTypes(of: type).contains(other) || SchemaVocabulary.generalTypes(of: other).contains(type)
    }

    private static func isOnePerPage(_ types: [String], on model: BlockModel) -> Bool {
        func isMain(_ types: [String]) -> Bool {
            types.contains { !SchemaVocabulary.generalTypes(of: $0).isDisjoint(with: onePerPage) }
        }
        guard isMain(types) else { return false }
        let items = model.blocks.values.filter { block in
            let microdata = Microdata(of: block)
            return microdata.isItem && microdata.properties.isEmpty && isMain(microdata.types.compactMap(SchemaVocabulary.typeName))
        }
        return items.count == 1
    }

    /// Whether two values of `property` mean the same.
    static func isSame(_ value: String, _ other: String, property: String) -> Bool {
        switch property {
        case "telephone":
            let digits = [value, other].map { $0.filter(\.isNumber) }
            // With and without the country's number.
            return digits[0].hasSuffix(digits[1]) || digits[1].hasSuffix(digits[0])
        case "email":
            return plain(value.replacingOccurrences(of: "mailto:", with: "")) == plain(other.replacingOccurrences(of: "mailto:", with: ""))
        case "startDate", "endDate", "datePublished", "dateModified":
            return isSameDate(value, other)
        case "price", "ratingValue":
            if let number = Double(value), let otherNumber = Double(other) { return number == otherNumber }
            return plain(value) == plain(other)
        case "isbn":
            return value.filter { $0 != "-" } == other.filter { $0 != "-" }
        default:
            return plain(value) == plain(other)
        }
    }

    private static func plain(_ text: String) -> String {
        text.split(whereSeparator: \.isWhitespace).joined(separator: " ").lowercased()
    }

    /// A date that can't be read isn't called different: the note about that is another one.
    private static func isSameDate(_ value: String, _ other: String) -> Bool {
        guard let date = instant(value), let otherDate = instant(other) else { return true }
        // A day, or a time with no zone, can be another day in the other one's zone.
        let slack: TimeInterval = date.isExact && otherDate.isExact ? 60 : 24 * 60 * 60
        return abs(date.date.timeIntervalSince(otherDate.date)) <= slack
    }

    private static func instant(_ text: String) -> (date: Date, isExact: Bool)? {
        let text = text.trimmingCharacters(in: .whitespacesAndNewlines)
        for hasFraction in [true, false] {
            if let date = try? Date(text, strategy: Date.ISO8601FormatStyle(includingFractionalSeconds: hasFraction)) {
                return (date, true)
            }
        }
        // To the minute, as an owner writes it.
        if let minutes = text.range(of: #"^\d{4}-\d{2}-\d{2}T\d{2}:\d{2}(?=Z|[+-])"#, options: .regularExpression),
           let date = try? Date(text[minutes] + ":00" + text[minutes.upperBound...], strategy: .iso8601) {
            return (date, true)
        }
        guard text.count >= 10 else { return nil }
        return (try? Date(text.prefix(10) + "T12:00:00Z", strategy: .iso8601)).map { ($0, false) }
    }
}
