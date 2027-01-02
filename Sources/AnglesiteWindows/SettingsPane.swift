import AnglesiteBridgeCore
import AnglesiteCore
import AnglesiteShellCore
import Foundation
import WinUI
import WindowsFoundation

/// The pane with the settings of the page and of the block that is selected on it, and with the block's style.
/// There is no Save: a change is there when the owner leaves its field, as one step of Undo.
@MainActor
final class SettingsPane {
    let view = Grid()

    /// Asks the owner for a file of a kind.
    var chooseFile: @MainActor (WYSIWYGMediaFileKind) async -> URL? = { _ in nil }
    /// Does a change of the page, and shows what came of it.
    var change: (@escaping @MainActor () async -> SiteActions.Outcome) -> Void = { _ in }
    /// Shows why a change didn't happen.
    var onFailure: (OwnerFailure) -> Void = { _ in }

    /// The Style tab.
    let stylePane = StylePane()

    private let tabs = SelectorBar()
    private var tabItems: [SelectorBarItem] = []
    private let scroll = ScrollViewer()
    private let fieldsPart = StackPanel()
    private let page = Section()
    private let block = Section()
    private let nothing = TextBlock()
    private var settings: PageSettings?
    private var fields: WYSIWYGBlockFields?
    /// The fields that the block had when they were made.
    private var shown: [WYSIWYGPropDescriptor] = []

    init() {
        nothing.text = "Open a page to see its settings."
        nothing.textWrapping = .wrap
        fieldsPart.spacing = 24
        for part in [nothing, block.view, page.view] as [FrameworkElement] { fieldsPart.children.append(part) }
        stylePane.view.visibility = .collapsed
        let all = StackPanel()
        all.margin = Thickness(left: 12, top: 12, right: 12, bottom: 24)
        all.children.append(fieldsPart)
        all.children.append(stylePane.view)
        scroll.content = all
        scroll.verticalScrollBarVisibility = .auto
        for (row, height) in [GridUnitType.auto, .star].enumerated() {
            let definition = RowDefinition()
            definition.height = GridLength(value: 1, gridUnitType: height)
            view.rowDefinitions.append(definition)
            let part: FrameworkElement = row == 0 ? tabs : scroll
            try? Grid.setRow(part, Int32(row))
            view.children.append(part)
        }
        for name in ["Settings", "Style"] {
            let item = SelectorBarItem()
            item.text = name
            tabItems.append(item)
            tabs.items.append(item)
        }
        tabs.selectedItem = tabItems[0]
        tabs.selectionChanged.addHandler { [weak self] _, _ in ui { self?.showTab() } }
        try? AutomationProperties.setName(view, "Settings")
        page.show(nil, [])
        block.show(nil, [])
    }

    /// Whether the Style tab is open.
    private var showsStyle: Bool { tabs.selectedItem == tabItems[1] }

    private func showTab() {
        fieldsPart.visibility = showsStyle ? .collapsed : .visible
        stylePane.view.visibility = showsStyle ? .visible : .collapsed
        stylePane.changed()
    }

    /// Sends the words of a field that the owner is still in, and waits until the page has those of the block.
    func save() async {
        block.save()
        page.save()
        await fields?.settled()
        await stylePane.save()
    }

    /// Whether a field has words that the site doesn't have yet.
    var hasUnsentText: Bool { page.hasUnsentText || block.hasUnsentText }

    // MARK: The page

    /// Shows the settings of a page, or that there are none.
    func show(_ new: PageSettings?) {
        guard new !== settings else { return page.update() }
        // The words of a field that the owner is still in belong to the page before.
        page.save()
        settings = new
        nothing.visibility = new == nil ? .visible : .collapsed
        guard let new else { return page.show(nil, []) }
        let isPost = new.item.collection != nil
        var rows: [Row] = []
        if new.canChangeTitle {
            rows.append(.text("Title", value: { new.item.title }) { [weak self] text in self?.change { await new.setTitle(text) } })
        }
        if new.canChangeAddress {
            rows.append(.text(
                new.addressStart == "/" ? "Address" : "Address after \(new.addressStart)",
                note: "The old address will bring visitors to the new one.", value: { new.address }
            ) { [weak self] text in self?.change { await new.setAddress(text) } })
        }
        if new.description != nil {
            rows.append(.text(
                "Description", note: "Search engines show it under the title.", value: { new.description ?? "" }
            ) { [weak self] text in self?.change { await new.setDescription(text) } })
        }
        if isPost {
            rows.append(.toggle("Visitors can see it", value: { !new.item.isDraft }) { [weak self] isOn in
                self?.change { await new.setDraft(!isOn) }
            })
        }
        if new.text != nil {
            rows.append(.text("Text", lines: 12, value: { new.text ?? "" }) { [weak self] text in
                self?.change { await new.setText(text) }
            })
        }
        if rows.isEmpty { rows.append(.note { "This page has no settings that can change here." }) }
        page.show(isPost ? "Post" : "Page", rows)
    }

