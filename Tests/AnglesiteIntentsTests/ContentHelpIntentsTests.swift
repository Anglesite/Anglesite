import Testing
import Foundation
@testable import AnglesiteCore
@testable import AnglesiteIntents

/// Covers the site-folder-unavailable guard shared by all three content-help intents (#465).
/// The success paths call the real `CopyEditAuditorFactory`/`SocialMediaPlannerFactory`/
/// `PostRepurposerFactory` (no test-only override exists for any of them yet, unlike
/// `DomainOperationsOverride` et al.), so they aren't exercised here.
extension AppIntentsTests {
    @Suite("ContentHelpIntents")
    struct ContentHelpIntentsTests {
        private func entity(directory: URL? = nil) -> SiteEntity {
            SiteEntity(id: "s1", name: "Portfolio", creationDate: nil, modificationDate: nil, directory: directory)
        }

        @Test("ReviewCopyIntent reports a missing site folder instead of crashing")
        func reviewCopyReportsMissingSiteFolder() async throws {
            var intent = ReviewCopyIntent()
            intent.site = entity(directory: nil)

            let dialog = try await intent.performForTesting()

            #expect(dialog == ContentHelpDialogs.siteFolderUnavailable(siteName: "Portfolio"))
            #expect(dialog.contains("Portfolio"))
        }

        @Test("SiteHelpIntent answers from the book, for the site's kind")
        func siteHelp() async throws {
            let root = FileManager.default.temporaryDirectory.appendingPathComponent("site-help-\(UUID().uuidString)")
            defer { try? FileManager.default.removeItem(at: root) }
            let package = AnglesitePackage(url: root.appendingPathComponent("Portfolio.anglesite"))
            let book = root.appendingPathComponent("Anglesite.help")
            let topics = book.appendingPathComponent("Contents/Resources/en.lproj/topics")
            for folder in [package.sourceURL, topics] {
                try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
            }
            try "SITE_KIND=bakery\n".write(
                to: package.sourceURL.appendingPathComponent(".site-config"), atomically: true, encoding: .utf8)
            try #"{"topics": [{"task": "prices", "title": "Show your prices", "words": ["cost"], "steps": ["Choose New Page."]}]}"#
                .write(to: topics.appendingPathComponent("bakery.json"), atomically: true, encoding: .utf8)

            var intent = SiteHelpIntent()
            intent.site = entity(directory: package.url)
            intent.question = "what it costs"
            #expect(await intent.answer(book: book) == "Show your prices\n1. Choose New Page.")
            #expect(await intent.answer(book: nil) == ContentHelpDialogs.helpUnavailable)

            intent.site = entity(directory: nil)
            #expect(await intent.answer(book: book) == ContentHelpDialogs.siteFolderUnavailable(siteName: "Portfolio"))
        }

        @Test("PlanSocialMediaIntent reports a missing site folder instead of crashing")
        func planSocialMediaReportsMissingSiteFolder() async throws {
            var intent = PlanSocialMediaIntent()
            intent.site = entity(directory: nil)
            intent.weeks = 4

            let dialog = try await intent.performForTesting()

            #expect(dialog == ContentHelpDialogs.siteFolderUnavailable(siteName: "Portfolio"))
            #expect(dialog.contains("Portfolio"))
        }

        @Test("RepurposePostIntent reports a missing site folder instead of crashing, with an empty value")
        func repurposePostReportsMissingSiteFolder() async throws {
            var intent = RepurposePostIntent()
            intent.site = entity(directory: nil)
            intent.slug = "coast-trip"

            let (value, dialog) = try await intent.performForTesting()

            #expect(value.isEmpty)
            #expect(dialog == ContentHelpDialogs.siteFolderUnavailable(siteName: "Portfolio"))
            #expect(dialog.contains("Portfolio"))
        }
    }
}
