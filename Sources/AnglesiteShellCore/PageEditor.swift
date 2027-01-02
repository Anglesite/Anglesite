import AnglesiteBridgeCore
import AnglesiteCore
import Foundation
import Observation

/// The web view that shows the page, as the Windows app's editor uses it.
@MainActor
public protocol EditorPage: WYSIWYGPage {
    /// Has the browser do one of its own commands, as its keys do, so that it can use the clipboard.
    func perform(_ command: BrowserCommand)
}

/// A command of the browser's own editor. The names are Chromium's.
public enum BrowserCommand: String, Sendable {
    case cut = "Cut", copy = "Copy", paste = "Paste", pasteText = "PasteAndMatchStyle"
    case delete = "Delete", selectAll = "SelectAll"
}

/// The block editor of one window (#569). It puts the editor on each page that the preview shows, and does
/// the commands of the Edit, Insert and Format menus with it. The editor itself is
/// `WYSIWYGCanvasController`, which the Mac has too.
@MainActor @Observable
public final class PageEditor {
    /// Whether the page that shows can be edited.
    public enum Status: Equatable, Sendable {
        /// No page shows, or the owner turned the editor off.
        case off
        case loading
        case editing
        /// The page isn't one that the block editor can change, such as a post.
        case cannotEdit
    }

    public private(set) var status = Status.off
    /// The editor of the page that shows now.
    public private(set) var canvas: WYSIWYGCanvasController?
    /// Whether the owner wants to edit the pages.
    public private(set) var isOn = true
    /// The steps of this window that Undo can take back.
    @ObservationIgnored public let undoManager: UndoManager
    /// Asks the owner for a file of a kind. `nil` is a no.
    @ObservationIgnored public var chooseFile: @MainActor (WYSIWYGMediaFileKind) async -> URL? = { _ in nil }
    /// Shows why a file isn't on the page.
    @ObservationIgnored public var onFailure: @MainActor (OwnerFailure) -> Void = { _ in }
    @ObservationIgnored private var lastChange: Task<Void, Never>?
    /// The messages of the page whose change the site has not answered yet, and who waits for the last one.
    @ObservationIgnored private var arriving = 0
    @ObservationIgnored private var waiting: [CheckedContinuation<Void, Never>] = []

    private let site: ShellModel.OpenedSite
    @ObservationIgnored private weak var page: (any EditorPage)?
    private let shell: any WYSIWYGShell
    private let pasteboard: any WYSIWYGPasteboard
    private let pageModels: PageModelClient
    private let logCenter: LogCenter
    /// The page that shows, as its file in the site's folder.
    private var path: String?
    /// Counts the pages, so that a slow answer about an earlier one is not used.
    @ObservationIgnored private var generation = 0

    /// - Parameters:
    ///   - site: The site that is open.
    ///   - page: The web view with its preview.
    ///   - shell: The window's own parts of the editor, such as its list for `/`.
    ///   - pasteboard: The system's clipboard.
    ///   - undoManager: The steps of the window, which can also have steps that aren't of the page.
    ///   - pageModels: Reads a page. `nil` asks the site's container.
    ///   - logCenter: The log.
    public init(
        site: ShellModel.OpenedSite, page: any EditorPage, shell: any WYSIWYGShell, pasteboard: any WYSIWYGPasteboard,
        undoManager: UndoManager = UndoManager(), pageModels: PageModelClient? = nil, logCenter: LogCenter = .shared
    ) {
        (self.site, self.page, self.shell, self.pasteboard, self.logCenter) = (site, page, shell, pasteboard, logCenter)
        self.undoManager = undoManager
        let runtime = site.runtime
        self.pageModels = pageModels ?? PageModelClient(mcpClient: { [weak runtime] in await runtime?.mcpClient })
        // Each change opens a group of its own (`WYSIWYGUndoCoordinator`).
        undoManager.groupsByEvent = false
    }

    // MARK: Pages

    /// Puts the editor on the page that the preview has just opened, or opened again.
    ///
    /// - Parameter route: The page's address in the site.
    public func didShow(route: String) async {
        await didShow(path: Self.file(of: route, in: site.sourceDirectory))
    }

