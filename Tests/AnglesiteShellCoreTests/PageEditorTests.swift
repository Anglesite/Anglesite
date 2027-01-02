import AnglesiteBridgeCore
import AnglesiteCore
import Foundation
import Testing
@testable import AnglesiteShellCore

@MainActor
@Suite("The block editor of a Windows window")
struct PageEditorTests {
    private static let home = "src/pages/index.astro"

    /// A page with a heading and two paragraphs.
    private nonisolated static func model(_ path: String) throws -> MCPClient.ToolCallResult {
        func text(_ id: String, _ tag: String, _ text: String) -> [String: Any] {
            [
                "id": id, "kind": "element", "tag": tag, "attrs": [Any](), "span": [0, 0], "children": [
                    ["id": "\(id)-text", "kind": "text", "attrs": [Any](), "span": [0, 0], "text": text, "children": [Any]()]
                ],
                "runs": [["kind": "text", "text": text]],
            ]
        }
        let page: [String: Any] = [
            "version": "v1", "path": path, "tree": [
                "id": "n0", "kind": "fragment", "attrs": [Any](), "span": [0, 0],
                "children": [text("n1", "h1", "Garden"), text("n2", "p", "One"), text("n3", "p", "Two")],
            ],
        ]
        return .init(content: [.init(type: "text", text: PageScript.json(page))], isError: false)
    }

    @MainActor
    private struct Parts {
        let page = FakePage()
        let shell = FakeShell()
        let clipboard = FakeClipboard()
        let editor: PageEditor

        init(source: URL? = nil, answers: @escaping PageModelClient.ToolCaller) {
            editor = PageEditor(
                site: .init(displayName: "Garden", siteID: "1", runtime: NoRuntime(), sourceDirectory: source),
                page: page, shell: shell, pasteboard: clipboard, pageModels: PageModelClient(toolCaller: answers),
                logCenter: LogCenter())
        }
    }

    private func parts(source: URL? = nil) -> Parts {
        Parts(source: source) { _, arguments in
            guard case .object(let object) = arguments, case .string(let path)? = object["path"], path.hasSuffix(".astro") else {
                throw PageModelClient.ModelError.notConnected
            }
            return try Self.model(path)
        }
    }

    @Test("a page gets the editor, and the same page after a reload keeps it")
    func follows() async throws {
        let parts = parts()
        #expect(parts.editor.status == .off)
        await parts.editor.didShow(path: Self.home)
        #expect(parts.editor.status == .editing)
        let canvas = try #require(parts.editor.canvas)
        #expect(canvas.model.rootIds.count == 3)
        #expect(canvas.mountCount == 1)
        #expect(canvas.blockPalette.first?.displayName == "Paragraph")

        await parts.editor.didShow(path: Self.home)
        #expect(parts.editor.canvas === canvas)
        #expect(canvas.mountCount == 2)

        await parts.editor.didShow(path: "src/pages/about.astro")
        #expect(parts.editor.canvas !== canvas)
    }

    @Test("a page that the block editor can't change has none, and the next page has one again")
    func otherPages() async {
        let parts = parts()
        await parts.editor.didShow(path: "src/content/blog/hello.mdoc")
        #expect(parts.editor.status == .cannotEdit)
        #expect(parts.editor.canvas == nil)
        #expect(!parts.editor.isEnabled(.insert("p")))
        await parts.editor.didShow(path: Self.home)
        #expect(parts.editor.status == .editing)
    }

    @Test("a page outside the site has no editor, and a step of a page that is gone leaves Undo")
    func leaves() async throws {
        let parts = parts()
        await parts.editor.didShow(path: Self.home)
        let undoManager = parts.editor.undoManager
        undoManager.beginUndoGrouping()
        undoManager.registerUndo(withTarget: parts.page) { _ in }
        undoManager.setActionName("Delete Page")
        undoManager.endUndoGrouping()
        let step = Op.setProp(blockId: "n2", propName: "id", value: .string("a"), previousValue: .null)
        try #require(parts.editor.canvas).undoCoordinator.registerApplied(op: step, inverse: .op(step), actionName: "Edit")
        #expect(undoManager.undoActionName == "Edit")

        parts.editor.didLeaveSite()
        #expect(parts.editor.status == .off)
        #expect(undoManager.undoActionName == "Delete Page", "it isn't the editor's")
        await parts.editor.didShow(path: Self.home)
        #expect(parts.editor.status == .editing)
    }

