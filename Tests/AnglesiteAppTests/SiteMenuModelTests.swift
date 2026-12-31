import Foundation
import Testing
@testable import AnglesiteAppCore
@testable import AnglesiteCore

@Suite("The Menu tab of Website Settings (#2945)")
@MainActor
struct SiteMenuModelTests {
    private let source: URL

    init() throws {
        source = FileManager.default.temporaryDirectory
            .appendingPathComponent("SiteMenuModelTests-\(UUID().uuidString)", isDirectory: true)
        for (path, contents) in [
            // A site of today: its header shows the menu, and it has the parts.
            "src/components/SiteHeader.astro": "const links = await headerMenu();",
            "src/components/SiteMenu.astro": "", "src/lib/site-menu.ts": "", "src/lib/site-menu-astro.ts": "",
            "src/lib/site-pages.ts": "", "src/pages/blog/index.astro": "",
            "src/data/first-links.json": #"[{"path":"/blog/","label":"Blog"}]"#,
        ] {
            let url = source.appendingPathComponent(path)
            try FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try contents.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    private func makeModel(_ spy: PlistEditorRedirectsCommitSpy = PlistEditorRedirectsCommitSpy()) -> SiteMenuModel {
        SiteMenuModel(sourceDirectory: source, templateDirectory: nil, commitSettings: SettingsCommitter(
            sourceDirectory: source, commit: { _, paths, message in
                for path in paths { spy.record(path, message) }
                return "deadbeef"
            }))
    }

    @Test("starts with the links that the site shows, and saves one file")
    func save() async throws {
        let spy = PlistEditorRedirectsCommitSpy()
        let model = makeModel(spy)
        model.load()
        #expect(model.menu.items.map(\.label) == ["Blog"])
        #expect(!model.isDirty)

        model.add(SiteMenu.Item(label: "Visit", links: []))
        model.add(SiteMenu.Item(label: "Tickets", path: "example.com"))
        #expect(model.isDirty)
        #expect(await model.save())
        #expect(!model.isDirty)
        // The address is whole in the editor too.
        #expect(model.menu.rows.map(\.item.path) == ["/blog/", "", "https://example.com"])
        #expect(spy.paths() == [SiteMenuStore.path])

        let reopened = makeModel()
        reopened.load()
        #expect(reopened.menu.rows.map(\.item.label) == ["Blog", "Visit", "Tickets"])
    }

    @Test("a link with no address stays in the editor, and the owner reads which one it is")
    func incomplete() async {
        let spy = PlistEditorRedirectsCommitSpy()
        let model = makeModel(spy)
        model.load()
        model.add(SiteMenu.Item(label: "Tickets", path: ""))
        #expect(await !model.save())
        #expect(model.failure?.summary.contains("“Tickets”") == true)
        #expect(model.isDirty)
        #expect(spy.paths().isEmpty)
    }

    @Test("a menu file that can't be read is never replaced")
    func damaged() async throws {
        let file = source.appendingPathComponent(SiteMenuStore.path)
        try "{".write(to: file, atomically: true, encoding: .utf8)
        let model = makeModel()
        #expect(model.load() != nil)
        #expect(model.loadFailed)
        model.add(SiteMenu.Item(label: "News", path: "/news/"))
        #expect(await model.save())
        #expect(try String(contentsOf: file, encoding: .utf8) == "{")
    }

    @Test("Undo takes back a change, and Redo makes it again")
    func undo() {
        let undoManager = UndoManager()
        undoManager.groupsByEvent = false
        let model = makeModel()
        model.undoManager = undoManager
        model.load()
        let before = model.menu
        undoManager.beginUndoGrouping()
        model.selection = model.menu.items.first?.id
        model.removeSelection()
        undoManager.endUndoGrouping()
        #expect(model.menu.items.isEmpty)
        undoManager.undo()
        #expect(model.menu == before)
        undoManager.redo()
        #expect(model.menu.items.isEmpty)
    }
}
