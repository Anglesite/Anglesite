import Testing
import Foundation
import AnglesiteCore
@testable import AnglesiteAppCore

/// The owner copy `SiteActions.ImportError` and `SiteActions.WXRImportError` carry (#2292): the
/// summary names the site or file and never quotes the underlying error, which stays in `detail`
/// for Show Details. `errorDescription` is the summary, so a plain `NSAlert(error:)` is safe too.
@Suite("SiteActions error copy (#2292)")
@MainActor
struct SiteActionsErrorCopyTests {
    private struct Boom: LocalizedError {
        var errorDescription: String? { "marker unreadable at /Users/owner/Sites/Blog.anglesite/Info.plist" }
    }

    @Test("an open failure names the site and keeps the raw reason for Show Details")
    func openCopy() {
        let error = SiteActions.ImportError(folderName: "Blog.anglesite", underlying: Boom())
        #expect(error.title == "Couldn't Open the Site")
        #expect(error.failure.summary
            == "Anglesite couldn't open “Blog.anglesite”. Its files are unchanged. Check that it is an Anglesite site, then try again.")
        #expect(error.failure.detail?.contains("/Users/owner/Sites") == true)
        #expect(error.errorDescription == error.failure.summary)
        #expect(error.localizedDescription.contains("/Users/owner") == false)
    }

    @Test("an import failure says the chosen folder is unchanged")
    func importCopy() {
        let error = SiteActions.ImportError(folderName: "Blog", underlying: Boom(), action: .importFolder)
        #expect(error.title == "Couldn't Import the Site")
        #expect(error.failure.summary
            == "Anglesite couldn't import “Blog”. The folder you chose is unchanged. Check that it is an Anglesite site folder, then try again.")
        #expect(error.failure.detail != nil)
    }

    @Test("a folder that import refuses says why, with the file names under Show Details (#2674)")
    func importRefusalCopy() {
        let folder = URL(fileURLWithPath: "/Users/owner/Blog", isDirectory: true)
        func failure(found: String?) -> OwnerFacingCopy.Failure {
            SiteActions.ImportError(
                folderName: "Blog",
                underlying: PackageTransfer.TransferError.missingAstroConfig(folder, found: found),
                action: .importFolder
            ).failure
        }

        let none = failure(found: nil)
        #expect(none.summary
            == "“Blog” doesn't hold a site that Anglesite can open. The folder you chose is unchanged. Choose the main folder of the site.")
        #expect(none.detail?.contains("astro.config.ts") == true)

        let renamable = failure(found: "astro.config.mjs")
        #expect(renamable.summary
            == "Anglesite can't open “Blog” yet, because its settings file needs a different name. The folder you chose is unchanged. Show Details names the file. Rename it, then import the folder again.")
        #expect(renamable.detail?.contains("astro.config.mjs") == true)

        let ownFiles = SiteActions.ImportError(
            folderName: "Blog",
            underlying: PackageTransfer.TransferError.ownFilesAtAppPaths(folder, paths: ["src/lib/tags.ts"]),
            action: .importFolder
        ).failure
        #expect(ownFiles.summary
            == "Anglesite can't import “Blog” yet, because some of its files have the same names as files that Anglesite uses. The folder you chose is unchanged. Show Details names the files. Rename them, then import the folder again.")
        #expect(ownFiles.detail?.contains("src/lib/tags.ts") == true)
    }

    @Test("choosing a different site during re-authorization says so, with no detail")
    func mismatchCopy() {
        let error = SiteActions.ImportError(
            folderName: "Other.anglesite", underlying: SiteActions.ReauthorizationMismatchError())
        #expect(error.failure.summary
            == "“Other.anglesite” is a different site. Its files are unchanged. Choose the original site instead.")
        #expect(error.failure.detail == nil)
    }

    @Test("a WXR parse failure asks for a WordPress export")
    func wxrParseCopy() {
        let error = SiteActions.WXRImportError(
            fileName: "notes.xml", underlying: WXRParseError(message: "No <channel> element"))
        #expect(error.title == "Couldn't Import the WordPress Export")
        #expect(error.failure.summary
            == "Anglesite couldn't import “notes.xml”. The export file is unchanged. Check that the file is a WordPress export (WXR), then try again.")
        #expect(error.failure.detail?.contains("<channel>") == true)
    }

    @Test("a WXR setup failure keeps its own copy and detail")
    func wxrSetupCopy() {
        let setup = OwnerFacingCopy.Failure(summary: "Anglesite couldn't load its site designs.", detail: "decode error")
        let error = SiteActions.WXRImportError(fileName: "export.xml", underlying: Boom(), setupFailure: setup)
        #expect(error.failure == setup)
    }

    @Test("a WXR scaffold failure uses the problem's copy: a registry failure says the site exists")
    func wxrScaffoldCopy() {
        let error = SiteActions.WXRImportError(
            fileName: "export.xml",
            underlying: SiteActions.ScaffoldFailure(step: "registering", problem: .couldNotAddToList, detail: "x"))
        #expect(error.failure.summary == ScaffoldProblemCopy.text(for: .couldNotAddToList))
        #expect(error.failure.summary.contains("File ▸ Open Site"))
        #expect(!error.failure.summary.contains("Try again"))
        #expect(error.failure.detail == "x")
    }
}
