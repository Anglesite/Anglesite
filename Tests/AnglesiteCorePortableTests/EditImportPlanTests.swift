import Testing
import Foundation
@testable import AnglesiteCore

/// `EditImportPlan` (#2251): only an actual overlap keeps an editor edit from being saved.
@Suite("EditImportPlan")
struct EditImportPlanTests {
    @Test("unrelated uncommitted work doesn't block the edit")
    func unrelatedDirtyApplies() {
        #expect(EditImportPlan.verdict(
            edited: ["src/pages/index.astro"], dirty: ["src/pages/about.md", "notes/"],
            hasStaged: false, changedSinceBase: []) == .apply)
    }

    @Test("an edited file with outside changes blocks, naming only the overlapping files")
    func overlappingDirtyBlocks() {
        #expect(EditImportPlan.verdict(
            edited: ["src/pages/index.astro", "src/pages/about.md"], dirty: ["src/pages/about.md", "README.md"],
            hasStaged: false, changedSinceBase: []) == .blockedByOutsideEdits(["src/pages/about.md"]))
    }

    @Test("a new file inside an untracked folder counts as overlapping that folder")
    func untrackedDirectoryOverlaps() {
        #expect(EditImportPlan.verdict(
            edited: ["drafts/new.md"], dirty: ["drafts/"], hasStaged: false, changedSinceBase: [])
            == .blockedByOutsideEdits(["drafts/new.md"]))
        // A sibling whose name merely starts the same doesn't.
        #expect(EditImportPlan.verdict(
            edited: ["drafts-old/new.md"], dirty: ["drafts/"], hasStaged: false, changedSinceBase: []) == .apply)
    }

    @Test("a file changed on the host since the edit's base blocks; outside edits are reported first")
    func newerChanges() {
        #expect(EditImportPlan.verdict(
            edited: ["a.md"], dirty: [], hasStaged: false, changedSinceBase: ["a.md"]) == .blockedByNewerChanges(["a.md"]))
        #expect(EditImportPlan.verdict(
            edited: ["a.md", "b.md"], dirty: ["b.md"], hasStaged: false, changedSinceBase: ["a.md"]) == .blockedByOutsideEdits(["b.md"]))
    }

    @Test("anything staged blocks, since a commit would sweep it in")
    func stagedBlocks() {
        #expect(EditImportPlan.verdict(edited: ["a.md"], dirty: ["b.md"], hasStaged: true, changedSinceBase: []) == .blockedByStagedChanges)
    }

    @Test("pathspec pattern characters are spotted")
    func pathspecMagic() {
        #expect(EditImportPlan.hasPathspecMagic("src/pages/[slug].astro"))
        #expect(EditImportPlan.hasPathspecMagic("a*.md"))
        #expect(!EditImportPlan.hasPathspecMagic("src/pages/about-us.md"))
    }

    @Test("the owner sees their file names, never git words")
    func ownerMessages() {
        let one = SiteRuntimePersistenceError.savePendingOutsideEdits(paths: ["src/pages/about.md"]).localizedDescription
        #expect(one == "Your change to about.md shows in the preview but isn't saved to your site yet, because that file was also changed in another app. Anglesite will save it automatically once those changes are finished.")
        let many = SiteRuntimePersistenceError.savePendingNewerChanges(paths: ["a/1.md", "b/2.md", "c/3.md", "d/4.md"]).localizedDescription
        #expect(many.hasPrefix("Your change to 1.md, 2.md and 2 more shows in the preview"))
        for error in [SiteRuntimePersistenceError.savePendingOutsideEdits(paths: ["x.md"]), .savePendingNewerChanges(paths: ["x.md"]), .savePendingStagedChanges] {
            #expect(error.isPendingSave)
            let text = error.localizedDescription.lowercased()
            for word in ["git", "commit", "stage", "index", "repository", "source/"] { #expect(!text.contains(word), "\(word) in \(text)") }
        }
        #expect(!SiteRuntimePersistenceError.syncFailed("x").isPendingSave)
    }
}
