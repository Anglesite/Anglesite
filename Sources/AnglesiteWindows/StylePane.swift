import AnglesiteBridgeCore
import AnglesiteCore
import AnglesiteShellCore
import WinUI
import WindowsFoundation

/// The Style tab: how the selected element of the page looks. A change is for this element only, and is one
/// step of Undo.
@MainActor
final class StylePane {
    let view = StackPanel()
    /// Makes one step of Undo from what a change wrote.
    var register: ([AssistantEditSnapshot.FileChange]) -> Void = { _ in }
    /// Asks the window to show the editor again, after a choice in this pane.
    var changed: () -> Void = {}

    private let message = TextBlock()
    private let parts = StackPanel()
    private let when = ComboBox()
    private let search = TextBox()
    private let list = StackPanel()
    private let conditions = [StyleCondition.always] + StyleCondition.usual

    private var model: ElementStyleModel?
    private weak var canvas: WYSIWYGCanvasController?
    /// The version of the page that the model has read, or reads now.
    private var loaded: String?
    private var sections: [SectionView] = []
    private var found: [StyleRowView] = []
    /// The sections that were opened or closed by hand. All others are open when they have a value.
    private var opened: [String: Bool] = [:]

    init() {
        message.textWrapping = .wrap
        let hint = TextBlock()
        hint.text = "Changes only the selected element."
        hint.textWrapping = .wrap
        hint.style = style("CaptionTextBlockStyle")
        when.header = "When"
        try? AutomationProperties.setName(when, "When")
        when.horizontalAlignment = .stretch
        for condition in conditions { when.items.append(StyleWords.title(of: condition)) }
        when.selectedIndex = 0
        when.selectionChanged.addHandler { [weak self] _, _ in
            ui {
                guard let self, let model = self.model, self.conditions.indices.contains(Int(self.when.selectedIndex)) else { return }
                let condition = self.conditions[Int(self.when.selectedIndex)]
                guard condition != model.condition else { return }
                model.condition = condition
                self.clear()
                self.changed()
            }
        }
        search.placeholderText = "Find a property"
        try? AutomationProperties.setName(search, "Find a property")
        search.textChanged.addHandler { [weak self] _, _ in
            ui {
                self?.clear()
                self?.changed()
            }
        }
        list.spacing = 8
        parts.spacing = 12
        for part in [hint, when, search, list] as [FrameworkElement] { parts.children.append(part) }
        view.children.append(message)
        view.children.append(parts)
    }

    /// Shows the style of the element that is selected, or nothing while the tab is closed.
    func show(_ new: WYSIWYGCanvasController?) {
        let selected = new?.selectedBlockId
        if new !== canvas || selected != model?.blockId {
            model?.stop()
            canvas = new
            model = new.flatMap { canvas in
                selected.map { block in
                    ElementStyleModel(controller: canvas, blockId: block, sourceDirectory: canvas.mediaSiteDirectory) { [weak self] in self?.register($0) }
                }
            }
            loaded = nil
            when.selectedIndex = 0
            clear()
            if let model { Task { await model.loadSupport() } }
        }
        guard let model else { return say("Select something on the page.") }
        if loaded != model.pageVersion {
            loaded = model.pageVersion
            Task { await model.load() }
        }
        guard model.canStyle != false else {
            return say("This block gets its style from the site. Select words, a heading or a picture to change how it looks.")
        }
        guard let sections = model.sections, let catalog = model.catalog else {
            return say(model.catalog == nil ? "Anglesite can't change styles, because one of its parts is missing. Install it again." : "Reading the style…")
        }
        message.visibility = .collapsed
        parts.visibility = .visible
        let words = search.text.trimmingCharacters(in: .whitespaces)
        if words.isEmpty {
            show(sections.sections(usual: StyleWords.usual))
        } else {
            show(StyleWords.search(words, in: catalog, model.support).map(sections.row))
        }
    }

    /// Waits until the page has all changes of the style.
    func save() async {
        for row in found { await row.save() }
        for section in sections { await section.save() }
    }