    // MARK: The block

    /// Shows the fields of the selected block, and again after each change of the page.
    func show(_ editor: PageEditor?) {
        let canvas = editor?.canvas
        stylePane.show(showsStyle && view.visibility == .visible ? canvas : nil)
        let selected = canvas?.selectedBlockId
        if fields?.controller !== canvas || fields?.blockId != selected {
            // The words of a field that the owner is still in belong to the block before.
            block.save()
            fields = canvas.flatMap { canvas in
                selected.map { WYSIWYGBlockFields(controller: canvas, blockId: $0, sourceDirectory: canvas.mediaSiteDirectory) }
            }
            shown = []
            block.show(nil, [])
        }
        if let fields, fields.node != nil {
            let descriptors = Self.editable(fields)
            if descriptors != shown || !block.isShown {
                shown = descriptors
                block.show(name(of: fields), descriptors.isEmpty
                    ? [.note { "This block has no settings. Click its text to change it." }]
                    : descriptors.flatMap { rows(for: $0, of: fields) })
            }
        } else if block.isShown {
            shown = []
            block.show(nil, [])
        }
        block.update()
        if let canvas, let request = canvas.inspectorFocusRequest {
            Task {
                canvas.inspectorFocusRequest = nil
                block.focus(last: request == .backward)
            }
        }
    }

    /// The fields that this pane has a control for. An image has a button in place of its address.
    private static func editable(_ fields: WYSIWYGBlockFields) -> [WYSIWYGPropDescriptor] {
        fields.descriptors.compactMap { descriptor in
            switch descriptor.kind {
            case .embedAddress, .embedLoading: nil
            case .text where fields.node?.componentName == "img" && descriptor.name == "src":
                .file(name: "src", label: EditorWords.name(of: "img"), fileKind: .image)
            default: descriptor
            }
        }
    }

    private func name(of fields: WYSIWYGBlockFields) -> String {
        guard let node = fields.node else { return "" }
        if node.componentName.isEmpty { return "Text" }
        return node.manifestName ?? EditorWords.name(of: node.componentName)
    }

    private func rows(for descriptor: WYSIWYGPropDescriptor, of fields: WYSIWYGBlockFields) -> [Row] {
        let (name, label) = (descriptor.name, descriptor.label)
        switch descriptor.kind {
        case .text, .color, .embedAddress, .embedLoading:
            return [.text(label, value: { fields.stringValue(for: name) }) { fields.setString($0, for: name) }]
        case .language:
            return [.text(label, note: "A language code, such as en or es.", value: { fields.stringValue(for: name) }) {
                fields.setString($0, for: name)
            }]
        case .number:
            return [.number(label, step: descriptor.step ?? 1, value: { fields.number(for: descriptor) }) { fields.setNumber($0, for: name) }]
        case .boolean:
            return [.toggle(label, value: { fields.boolValue(for: name) }) { fields.setBool($0, for: name) }]
        case .enumeration:
            return [.choice(label, descriptor.enumOptions.map { ($0, $0) }, value: { fields.choice(for: descriptor) }) {
                fields.setString($0, for: name)
            }]
        case .themeColor:
            let colors: [(ThemeColorToken, String)] = [
                (.primary, "Main color"), (.accent, "Accent color"), (.background, "Page background"), (.surface, "Card background"), (.text, "Text"),
            ]
            return [
                .choice(label, colors.map { ($0.rawValue, $1) }, value: { fields.choice(for: descriptor) }) { fields.setString($0, for: name) },
                .note { fields.isHardToRead(descriptor) ? "These letters are hard to read on this wall in the light or dark version of your site. Choose another color." : "" },
            ]
        case .file:
            return [.file(label, status: { Self.words(for: fields.fileStatus(for: name)) }) { [weak self] in
                Task { await self?.chooseFile(for: descriptor, of: fields) }
            }]
        case .imageDescription:
            return [
                .text(
                    "Description", hint: "What the image shows", isEnabled: { fields.imageDescription(for: name) != .decoration },
                    value: { if case .words(let words) = fields.imageDescription(for: name) { words } else { "" } }
                ) { fields.setImageDescription(ImageDescription(typed: $0), for: name) },
                .toggle("This image is decoration", value: { fields.imageDescription(for: name) == .decoration }) {
                    fields.setImageDescription($0 ? .decoration : .notWritten, for: name)
                },
                .note {
                    fields.imageDescription(for: name) == .notWritten ? "People who can’t see this image don’t know what it shows yet." : ""
                },
            ]
        }
    }

