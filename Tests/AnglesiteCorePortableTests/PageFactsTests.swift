import Foundation
import Testing
@testable import AnglesiteCore

/// Microdata must not contradict what the page already tells search engines.
@Suite("Microdata and the page's JSON-LD")
struct PageFactsTests {
    private typealias Microdata = MicrodataTests

    /// As `visit.ts` of the template writes it.
    private static let business = """
        {"@context":"https://schema.org","@type":"LocalBusiness","name":"Old Quad Bikes","telephone":"(408) 555-0142",
         "address":{"@type":"PostalAddress","streetAddress":"1 Main Street","postalCode":"95050"},"openingHours":["Tu-Fr 10:00-18:00"]}
        """

    private static func page(name: String = "Old Quad Bikes", phone: String = "tel:+14085550142", code: String = "95050", type: String = "BikeStore") -> BlockModel {
        Microdata.page(["s"], [
            Microdata.block("s", "section", ["itemscope": "", "itemtype": SchemaVocabulary.base + type], children: ["n", "t", "a", "o"]),
            Microdata.block("n", "h2", ["itemprop": "name"], text: name),
            Microdata.block("t", "a", ["itemprop": "telephone", "href": phone], text: "Call"),
            Microdata.block("a", "div", ["itemprop": "address", "itemscope": "", "itemtype": "https://schema.org/PostalAddress"], children: ["c"]),
            Microdata.block("c", "span", ["itemprop": "postalCode"], text: code),
            Microdata.block("o", "p", ["itemprop": "openingHours"], text: "Tuesday to Friday, 10 to 6"),
        ])
    }

    private func differences(_ page: BlockModel, _ scripts: String...) -> [String]? {
        PageFacts(scripts: scripts).differences(for: "s", on: page)?.map { "\($0.block) \($0.property) \($0.value)" }
    }

    @Test("an element in the item has only the differences of its own value")
    func ofOneElement() {
        let facts = PageFacts(scripts: [Self.business])
        let page = Self.page(phone: "tel:+14085550199", code: "95051")
        #expect(facts.differences(for: "c", on: page)?.map(\.property) == ["postalCode"])
        #expect(facts.differences(for: "t", on: page)?.map(\.property) == ["telephone"])
        #expect(facts.differences(for: "n", on: page) == nil)
        #expect(facts.differences(for: "a", on: page) == nil)
    }

    @Test("the value is the one on the page, and a repeated element has no single one")
    func values() {
        let page = Microdata.page(["s"], [
            Microdata.block("s", "section", ["itemscope": "", "itemtype": "https://schema.org/Event"], children: ["d", "e"]),
            Microdata.block("d", "time", ["itemprop": "startDate", "datetime": "event.date"]),
            Microdata.block("e", "", children: ["l"]), Microdata.block("l", "span", ["itemprop": "name"]),
        ])
        #expect(page.microdataProblems(of: "d") == [.needsDate("startDate")], "the source alone can't tell code from a date")
        let facts = PageFacts(values: ["d": "2027-02-06"])
        #expect(facts.value(of: "d", on: page) == .attribute(name: "datetime", value: "2027-02-06"))
        #expect(page.microdataProblems(of: "d", value: facts.value(of: "d", on: page)).isEmpty)
        #expect(facts.value(of: "l", on: page) == nil)
        #expect(PageFacts(values: ["l": " Bike\n Night "]).value(of: "l", on: page) == .text("Bike Night"))
        #expect(facts.value(of: "s", on: page) == .item)
    }

    @Test("the same facts in other forms are no difference")
    func same() {
        #expect(differences(Self.page(), Self.business) == [])
        #expect(differences(Self.page(name: "old quad  bikes", phone: "tel:4085550142"), Self.business) == [])
    }

    @Test("another value is a difference, also in the address")
    func different() {
        #expect(differences(Self.page(phone: "tel:+14085550199", code: "95051"), Self.business)
            == ["c postalCode 95050", "t telephone (408) 555-0142"])
        #expect(differences(Self.page(name: "Old Quad Cycles"), Self.business) == ["n name Old Quad Bikes"])
    }

    @Test("a page with no JSON-LD about the thing says nothing")
    func noFacts() {
        #expect(differences(Self.page()) == nil)
        #expect(differences(Self.page(), "not JSON", "[]", "3") == nil)
        #expect(differences(Self.page(), #"{"@type":"Person","name":"Old Quad Bikes"}"#) == nil)
        #expect(differences(Self.page(), #"{"@graph":[{"@type":["Thing2"]},\#(Self.business)]}"#) == [])
    }

    @Test("two events are the same one only with the same name")
    func events() {
        func page(_ name: String, _ start: String) -> BlockModel {
            Microdata.page(["s"], [
                Microdata.block("s", "article", ["itemscope": "", "itemtype": "https://schema.org/Event"], children: ["n", "d"]),
                Microdata.block("n", "h2", ["itemprop": "name"], text: name),
                Microdata.block("d", "time", ["itemprop": "startDate", "datetime": start], text: "Friday"),
            ])
        }
        let event = #"{"@type":"Event","name":"Bike Night","startDate":"2027-02-06T03:30:00.000Z"}"#
        #expect(differences(page("Repair Class", "2027-03-01"), event) == nil)
        #expect(differences(page("Bike Night", "2027-02-05T19:30-08:00"), event) == [])
        #expect(differences(page("Bike Night", "2027-02-05"), event) == [])
        #expect(differences(page("Bike Night", "2027-02-05T18:30-08:00"), event) == ["d startDate 2027-02-06T03:30:00.000Z"])
        #expect(differences(page("Bike Night", "2027-02-12"), event) == ["d startDate 2027-02-06T03:30:00.000Z"])
        #expect(differences(page("Bike Night", "Friday"), event) == [], "another note says that it isn't a date")
    }
}
