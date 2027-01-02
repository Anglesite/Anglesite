import AnglesiteBridgeCore
import AnglesiteCore
import AnglesiteShellCore
import Foundation
import Observation
import WinUI
import WindowsFoundation

/// The block editor of a window: it joins ``PageEditor`` with the preview, the menus and the parts over the
/// page.
@MainActor
final class WindowEditor {
    /// Whether the owner wants to edit the pages of this window.
    private(set) var isOn = true
    /// What goes over the page, in the same grid.
    var views: [FrameworkElement] { shell.panels + [findBar.view, note] }

    private let page: PreviewWebView
    private let menu: MenuBarView
    private let shell: EditorShell
    private let clipboard: WindowsClipboard
    private let findBar = FindBar()
    private let note = TextBlock()
    private let onFailure: (OwnerFailure) -> Void
    /// Shows the fields of the selected block.
    var showFields: (PageEditor?) -> Void = { _ in }
    /// Asks the owner for a file of a kind.
    var chooseFile: @MainActor (WYSIWYGMediaFileKind) async -> URL? = { _ in nil }
    private var undoManager = UndoManager()
    private var pageChanges: RunningChanges?
    private var editor: PageEditor?
    private var failure: OwnerFailure?
    /// Counts the times that this looked at the editor, because only the last one goes on.
    private var watchCount = 0

    /// - Parameters:
    ///   - page: The preview.
    ///   - menu: The window's menus.
    ///   - window: The window's id.
    ///   - onFailure: Shows what the page refused.
    init(page: PreviewWebView, menu: MenuBarView, window: UInt64, onFailure: @escaping (OwnerFailure) -> Void) {
        (self.page, self.menu, self.onFailure) = (page, menu, onFailure)
        shell = EditorShell(page: page)
        clipboard = WindowsClipboard(window: window)
        note.text = "This page can't be edited here yet."
        note.style = style("CaptionTextBlockStyle")
        note.horizontalAlignment = .right
        note.verticalAlignment = .bottom
        note.margin = Thickness(left: 0, top: 0, right: 24, bottom: 8)
        note.visibility = .collapsed

        shell.addLink = { [weak self] in self?.perform(.addLink) }
        menu.insert = { [weak self] entry in
            guard let editor = self?.editor else { return }
            Task { await editor.insert(entry) }
        }
        page.willLeavePage = { [weak self] in self?.editor?.willLeavePage() }
        page.didShow = { [weak self] route in await self?.editor?.didShow(route: route) }
        page.didLeaveSite = { [weak self] in self?.editor?.didLeaveSite() }
        page.receive = { [weak self] json in
            guard let self, let editor, let place = await editor.receive(json) else { return }
            showMenu(for: place.block, at: place.point)
        }
        findBar.search = { [weak self] in self?.find($0, backwards: $1) }
        findBar.close = { [weak self] in
            self?.editor?.canvas?.isFindBarPresented = false
            self?.page.focus()
        }
        update()
    }

    /// Edits the pages of a site whose preview is there.
    func open(_ site: ShellModel.OpenedSite) {
        stop()
        let editor = PageEditor(site: site, page: page, shell: shell, pasteboard: clipboard, undoManager: undoManager)
        editor.chooseFile = { [weak self] in await self?.chooseFile($0) }
        editor.onFailure = { [weak self] in self?.onFailure($0) }
        self.editor = editor
        if !isOn { setOn(false) }
        watch()
    }

    /// Whether the owner types in a text of the page.
    var isEditingText: Bool { editor?.canvas?.isEditingText == true }
    /// Whether a change of the page is still on its way into the site's files.
    var hasRunningChanges: Bool { pageChanges?.isRunning == true || editor?.canvas?.runningChanges.isRunning == true }

    func save() async { await editor?.save() }

    /// Takes the editor off the page. The steps of Undo stay, because the site is the same.
    func stop() {
        editor?.stop()
        editor = nil
        watchCount += 1
        update()
    }

    /// Starts with no steps to undo, for another site.
    ///
    /// - Parameters:
    ///   - undoManager: The steps of the window, also of its pages and posts.
    ///   - pageChanges: The changes of pages and posts that Undo waits for.
    func start(_ undoManager: UndoManager, pageChanges: RunningChanges) {
        stop()
        self.undoManager = undoManager
        self.pageChanges = pageChanges
        update()
    }

    func setOn(_ isOn: Bool) {
        self.isOn = isOn
        guard let editor else { return }
        Task { await editor.setOn(isOn) }
    }

    func perform(_ command: EditCommand) {
        Task {
            if command == .undo || command == .redo { await pageChanges?.finish() }
            guard let editor else {
                // Without a preview there can still be a page to bring back.
                switch command {
                case .undo where undoManager.canUndo: undoManager.undo()
                case .redo where undoManager.canRedo: undoManager.redo()
                default: shell.beep()
                }
                return update()
            }
            await LogCenter.shared.append(source: "window", level: .info, text: "command: \(command.id)")
            await editor.perform(command)
            // An item changes its own mark at a click, also when the page then refuses the command.
            update()
        }
    }

