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

    @Test("pattern characters are escaped so a path matches only itself")
    func literalPathspec() {
        #expect(EditImportPlan.literalPathspec("src/pages/[slug].astro") == #"src/pages/\[slug\].astro"#)
        #expect(EditImportPlan.literalPathspec("a*?.md") == #"a\*\?.md"#)
        #expect(EditImportPlan.literalPathspec("src/pages/about-us.md") == "src/pages/about-us.md")
    }

    @Test("the owner sees their file names, never git words, and no promise to retry")
    func ownerMessages() {
        let one = SiteRuntimePersistenceError.setAside(paths: ["src/pages/about.md"], reason: .outsideEdits).localizedDescription
        #expect(one == "Your change to about.md wasn't saved, because that file also changed in another app. The preview now shows that file as saved there, and a copy of your change was kept with this site.")
        let many = SiteRuntimePersistenceError.setAside(paths: ["a/1.md", "b/2.md", "c/3.md", "d/4.md"], reason: .newerChanges).localizedDescription
        #expect(many.hasPrefix("Your change to 1.md, 2.md and 2 more wasn't saved"))
        for reason in [SiteRuntimePersistenceError.SetAsideReason.outsideEdits, .newerChanges, .stagedChanges] {
            let error = SiteRuntimePersistenceError.setAside(paths: ["x.md"], reason: reason)
            #expect(error.isSetAside)
            let text = error.localizedDescription.lowercased()
            for word in ["git", "commit", "stage", "index", "repository", "source/", "automatically", "later"] {
                #expect(!text.contains(word), "\(word) in \(text)")
            }
        }
        #expect(!SiteRuntimePersistenceError.syncFailed("x").isSetAside)
    }

    @Test("set-aside output parses into the editor's files; unsafe paths are dropped")
    func parseSetAside() {
        let out = "F src/pages/[slug].astro\n\(Data("hi".utf8).base64EncodedString())\n.\nD old.md\nF ../escape.md\naGk=\n.\n"
        let files = ContainerEditExport.parseSetAside(out)
        #expect(files.map(\.path) == ["src/pages/[slug].astro", "old.md"])
        #expect(files[0].contents == Data("hi".utf8))
        #expect(files[1].contents == nil)
    }

    @Test("set-aside copies go in the package's Config folder, never Source")
    func setAsideDirectory() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent("set-aside-\(UUID().uuidString).anglesite")
        defer { try? FileManager.default.removeItem(at: root) }
        let source = root.appendingPathComponent("Source")
        try FileManager.default.createDirectory(at: source, withIntermediateDirectories: true)
        #expect(ContainerEditExport.setAsideDirectory(for: source) == nil)
        try FileManager.default.createDirectory(at: root.appendingPathComponent("Config"), withIntermediateDirectories: true)
        let directory = try #require(ContainerEditExport.setAsideDirectory(for: source, at: Date(timeIntervalSince1970: 0)))
        #expect(directory.deletingLastPathComponent().path == root.appendingPathComponent("Config/Set Aside").path)
        #expect(!directory.lastPathComponent.contains(":"))
    }
}