    @Test("the owner can turn the editor off, and it stays off on the next page")
    func off() async {
        let parts = parts()
        await parts.editor.didShow(path: Self.home)
        await parts.editor.setOn(false)
        #expect(parts.editor.canvas == nil)
        #expect(parts.page.scripts.contains { $0.contains("unmount") })
        await parts.editor.didShow(path: "src/pages/about.astro")
        #expect(parts.editor.canvas == nil)
        await parts.editor.setOn(true)
        #expect(parts.editor.canvas?.model.path == "src/pages/about.astro")
    }

    @Test("what a command can do comes from the selection")
    func enabled() async throws {
        let parts = parts()
        let editor = parts.editor
        #expect(!EditCommand.all.contains { editor.isEnabled($0) }, "no page is there")
        await editor.didShow(path: Self.home)
        #expect(editor.isEnabled(.insert("p")))
        #expect(editor.isEnabled(.element(.section)))
        #expect(!editor.isEnabled(.siteBlock("Gallery")), "the site has no such block")
        #expect(!editor.isEnabled(.undo))
        #expect(!editor.isEnabled(.duplicate))

        try await select("n2", in: editor)
        #expect(editor.isEnabled(.duplicate))
        #expect(editor.isEnabled(.moveUp))
        #expect(editor.isEnabled(.textType("h2")))
        #expect(editor.isChecked(.textType("p")) == true)
        #expect(editor.isChecked(.textType("h2")) == false)
        #expect(editor.isChecked(.duplicate) == nil)
        #expect(!editor.isEnabled(.format(.strong)), "no text is being edited")

        _ = await editor.receive(PageScript.json(["type": "text-editing-changed", "editing": true, "revision": 1.0] as [String: Any]))
        #expect(editor.isEnabled(.format(.strong)))
        #expect(editor.isEnabled(.undo))
    }

    @Test("Cut, Copy and Paste are the browser's in a text, and the app's for a block")
    func clipboard() async throws {
        let parts = parts()
        await parts.editor.didShow(path: Self.home)
        try await select("n2", in: parts.editor)
        await parts.editor.perform(.copy)
        #expect(parts.clipboard.html == "<p>One</p>")
        #expect(parts.page.commands.isEmpty)
        // The clipboard has no block of this site, because no container answers.
        await parts.editor.perform(.paste)
        #expect(parts.shell.beeps == 1)

        _ = await parts.editor.receive(PageScript.json(["type": "text-editing-changed", "editing": true, "revision": 1.0] as [String: Any]))
        for command in [EditCommand.cut, .copy, .paste, .pasteText, .delete] { await parts.editor.perform(command) }
        #expect(parts.page.commands == [.cut, .copy, .paste, .pasteText, .delete])
    }

    @Test("Undo takes back the words in a text first, and then the steps of the page")
    func undo() async {
        let parts = parts()
        await parts.editor.didShow(path: Self.home)
        var undone = 0
        parts.editor.undoManager.beginUndoGrouping()
        parts.editor.undoManager.registerUndo(withTarget: parts.page) { _ in undone += 1 }
        parts.editor.undoManager.endUndoGrouping()

        _ = await parts.editor.receive(PageScript.json(["type": "text-editing-changed", "editing": true, "revision": 1.0] as [String: Any]))
        parts.page.reply = true
        await parts.editor.perform(.undo)
        #expect(undone == 0)
        parts.page.reply = false
        await parts.editor.perform(.undo)
        #expect(undone == 1)
        #expect(parts.page.calls.last?.contains("save()") == true, "the edit of the text ends first")
    }

    @Test("Undo waits for a change that still runs, and takes back that one")
    func undoOfRunningChange() async throws {
        let parts = parts()
        await parts.editor.didShow(path: Self.home)
        var undone: [String] = []
        func step(_ name: String) {
            parts.editor.undoManager.beginUndoGrouping()
            parts.editor.undoManager.registerUndo(withTarget: parts.page) { _ in undone.append(name) }
            parts.editor.undoManager.endUndoGrouping()
        }
        step("first")
        let canvas = try #require(parts.editor.canvas)
        canvas.runningChanges.begin()
        let change = Task {
            for _ in 0..<100 { await Task.yield() }
            step("second")
            canvas.runningChanges.end()
        }
        await parts.editor.perform(.undo)
        await change.value
        #expect(undone == ["second"])
    }

