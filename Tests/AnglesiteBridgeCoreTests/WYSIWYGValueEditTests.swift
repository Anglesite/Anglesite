import Foundation
import Testing
@testable import AnglesiteBridgeCore

@Suite("Dates and readings in a text (#2831)")
struct WYSIWYGValueEditTests {
    @Test("decodes the reply, with and without a value")
    func decodesContext() {
        var reply: [String: Any] = ["value": "2027-01-01", "text": "New Year", "rect": ["x": 1, "y": 2, "width": 3, "height": 4]]
        #expect(WYSIWYGValueEdit.Context(jsReply: reply) == .init(
            value: "2027-01-01", text: "New Year", rect: .init(x: 1, y: 2, width: 3, height: 4)))
        reply["value"] = NSNull()
        #expect(WYSIWYGValueEdit.Context(jsReply: reply)?.value == nil)
        #expect(WYSIWYGValueEdit.Context(jsReply: NSNull()) == nil)
    }

    private func ruby(_ value: String? = nil, _ text: String = "東京", readings: [(String, String)] = [], characters: [String] = ["東", "京"]) throws
        -> WYSIWYGValueEdit.RubyFields {
        var reply: [String: Any] = ["text": text, "rect": ["x": 1, "y": 2, "width": 3, "height": 4], "characters": characters]
        if let value { reply["value"] = value }
        if !readings.isEmpty { reply["readings"] = readings.map { ["text": $0.0, "value": $0.1] } }
        return .init(try #require(WYSIWYGValueEdit.Context(jsReply: reply)))
    }

    @Test("one reading goes over all of the text")
    func wholeReading() throws {
        var fields = try ruby("とうきょう")
        #expect(!fields.isSplit && fields.canSplit)
        #expect(fields.whole == "とうきょう")
        fields.whole = " Tōkyō "
        #expect(fields.value == .text("Tōkyō"))
        #expect(fields.value?.jsValue as? String == "Tōkyō")
        fields.whole = " "
        #expect(fields.value == nil)
        #expect(try !ruby(nil, "東", characters: ["東"]).canSplit)
    }

    @Test("each character has its own reading, and can have none")
    func splitReadings() throws {
        var fields = try ruby("とり", "取り", readings: [("取", "と"), ("り", "")], characters: ["取", "り"])
        #expect(fields.isSplit)
        #expect(fields.value == .readings([.init(text: "取", value: "と"), .init(text: "り", value: "")]))
        #expect(fields.value?.jsValue as? [[String: String]] == [["text": "取", "value": "と"], ["text": "り", "value": ""]])
        fields.parts[0].value = ""
        #expect(fields.value == nil)
    }

    @Test("the other way keeps what was typed, where it can show it")
    func changesTheWay() throws {
        var fields = try ruby("とう きょう")
        fields.split(true)
        #expect(fields.parts.map(\.value) == ["とう", "きょう"])
        fields.whole = ""
        fields.split(false)
        #expect(fields.whole == "とうきょう")
        fields = try ruby("とうきょう")
        fields.split(true)
        #expect(fields.parts.map(\.value) == ["", ""])
    }

    @Test("a date, and a date with a time, go in the fields and come back the same", arguments: [
        ("2027-01-01", false), ("2028-02-29", false), ("0999-12-31", false), ("2027-07-04T18:30", true), ("2027-07-04T00:05", true),
    ])
    func dates(attribute: String, hasTime: Bool) throws {
        let value = try #require(WYSIWYGValueEdit.DateValue(attribute: attribute))
        #expect(value.hasTime == hasTime)
        #expect(value.attribute() == attribute)
    }

    @Test("another form of time isn't for the date fields", arguments: [
        "", "2027", "2027-01", "2027-W05", "PT2H", "18:30", "2027-02-30", "2027-07-04T18:30Z", "2027-07-04T18:30:15",
    ])
    func otherForms(attribute: String) {
        #expect(WYSIWYGValueEdit.DateValue(attribute: attribute) == nil)
    }
}
