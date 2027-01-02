import AnglesiteBridgeCore
import AnglesiteCore
import AnglesiteShellCore
import Foundation
import WinSDK
import WinUI
import WindowsFoundation

/// The window's own parts of the block editor: the list for `/`, the bar over selected text, and the small
/// windows that ask for a link, a date, a reading or a formula. The Mac's are in `MacWYSIWYGShell`.
@MainActor
final class EditorShell: WYSIWYGShell {
    let words = EditorWords.shell
    let cssProperties = EditorShell.bundledCSSProperties
    /// Read once: the file has 842 properties.
    private static let bundledCSSProperties = ShellModel.cssProperties(programFolder: WindowsShell.programFolder)
    /// For Add Link… in the bar over selected text.
    var addLink: () -> Void = {}

    /// What goes over the page, in the same grid.
    var panels: [FrameworkElement] { [slashPanel.view, textPanel.view] }

    private let page: PreviewWebView
    private let slashList = StackPanel()
    private let slashScroll = ScrollViewer()
    private lazy var slashPanel = FloatingPanel(slashScroll)
    private var slashButtons: [(id: String, button: Button)] = []
    private var slashChoice: String?
    private var slashRevision = -Double.infinity

    private let textButtons = StackPanel()
    private lazy var textPanel = FloatingPanel(textButtons)
    private var formatButtons: [(format: WYSIWYGTextBar.Format, button: Button)] = []
    private var textRevision = -Double.infinity

    /// The open window that asks for a value. A second one must not open over the same text.
    private var question: Flyout?
    /// The next question waits for the page's answer.
    private var isAsking = false

    init(page: PreviewWebView) {
        self.page = page
        slashScroll.content = slashList
        slashScroll.maxHeight = 320
        slashScroll.minWidth = 220
        try? AutomationProperties.setName(slashList, "Blocks")
        textButtons.orientation = .horizontal
        textButtons.spacing = 2
        try? AutomationProperties.setName(textButtons, "Format")
        for (format, glyph) in [(WYSIWYGTextBar.Format.strong, "\u{E8DD}"), (.em, "\u{E8DB}"), (.code, "\u{E943}"), (.link, "\u{E71B}")] {
            let name = EditCommand.format(format).title
            let button = panelButton(symbol(glyph), name: format == .link ? EditCommand.addLink.title : name) { [weak self] in
                if format == .link {
                    self?.addLink()
                } else if let action = WYSIWYGTextBar.Action(rawValue: format.rawValue) {
                    self?.performInTextBar(action)
                }
            }
            formatButtons.append((format, button))
            textButtons.children.append(button)
        }
    }

    // MARK: Small signs

    func beep() { MessageBeep(UINT(MB_OK)) }

    func announce(_ news: WYSIWYGNews) {
        let text = switch news {
        case .notFound(let query): "\(query) not found"
        case .moved(let direction, let index, let count):
            "Moved \(direction == .up ? "up" : "down"), \(index + 1) of \(count)"
        case .pasted(let index, let count): "Pasted, \(index + 1) of \(count)"
        case .failure(let text): text
        }
        AnglesiteWindows.announce(text, from: page.view)
    }

    func refusedBlock(reason: OpRejectionReason, message: String?) -> OwnerFailure {
        ShellFailureCopy.refusedBlock(reason: reason, message: message)
    }

    // MARK: The list for "/"

    func updateSlashMenu(_ update: WYSIWYGSlashMenu.Update, allItems: [WYSIWYGSlashMenuItem], on page: any WYSIWYGPage) {
        guard update.revision > slashRevision else { return }
        slashRevision = update.revision
        guard let state = update.state else { return closeSlashMenu() }
        if slashButtons.map(\.id) != state.itemIDs {
            slashList.children.clear()
            slashButtons = state.itemIDs.compactMap { id in
                guard let item = allItems.first(where: { $0.id == id }) else { return nil }
                let button = panelButton(item.title, name: item.title) { [weak self] in
                    self?.call(WYSIWYGSlashMenu.chooseScript, ["id": id])
                }
                button.horizontalAlignment = .stretch
                button.horizontalContentAlignment = .left
                slashList.children.append(button)
                return (id, button)
            }
        }
        for (id, button) in slashButtons { mark(button, id == state.selectedID) }
        slashPanel.show(.below, state.rect, in: self.page.view)
        guard state.selectedID != slashChoice else { return }
        slashChoice = state.selectedID
        // The keyboard is in the page, so a screen reader doesn't see the choice by itself.
        if let chosen = allItems.first(where: { $0.id == state.selectedID }) { AnglesiteWindows.announce(chosen.title, from: self.page.view) }
        try? slashButtons.first { $0.id == state.selectedID }?.button.startBringIntoView()
    }