    @Test("a right-click asks the window for a menu, and a command that can't be done beeps")
    func messages() async throws {
        let parts = parts()
        await parts.editor.didShow(path: Self.home)
        let menu = await parts.editor.receive(PageScript.json(["type": "context-menu", "blockId": "n3", "x": 10.0, "y": 20.0] as [String: Any]))
        #expect(menu?.block == "n3")
        #expect(menu?.point == WYSIWYGPoint(x: 10, y: 20))
        await parts.editor.perform(.duplicate)
        #expect(parts.shell.beeps == 1)
        await parts.editor.perform(.find)
        #expect(parts.editor.canvas?.isFindBarPresented == true)
        #expect(await parts.editor.receive("nonsense") == nil)
    }

    @Test("a file that is no picture is refused, and a picture that the page refuses leaves the site again")
    func image() async throws {
        let site = FileManager.default.temporaryDirectory.appending(path: "image-\(UUID().uuidString).anglesite")
        let folder = site.appending(path: "Source")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: site) }
        let parts = parts(source: folder)
        #expect(!parts.editor.isEnabled(.image))
        await parts.editor.didShow(path: Self.home)
        #expect(parts.editor.isEnabled(.image))
        var failures: [OwnerFailure] = []
        parts.editor.onFailure = { failures.append($0) }

        // The owner closes the list of files.
        await parts.editor.perform(.image)
        #expect(failures.isEmpty)

        let (text, picture) = (folder.appending(path: "notes.png"), folder.appending(path: "red.gif"))
        try Data("no picture".utf8).write(to: text)
        try Data("GIF89a".utf8).write(to: picture)
        parts.editor.chooseFile = { kind in
            #expect(kind == .image)
            return text
        }
        await parts.editor.perform(.image)
        #expect(failures == [ShellFailureCopy.file(.refused(.imageRefused(fileName: "notes.png")), .image)])

        // No container answers, so the page can't take it.
        await parts.editor.addImage(at: picture)
        #expect(parts.editor.canvas?.dropFailure != nil)
        let left = try? FileManager.default.contentsOfDirectory(atPath: folder.appending(path: "public/images").path(percentEncoded: false))
        #expect(left?.isEmpty != false, "\(left ?? [])")
    }

    private func select(_ id: String, in editor: PageEditor) async throws {
        #expect(await editor.receive(PageScript.json(["type": "selection-changed", "blockId": id] as [String: Any])) == nil)
        try #require(editor.canvas?.selectedBlockId == id)
    }
}

@Suite("The scripts for the web view")
struct PageScriptTests {
    @Test("a call has its variables, and its answer comes back")
    func call() throws {
        let sent = PageScript.call("return a + b", arguments: ["b": 2, "a": "x\"\n"], context: 7)
        let object = try #require(try JSONSerialization.jsonObject(with: Data(sent.utf8)) as? [String: Any])
        #expect(object["expression"] as? String == "(async ({ a, b }) => {\nreturn a + b\n})({\"a\":\"x\\\"\\n\",\"b\":2})")
        #expect(object["awaitPromise"] as? Bool == true)
        #expect(object["contextId"] as? Int == 7)

        #expect(try PageScript.value(of: #"{"result":{"type":"boolean","value":true}}"#) as? Bool == true)
        #expect(try PageScript.value(of: #"{"result":{"type":"undefined"}}"#) == nil)
        #expect(try PageScript.value(of: #"{"result":{"type":"object","subtype":"null","value":null}}"#) == nil)
        let error = #"{"result":{},"exceptionDetails":{"text":"Uncaught","exception":{"description":"TypeError: no"}}}"#
        #expect(throws: PageScript.Failure.self) { try PageScript.value(of: error) }
    }

