import Foundation
import Testing
@testable import AnglesiteCore

/// What the inspector reads in the microdata of a page, and what it writes.
@Suite("Microdata")
struct MicrodataTests {
    static func block(
        _ id: BlockId, _ tag: String, _ props: [String: String] = [:], text: String? = nil, children: [BlockId] = [],
        kind: BlockKind = .element
    ) -> BlockNode {
        BlockNode(
            id: id, kind: kind, componentName: tag, props: props.mapValues(PropValue.string),
            slots: children.isEmpty ? [:] : ["default": children], sourceSpan: [0, 0],
            richText: text.map { [RichTextRun(kind: .text, text: $0)] })
    }

    static func page(_ roots: [BlockId], _ blocks: [BlockNode]) -> BlockModel {
        BlockModel(
            path: "src/pages/index.astro", version: "v0", rootIds: roots,
            blocks: Dictionary(uniqueKeysWithValues: blocks.map { ($0.id, $0) }))
    }

    static let business = "https://schema.org/LocalBusiness"

    /// A business with a name, an address of its own, and its phone number in the footer.
    static let shop = page(["s", "f"], [
        block("s", "section", ["itemscope": "", "itemtype": business, "itemref": "phone"], children: ["h", "d", "a"]),
        block("h", "h2", ["itemprop": "name"], text: "Old Quad\n  Bikes"),
        block("d", "div", children: ["i"]),
        block("i", "img", ["itemprop": "image", "src": "/shop.jpg"]),
        block("a", "div", ["itemprop": "address", "itemscope": "", "itemtype": "https://schema.org/PostalAddress"], children: ["l"]),
        block("l", "span", ["itemprop": "addressLocality"], text: "Santa Clara"),
        block("f", "footer", ["id": "phone"], children: ["t"]),
        block("t", "a", ["itemprop": "telephone", "href": "tel:+14085550142"], text: "Call us"),
    ])

    // MARK: - Reading

    @Test("an element's attributes are read with the standard's rules for lists")
    func attributes() {
        let element = Microdata(of: Self.block("x", "p", [
            "itemscope": "", "itemtype": " \(Self.business)\n", "itemid": " urn:isbn:1 ", "itemprop": "name  alternateName name",
        ]))
        #expect(element.isItem)
        #expect(element.types == [Self.business])
        #expect(element.id == "urn:isbn:1")
        #expect(element.properties == ["name", "alternateName"])
        #expect(element.references.isEmpty)
        #expect(Microdata(of: Self.block("y", "p", ["class": "x"])).isEmpty)
    }

    @Test("a property belongs to the nearest item around it, and to an item that refers to it")
    func items() {
        #expect(Self.shop.microdataItems(holding: "h") == ["s"])
        #expect(Self.shop.microdataItems(holding: "i") == ["s"])
        #expect(Self.shop.microdataItems(holding: "a") == ["s"], "an item in an item is a property of the outer one")
        #expect(Self.shop.microdataItems(holding: "l") == ["a"])
        #expect(Self.shop.microdataItems(holding: "t") == ["s"])
        #expect(Self.shop.microdataItems(holding: "s").isEmpty)
        #expect(Self.shop.microdataProperties(ofItem: "s").map(\.id) == ["h", "i", "a", "t"])
    }

    @Test("the value comes from the part of the element that the standard names", arguments: [
        ("meta", ["content": "$$"], MicrodataValue.attribute(name: "content", value: "$$")),
        ("img", ["src": "/a.png"], .attribute(name: "src", value: "/a.png")),
        ("iframe", [:], .attribute(name: "src", value: nil)),
        ("a", ["href": "/menu"], .attribute(name: "href", value: "/menu")),
        ("object", ["data": "/a.pdf"], .attribute(name: "data", value: "/a.pdf")),
        ("data", ["value": "42"], .attribute(name: "value", value: "42")),
        ("meter", ["value": "4"], .attribute(name: "value", value: "4")),
        ("time", ["datetime": "2027-01-31"], .attribute(name: "datetime", value: "2027-01-31")),
        ("time", [:], .text("Words here")),
        ("h1", [:], .text("Words here")),
        ("img", ["src": "/a.png", "itemscope": ""], .item),
    ] as [(String, [String: String], MicrodataValue)])
    func value(tag: String, props: [String: String], expected: MicrodataValue) {
        let page = Self.page(["x"], [Self.block("x", tag, props, text: "Words  here")])
        #expect(page.microdataValue(of: "x") == expected)
    }

    @Test("an element in a list that the page's code makes is repeated")
    func repeated() {
        let page = Self.page(["u"], [
            Self.block("u", "ul", children: ["e"]), Self.block("e", "", children: ["l"]), Self.block("l", "li"),
        ])
        #expect(page.isRepeated("l"))
        #expect(!page.isRepeated("u"))
        #expect(!Self.shop.isRepeated("l"))
    }

    // MARK: - Problems

