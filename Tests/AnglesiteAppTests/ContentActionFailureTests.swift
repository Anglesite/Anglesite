import Testing
import Foundation
import AnglesiteCore
@testable import AnglesiteAppCore

/// Owner copy for a failed content operation (#2292): the summary follows the reason's
/// `ContentFailureKind` and never quotes the reason, which can hold a path or a thrown error;
/// the reason stays whole in `detail`.
@Suite("ContentActionFailure (#2292)")
struct ContentActionFailureTests {
    @Test("a name collision on a create asks for a different name")
    func alreadyExists() {
        let failure = ContentActionFailure.failure(
            .createPage, reason: "A page already exists at src/pages/about.astro", kind: .alreadyExists)
        #expect(failure.summary
            == "Anglesite couldn't create the page. Something with that name already exists. Give it a different name, then try again.")
        #expect(!failure.summary.contains("src/pages"))
        #expect(failure.detail == "A page already exists at src/pages/about.astro")
    }

    @Test("a collision the owner didn't name never ends in a retry that can't work (#2448 review)")
    func alreadyExistsNotOwnerNamed() {
        let summary = ContentActionFailure.failure(
            .createVariant, reason: "A variant page already exists at src/pages/x/a/b.astro", kind: .alreadyExists).summary
        #expect(summary == "Anglesite couldn't create the variant page. A page for this variant is already in your site.")
        #expect(!summary.contains("Try again"))
    }

    @Test("not found names what is missing for the action")
    func notFound() {
        #expect(ContentActionFailure.failure(.delete, reason: "No file exists at src/pages/a.astro", kind: .notFound).summary
            == "Anglesite couldn't delete the item. It is no longer in your site.")
        #expect(ContentActionFailure.failure(.createVariant, reason: "No page exists at src/pages/index.astro", kind: .notFound).summary
            == "Anglesite couldn't create the variant page. The page to copy is no longer in your site.")
        #expect(ContentActionFailure.failure(.endExperiment, reason: "No variant page exists at x", kind: .notFound).summary
            == "Anglesite couldn't finish ending the experiment. The variant page is no longer in your site.")
    }

    @Test("a change on disk with no history commit says the change is there")
    func savedButNotCommitted() {
        let failure = ContentActionFailure.failure(
            .publish, reason: "Published src/content/blog/a.md, but couldn't save it to your site's history. Try again in a moment.",
            kind: .savedButNotCommitted)
        #expect(failure.summary
            == "The change is in your site, but Anglesite couldn't save it in your site's history. Try again in a moment.")
    }

    @Test("any other reason says what is safe for the action, and never quotes the reason")
    func other() {
        let thrown = "Error Domain=NSCocoaErrorDomain Code=513 \"You don't have permission.\" UserInfo={NSFilePath=/Users/x/Site.anglesite/Source/src/pages/a.astro}"
        let failure = ContentActionFailure.failure(.duplicate, reason: thrown, kind: .other)
        #expect(failure.summary == "Anglesite couldn't duplicate the item. The original is unchanged. Try again.")
        #expect(failure.detail == thrown)

        #expect(ContentActionFailure.failure(.undo, reason: "x", kind: .other).summary
            == "Anglesite couldn't undo or redo the change. Try again.")
        #expect(ContentActionFailure.failure(.saveLinkPost, reason: "x", kind: .other).summary
            == "Anglesite couldn't save the link post. Your other content is unchanged. Try again.")
    }
}
