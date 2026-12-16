import Foundation
import Testing
import AnglesiteCore
@testable import AnglesiteAppCore

/// #2372 item 2: `AssistantCalendarPluralTests` reads the string catalog as JSON. This checks that
/// Foundation picks the catalog's plural variant at run time. No SwiftPM test target processes the
/// app's catalog, so the test compiles it with Xcode's `xcstringstool` (the tool the app build
/// uses) into a scratch bundle, and asks the card copy for its text from that bundle.
@Suite("Social calendar card plural at run time")
struct AssistantCalendarPluralRuntimeTests {
    private static var catalog: URL {
        URL(fileURLWithPath: #filePath)
            .deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("Sources/AnglesiteApp/Localizable.xcstrings")
    }

    /// Compiles the catalog into `directory` (`en.lproj/Localizable.strings` + `.stringsdict`)
    /// and opens it as a bundle.
    private static func compiledCatalog(in directory: URL) throws -> Bundle {
        let process = Process()
        process.executableURL = URL(fileURLWithPath: "/usr/bin/xcrun")
        process.arguments = ["xcstringstool", "compile", "--output-directory", directory.path, catalog.path]
        let errors = Pipe()
        process.standardError = errors
        try process.run()
        let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        process.waitUntilExit()
        try #require(process.terminationStatus == 0, "xcstringstool compile failed: \(message)")
        // `Bundle(url:)` opens any directory, so check the layout first: without the plural
        // table, the lookup falls back to the key and the failure would only show as a wrong
        // string.
        let plurals = directory.appendingPathComponent("en.lproj/Localizable.stringsdict")
        try #require(
            FileManager.default.fileExists(atPath: plurals.path),
            "xcstringstool wrote no en.lproj/Localizable.stringsdict: \((try? FileManager.default.subpathsOfDirectory(atPath: directory.path)) ?? [])")
        return try #require(Bundle(url: directory), "no bundle at \(directory.path)")
    }

    @Test("one week reads 'the next week'; more keep the count")
    func pluralAtRunTime() throws {
        let directory = FileManager.default.temporaryDirectory
            .appendingPathComponent("anglesite-catalog-\(UUID().uuidString)", isDirectory: true)
        try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: directory) }
        let bundle = try Self.compiledCatalog(in: directory)

        // English plural rules, whatever the Mac's language (#2482 review).
        let english = Locale(identifier: "en_US")
        #expect(AssistantProposalCopy.calendarSpan(weeks: 1, bundle: bundle, locale: english)
            == "A posting calendar for the next week.")
        #expect(AssistantProposalCopy.calendarSpan(weeks: 4, bundle: bundle, locale: english)
            == "A posting calendar for the next 4 weeks.")
    }

    @Test("the social-calendar card shows calendarSpan as its detail")
    func cardUsesSpan() {
        // Same bundle and locale on both sides (`.main`, `.current`), so this checks the wiring:
        // the card shows what `calendarSpan` returns, which the test above checks.
        for weeks in [1, 4] {
            let card = AssistantProposalCopy.card(
                for: AssistantProposal(kind: .socialCalendar(weeks: weeks, pillars: []), text: ""))
            #expect(card.detail == AssistantProposalCopy.calendarSpan(weeks: weeks))
        }
    }
}