    func closeSlashMenu() {
        slashChoice = nil
        slashPanel.hide()
    }

    // MARK: The bar over selected text

    func updateTextBar(_ update: WYSIWYGTextBar.Update, on page: any WYSIWYGPage) -> Bool {
        guard update.revision > textRevision else { return false }
        textRevision = update.revision
        // Nothing on Windows writes suggestions yet, so there are only the buttons.
        guard let state = update.state, state.phase == .buttons else {
            closeTextBar()
            return true
        }
        for (format, button) in formatButtons { mark(button, state.formats.contains(format)) }
        textPanel.show(.above, state.rect, in: self.page.view)
        return true
    }

    func closeTextBar() { textPanel.hide() }

    func performInTextBar(_ action: WYSIWYGTextBar.Action) { call(WYSIWYGTextBar.performScript, ["action": action.rawValue]) }

    private func call(_ script: String, _ arguments: [String: Any]) {
        Task { _ = await answer(to: script, arguments) }
    }

    /// Calls the editor in the page. A script error goes to the log, and is no answer.
    private func answer(to script: String, _ arguments: [String: Any] = [:]) async -> Any? {
        do {
            return try await page.call(script, arguments: arguments, in: .page)
        } catch {
            await LogCenter.shared.append(source: "editor", level: .error, text: "a script failed: \(error)")
            return nil
        }
    }

    // MARK: Questions over selected text

    func askForLink(on page: any WYSIWYGPage) {
        Task {
            guard question == nil, !isAsking else { return beep() }
            isAsking = true
            defer { isAsking = false }
            guard let context = WYSIWYGLinkEdit.Context(jsReply: await answer(to: WYSIWYGLinkEdit.beginScript)) else { return beep() }
            let address = TextBox()
            address.header = "Link to"
            address.placeholderText = "example.com"
            address.text = context.href ?? ""
            address.minWidth = 300
            ask([address], button: context.href == nil ? "Add Link" : "Update Link", over: context.rect) { [weak self] in
                let reply = await self?.answer(to: WYSIWYGLinkEdit.commitScript, ["href": address.text]) as? String
                switch reply.flatMap(WYSIWYGLinkEdit.CommitResult.init(rawValue:)) ?? .stale {
                case .invalid: return "That address can't be used as a link."
                case .stale: self?.beep()
                case .applied, .removed: break
                }
                return nil
            }
        }
    }

    func askForValue(_ kind: WYSIWYGValueEdit.Kind, on page: any WYSIWYGPage) {
        Task {
            guard question == nil, !isAsking else { return beep() }
            isAsking = true
            defer { isAsking = false }
            guard let context = WYSIWYGValueEdit.Context(jsReply: await answer(to: WYSIWYGValueEdit.beginScript, ["kind": kind.rawValue]))
            else { return beep() }
            switch kind {
            case .time: askForDate(context)
            case .ruby: askForReading(context)
            }
        }
    }

    private func askForDate(_ context: WYSIWYGValueEdit.Context) {
        let old = (context.value ?? context.text).trimmingCharacters(in: .whitespaces)
        let known = WYSIWYGValueEdit.DateValue(attribute: old) ?? .init(date: .now, hasTime: false)
        let (date, time, hasTime) = (CalendarDatePicker(), TimePicker(), CheckBox())
        date.header = "Date"
        // Without this, a date from before the last hundred years becomes another one.
        date.minDate = DateTime(min(known.date, Date(timeIntervalSince1970: -10_000_000_000)))
        date.date = DateTime(known.date)
        hasTime.content = "With a time"
        hasTime.isChecked = known.hasTime
        try? AutomationProperties.setName(time, "Time")
        time.time = TimeSpan(seconds: ClockTime.seconds(of: known.date))
        time.visibility = known.hasTime ? .visible : .collapsed
        hasTime.onClick { time.visibility = hasTime.isChecked == true ? .visible : .collapsed }
        ask([date, hasTime, time], button: "OK", remove: context.value == nil ? nil : "Remove", over: context.rect) { [weak self] in
            guard let day = date.date else { return "Choose a date." }
            let moment = ClockTime.date(on: day.date, seconds: time.time.seconds)
            await self?.commit(.text(WYSIWYGValueEdit.DateValue(date: moment, hasTime: hasTime.isChecked == true).attribute()), of: .time)
            return nil
        } onRemove: { [weak self] in
            await self?.commit(nil, of: .time)
        }
    }

