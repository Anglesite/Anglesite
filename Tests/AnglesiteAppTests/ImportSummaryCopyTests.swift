import Testing
import Foundation
import AnglesiteCore
@testable import Anglesite

/// `ImportSummaryCopy` (#2292): the WordPress import alert no longer says "Import complete" when
/// some parts failed to save, and it never puts a problem's raw message in the alert text.
@MainActor
struct ImportSummaryCopyTests {
    private static func report(writeProblems: [ImportProblem], problems: [ImportProblem] = []) -> ImportReport {
        ImportReport(
            plan: ImportPlan(counts: ["blog": 3], imageCount: 1, problems: problems, skippedURLs: [],
                             rungBreakdown: [:], seeds: SiteConfigSeeds(siteName: "Site")),
            writtenPaths: [], installedImagePaths: [], redirects: [], writeProblems: writeProblems)
    }

    @Test("a clean import keeps the complete title and has no Show Details")
    func cleanImport() {
        let alert = ImportSummaryCopy.alert(for: Self.report(writeProblems: []))
        #expect(alert.title == String(localized: "Import complete"))
        #expect(alert.text == "3 blog posts, 1 image")
        #expect(alert.detail == nil)
    }

    @Test("a failed write changes the title and keeps its message under Show Details")
    func failedWrite() {
        let problem = ImportProblem(
            sourceURL: "https://old.example/hello",
            message: "Could not write src/content/blog/hello.md: You don't have permission.")
        let alert = ImportSummaryCopy.alert(for: Self.report(writeProblems: [problem]))
        #expect(alert.title == String(localized: "Import finished with problems"))
        #expect(alert.text.contains("1 part of the import couldn't be saved."))
        #expect(alert.text.contains(String(localized: "Everything else is in your new site.")))
        #expect(!alert.text.contains("src/content"))
        #expect(!alert.text.contains("permission"))
        #expect(alert.detail?.contains("src/content/blog/hello.md") == true)
    }

    @Test("extraction problems alone keep the complete title but offer Show Details")
    func extractionProblemsOnly() {
        let alert = ImportSummaryCopy.alert(for: Self.report(
            writeProblems: [], problems: [ImportProblem(sourceURL: "https://old.example/p", message: "unparseable")]))
        #expect(alert.title == String(localized: "Import complete"))
        #expect(alert.text.contains("1 page couldn't be brought over cleanly"))
        #expect(!alert.text.contains("unparseable"))
        #expect(alert.detail == "https://old.example/p: unparseable")
    }
}