    /// The file of the page at `route`, from the site's folder. A page of a folder can have either of two
    /// names. For a post it is a file that isn't there, and then the page can't be edited here.
    static func file(of route: String, in folder: URL?) -> String {
        let file = PageSourcePath.resolve(route: route, pages: [])
        let index = file.replacing(/\.astro$/, with: "/index.astro")
        guard let folder else { return file }
        func isThere(_ path: String) -> Bool { FileManager.default.fileExists(atPath: folder.appending(path: path).path(percentEncoded: false)) }
        return !isThere(file) && isThere(index) ? index : file
    }

    func didShow(path: String) async {
        let isSame = path == self.path
        self.path = path
        guard isOn else { return }
        if isSame, let canvas {
            // The page's script is new, and the change that made the preview open it again can come from
            // another app.
            canvas.mountEngine()
            await canvas.refreshFromSource { self.canvas === canvas }
        } else {
            await edit(path)
        }
    }

    /// For when the preview shows something that isn't a page of the site, such as the page of a link.
    public func didLeaveSite() {
        path = nil
        stop()
    }

    /// For when the preview leaves its page. The page can't say any more that a panel over it closes.
    public func willLeavePage() { canvas?.closeFloatingPanels() }

    /// Turns the editor on or off for this window.
    public func setOn(_ isOn: Bool) async {
        guard isOn != self.isOn else { return }
        self.isOn = isOn
        if isOn, let path {
            await edit(path)
        } else {
            await save()
            // The owner can turn it on again in that time.
            if !self.isOn { stop() }
        }
    }

    /// Waits until all changes are in the site's files, also the words that were typed a moment ago.
    public func save() async {
        await lastChange?.value
        await canvas?.saveText()
        await settled()
    }

    /// Waits until the site has all changes that run now: those that the page made itself, such as the words
    /// of a text that is no longer being edited, and those of the settings and the styles.
    private func settled() async {
        await canvas?.runningChanges.finish()
        _ = try? await page?.call(PageScript.waitForChanges, arguments: [:], in: .page)
        if arriving > 0 { await withCheckedContinuation { waiting.append($0) } }
    }

    /// Takes the editor off the page.
    public func stop() {
        generation += 1
        canvas?.closeFloatingPanels()
        canvas?.unmountEngine()
        canvas?.undoCoordinator.removeAll()
        canvas = nil
        status = .off
    }

    private func edit(_ path: String) async {
        generation += 1
        let mine = generation
        canvas?.undoCoordinator.removeAll()
        canvas = nil
        status = .loading
        let model: PageModel
        do {
            model = try await pageModels.fetch(path: path)
        } catch {
            await logCenter.append(source: "editor", level: .info, text: "\(path) can't be edited: \(error)")
            if mine == generation { status = .cannotEdit }
            return
        }
        let folder = site.sourceDirectory
        let parts = await SiteParts.read(from: folder, log: logCenter)
        guard mine == generation else { return }
        let seed = PageModelBlockAdapter.adapt(model)
        let new = WYSIWYGCanvasController(
            initialModel: seed,
            transport: SidecarWYSIWYGHostTransport(
                path: path, pageModelClient: pageModels, editRouter: site.router, rootId: model.tree.id,
                phoneNumbers: folder.map(PublicPhoneNumbers.init(sourceDirectory:))),
            // A new drawing needs the Mac app's Drawing sheet.
            blockPalette: WYSIWYGBlockPalette.entries(
                text: EditorWords.blocks, image: EditorWords.image, manifest: parts.manifest, forms: parts.forms
            ).filter { $0.componentName != SiteDrawing.componentName },
            shell: shell)
        new.undoCoordinator.undoManager = undoManager
        new.siteID = site.siteID
        new.nodeSourceClient = ComponentModelClient(mcpClient: { [weak runtime = site.runtime] in await runtime?.mcpClient })
        new.mediaSiteDirectory = folder
        new.qualityGateContext = parts.gates
        new.page = page
        canvas = new
        status = .editing
        new.mountEngine()
        await logCenter.append(source: "editor", level: .info, text: "the editor is on \(path)")
        await new.runQualityGates(model: seed)
    }

    /// What the editor needs from the site's files.
    private struct SiteParts: Sendable {
        var manifest = BlockManifest(blocks: [])
        var forms: [SiteForm] = []
        var gates: GateContext?

