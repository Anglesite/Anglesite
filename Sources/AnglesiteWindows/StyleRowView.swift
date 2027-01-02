import AnglesiteCore
import AnglesiteShellCore
import WinUI

/// One property of the Style tab: its name, a control for its value, and a menu with the other values that it
/// can take.
@MainActor
final class StyleRowView {
    /// What a row does, and what it knows of the element.
    struct Context {
        /// Writes a value. Gives `false` when CSS does not accept it, and then nothing was written.
        let set: @MainActor (_ property: String, _ value: String) async -> Bool
        let remove: @MainActor (_ property: String) async -> Void
        /// Shows a value on the page without writing it. `nil` takes it away.
        let preview: @MainActor (_ property: String, _ value: String?) -> Void
        /// What the page's browser has of CSS, and the custom properties of the element.
        let support: @MainActor () -> StyleSupport
        let variables: @MainActor () -> [(name: String, value: String)]
        /// Where the value of a row comes from, when that is not the element's own style.
        let source: @MainActor (StyleRow) -> String
    }

    /// The controls for a value, next to the menu.
    private enum Field {
        case number(NumberBox), text(TextBox), color(ColorButton)

        @MainActor var view: FrameworkElement {
            switch self {
            case .number(let box): box
            case .text(let box): box
            case .color(let button): button.view
            }
        }
        @MainActor func isSame(as other: StyleControl, asText: Bool) -> Bool {
            switch (self, other) {
            case (.text, _) where asText: true
            case (.number, .measure), (.text, .text): !asText
            case (.color, .color(let css)): !asText && ColorButton.canShow(css)
            case (.text, .color(let css)): !ColorButton.canShow(css)
            default: false
            }
        }
    }

    let view = StackPanel()
    private(set) var row: StyleRow
    private let context: Context
    private let title: String
    private let line = Grid()
    private let menu = Button()
    private let note = TextBlock()
    private let parts = StackPanel()
    private var partRows: [StyleRowView] = []
    private var field: Field?
    /// The value that the field has from the page, or that it sent last.
    private var known = ""
    /// Shows the value as text, also when a control can show it.
    private var editsText = false
    private var isRefused = false
    /// The value that goes to the page after the one that is on its way.
    private var next: String?
    private var writing: Task<Void, Never>?
    private var isWriting: Bool { writing != nil }
    /// Sends the words of a text field that the owner is still in.
    private var sendText: @MainActor () -> Void = {}

    /// - Parameters:
    ///   - row: The property.
    ///   - shorthand: The property that this one is a part of.
    ///   - showsName: Whether to show the name in CSS too.
    ///   - context: What it does.
    init(_ row: StyleRow, in shorthand: String? = nil, showsName: Bool = false, _ context: Context) {
        (self.row, self.context) = (row, context)
        title = StyleWords.title(of: row, in: shorthand)
        view.spacing = 4
        parts.spacing = 8
        parts.margin = Thickness(left: 12, top: 4, right: 0, bottom: 4)
        parts.visibility = .collapsed
        for width in [GridUnitType.star, .auto] {
            let column = ColumnDefinition()
            column.width = GridLength(value: 1, gridUnitType: width)
            line.columnDefinitions.append(column)
        }
        line.columnSpacing = 4
        line.children.append(menu)
        menu.onClick { [weak self] in self?.openMenu() }
        note.textWrapping = .wrap
        note.style = style("CaptionTextBlockStyle")
        view.children.append(head(showsName && title != row.id ? "\(title) (\(row.id))" : title))
        for part in [line, note, parts] as [FrameworkElement] { view.children.append(part) }
        update(row)
    }

    /// The name, which opens the parts of a shorthand.
    private func head(_ name: String) -> FrameworkElement {
        guard !row.parts.isEmpty else {
            let text = TextBlock()
            text.text = name
            text.textWrapping = .wrap
            try? ToolTipService.setToolTip(text, row.id)
            return text
        }
        let button = panelButton("\(name) ▸", name: "Parts of \(name)") {}
        button.allowFocusOnInteraction = true
        button.isTabStop = true
        button.padding = Thickness(left: 0, top: 2, right: 8, bottom: 2)
        try? AutomationProperties.setItemStatus(button, "Collapsed")
        button.onClick { [weak self, weak button] in
            guard let self, let button else { return }
            let opens = parts.visibility == .collapsed
            parts.visibility = opens ? .visible : .collapsed
            button.content = "\(name) \(opens ? "▾" : "▸")"
            try? AutomationProperties.setItemStatus(button, opens ? "Expanded" : "Collapsed")
            announce(opens ? "Expanded" : "Collapsed", from: button)
            if opens { updateParts() }
        }
        return button
    }