    private func problems(
        _ props: [String: String], tag: String = "p", text: String = "Words", in type: String? = nil,
        facts: PageFacts = PageFacts(), code: Set<MicrodataAttribute> = []
    ) -> [MicrodataProblem] {
        var item = ["itemscope": ""]
        item["itemtype"] = type.map { SchemaVocabulary.base + $0 }
        let page = Self.page(["o"], [
            Self.block("o", "section", type == nil ? [:] : item, children: ["x"]), Self.block("x", tag, props, text: text),
        ])
        return page.microdataProblems(of: "x", facts: facts, code: code)
    }

    @Test("correct microdata has no problems")
    func noProblems() {
        for id in Self.shop.blocks.keys { #expect(Self.shop.microdataProblems(of: id).isEmpty, "\(id)") }
        #expect(problems(["class": "x"]).isEmpty)
    }

    @Test("an attribute that only an item can have needs an item")
    func needsItem() {
        #expect(problems(["itemtype": Self.business, "itemid": "urn:x:1", "itemref": "o"])
            == [.needsItem(.itemtype), .needsItem(.itemid), .needsItem(.itemref)])
        #expect(problems(["itemscope": "", "itemid": "urn:x:1"]) == [.idNeedsType])
    }

    @Test("a type is a whole address, and two types are of one vocabulary")
    func types() {
        #expect(problems(["itemscope": "", "itemtype": "Person"]) == [.typeIsNotAnAddress("Person")])
        #expect(problems(["itemscope": "", "itemtype": "https://schema.org/Product http://schema.org/Book"]).isEmpty)
        #expect(problems(["itemscope": "", "itemtype": "https://schema.org/Product https://example.com/Bike"]) == [.typesDoNotMatch])
    }

    @Test("a property needs an item around it and a name that can be one")
    func properties() {
        #expect(problems(["itemprop": "name"]) == [.belongsToNoItem])
        #expect(problems(["itemprop": "schema:name"], in: "Person") == [])
        #expect(problems(["itemprop": "schema.name"], in: "Person") == [.invalidProperty("schema.name")])
        #expect(problems(["itemprop": "https://example.com/gears"], in: "Product").isEmpty)
    }

    @Test("a value that a search engine can't use is a problem")
    func values() {
        #expect(problems(["itemprop": "image"], in: "Product") == [.needsAddress("image")])
        #expect(problems(["itemprop": "image"], tag: "img", in: "Product") == [.noValue(attribute: "src")])
        #expect(problems(["itemprop": "name", "href": "/bob"], tag: "a", in: "Person") == [.givesAddress("name")])
        #expect(problems(["itemprop": "email", "href": "MAILTO:a@example.com"], tag: "a", in: "Person").isEmpty)
        #expect(problems(["itemprop": "startDate"], text: "next Friday", in: "Event") == [.needsDate("startDate")])
        #expect(problems(["itemprop": "startDate"], text: "2027-02-05", in: "MusicEvent").isEmpty)
        #expect(problems(["itemprop": "startDate", "datetime": "2027-02-05T19:30"], tag: "time", text: "Friday", in: "Event").isEmpty)
        #expect(problems(["itemprop": "totalTime", "datetime": "PT1H30M"], tag: "time", in: "Recipe").isEmpty)
    }

    @Test("what the page's code, its layout or its blocks give is not a problem")
    func fromElsewhere() {
        #expect(problems(["itemscope": "", "itemtype": "type"], code: [.itemtype]).isEmpty)
        #expect(problems(["itemtype": Self.business], code: Set(MicrodataAttribute.allCases)).isEmpty)
        #expect(problems(["itemprop": "a.b"], in: "Event", code: [.itemprop]).isEmpty)
        #expect(problems(["itemprop": "startDate"], text: "", in: "Event", facts: PageFacts(values: ["x": "2027-02-06"])).isEmpty)
        #expect(problems(["itemprop": "name"], facts: PageFacts(held: ["x"])).isEmpty)

        let item = ["itemscope": "", "itemref": "main gone"]
        #expect(problems(item).isEmpty, "the page wasn't read")
        #expect(problems(item, facts: PageFacts(ids: ["main"])) == [.missingReference("gone")])
        #expect(problems(item, facts: PageFacts(ids: ["main"]), code: [.itemref]).isEmpty)
    }

    // MARK: - Edits

    private func edits(_ props: [String: String], _ change: (inout Microdata) -> Void) -> [String] {
        let block = Self.block("x", "p", props)
        var microdata = Microdata(of: block)
        change(&microdata)
        return microdata.edits(from: block).map { "\($0.attribute.rawValue)=\($0.value ?? "-")" }
    }

    @Test("a new item gets its start before its type")
    func startItem() {
        #expect(edits([:]) { $0.startItem(of: [Self.business]) } == ["itemscope=", "itemtype=\(Self.business)"])
    }

