import Foundation
@testable import AnglesiteBridgeCore
@testable import AnglesiteCore

/// An app around the block editor that writes down what the editor asks of it.
@MainActor
final class FakeWYSIWYGShell: WYSIWYGShell {
    enum Call: Equatable {
        case beep, closeSlashMenu, closeTextBar, askForLink
        case askForValue(WYSIWYGValueEdit.Kind)
        case slashMenu([String])
        case textBar(WYSIWYGTextBar.Action)
        case drawingSheet(description: String?, isDecorative: Bool)
        case drawingCannotOpen
    }

    private(set) var calls: [Call] = []
    private(set) var news: [WYSIWYGNews] = []
    /// What the owner types in the Equation sheet, or `nil` for Cancel.
    var formula: String?
    /// What the owner draws in the Drawing sheet, or `nil` for Cancel.
    var drawing: DrawingEditor.Result?

    let words = WYSIWYGShellWords(
        cut: "Cut", paste: "Paste", changeMicrodata: "Change Microdata", changeDrawing: "Change Drawing", form: "Form",
        elements: .init(
            details: "Details", open: "Open", close: "Close", navigation: "Related pages", search: "Search",
            progress: "Progress", meter: "Level"),
        engine: ["selectionToolbar.accept": "Use"])
    let cssProperties = try? CSSPropertyCatalog.bundled()

    func beep() { calls.append(.beep) }
    func announce(_ news: WYSIWYGNews) { self.news.append(news) }
    func refusedBlock(reason: OpRejectionReason, message: String?) -> OwnerFailure {
        OwnerFailure(summary: "refused: \(reason.rawValue)", detail: message)
    }
    func updateSlashMenu(_ update: WYSIWYGSlashMenu.Update, allItems: [WYSIWYGSlashMenuItem], on page: any WYSIWYGPage) {
        calls.append(.slashMenu(allItems.map(\.id)))
    }
    func closeSlashMenu() { calls.append(.closeSlashMenu) }
    func updateTextBar(_ update: WYSIWYGTextBar.Update, on page: any WYSIWYGPage) -> Bool { true }
    func closeTextBar() { calls.append(.closeTextBar) }
    func performInTextBar(_ action: WYSIWYGTextBar.Action) { calls.append(.textBar(action)) }
    func askForLink(on page: any WYSIWYGPage) { calls.append(.askForLink) }
    func askForValue(_ kind: WYSIWYGValueEdit.Kind, on page: any WYSIWYGPage) { calls.append(.askForValue(kind)) }
    func equationSheet(on page: any WYSIWYGPage) -> WYSIWYGEquationSheet? { { [formula] _, _ in formula } }
    func drawingSheet(on page: any WYSIWYGPage) -> WYSIWYGDrawingSheet? {
        { [weak self] old, isDecorative, _ in
            self?.calls.append(.drawingSheet(description: old?.description, isDecorative: isDecorative))
            return self?.drawing
        }
    }
    func sayDrawingCannotOpen(on page: any WYSIWYGPage) async { calls.append(.drawingCannotOpen) }
    func unsavedDrawing(_ error: (any Error)?) -> OwnerFailure {
        OwnerFailure(summary: "not saved", detail: error.map { "\($0)" })
    }
}

/// A web view that writes down the scripts it gets. A call that returns something answers with `reply`.
@MainActor
final class FakeWYSIWYGPage: WYSIWYGPage {
    private(set) var scripts: [String] = []
    private(set) var calls: [(body: String, world: WYSIWYGPageWorld)] = []
    private(set) var searches: [String] = []
    private(set) var focusCount = 0
    var reply: Any?
    /// Whether the page has the words that Find looks for.
    var hasMatch = true

    func run(_ script: String) { scripts.append(script) }
    func call(_ body: String, arguments: [String: Any], in world: WYSIWYGPageWorld) async throws -> Any? {
        calls.append((body, world))
        return reply
    }
    func find(_ query: String, backwards: Bool, found: @escaping @MainActor (Bool) -> Void) {
        searches.append(query)
        found(hasMatch)
    }
    func focus() { focusCount += 1 }
}

@MainActor
final class FakeWYSIWYGPasteboard: WYSIWYGPasteboard {
    private(set) var changeCount = 0
    private(set) var html: String?
    private(set) var plainText: String?
    private var data: Data?

    func write(html: String, plainText: String, block: Data?) {
        changeCount += 1
        (self.html, self.plainText, data) = (html, plainText, block)
    }
    func add(block: Data) { data = block }
    func block() -> Data? { data }
}

extension WYSIWYGSlashMenuItem {
    static let paragraph = WYSIWYGSlashMenuItem(
        id: "p", title: "Paragraph", symbolName: "text.alignleft", block: .init(kind: .text, componentName: "p"))
    static func heading(_ level: Int) -> WYSIWYGSlashMenuItem {
        WYSIWYGSlashMenuItem(
            id: "h\(level)", title: "Heading \(level)", symbolName: "textformat.size",
            block: .init(kind: .text, componentName: "h\(level)"))
    }
    static let image = WYSIWYGSlashMenuItem(
        id: "img", title: "Image", symbolName: "photo", block: .init(kind: .element, componentName: "img"))
}

extension WYSIWYGCanvasController {
    convenience init(
        initialModel: BlockModel, transport: any WYSIWYGHostTransport, manifest: BlockManifest = BlockManifest(blocks: []),
        shell: FakeWYSIWYGShell = FakeWYSIWYGShell()
    ) {
        self.init(
            initialModel: initialModel, transport: transport,
            blockPalette: WYSIWYGBlockPalette.entries(text: [.paragraph, .heading(2)], image: .image, manifest: manifest),
            shell: shell)
    }
}