    private static func words(for status: WYSIWYGMediaFileStatus) -> String {
        switch status {
        case .none: "None"
        case .onSite(let name): name
        case .missing(let name): "\(name) isn’t on your site yet. Choose a file."
        case .notOnSite: "Your page can only use files that are on your site. Choose a file to add it."
        }
    }

    private func chooseFile(for descriptor: WYSIWYGPropDescriptor, of fields: WYSIWYGBlockFields) async {
        guard let kind = descriptor.fileKind, let file = await chooseFile(kind) else { return }
        do {
            try await fields.chooseFile(at: file, for: descriptor, undoActionName: "Choose File")
        } catch {
            onFailure(ShellFailureCopy.file(error, kind))
        }
    }
}

/// A title with fields under it.
@MainActor
private final class Section {
    let view = StackPanel()
    private let title = TextBlock()
    private var rows: [Row] = []
    var isShown: Bool { view.visibility == .visible }

    init() {
        view.spacing = 12
        title.style = style("SubtitleTextBlockStyle")
        title.textWrapping = .wrap
        try? AutomationProperties.setHeadingLevel(title, .level2)
    }

    /// Shows other fields, or nothing without a title.
    func show(_ name: String?, _ rows: [Row]) {
        // A page with a new address has the same fields again, and the owner is still in one of them.
        let focused = self.rows.lazy.compactMap(\.field).first { $0.focusState != .unfocused }.flatMap { try? AutomationProperties.getName($0) }
        self.rows = rows
        view.visibility = name == nil ? .collapsed : .visible
        title.text = name ?? ""
        view.children.clear()
        view.children.append(title)
        for row in rows { view.children.append(row.view) }
        update()
        if let focused, let same = rows.lazy.compactMap(\.field).first(where: { (try? AutomationProperties.getName($0)) == focused }) {
            _ = try? same.focus(.programmatic)
        }
    }

    func update() { for row in rows { row.update() } }
    func save() { for row in rows { row.save() } }
    var hasUnsentText: Bool { rows.contains { $0.hasUnsentText() } }

    func focus(last: Bool) {
        let fields = rows.filter { $0.field != nil }
        _ = try? (last ? fields.last : fields.first)?.field?.focus(.keyboard)
    }
}

/// One field of the pane.
@MainActor
private struct Row {
    let view: FrameworkElement
    /// What gets the keyboard, if something can.
    var field: UIElement?
    /// Shows the value that the page has now.
    let update: @MainActor () -> Void
    /// Sends what the owner has typed and not yet left.
    var save: @MainActor () -> Void = {}
    /// Whether the owner has typed words and not yet left.
    var hasUnsentText: @MainActor () -> Bool = { false }