    // MARK: The value

    /// Shows what the page has now.
    func update(_ new: StyleRow) {
        if new.value != row.value { isRefused = false }
        row = new
        let siteValues = StyleSiteValue.values(for: row.property, among: context.variables())
        let words = StyleWords.value(of: row, among: siteValues, asText: editsText)
        let label = TextBlock()
        label.text = words
        label.textTrimming = .characterEllipsis
        label.maxWidth = 190
        menu.content = label
        try? AutomationProperties.setName(menu, "\(title): \(words)")
        placeField()
        // A value that is on its way is newer than the page's.
        if !isWriting { updateField() }
        showNote()
        if parts.visibility == .visible { updateParts() }
    }

    private func showNote() {
        note.text = isRefused ? "CSS does not accept this value, so the page did not change." : context.source(row)
        note.visibility = note.text.isEmpty ? .collapsed : .visible
    }

    private func updateParts() {
        if partRows.count == row.parts.count {
            for (view, part) in zip(partRows, row.parts) { view.update(part) }
            return
        }
        parts.children.clear()
        partRows = row.parts.map { StyleRowView($0, in: row.id, context) }
        for part in partRows { parts.children.append(part.view) }
    }

    /// Puts the control for the value next to the menu, or only the menu for a word.
    private func placeField() {
        let hasField = switch row.control {
        case _ where editsText: true
        case .keyword, .siteValue: false
        case .measure, .color, .text: true
        }
        if hasField, field?.isSame(as: row.control, asText: editsText) == true { return }
        guard hasField || field != nil else { return layMenu(isAlone: true) }
        let (hadFocus, menuHadFocus) = (field.map { $0.view.focusState != .unfocused } ?? false, menu.focusState != .unfocused)
        field = hasField ? makeField() : nil
        line.children.clear()
        if let field { line.children.append(field.view) }
        line.children.append(menu)
        layMenu(isAlone: field == nil)
        if hadFocus || menuHadFocus { _ = try? (menuHadFocus ? menu : field?.view ?? menu).focus(.programmatic) }
    }

    private func layMenu(isAlone: Bool) {
        try? Grid.setColumn(menu, isAlone ? 0 : 1)
        try? Grid.setColumnSpan(menu, isAlone ? 2 : 1)
        menu.horizontalAlignment = isAlone ? .stretch : .right
        menu.horizontalContentAlignment = .left
    }

    private func makeField() -> Field {
        known = ""
        sendText = {}
        switch row.control {
        case .measure where !editsText:
            let box = NumberBox()
            box.spinButtonPlacementMode = .compact
            if let minimum = row.property.minimum { box.minimum = minimum }
            try? AutomationProperties.setName(box, title)
            let send: @MainActor (Double) -> Void = { [weak self] number in
                // An empty field has no number, and the page keeps the one that it has.
                guard let self, number.isFinite else { return }
                let new = StyleControl.format(number)
                guard new != known else { return }
                known = new
                commit(row.value(typed: new))
            }
            box.valueChanged.addHandler { _, _ in ui { send(box.value) } }
            // The box takes what the owner typed only when they leave it.
            sendText = {
                guard let typed = Double(box.text.replacingOccurrences(of: ",", with: ".")) else { return }
                send(max(typed, box.minimum))
            }
            return .number(box)
        case .color(let css) where !editsText && ColorButton.canShow(css):
            let button = ColorButton(name: title)
            button.preview = { [weak self] css in
                guard let self else { return }
                context.preview(row.id, css)
            }
            button.choose = { [weak self] css in
                guard let self else { return }
                if let css { commit(css) } else { context.preview(row.id, nil) }
            }
            return .color(button)
        default:
            let box = TextBox()
            box.fontFamily = FontFamily("Consolas")
            try? AutomationProperties.setName(box, title)
            let send: @MainActor () -> Void = { [weak self] in
                guard let self, box.text != known, !box.text.allSatisfy(\.isWhitespace) else { return }
                known = box.text
                commit(box.text)
            }
            sendText = send
            box.lostFocus.addHandler { _, _ in ui(send) }
            box.keyDown.addHandler { _, args in
                guard args?.key == .enter else { return }
                args?.handled = true
                ui(send)
            }
            return .text(box)
        }
    }