    @Test("an item ends with all that only an item can have, and stays a property")
    func endItem() {
        let item = ["itemscope": "", "itemtype": Self.business, "itemid": "urn:x:1", "itemref": "a", "itemprop": "address"]
        #expect(edits(item) { $0.endItem() } == ["itemid=-", "itemtype=-", "itemref=-", "itemscope=-"])
        #expect(edits(item) { $0.startItem(of: []) } == ["itemid=-", "itemtype=-"])
        #expect(edits(item) { $0.startItem(of: ["https://schema.org/Person"]) } == ["itemtype=https://schema.org/Person"])
    }

    @Test("what stays the same is not written again")
    func noEdits() {
        #expect(edits(["itemprop": " name  url"]) { _ in }.isEmpty)
        #expect(edits(["itemprop": "name"]) { $0.properties.append("url") } == ["itemprop=name url"])
        #expect(edits(["itemprop": "name"]) { $0.properties = [] } == ["itemprop=-"])
        #expect(edits(["itemprop": ""]) { _ in }.isEmpty)
    }

    @Test("a change of one thing leaves the rest as the owner wrote it, also when it isn't correct")
    func onlyWhatChanged() {
        let person = ["itemtype": "https://schema.org/Person", "itemref": "a", "itemprop": "author"]
        #expect(edits(person) { $0.properties = ["editor"] } == ["itemprop=editor"])
        #expect(edits(["itemscope": "", "itemid": "urn:x:1"]) { $0.references = ["a"] } == ["itemref=a"])
        #expect(edits(person) { $0.endItem() } == ["itemtype=-", "itemref=-"])
    }

    // MARK: - The vocabulary

    @Test("a type's own properties come after its name, and a specific type has those of the general one")
    func vocabulary() {
        let shop = SchemaVocabulary.properties(of: ["http://schema.org/BikeStore"]).map(\.name)
        #expect(shop.prefix(3) == ["name", "telephone", "address"])
        #expect(shop.count == Set(shop).count)
        #expect(SchemaVocabulary.properties(of: ["https://schema.org/Bakery"]).contains { $0.name == "servesCuisine" })
        #expect(SchemaVocabulary.properties(of: ["https://schema.org/Volcano"]).map(\.name).prefix(2) == ["name", "description"])
        #expect(SchemaVocabulary.properties(of: ["https://example.com/Bike"]).isEmpty)
    }

    @Test("an owner can type a type as words, as a name or as an address")
    func typeAddress() {
        #expect(SchemaVocabulary.typeAddress(from: "local business") == Self.business)
        #expect(SchemaVocabulary.typeAddress(from: " hvacbusiness ") == "https://schema.org/HVACBusiness")
        #expect(SchemaVocabulary.typeAddress(from: "Volcano") == "https://schema.org/Volcano")
        #expect(SchemaVocabulary.typeAddress(from: "https://example.com/Bike") == "https://example.com/Bike")
        #expect(SchemaVocabulary.typeAddress(from: "a/b") == nil)
        #expect(SchemaVocabulary.typeAddress(from: "  ") == nil)
    }

    @Test("a name of the vocabulary reads as words", arguments: [
        ("BarOrPub", "Bar Or Pub"), ("HVACBusiness", "HVAC Business"), ("telephone", "Telephone"), ("NGO", "NGO"),
        ("FAQPage", "FAQ Page"), ("priceCurrency", "Price Currency"),
    ])
    func words(name: String, expected: String) {
        #expect(SchemaVocabulary.words(of: name) == expected)
    }

    // MARK: - The page's own code

    @Test("the page's code locks an attribute, and so does one that the site's tools measure wrong")
    func locked() {
        func locked(_ markup: String) -> Set<MicrodataAttribute>? { AstroMarkup.microdataSource(onTagOf: markup)?.locked }
        #expect(locked(#"<section itemscope itemtype="https://schema.org/Person">"#) == [])
        #expect(locked("<p>") == [])
        #expect(locked("<section itemscope itemtype={type}>") == [.itemtype])
        #expect(locked("<section {...rest}>") == Set(MicrodataAttribute.allCases))
        #expect(locked("no tag") == nil)
        // A new attribute goes after the last one.
        #expect(locked(#"<a itemprop="url" href="/?a=1&amp;b=2">"#) == [.itemscope, .itemtype, .itemid, .itemref])
        #expect(locked(#"<a href="/?a=1&amp;b=2" itemprop="url">"#) == [])
        #expect(locked("<a itemprop=url>") == Set(MicrodataAttribute.allCases))
        #expect(locked(#"<a class = "x">"#) == Set(MicrodataAttribute.allCases))
        #expect(locked("<a {title}>") == Set(MicrodataAttribute.allCases))

        func code(_ markup: String) -> Set<MicrodataAttribute>? { AstroMarkup.microdataSource(onTagOf: markup)?.code }
        #expect(code("<section itemscope itemtype={type} itemprop=name>") == [.itemtype])
        #expect(code("<section {...rest}>") == Set(MicrodataAttribute.allCases))
    }
}
