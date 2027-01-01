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