        static func read(from folder: URL?, log: LogCenter) async -> SiteParts {
            guard let folder else { return SiteParts() }
            return await Task.detached(priority: .userInitiated) {
                var parts = SiteParts()
                do {
                    parts.manifest = try BlockManifest.load(siteDirectory: folder)
                } catch {
                    await log.append(source: "editor", level: .warn, text: "couldn't read \(BlockManifest.fileName): \(error)")
                }
                // With a list of forms that can't be read, the site has the other blocks.
                parts.forms = (try? SiteFormsStore(sourceDirectory: folder).load()) ?? []
                parts.gates = GateContext.build(fromSourceDirectory: folder)
                return parts
            }.value
        }
    }

    // MARK: Messages of the page

    /// Takes a message of the page's script.
    ///
    /// - Parameter json: The message.
    /// - Returns: What the window has to show a menu for, or `nil`.
    public func receive(_ json: String) async -> (block: BlockId, point: WYSIWYGPoint)? {
        guard let body = try? JSONSerialization.jsonObject(with: Data(json.utf8), options: .fragmentsAllowed) else {
            await logCenter.append(source: "editor", level: .warn, text: "a message that isn't JSON: \(json.prefix(200))")
            return nil
        }
        let canvas = canvas
        let handlers = WYSIWYGOpsDispatcher.Handlers(
            imageReplace: { [router = site.router, logCenter] message in
                let reply = await router.apply(message)
                guard reply.failureKind != nil else { return reply }
                await logCenter.append(source: "editor", level: .error, text: "replacing the image failed: \(reply.message ?? "no reason")")
                // The page shows it, after it has put the old picture back.
                return reply.replacingMessage("Anglesite couldn't replace the image. Try again.")
            },
            onMatchedStyles: { [weak canvas] in await canvas?.receive($0) })
        arriving += 1
        let result = await WYSIWYGOpsDispatcher.dispatch(body: body, via: canvas, handlers: handlers)
        arriving -= 1
        if arriving == 0 {
            waiting.forEach { $0.resume() }
            waiting = []
        }
        switch result {
        case .contextMenu(let block, let point): return (block, point)
        case .selectionChanged(let block): canvas?.selectedBlockId = block
        case .textEditingChanged(let editing, let revision): canvas?.updateTextEditing(editing, revision: revision)
        case .slashMenu(let update): canvas?.updateSlashMenu(update)
        case .textBar(let update): canvas?.updateTextBar(update)
        case .textLayout(let update): canvas?.updateTextLayout(update)
        case .editFormula(let block): await canvas?.editEquation(block)
        case .focusInspector(let direction, let block):
            canvas?.selectedBlockId = block
            canvas?.inspectorFocusRequest = direction
        case .opResult(let id, let result): reply("_handleOpResult", id, result)
        case .writingHelpReply(let id, let outcome): reply("_handleWritingHelpReply", id, outcome)
        case .imageReplaceReply(let id, let outcome): reply("_handleImageReplaceReply", id, outcome)
        case .log(let text, let isWarning): await logCenter.append(source: "editor", level: isWarning ? .warn : .info, text: text)
        case .rejected(let reason): await logCenter.append(source: "editor", level: .warn, text: "rejected message: \(reason)")
        // Nothing on Windows asks for these.
        case .visibleElementsHandled, .visibleElementsDropped, .canvasSelectionHandled, .canvasSelectionDropped,
             .computedStylesHandled, .computedStylesDropped, .matchedStylesHandled, .matchedStylesDropped,
             .placementPickHandled, .placementPickDropped, .goalElementPickHandled, .goalElementPickDropped: break
        }
        return nil
    }

    private func reply(_ callback: String, _ id: String, _ payload: some Encodable) {
        guard let payload = try? JSONEncoder().encode(payload) else { return }
        page?.run("window.__anglesiteWysiwygHost?.\(callback)?.(\(PageScript.json(id)), \(String(decoding: payload, as: UTF8.self)))")
    }

    // MARK: Commands