    // MARK: Changes

    /// Shows what the editor says now, and again after each change.
    func watch() {
        watchCount += 1
        let mine = watchCount
        withObservationTracking {
            update()
        } onChange: { [weak self] in
            // All changes of one moment come in one update.
            Task { @MainActor in
                guard let self, self.watchCount == mine else { return }
                self.watch()
            }
        }
    }

    func update() {
        menu.update(editor, undoManager)
        showFields(editor)
        let canvas = editor?.canvas
        note.visibility = editor?.status == .cannotEdit ? .visible : .collapsed
        findBar.update(isShown: canvas?.isFindBarPresented == true, foundNothing: canvas?.findFoundNothing == true)
        if let new = canvas?.dropFailure, new != failure { onFailure(new) }
        failure = canvas?.dropFailure
    }

    private func find(_ words: String, backwards: Bool) {
        guard let canvas = editor?.canvas else { return }
        canvas.findQuery = words
        canvas.find(backwards: backwards)
    }

    // MARK: The menu of a block

    /// A right-click asks about the block, also while a text in it is being edited.
    private func showMenu(for block: BlockId, at point: WYSIWYGPoint) {
        guard let editor, let canvas = editor.canvas else { return }
        canvas.selectedBlockId = block
        let flyout = MenuFlyout()
        func item(_ command: EditCommand, isMarked: Bool? = nil) -> MenuFlyoutItem {
            let item = isMarked == nil ? MenuFlyoutItem() : ToggleMenuFlyoutItem()
            item.text = command.title
            item.isEnabled = editor.isEnabled(command)
            (item as? ToggleMenuFlyoutItem)?.isChecked = isMarked == true
            item.onClick { Task { await editor.perform(command, on: block) } }
            return item
        }
        for command in [EditCommand.cut, .copy, .paste] { flyout.items.append(item(command)) }
        if let current = canvas.textType(of: block) {
            let format = MenuFlyoutSubItem()
            format.text = "Format"
            for tag in WYSIWYGTextType.text + WYSIWYGTextType.lists where tag == current || canvas.canTurn(block, into: tag) {
                format.items.append(item(.textType(tag), isMarked: tag == current))
            }
            flyout.items.append(MenuFlyoutSeparator())
            flyout.items.append(format)
        }
        flyout.items.append(MenuFlyoutSeparator())
        for command in [EditCommand.duplicate, .delete] { flyout.items.append(item(command)) }
        flyout.items.append(MenuFlyoutSeparator())
        for command in [EditCommand.moveUp, .moveDown] { flyout.items.append(item(command)) }
        try? flyout.showAt(page.view, Point(x: Float(point.x), y: Float(point.y)))
    }
}

/// The small bar that finds words on the page.
@MainActor
final class FindBar {
    let view = Border()
    var search: (_ words: String, _ backwards: Bool) -> Void = { _, _ in }
    var close: () -> Void = {}

    private let words = TextBox()
    private let result = TextBlock()

    init() {
        words.placeholderText = "Find"
        words.width = 220
        try? AutomationProperties.setName(words, "Find")
        result.verticalAlignment = .center
        let parts = StackPanel()
        parts.orientation = .horizontal
        parts.spacing = 4
        parts.children.append(words)
        parts.children.append(result)
        for (glyph, command, backwards) in [("\u{E70E}", EditCommand.findPrevious, true), ("\u{E70D}", .findNext, false)] {
            let button = button(glyph, command.title) { [weak self] in
                guard let self else { return }
                search(words.text, backwards)
            }
            parts.children.append(button)
        }
        parts.children.append(button("\u{E711}", "Close") { [weak self] in self?.close() })
        words.keyDown.addHandler { [weak self] _, args in
            guard let key = args?.key, key == .enter || key == .escape else { return }
            args?.handled = true
            ui {
                guard let self else { return }
                key == .enter ? self.search(self.words.text, false) : self.close()
            }
        }
        view.child = parts
        view.padding = Thickness(left: 8, top: 8, right: 8, bottom: 8)
        view.margin = Thickness(left: 0, top: 8, right: 24, bottom: 0)
        view.cornerRadius = CornerRadius(topLeft: 8, topRight: 8, bottomRight: 8, bottomLeft: 8)
        view.horizontalAlignment = .right
        view.verticalAlignment = .top
        view.visibility = .collapsed
    }

    private func button(_ glyph: String, _ name: String, _ action: @escaping @MainActor () -> Void) -> Button {
        let button = Button()
        button.content = symbol(glyph)
        try? AutomationProperties.setName(button, name)
        try? ToolTipService.setToolTip(button, name)
        button.onClick(action)
        return button
    }

    func update(isShown: Bool, foundNothing: Bool) {
        result.text = foundNothing ? "Not found" : ""
        guard isShown != (view.visibility == .visible) else { return }
        view.background = brush("SolidBackgroundFillColorTertiaryBrush")
        view.visibility = isShown ? .visible : .collapsed
        guard isShown else { return }
        _ = try? words.focus(.keyboard)
        try? words.selectAll()
    }
}