    private func say(_ text: String) {
        message.text = text
        message.visibility = .visible
        parts.visibility = .collapsed
    }

    private func clear() {
        // The words of a field that the owner is still in.
        for row in found { row.send() }
        for section in sections { section.send() }
        list.children.clear()
        (sections, found) = ([], [])
    }

    private func show(_ new: [StyleSection]) {
        if new.map(\.id) != sections.map(\.section.id) {
            clear()
            for section in new {
                let view = SectionView(section, isOpen: opened[section.id] ?? section.isSet, context)
                view.opened = { [weak self] in self?.opened[section.id] = $0 }
                sections.append(view)
                list.children.append(view.view)
            }
        }
        for (view, section) in zip(sections, new) { view.update(section) }
    }

    private func show(_ rows: [StyleRow]) {
        if rows.isEmpty || rows.map(\.id) != found.map(\.row.id) {
            clear()
            found = rows.map { StyleRowView($0, showsName: true, context) }
            for row in found { list.children.append(row.view) }
            if rows.isEmpty {
                let nothing = TextBlock()
                nothing.text = "CSS has no property with this name."
                nothing.textWrapping = .wrap
                list.children.append(nothing)
            }
        } else {
            for (view, row) in zip(found, rows) { view.update(row) }
        }
    }

    /// What a row does with the element, and for the condition, that are selected when the row is made.
    private var context: StyleRowView.Context {
        let (model, condition) = (model, model?.condition)
        return .init(
            set: { await model?.set($0, to: $1, when: condition) ?? false },
            remove: { _ = await model?.remove($0) },
            preview: { model?.preview($0, $1) },
            support: { model?.support ?? StyleSupport() },
            variables: { model?.cascade?.customProperties ?? [] },
            source: { row in model.map { StyleWords.source(of: row, page: $0.pagePath, marker: $0.marker) } ?? "" })
    }
}

/// The properties of one module of CSS. Its rows are made when the owner opens it.
@MainActor
private final class SectionView {
    let view = Expander()
    private(set) var section: StyleSection
    var opened: (Bool) -> Void = { _ in }

    private let context: StyleRowView.Context
    private let list = StackPanel()
    private var rows: [StyleRowView] = []

    init(_ section: StyleSection, isOpen: Bool, _ context: StyleRowView.Context) {
        (self.section, self.context) = (section, context)
        let (head, title, summary) = (StackPanel(), TextBlock(), TextBlock())
        title.text = section.title
        title.style = style("BodyStrongTextBlockStyle")
        summary.text = StyleWords.summary(of: section) ?? ""
        summary.style = style("CaptionTextBlockStyle")
        for text in [title, summary] where !text.text.isEmpty {
            text.textWrapping = .wrap
            head.children.append(text)
        }
        head.margin = Thickness(left: 0, top: 8, right: 0, bottom: 8)
        view.header = head
        try? AutomationProperties.setName(view, section.title)
        list.spacing = 12
        view.content = list
        view.horizontalAlignment = .stretch
        view.horizontalContentAlignment = .stretch
        view.padding = Thickness(left: 12, top: 12, right: 12, bottom: 12)
        view.isExpanded = isOpen
        view.expanding.addHandler { [weak self] _, _ in
            ui {
                self?.opened(true)
                self?.showRows()
            }
        }
        view.collapsed.addHandler { [weak self] _, _ in ui { self?.opened(false) } }
    }

    func update(_ new: StyleSection) {
        section = new
        if view.isExpanded { showRows() }
    }

    func send() { for row in rows { row.send() } }

    func save() async { for row in rows { await row.save() } }

    private func showRows() {
        if rows.map(\.row.id) != section.rows.map(\.id) {
            list.children.clear()
            rows = section.rows.map { StyleRowView($0, context) }
            for row in rows { list.children.append(row.view) }
        } else {
            for (view, row) in zip(rows, section.rows) { view.update(row) }
        }
    }
}