    /// Whether the command can do something now.
    public func isEnabled(_ command: EditCommand) -> Bool {
        switch command {
        case .undo: return undoManager.canUndo || canvas?.isEditingText == true
        case .redo: return undoManager.canRedo || canvas?.isEditingText == true
        default: break
        }
        guard let canvas else { return false }
        let block = canvas.selectedBlockId
        switch command {
        case .undo, .redo, .copy, .paste, .selectAll, .find, .insert, .equation: return true
        case .image: return site.sourceDirectory != nil
        case .findNext, .findPrevious: return !canvas.findQuery.isEmpty
        case .cut: return canvas.isEditingText || canvas.canCutSelectedBlock
        case .delete: return canvas.isEditingText || block != nil
        case .pasteText, .lineBreak, .wordBreak, .format, .dateOrTime, .ruby, .addLink, .removeLink: return canvas.isEditingText
        case .duplicate, .selectParent: return block != nil
        case .moveUp: return canvas.canMoveSelectedBlock(.up)
        case .moveDown: return canvas.canMoveSelectedBlock(.down)
        case .element(let element): return canvas.canAdd(element)
        case .siteBlock(let component): return canvas.blockPalette.contains { $0.componentName == component }
        case .copyStyle: return canvas.canStyleSelection
        case .pasteStyle: return canvas.canStyleSelection && TextStyleClipboard.shared.style != nil
        case .align, .direction: return canvas.textLayout != nil
        case .textType(let tag): return block.map { canvas.canTurn($0, into: tag) } ?? false
        case .increaseLevel: return block.map { canvas.canIndent($0, outward: false) } ?? false
        case .decreaseLevel: return block.map { canvas.canIndent($0, outward: true) } ?? false
        }
    }

    /// Whether the command's item has a mark, or `nil` for one that never has.
    public func isChecked(_ command: EditCommand) -> Bool? {
        switch command {
        case .format(let format): canvas?.selectionFormats.contains(format) ?? false
        case .dateOrTime: canvas?.selectionFormats.contains(.time) ?? false
        case .ruby: canvas?.selectionFormats.contains(.ruby) ?? false
        case .align(let alignment): canvas?.textLayout?.alignment == alignment
        case .direction(let direction): canvas?.textLayout?.direction == direction
        case .textType(let tag): canvas.flatMap { canvas in canvas.selectedBlockId.flatMap(canvas.textType(of:)) } == tag
        default: nil
        }
    }

    /// Does a command of the menus. It beeps when the command can't do anything.
    ///
    /// - Parameters:
    ///   - command: The command.
    ///   - chosen: The block that it is for, also while a text in it is being edited, as in the menu of a
    ///     right-click. Without it, the command is for what is selected.
    public func perform(_ command: EditCommand, on chosen: BlockId? = nil) async {
        switch command {
        // These ask the owner first, for as long as that takes.
        case .image, .equation: await run(command, on: chosen)
        default: await inTurn { await self.run(command, on: chosen) }
        }
    }

    /// Does the changes of fast keys one after the other. Each one starts from the page as the one before it
    /// left it, or else the site refuses it.
    private func inTurn(_ change: @escaping @MainActor () async -> Void) async {
        let before = lastChange
        let change = Task {
            await before?.value
            await settled()
            await change()
            await canvas?.undoCoordinator.pendingPerform?.value
        }
        lastChange = change
        await change.value
    }