    @Test("the page keeps the browser's own keys, and gets each other key one time")
    func keys() {
        let script = PageScript.keys(send: "send")
        #expect(script.contains(#""command":"undo""#))
        #expect(script.contains(#""command":"openSite""#))
        #expect(!script.contains(#""command":"selectAll""#))
        #expect(script.contains(#""command":"menu:Insert""#))
        #expect(["back", "nextArea", "menu:Edit"].allSatisfy(PageScript.isForAnyPage))
        #expect(!["closeWindow", "exit", "restartPreview", EditCommand.delete.id, "no such command"].contains(where: PageScript.isForAnyPage))
        #expect(EditCommand(id: EditCommand.format(.strong).id) == .format(.strong))
        #expect(EditCommand(id: EditCommand.textType("h3").id) == .textType("h3"))
        #expect(EditCommand(id: "no such command") == nil)
    }

    @Test("HTML for the clipboard has the places of its parts in bytes")
    func clipboardHTML() throws {
        let data = ClipboardHTML.data(for: "<p>Füße</p>")
        let text = String(decoding: data, as: UTF8.self)
        func place(_ name: String) throws -> Int {
            try #require(text.firstMatch(of: try Regex("\(name):(\\d+)", as: (Substring, Substring).self)).flatMap { Int($0.1) })
        }
        #expect(String(decoding: data[try place("StartFragment")..<place("EndFragment")], as: UTF8.self) == "<p>Füße</p>")
        #expect(String(decoding: data[try place("StartHTML")...], as: UTF8.self).hasPrefix("<html>"))
        #expect(try place("EndHTML") == data.count)
    }
}

// MARK: Stand-ins

@MainActor
private final class FakePage: EditorPage {
    private(set) var scripts: [String] = []
    private(set) var calls: [String] = []
    private(set) var commands: [BrowserCommand] = []
    var reply: Any?

    func run(_ script: String) { scripts.append(script) }
    func call(_ body: String, arguments: [String: Any], in world: WYSIWYGPageWorld) async throws -> Any? {
        calls.append(body)
        return reply
    }
    func find(_ query: String, backwards: Bool, found: @escaping @MainActor (Bool) -> Void) { found(true) }
    func focus() {}
    func perform(_ command: BrowserCommand) { commands.append(command) }
}

@MainActor
private final class FakeShell: WYSIWYGShell {
    private(set) var beeps = 0

    let words = EditorWords.shell
    let cssProperties: CSSPropertyCatalog? = nil
    func beep() { beeps += 1 }
    func announce(_ news: WYSIWYGNews) {}
    func refusedBlock(reason: OpRejectionReason, message: String?) -> OwnerFailure {
        ShellFailureCopy.refusedBlock(reason: reason, message: message)
    }
    func updateSlashMenu(_ update: WYSIWYGSlashMenu.Update, allItems: [WYSIWYGSlashMenuItem], on page: any WYSIWYGPage) {}
    func closeSlashMenu() {}
    func updateTextBar(_ update: WYSIWYGTextBar.Update, on page: any WYSIWYGPage) -> Bool { true }
    func closeTextBar() {}
    func performInTextBar(_ action: WYSIWYGTextBar.Action) {}
    func askForLink(on page: any WYSIWYGPage) {}
    func askForValue(_ kind: WYSIWYGValueEdit.Kind, on page: any WYSIWYGPage) {}
    func equationSheet(on page: any WYSIWYGPage) -> WYSIWYGEquationSheet? { nil }
    func drawingSheet(on page: any WYSIWYGPage) -> WYSIWYGDrawingSheet? { nil }
    func sayDrawingCannotOpen(on page: any WYSIWYGPage) async {}
    func unsavedDrawing(_ error: (any Error)?) -> OwnerFailure { OwnerFailure(summary: "not saved", detail: nil) }
}

@MainActor
private final class FakeClipboard: WYSIWYGPasteboard {
    private(set) var changeCount = 0
    private(set) var html: String?
    private var data: Data?
    func write(html: String, plainText: String, block: Data?) {
        changeCount += 1
        (self.html, data) = (html, block)
    }
    func add(block: Data) { data = block }
    func block() -> Data? { data }
}

/// A site whose container never answers.
private actor NoRuntime: SiteRuntime {
    let mcpClient = MCPClient(supervisor: .shared)
    let state = SiteRuntimeState.idle
    func start(siteID: String, siteDirectory: URL) async {}
    func stop() async {}
    func observe() -> AsyncStream<SiteRuntimeState> { AsyncStream { $0.finish() } }
}