    private func askForReading(_ context: WYSIWYGValueEdit.Context) {
        var fields = WYSIWYGValueEdit.RubyFields(context)
        let whole = TextBox()
        whole.header = "How to read “\(context.text)”"
        whole.text = fields.whole
        whole.minWidth = 300
        let parts = fields.parts.map { part in
            let box = TextBox()
            box.header = part.text
            box.text = part.value
            return box
        }
        let each = StackPanel()
        each.spacing = 8
        for box in parts { each.children.append(box) }
        let split = CheckBox()
        split.content = "One for each character"
        split.isChecked = fields.isSplit
        split.visibility = fields.canSplit ? .visible : .collapsed
        func read() {
            fields.whole = whole.text
            for index in parts.indices { fields.parts[index].value = parts[index].text }
        }
        func show() {
            whole.visibility = fields.isSplit ? .collapsed : .visible
            each.visibility = fields.isSplit ? .visible : .collapsed
        }
        show()
        split.onClick {
            read()
            fields.split(split.isChecked == true)
            whole.text = fields.whole
            for index in parts.indices { parts[index].text = fields.parts[index].value }
            show()
        }
        ask([whole, each, split], button: "OK", remove: context.value == nil && context.readings.isEmpty ? nil : "Remove", over: context.rect) {
            [weak self] in
            read()
            await self?.commit(fields.value, of: .ruby)
            return nil
        } onRemove: { [weak self] in
            await self?.commit(nil, of: .ruby)
        }
    }

    private func commit(_ value: WYSIWYGValueEdit.Value?, of kind: WYSIWYGValueEdit.Kind) async {
        let reply = await answer(to: WYSIWYGValueEdit.commitScript, ["kind": kind.rawValue, "value": value?.jsValue ?? NSNull()]) as? String
        if reply.flatMap(WYSIWYGLinkEdit.CommitResult.init(rawValue:)) ?? .stale == .stale { beep() }
    }

    /// Opens a small window under the selected text. The page keeps the text selected until it closes.
    ///
    /// - Parameters:
    ///   - fields: The fields, from the top down.
    ///   - button: What the button that uses the values says. Enter does the same.
    ///   - remove: What the button that takes the old value away says.
    ///   - rect: Where the text is.
    ///   - onUse: Uses the values. It returns what is wrong with them, and then the window stays.
    ///   - onRemove: Takes the old value away.
    private func ask(
        _ fields: [FrameworkElement], button: String, remove: String? = nil, over rect: WYSIWYGLinkEdit.ViewportRect,
        onUse: @escaping @MainActor () async -> String?, onRemove: @escaping @MainActor () async -> Void = {}
    ) {
        let flyout = Flyout()
        let problem = TextBlock()
        problem.textWrapping = .wrap
        problem.maxWidth = 300
        problem.foreground = brush("SystemFillColorCriticalBrush")
        problem.visibility = .collapsed
        var (isUsed, isWorking) = (false, false)
        func finish(_ work: @escaping @MainActor () async -> String?) {
            guard !isWorking else { return }
            isWorking = true
            Task {
                let wrong = await work()
                isWorking = false
                problem.text = wrong ?? ""
                problem.visibility = wrong == nil ? .collapsed : .visible
                if let wrong {
                    AnglesiteWindows.announce(wrong, from: problem)
                    beep()
                } else {
                    isUsed = true
                    try? flyout.hide()
                }
            }
        }

        let all = StackPanel()
        all.spacing = 12
        for field in fields { all.children.append(field) }
        all.children.append(problem)
        let buttons = StackPanel()
        buttons.orientation = .horizontal
        buttons.spacing = 8
        buttons.horizontalAlignment = .right
        let use = Button()
        use.content = button
        use.style = style("AccentButtonStyle")
        use.onClick { finish(onUse) }
        buttons.children.append(use)
        if let remove {
            let old = Button()
            old.content = remove
            old.onClick {
                finish {
                    await onRemove()
                    return nil
                }
            }
            buttons.children.append(old)
        }
        let cancel = Button()
        cancel.content = "Cancel"
        cancel.onClick { try? flyout.hide() }
        buttons.children.append(cancel)
        all.children.append(buttons)
        for field in fields {
            field.keyDown.addHandler { _, args in
                guard args?.key == .enter else { return }
                args?.handled = true
                ui { finish(onUse) }
            }
        }

        flyout.content = all
        flyout.closed.addHandler { [weak self] _, _ in
            ui {
                guard let self else { return }
                self.question = nil
                if !isUsed { self.page.run(WYSIWYGLinkEdit.cancelScript) }
                self.page.focus()
            }
        }
        question = flyout
        let options = FlyoutShowOptions()
        options.placement = .bottom
        // A place that was scrolled away still gets the window, in the middle of the page.
        let isInSight = rect.y + rect.height > 0 && rect.y < page.view.actualHeight
        options.position = isInSight
            ? Point(x: Float(rect.x + rect.width / 2), y: Float(rect.y + rect.height))
            : Point(x: Float(page.view.actualWidth / 2), y: Float(page.view.actualHeight / 2))
        try? flyout.showAt(page.view, options)
    }

