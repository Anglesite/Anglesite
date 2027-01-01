import Testing
import Foundation
import AnglesiteCore
@testable import AnglesiteAppCore

/// `ImportSummaryCopy` (#2292): the WordPress import alert no longer says "Import complete" when
/// some parts failed to save, says what each kind of problem means for the new site, and never
/// puts a problem's raw message in the alert text (#2475 review).
@MainActor
struct ImportSummaryCopyTests {
    private static func report(
        counts: [String: Int] = ["blog": 3], imageCount: Int = 1,
        writeProblems: [ImportProblem], problems: [ImportProblem] = []
    ) -> ImportReport {
        ImportReport(
            plan: ImportPlan(counts: counts, imageCount: imageCount, problems: problems, skippedURLs: [],
                             rungBreakdown: [:], seeds: SiteConfigSeeds(siteName: "Site")),
            writtenPaths: [], installedImagePaths: [], redirects: [], writeProblems: writeProblems)
    }

    private static let next = String(localized: "To try again, import the same export again. That makes another new site, so this one stays as it is. Show Details lists what went wrong.")

    @Test("a clean import keeps the complete title and has no Show Details")
    func cleanImport() {
        let alert = ImportSummaryCopy.alert(for: Self.report(writeProblems: []))
        #expect(alert.title == String(localized: "Import complete"))
        #expect(alert.text == "3 blog posts, 1 image")
        #expect(alert.detail == nil)
    }

    @Test("a post that failed to write changes the title and keeps its message under Show Details")
    func failedPost() {
        let problem = ImportProblem(
            sourceURL: "https://old.example/hello",
            message: "Could not write src/content/blog/hello.md: You don't have permission.", kind: .postNotSaved)
        let alert = ImportSummaryCopy.alert(for: Self.report(writeProblems: [problem]))
        #expect(alert.title == String(localized: "Import finished with problems"))
        #expect(alert.text.contains("1 post couldn't be saved."))
        #expect(alert.text.contains(String(localized: "Everything else is in your new site.")))
        #expect(alert.text.contains(Self.next))
        #expect(!alert.text.contains("src/content"))
        #expect(!alert.text.contains("permission"))
        #expect(alert.detail?.contains("src/content/blog/hello.md") == true)
    }

    @Test("each kind says what it means for the site, and never asks the owner to fix a file by hand")
    func eachKind() {
        let problems = [
            ImportProblem(sourceURL: "https://old.example/a.jpg", message: "Image could not be imported: x", kind: .imageNotCopied),
            ImportProblem(sourceURL: "https://old.example/b.jpg", message: "Image could not be imported: y", kind: .imageNotCopied),
            ImportProblem(sourceURL: "/s/redirects.json", message: "Could not update redirects.json: z", kind: .redirectsNotSaved),
            ImportProblem(sourceURL: "/s/.site-config", message: "Could not write .site-config: w", kind: .settingsNotSaved),
        ]
        let alert = ImportSummaryCopy.alert(for: Self.report(writeProblems: problems))
        #expect(alert.text.contains("2 images couldn't be copied, so some posts still show images from your old site."))
        #expect(alert.text.contains(String(localized: "Links to your old posts may not reach the new pages.")))
        #expect(alert.text.contains(String(localized: "Your site's name and settings from the export weren't saved.")))
        #expect(!alert.text.contains("post couldn't be saved"))
        #expect(!alert.text.contains("redirects.json"))
        #expect(!alert.text.contains(".site-config"))
        #expect(!alert.text.contains("by hand"))
    }

    @Test("files that came over are counted, and the ones that didn't say where their links go")
    func files() {
        var report = Self.report(writeProblems: [
            ImportProblem(sourceURL: "https://old.example/s/menu.pdf", message: "Download failed (status 404)", kind: .fileNotCopied),
        ])
        report.installedFilePaths = ["public/s/prices.pdf", "public/s/plan.pdf"]
        report.picturesMadeSmaller = 1
        let alert = ImportSummaryCopy.alert(for: report)
        #expect(alert.title == String(localized: "Import finished with problems"))
        #expect(alert.text.hasPrefix("3 blog posts, 1 image, 2 files\nMade smaller for the web: 1 image.\n"))
        #expect(alert.text.contains("1 file couldn't be copied, so the links still open your old site."))
        #expect(alert.detail?.contains("status 404") == true)
    }

    @Test("pages that the owner left on the old site are named, and a check that wasn't possible is said")
    func switchedOffPages() {
        var report = Self.report(writeProblems: [])
        report.switchedOffPagesLeftOut = ["Old prices", "Test"]
        #expect(ImportSummaryCopy.alert(for: report).text.hasSuffix("You left these on your old site: Old prices and Test."))
        report.switchedOffPagesLeftOut = nil
        report.switchedOffPagesUnknown = true
        let alert = ImportSummaryCopy.alert(for: report)
        #expect(alert.title == String(localized: "Import complete"))
        #expect(alert.text.contains("look for them before you publish"))
    }

    @Test("with no counts the text has no empty first line")
    func noCountsNoEmptyLine() {
        let problem = ImportProblem(sourceURL: "u", message: "m", kind: .postNotSaved)
        let alert = ImportSummaryCopy.alert(for: Self.report(counts: [:], imageCount: 0, writeProblems: [problem]))
        #expect(!alert.text.hasPrefix("\n"))
        #expect(alert.text.hasPrefix("1 post couldn't be saved."))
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

    @Test("a menu link without its page is named, and the import is still complete")
    func menuLinksLeftOut() {
        var report = Self.report(writeProblems: [])
        report.menuLinksLeftOut = ["Shop"]
        let alert = ImportSummaryCopy.alert(for: report)
        #expect(alert.title == String(localized: "Import complete"))
        #expect(alert.text.contains("the new site doesn't have their pages: Shop."))
        #expect(alert.detail == nil)
    }

    @Test("items that had a password are named, and the import is still complete")
    func passwordItems() {
        var report = Self.report(writeProblems: [])
        report.passwordDrafts = ["Private party", "Plan"]
        report.passwordItemsLeftOut = ["Board papers"]
        let alert = ImportSummaryCopy.alert(for: report)
        #expect(alert.title == String(localized: "Import complete"))
        #expect(alert.text.contains("They are drafts now, so visitors can't open them: Private party and Plan."))
        #expect(alert.text.contains("aren't in the new one: Board papers."))
        #expect(alert.detail == nil)
    }

    @Test("a long list of names is short in the alert and complete under Show Details")
    func manyPasswordItems() {
        var report = Self.report(writeProblems: [])
        report.passwordDrafts = (1...12).map { "Gallery \($0)." }
        let alert = ImportSummaryCopy.alert(for: report)
        #expect(alert.text.contains("Gallery 10., and 2 more"))
        #expect(!alert.text.contains("Gallery 11."))
        #expect(alert.detail?.contains("Gallery 12.") == true)
    }

    @Test("a menu that wasn't saved is a problem")
    func menuNotSaved() {
        let problem = ImportProblem(sourceURL: SiteMenuStore.path, message: "Could not write the menu: x", kind: .menuNotSaved)
        let alert = ImportSummaryCopy.alert(for: Self.report(writeProblems: [problem]))
        #expect(alert.title == String(localized: "Import finished with problems"))
        #expect(alert.text.contains(String(localized: "The menu of your old site isn't in the new one.")))
        #expect(!alert.text.contains("post couldn't be saved"))
    }
}
