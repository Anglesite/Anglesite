import AnglesiteCore
import Foundation

/// What the block editor needs from the app around it: the words in the owner's language, sounds, what a
/// screen reader says, and the native panels over the page.
@MainActor
public protocol WYSIWYGShell: AnyObject {
    var words: WYSIWYGShellWords { get }
    /// The CSS properties that the style editor knows. `nil` when the list can't be read.
    var cssProperties: CSSPropertyCatalog? { get }

    /// The sound for a command that can't do anything now.
    func beep()
    /// Has the screen reader say what happened.
    func announce(_ news: WYSIWYGNews)
    /// What the owner reads when the page doesn't take a new block.
    func refusedBlock(reason: OpRejectionReason, message: String?) -> OwnerFailure

    /// Shows, updates or closes the `/` list. `allItems` is the list that the page got when it was mounted.
    func updateSlashMenu(_ update: WYSIWYGSlashMenu.Update, allItems: [WYSIWYGSlashMenuItem], on page: any WYSIWYGPage)
    func closeSlashMenu()

    /// Shows, updates or closes the bar over selected text. Returns `false` for an update that is older than
    /// the last one.
    func updateTextBar(_ update: WYSIWYGTextBar.Update, on page: any WYSIWYGPage) -> Bool
    func closeTextBar()
    /// Does what a button of the bar does.
    func performInTextBar(_ action: WYSIWYGTextBar.Action)

    /// Asks for the address of a link over the selected text.
    func askForLink(on page: any WYSIWYGPage)
    /// Asks for a value, such as a date, over the selected text.
    func askForValue(_ kind: WYSIWYGValueEdit.Kind, on page: any WYSIWYGPage)
    /// The sheet that asks for a formula. `nil` when the page is in no window.
    func equationSheet(on page: any WYSIWYGPage) -> WYSIWYGEquationSheet?
    /// The sheet that makes or changes a drawing. `nil` when the page is in no window.
    func drawingSheet(on page: any WYSIWYGPage) -> WYSIWYGDrawingSheet?
    /// Says that a drawing's file can't be read, and comes back when the owner has seen it.
    func sayDrawingCannotOpen(on page: any WYSIWYGPage) async
    /// What the owner reads when the site didn't get a drawing's file. With no `error`, the file isn't a picture
    /// that the site can use.
    func unsavedDrawing(_ error: (any Error)?) -> OwnerFailure
}

/// Takes the source of the formula to change, or `nil` for a new one, and whether the formula is a block of its
/// own. Returns the new source, or `nil` when the owner cancels.
public typealias WYSIWYGEquationSheet = @MainActor (_ source: String?, _ isBlock: Bool) async -> String?

/// Takes the drawing to change, or `nil` for a new one, whether the page says that it is only decoration, and the
/// site's colors. Returns `nil` when the page stays as it is.
public typealias WYSIWYGDrawingSheet = @MainActor (
    _ drawing: SVGDrawing?, _ isDecorative: Bool, _ theme: DrawingTheme
) async -> DrawingEditor.Result?

/// What a screen reader says after a command of the block editor.
public enum WYSIWYGNews: Equatable, Sendable {
    /// Find has no match for `query`.
    case notFound(query: String)
    case moved(SiblingMove.Direction, newIndex: Int, siblingCount: Int)
    case pasted(newIndex: Int, siblingCount: Int)
    /// The text that a failure message shows.
    case failure(String)
}

/// The block editor's own words, in the owner's language.
public struct WYSIWYGShellWords: Sendable {
    /// The names of undo steps.
    public var cut: String
    public var paste: String
    public var changeMicrodata: String
    public var changeDrawing: String
    /// What a form block is called.
    public var form: String
    /// The words that the elements of the Insert menu start with.
    public var elements: WYSIWYGPageElement.Words
    /// The engine's own text by its key (`JS/wysiwyg-engine/src/strings.ts`). With none, the engine shows its
    /// English text.
    public var engine: [String: String]

    public init(
        cut: String, paste: String, changeMicrodata: String, changeDrawing: String, form: String, elements: WYSIWYGPageElement.Words,
        engine: [String: String]
    ) {
        self.cut = cut
        self.paste = paste
        self.changeMicrodata = changeMicrodata
        self.changeDrawing = changeDrawing
        self.form = form
        self.elements = elements
        self.engine = engine
    }
}

/// The system's pasteboard, as Copy, Cut and Paste of a block use it.
@MainActor
public protocol WYSIWYGPasteboard: AnyObject {
    /// A number that is different after each change, by any app.
    var changeCount: Int { get }
    /// Replaces what is on the pasteboard. `block` is a `WYSIWYGBlockClipboardPayload`, which only Anglesite reads.
    func write(html: String, plainText: String, block: Data?)
    /// Adds the block to what `write` put there.
    func add(block: Data)
    /// The block on the pasteboard, if one is there.
    func block() -> Data?
}
