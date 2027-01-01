import Accessibility
import AnglesiteBridge
import AnglesiteBridgeCore
import AnglesiteCore
import AppKit
import WebKit

/// The Mac app around one block editor: the words from the String Catalog, VoiceOver, and the panels over the
/// page. The editor itself is `WYSIWYGCanvasController`, which each system has.
@MainActor
final class MacWYSIWYGShell: WYSIWYGShell {
    /// For Add Link… in the bar over selected text.
    weak var controller: WYSIWYGCanvasController?

    private lazy var slashMenu = WYSIWYGSlashMenuPresenter()
    private lazy var textBar = WYSIWYGTextBarPresenter { [weak self] in self?.controller?.presentLinkEditor() }
    private lazy var linkPopover = WYSIWYGLinkPopoverPresenter()

    var words: WYSIWYGShellWords {
        WYSIWYGShellWords(
            cut: String(localized: "Cut"), paste: String(localized: "Paste"),
            changeMicrodata: String(localized: "Change Microdata"),
            changeDrawing: String(localized: "Change Drawing"), form: String(localized: "Form"),
            elements: WYSIWYGSlashMenuItems.elementWords, engine: WYSIWYGEngineStrings.table)
    }

    var cssProperties: CSSPropertyCatalog? { ComponentEditorModel.bundledCSSProperties }

    func beep() { NSSound.beep() }

    func announce(_ news: WYSIWYGNews) {
        switch news {
        case .notFound(let query):
            AccessibilityNotification.Announcement(String(
                localized: "\(query) not found", comment: "VoiceOver: read when Find has no match on the page. The placeholder is what the owner looks for.")).post()
        case .moved(let direction, let newIndex, let siblingCount):
            BlockMoveAnnouncement.post(direction: direction, newIndex: newIndex, siblingCount: siblingCount)
        case .pasted(let newIndex, let siblingCount):
            BlockMoveAnnouncement.postPasted(newIndex: newIndex, siblingCount: siblingCount)
        case .failure(let summary):
            AccessibilityNotification.Announcement(summary).post()
        }
    }

    func refusedBlock(reason: OpRejectionReason, message: String?) -> OwnerFailure {
        WYSIWYGDropFailure.refused(reason: reason, message: message, subject: .block)
    }

    func updateSlashMenu(_ update: WYSIWYGSlashMenu.Update, allItems: [WYSIWYGSlashMenuItem], on page: any WYSIWYGPage) {
        guard let webView = page as? WKWebView else { return }
        slashMenu.update(update, allItems: allItems, in: webView)
    }

    func closeSlashMenu() { slashMenu.close() }

    func updateTextBar(_ update: WYSIWYGTextBar.Update, on page: any WYSIWYGPage) -> Bool {
        guard let webView = page as? WKWebView else { return false }
        return textBar.update(update, in: webView)
    }

    func closeTextBar() { textBar.close() }

    func performInTextBar(_ action: WYSIWYGTextBar.Action) { textBar.perform(action) }

    func askForLink(on page: any WYSIWYGPage) {
        guard let webView = page as? WKWebView else { return }
        Task { await linkPopover.present(in: webView) }
    }

    func askForValue(_ kind: WYSIWYGValueEdit.Kind, on page: any WYSIWYGPage) {
        guard let webView = page as? WKWebView else { return }
        Task { await linkPopover.presentValue(kind, in: webView) }
    }

    func equationSheet(on page: any WYSIWYGPage) -> WYSIWYGEquationSheet? {
        guard let window = (page as? WKWebView)?.window else { return nil }
        return { await EquationSheetPresenter.ask($0, isBlock: $1, over: window) }
    }

    func drawingSheet(on page: any WYSIWYGPage) -> WYSIWYGDrawingSheet? {
        guard let window = (page as? WKWebView)?.window else { return nil }
        return { await DrawingSheetPresenter.ask($0, isDecorative: $1, theme: $2, over: window) }
    }

    func sayDrawingCannotOpen(on page: any WYSIWYGPage) async {
        guard let window = (page as? WKWebView)?.window else { return }
        await DrawingSheetPresenter.sayCannotOpen(over: window)
    }

    func unsavedDrawing(_ error: (any Error)?) -> OwnerFailure {
        error.map { WYSIWYGDropFailure.notSaved($0, subject: .image) } ?? WYSIWYGDropFailure.notUsableImage
    }
}

extension WYSIWYGCanvasController {
    /// An editor in the Mac app. `manifest` is the site's own list of blocks, and `forms` are the forms that the
    /// owner made.
    convenience init(
        initialModel: BlockModel, transport: any WYSIWYGHostTransport, manifest: BlockManifest = BlockManifest(blocks: []),
        forms: [SiteForm] = []
    ) {
        let shell = MacWYSIWYGShell()
        self.init(
            initialModel: initialModel, transport: transport,
            blockPalette: WYSIWYGBlockPalette.entries(
                text: WYSIWYGSlashMenuItems.pageItems, image: WYSIWYGSlashMenuItems.image, manifest: manifest, forms: forms),
            shell: shell)
        shell.controller = self
    }

    /// The page as the Mac app's own panels need it.
    var webView: WKWebView? {
        get { page as? WKWebView }
        set { page = newValue }
    }

    @discardableResult
    func copySelectedBlock(pasteboard: NSPasteboard = .general) -> Task<Void, Never>? {
        copySelectedBlock(to: pasteboard)
    }

    func cutSelectedBlock(pasteboard: NSPasteboard = .general) async { await cutSelectedBlock(to: pasteboard) }

    func canPasteBlock(pasteboard: NSPasteboard = .general) -> Bool { canPasteBlock(from: pasteboard) }

    func pasteBlock(pasteboard: NSPasteboard = .general) async { await pasteBlock(from: pasteboard) }
}