    private func run(_ command: EditCommand, on chosen: BlockId?) async {
        if let chosen { canvas?.selectedBlockId = chosen }
        guard isEnabled(command) else {
            await logCenter.append(source: "editor", level: .info, text: "nothing to do for \(command.id)")
            return shell.beep()
        }
        switch command {
        case .undo: return await undo()
        case .redo: return await redo()
        default: break
        }
        guard let canvas else { return }
        let block = canvas.selectedBlockId
        let isInText = canvas.isEditingText && chosen == nil
        switch command {
        case .undo, .redo: break
        case .cut: if isInText { page?.perform(.cut) } else { await canvas.cutSelectedBlock(to: pasteboard) }
        case .copy: if isInText || block == nil { page?.perform(.copy) } else { canvas.copySelectedBlock(to: pasteboard) }
        case .paste:
            if isInText {
                page?.perform(.paste)
            } else if canvas.canPasteBlock(from: pasteboard) {
                await canvas.pasteBlock(from: pasteboard)
            } else {
                shell.beep()
            }
        case .pasteText: page?.perform(.pasteText)
        case .delete: if isInText { page?.perform(.delete) } else { await canvas.deleteSelectedBlock() }
        case .selectAll: page?.perform(.selectAll)
        case .duplicate: await canvas.duplicateSelectedBlock()
        case .moveUp: await canvas.moveSelectedBlock(.up)
        case .moveDown: await canvas.moveSelectedBlock(.down)
        case .selectParent: canvas.selectParent()
        case .find: canvas.isFindBarPresented = true
        case .findNext: canvas.find()
        case .findPrevious: canvas.find(backwards: true)
        case .insert(let tag): await canvas.insertBlock(EditorWords.item(tag))
        case .element(let element): await canvas.add(element)
        case .siteBlock(let component):
            if let entry = canvas.blockPalette.first(where: { $0.componentName == component }) { await canvas.insertBlock(entry.item) }
        case .image: if let file = await chooseFile(.image) { await addImage(at: file) }
        case .lineBreak: canvas.insertLineBreak()
        case .wordBreak: canvas.insertWordBreak()
        case .equation: await canvas.editEquation()
        case .format(let format): canvas.applyFormat(format.rawValue)
        case .dateOrTime: canvas.presentValueEditor(.time)
        case .ruby: canvas.presentValueEditor(.ruby)
        case .copyStyle: canvas.copyStyle()
        case .pasteStyle: if let style = TextStyleClipboard.shared.style { canvas.pasteStyle(style) }
        case .align(let alignment): canvas.align(alignment)
        case .direction(let direction): canvas.setDirection(direction)
        case .textType(let tag): if let block { await canvas.turnBlock(block, into: tag)?.value }
        case .increaseLevel: if let block { await canvas.indentBlock(block, outward: false)?.value }
        case .decreaseLevel: if let block { await canvas.indentBlock(block, outward: true)?.value }
        case .addLink: canvas.presentLinkEditor()
        case .removeLink: canvas.removeLink()
        }
        await canvas.layoutChange?.value
    }

    /// Copies a picture into the site, and adds it to the page with no description, so that it has a note
    /// until the owner writes one or says that it is decoration.
    ///
    /// - Parameter file: The picture.
    public func addImage(at file: URL) async {
        guard let canvas, let folder = site.sourceDirectory else { return shell.beep() }
        let path: String
        do {
            path = try await Task.detached(priority: .userInitiated) {
                try await WYSIWYGMediaAssetImporter.importFile(at: file, kind: .image, siteDirectory: folder)
            }.value
        } catch {
            let problem = (error as? WYSIWYGMediaAssetImporter.ImportError).map(WYSIWYGBlockFields.FileProblem.refused) ?? .failed
            await logCenter.append(source: "editor", level: .error, text: "the picture was not added: \(error)")
            return onFailure(ShellFailureCopy.file(problem, .image))
        }
        canvas.trackMedia([path])
        var image = EditorWords.image
        image.block = .init(kind: .astro, componentName: "img", props: ["src": .string(path)])
        await canvas.insertBlock(image)
        // A picture that the page refused goes out of the site again, and so does one that Undo takes away.
        await canvas.reconcileMedia()
        await canvas.commitMedia([path])
    }

    /// Adds one of the site's own blocks, or one of its forms.
    public func insert(_ entry: WYSIWYGBlockPaletteEntry) async { await inTurn { await self.canvas?.insertBlock(entry.item) } }

    /// The site's own blocks for Insert ▸ Component, and its forms for Insert ▸ Form.
    public var siteBlocks: [WYSIWYGBlockPaletteEntry] {
        canvas?.blockPalette.filter { $0.group != .text && $0.componentName != WYSIWYGBlockPalette.formComponent && $0.id != "img" } ?? []
    }
    public var forms: [WYSIWYGBlockPaletteEntry] {
        canvas?.blockPalette.filter { $0.componentName == WYSIWYGBlockPalette.formComponent } ?? []
    }

    /// Takes back the last words in the text that is being edited, or else the last change of the page.
    private func undo() async {
        if await changesText(PageScript.undoInText) { return }
        undoManager.canUndo ? undoManager.undo() : shell.beep()
    }

    private func redo() async {
        if await changesText(PageScript.redoInText) { return }
        undoManager.canRedo ? undoManager.redo() : shell.beep()
    }

    private func changesText(_ script: String) async -> Bool {
        guard let canvas, canvas.isEditingText else { return false }
        if (try? await page?.call(script, arguments: [:], in: .page)) as? Bool == true { return true }
        // The text ends its edit, so that it shows what the app's own step makes of it.
        await canvas.saveText()
        return false
    }
}