    private func updateField() {
        switch (field, row.control) {
        case (.number(let box)?, .measure(let number, let unit)):
            box.smallChange = row.property.step(unit: unit)
            let now = StyleControl.format(number)
            guard now != known else { return }
            known = now
            box.value = number
        case (.color(let button)?, .color(let css)): button.show(css)
        case (.text(let box)?, _):
            let now = row.value ?? ""
            // Not over words that the owner is typing.
            guard now != known, box.text == known else { return }
            known = now
            box.text = now
        default: break
        }
    }

    // MARK: The menu

    private func openMenu() {
        let flyout = MenuFlyout()
        func item(_ text: String, _ action: @escaping @MainActor () -> Void) -> MenuFlyoutItem {
            let item = MenuFlyoutItem()
            item.text = text
            item.onClick(action)
            return item
        }
        func value(_ css: String, _ text: String? = nil) -> MenuFlyoutItem { item(text ?? css) { [weak self] in self?.commit(css) } }
        func submenu(_ text: String, _ items: [MenuFlyoutItem]) {
            guard !items.isEmpty else { return }
            let menu = MenuFlyoutSubItem()
            menu.text = text
            for item in items { menu.items.append(item) }
            flyout.items.append(menu)
        }
        let words = context.support().keywords(of: row.property)
        submenu("From this site", StyleSiteValue.values(for: row.property, among: context.variables()).map { value($0.css, StyleWords.name(of: $0)) })
        if row.property.kinds.contains(.color) { flyout.items.append(value("#808080", "Other Color…")) }
        submenu("Number", row.property.offeredUnits.map { value(row.value(in: $0), $0.isEmpty ? "No unit" : $0) })
        if words.count > 24 {
            submenu("Words", words.map { value($0) })
        } else {
            for word in words { flyout.items.append(value(word)) }
        }
        flyout.items.append(MenuFlyoutSeparator())
        submenu("Reset", StyleControl.cssWideKeywords.map { value($0) })
        let asText = ToggleMenuFlyoutItem()
        asText.text = "Edit as CSS"
        asText.isChecked = editsText
        asText.onClick { [weak self] in
            guard let self else { return }
            editsText.toggle()
            update(row)
            if editsText { _ = try? field?.view.focus(.programmatic) }
        }
        flyout.items.append(asText)
        let specification = row.property.specification
        flyout.items.append(item("About \(row.id)") { WindowsShell.openInBrowser(specification) })
        if row.isDeclared {
            flyout.items.append(MenuFlyoutSeparator())
            flyout.items.append(item("Remove") { [weak self] in
                guard let self else { return }
                Task { await self.context.remove(self.row.id) }
            })
        }
        try? flyout.showAt(menu)
    }

    // MARK: Changes

    /// Sends the words that the owner has just typed, also those of the parts.
    func send() {
        sendText()
        for part in partRows { part.send() }
    }

    /// Waits until the page has all changes, also the words that the owner has just typed.
    func save() async {
        sendText()
        await writing?.value
        for part in partRows { await part.save() }
    }

    /// Sends a value, and after it only the last one that came in that time.
    private func commit(_ value: String) {
        next = value
        guard !isWriting else { return }
        let before = row.value
        writing = Task {
            var isAccepted = true
            while let value = next {
                next = nil
                isAccepted = await context.set(row.id, value)
            }
            writing = nil
            context.preview(row.id, nil)
            // The page shows an accepted value in a moment, and until then this row still has the old one.
            if isAccepted, row.value != before { updateField() }
            isRefused = !isAccepted
            showNote()
            if isRefused { announce(note.text, from: note) }
        }
    }
}
