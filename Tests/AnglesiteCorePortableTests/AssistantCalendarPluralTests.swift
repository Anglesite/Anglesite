import Foundation
import Testing

/// #2344 item 5: the social-calendar card says "the next week" for one week. That variant lives
/// only in the app's string catalog, which no SwiftPM test target processes (`String(localized:)`
/// in a test binary looks in the test bundle, not the app's), so a copy test can't see it. This
/// reads the catalog itself — in the portable target so Linux CI runs it too — and checks that
/// the plural variants exist and that the app's copy still asks for that key. On a Mac,
/// `AssistantCalendarPluralRuntimeTests` (AnglesiteAppTests, #2372) compiles the catalog and checks
/// that Foundation picks the variant at run time.
@Suite("Social calendar card plural")
struct AssistantCalendarPluralTests {
    private static let key = "A posting calendar for the next %lld weeks."

    private static var appSources: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/AnglesiteApp")
    }

    @Test("the catalog says 'the next week' for one week and keeps the count for more")
    func pluralVariants() throws {
        let data = try Data(contentsOf: Self.appSources.appendingPathComponent("Localizable.xcstrings"))
        let catalog = try #require(try JSONSerialization.jsonObject(with: data) as? [String: Any])
        let strings = try #require(catalog["strings"] as? [String: Any])
        let entry = try #require(strings[Self.key] as? [String: Any])
        let english = try #require((entry["localizations"] as? [String: Any])?["en"] as? [String: Any])
        let plural = try #require((english["variations"] as? [String: Any])?["plural"] as? [String: Any])

        func value(_ category: String) -> String? {
            ((plural[category] as? [String: Any])?["stringUnit"] as? [String: Any])?["value"] as? String
        }
        #expect(value("one") == "A posting calendar for the next week.")
        #expect(value("other") == Self.key)
    }

    @Test("the card copy asks for the catalog's plural key")
    func copyUsesKey() throws {
        let source = try String(
            contentsOf: Self.appSources.appendingPathComponent("AssistantProposalCopy.swift"), encoding: .utf8)
        // `\(weeks)` with an `Int` is what becomes `%lld` in the catalog key.
        #expect(source.contains(#"String(localized: "A posting calendar for the next \(weeks) weeks.""#))
        // …and the card's `.socialCalendar` case still goes through that helper (#2482 review).
        #expect(source.contains("let span = calendarSpan(weeks: weeks)"))
    }
}