    /// A line of text, or a larger field. It sends its text when the owner leaves it or presses Enter.
    static func text(
        _ label: String, note: String? = nil, hint: String = "", lines: Int = 1, isEnabled: @escaping @MainActor () -> Bool = { true },
        value: @escaping @MainActor () -> String, set: @escaping @MainActor (String) -> Void
    ) -> Row {
        let box = TextBox()
        box.header = label
        box.placeholderText = hint
        try? AutomationProperties.setName(box, label)
        if let note {
            let text = TextBlock()
            text.text = note
            text.textWrapping = .wrap
            box.description = text
        }
        if lines > 1 {
            box.acceptsReturn = true
            box.textWrapping = .wrap
            box.height = Double(lines) * 20
        }
        // A text box of Windows has its own line ends.
        func plain(_ text: String) -> String { text.replacing("\r\n", with: "\n").replacing("\r", with: "\n") }
        var known = ""
        let save: @MainActor () -> Void = {
            let new = plain(box.text)
            guard new != known else { return }
            known = new
            set(new)
        }
        box.lostFocus.addHandler { _, _ in ui(save) }
        if lines == 1 {
            box.keyDown.addHandler { _, args in
                guard args?.key == .enter else { return }
                args?.handled = true
                ui(save)
            }
        }
        return Row(view: box, field: box, update: {
            box.isEnabled = isEnabled()
            let now = value()
            // Not over words that the owner is typing.
            guard now != known, plain(box.text) == known else { return }
            known = now
            box.text = now
        }, save: save, hasUnsentText: { plain(box.text) != known })
    }

    static func number(
        _ label: String, step: Double, value: @escaping @MainActor () -> Double, set: @escaping @MainActor (Double) -> Void
    ) -> Row {
        let box = NumberBox()
        box.header = label
        try? AutomationProperties.setName(box, label)
        box.smallChange = step
        box.spinButtonPlacementMode = .inline
        var known = Double.nan
        box.valueChanged.addHandler { _, _ in
            ui {
                // An empty field has no number, and the page keeps the one that it has.
                guard box.value.isFinite, box.value != known else { return }
                known = box.value
                set(known)
            }
        }
        return Row(view: box, field: box, update: {
            let now = value()
            guard now != known else { return }
            known = now
            box.value = now
        })
    }

    static func toggle(_ label: String, value: @escaping @MainActor () -> Bool, set: @escaping @MainActor (Bool) -> Void) -> Row {
        let box = CheckBox()
        box.content = label
        var known = false
        func changed() {
            let isOn = box.isChecked == true
            guard isOn != known else { return }
            known = isOn
            set(isOn)
        }
        box.onClick { changed() }
        return Row(view: box, field: box, update: {
            known = value()
            if box.isChecked != known { box.isChecked = known }
        })
    }

    static func choice(
        _ label: String, _ options: [(value: String, title: String)], value: @escaping @MainActor () -> String,
        set: @escaping @MainActor (String) -> Void
    ) -> Row {
        let box = ComboBox()
        box.header = label
        try? AutomationProperties.setName(box, label)
        box.horizontalAlignment = .stretch
        for option in options { box.items.append(option.title) }
        var known = -1
        box.selectionChanged.addHandler { _, _ in
            ui {
                let index = Int(box.selectedIndex)
                guard index != known, options.indices.contains(index) else { return }
                known = index
                set(options[index].value)
            }
        }
        return Row(view: box, field: box, update: {
            let now = value()
            known = options.firstIndex { $0.value == now } ?? -1
            if Int(box.selectedIndex) != known { box.selectedIndex = Int32(known) }
        })
    }

    /// The name of a file, and a button for another one.
    static func file(_ label: String, status: @escaping @MainActor () -> String, choose: @escaping @MainActor () -> Void) -> Row {
        let (title, name, button) = (TextBlock(), TextBlock(), Button())
        title.text = label
        name.textWrapping = .wrap
        name.style = style("CaptionTextBlockStyle")
        button.content = "Choose…"
        try? AutomationProperties.setName(button, "Choose \(label)")
        button.onClick(choose)
        let all = StackPanel()
        all.spacing = 4
        for part in [title, name, button] as [FrameworkElement] { all.children.append(part) }
        return Row(view: all, field: button, update: { name.text = status() })
    }

    /// A text that is there only while it says something.
    static func note(_ text: @escaping @MainActor () -> String) -> Row {
        let block = TextBlock()
        block.textWrapping = .wrap
        block.style = style("CaptionTextBlockStyle")
        return Row(view: block, update: {
            block.text = text()
            block.visibility = block.text.isEmpty ? .collapsed : .visible
        })
    }
}