    // MARK: Drawing

    /// There is no sheet for drawings on Windows yet. A double click on one says so.
    func drawingSheet(on page: any WYSIWYGPage) -> WYSIWYGDrawingSheet? {
        guard self.page.view.xamlRoot != nil else { return nil }
        return { [weak self] _, _, _ in
            await self?.say("Drawing", "You can't change a drawing in Anglesite for Windows yet. Your page is unchanged.")
            return nil
        }
    }

    func sayDrawingCannotOpen(on page: any WYSIWYGPage) async {
        await say("Drawing", "Anglesite can't read this drawing's file. Your page is unchanged.")
    }

    func unsavedDrawing(_ error: (any Swift.Error)?) -> OwnerFailure {
        OwnerFailure(summary: "The drawing was not saved. Your page is unchanged.", detail: error.map { "\($0)" })
    }

    private func say(_ title: String, _ text: String) async {
        let dialog = ContentDialog()
        dialog.xamlRoot = page.view.xamlRoot
        dialog.title = title
        dialog.content = text
        dialog.closeButtonText = "OK"
        _ = try? await dialog.showAsync().get()
    }

    // MARK: Formula

    func equationSheet(on page: any WYSIWYGPage) -> WYSIWYGEquationSheet? {
        guard self.page.view.xamlRoot != nil else { return nil }
        return { [weak self] in await self?.askForFormula($0, isBlock: $1) }
    }

    private func askForFormula(_ source: String?, isBlock: Bool) async -> String? {
        let dialog = ContentDialog()
        dialog.xamlRoot = page.view.xamlRoot
        dialog.title = "Equation"
        dialog.closeButtonText = "Cancel"
        guard let old = source.map(MathFormula.init(editing:)) ?? MathFormula(row: [], isBlock: isBlock),
              let latex = old.row.isEmpty ? "" : old.latex else {
            dialog.content = "Anglesite can't show this equation as LaTeX. You can delete it and add a new one."
            _ = try? await dialog.showAsync().get()
            return nil
        }
        let box = TextBox()
        box.header = "LaTeX"
        box.placeholderText = #"a^2 + b^2 = c^2"#
        box.text = latex
        box.textWrapping = .wrap
        box.minWidth = 380
        box.isSpellCheckEnabled = false
        let problem = TextBlock()
        problem.textWrapping = .wrap
        let all = StackPanel()
        all.spacing = 8
        all.children.append(box)
        all.children.append(problem)
        dialog.content = all
        dialog.primaryButtonText = source == nil ? "Add" : "Update"
        dialog.defaultButton = .primary

        var new: MathFormula?
        func read() {
            do throws(MathLaTeXProblem) {
                new = try MathFormula(latex: box.text, isBlock: old.isBlock)
                problem.text = ""
            } catch {
                new = nil
                problem.text = box.text.isEmpty ? "" : EditorWords.text(for: error)
            }
            dialog.isPrimaryButtonEnabled = new?.row.isEmpty == false
        }
        read()
        box.textChanged.addHandler { _, _ in ui(read) }
        let result = try? await dialog.showAsync().get()
        guard result == .primary, let new, new != old else { return nil }
        return new.mathML
    }
}
