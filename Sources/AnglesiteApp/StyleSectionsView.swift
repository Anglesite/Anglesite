import SwiftUI
import AnglesiteCore

/// What a control of the Style tab does with a value. The view knows no file and no page, so that a
/// component and a page can use the same sections.
@MainActor
struct StyleActions {
    /// Writes a value. Gives `false` when CSS does not accept it, and then nothing was written.
    var set: @MainActor (_ property: CSSProperty, _ value: String) async -> Bool
    /// Takes the property out of the rule.
    var remove: @MainActor (_ property: CSSProperty) async -> Void
    /// Shows a value on the page without writing it. `nil` takes the preview away.
    var preview: @MainActor (_ property: CSSProperty, _ value: String?) -> Void
}

/// The properties of one style rule in the sections of CSS, with a field that finds any other property.
struct StyleSectionsView: View {
    let sections: StyleSections
    let catalog: CSSPropertyCatalog
    let support: StyleSupport
    /// The custom properties that the element has.
    let variables: [(name: String, value: String)]
    let actions: StyleActions
    @State private var search = ""
    /// The sections that were opened or closed by hand. All others are open when they have a value.
    @State private var opened: [String: Bool] = [:]

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("Find a property", text: $search)
                .textFieldStyle(.roundedBorder)
            let query = search.trimmingCharacters(in: .whitespaces)
            if query.isEmpty {
                ForEach(sections.sections(usual: StyleNames.usual)) { section in
                    DisclosureGroup(isExpanded: isOpen(section)) {
                        rows(section.rows)
                    } label: {
                        header(section)
                    }
                    Divider()
                }
            } else {
                let found = results(for: query)
                if found.isEmpty {
                    Text("CSS has no property with this name.").foregroundStyle(.secondary)
                } else {
                    rows(found, showsName: true)
                }
            }
        }
    }

    private func header(_ section: StyleSection) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            // The title is the name of the module in CSS, so it is the same in each language.
            Text(verbatim: section.title).bold()
            if let summary = StyleNames.summary(ofSection: section.id) {
                Text(summary).font(.caption).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isHeader)
    }

    private func rows(_ rows: [StyleRow], showsName: Bool = false) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            ForEach(rows) { row in
                StyleRowView(row: row, showsName: showsName, support: support, variables: variables, actions: actions)
            }
        }
        .padding(.vertical, 4)
    }

    /// By the plain name too, because that is what the tab shows.
    private func results(for query: String) -> [StyleRow] {
        let named = StyleNames.usual.filter { StyleNames.title(of: $0).localizedCaseInsensitiveContains(query) }.compactMap { catalog[$0] }
        let found = named + catalog.search(query).filter { property in !named.contains(property) }
        return found.filter(support.has).prefix(20).map(sections.row)
    }

    private func isOpen(_ section: StyleSection) -> Binding<Bool> {
        Binding(get: { opened[section.id] ?? section.isSet }, set: { opened[section.id] = $0 })
    }
}

/// One property: its name, a control for its value, and a menu with the other values that it can take.
private struct StyleRowView: View {
    let row: StyleRow
    /// The shorthand that this row is a part of.
    var shorthand: String?
    var showsName = false
    let support: StyleSupport
    let variables: [(name: String, value: String)]
    let actions: StyleActions
    @Environment(\.plainStyleSources) private var plainSources
    @State private var showsParts = false
    @State private var showsCompetitors = false
    /// Shows the value as text, also when a control can show it.
    @State private var editsText = false
    @State private var draft: String?
    @State private var isRefused = false
    /// The last color that the color panel gave. It goes to the file when the panel has been still for a moment.
    @State private var pickedColor: String?

    private var title: String {
        shorthand.map { StyleNames.title(of: row.id, in: $0) } ?? StyleNames.title(of: row.id)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 4) {
                name
                Spacer(minLength: 4)
                control
                valueMenu
            }
            if isRefused {
                Text("CSS does not accept this value, so the file did not change.")
                    .font(.caption).foregroundStyle(.red)
            }
            sourceLine
            if showsParts {
                ForEach(row.parts) { part in
                    StyleRowView(row: part, shorthand: row.id, support: support, variables: variables, actions: actions)
                }
                .padding(.leading, 12)
            }
        }
        .popover(isPresented: $showsCompetitors, arrowEdge: .leading) { competitors }
        .onChange(of: row.value) {
            draft = nil
            isRefused = false
        }
        .task(id: pickedColor) {
            guard let pickedColor else { return }
            try? await Task.sleep(for: ComponentEditorModel.colorCommitDebounce)
            guard !Task.isCancelled else { return }
            await write(pickedColor)
            actions.preview(row.property, nil)
            self.pickedColor = nil
        }
    }

    @ViewBuilder private var name: some View {
        let label = VStack(alignment: .leading, spacing: 0) {
            Text(verbatim: title).fontWeight(row.isSet ? .semibold : .regular)
            if showsName, title != row.id {
                Text(verbatim: row.id).font(.system(.caption2, design: .monospaced)).foregroundStyle(.secondary)
            }
        }
        .help(Text(verbatim: row.id))
        if row.parts.isEmpty {
            label
        } else {
            Button {
                showsParts.toggle()
            } label: {
                HStack(spacing: 4) {
                    Image(systemName: "chevron.forward")
                        .rotationEffect(.degrees(showsParts ? 90 : 0))
                        .font(.caption2)
                        .accessibilityHidden(true)
                    label
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .accessibilityValue(showsParts ? Text("Expanded") : Text("Collapsed"))
        }
    }

    // MARK: - Where the value comes from

    /// Only when the value of this rule is not the one that the element has.
    @ViewBuilder private var sourceLine: some View {
        if let winner = row.competitors.first, row.value == nil || row.isBeaten {
            Button {
                showsCompetitors = true
            } label: {
                sourceText(winner)
                    .font(.caption)
                    .multilineTextAlignment(.leading)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .foregroundStyle(row.isBeaten ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
            .help("Show where this value comes from")
        }
    }

    private func sourceText(_ winner: StyleCascade.Entry) -> Text {
        let source = plainSources?.source(of: winner) ?? StyleNames.source(of: winner)
        if row.isBeaten { return Text("No effect here: \(source) has \(winner.value)") }
        return winner.distance > 0 ? Text("Inherited from \(source)") : Text("From \(source)")
    }

    private var competitors: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 10) {
                Text("Where \(row.id) comes from").bold()
                ForEach(Array(row.competitors.enumerated()), id: \.offset) { _, entry in
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: entry.value + (entry.isImportant ? " !important" : ""))
                            .font(.system(.body, design: .monospaced))
                            .strikethrough(entry.beatenBy != nil)
                        Text(verbatim: plainSources?.source(of: entry) ?? StyleNames.source(of: entry)).font(.caption)
                        if let reason = entry.beatenBy {
                            Text(verbatim: plainSources?.explanation(of: reason) ?? StyleNames.explanation(of: reason))
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("This one has the effect.").font(.caption).foregroundStyle(.green)
                        }
                    }
                    .accessibilityElement(children: .combine)
                }
            }
            .padding(12)
            .frame(width: 280, alignment: .leading)
        }
        .frame(maxHeight: 360)
    }

    // MARK: - The value

    @ViewBuilder private var control: some View {
        switch row.control {
        case _ where editsText:
            textField
        case .measure(let number, let unit):
            TextField(text: text(StyleControl.format(number))) { Text(verbatim: title) }
                .labelsHidden()
                .multilineTextAlignment(.trailing)
                .frame(width: 56)
                .onSubmit { commitNumber(unit: unit) }
            Stepper {
                Text(verbatim: title)
            } onIncrement: {
                step(number, unit, by: 1)
            } onDecrement: {
                step(number, unit, by: -1)
            }
            .labelsHidden()
        case .color(let value):
            if let color = CSSColor.parse(pickedColor ?? value) {
                ColorPicker(selection: Binding(get: { color }, set: pick)) { Text(verbatim: title) }
                    .labelsHidden()
            } else {
                textField
            }
        case .text:
            textField
        case .keyword, .siteValue:
            EmptyView()
        }
    }

    private var textField: some View {
        TextField(text: text(row.value ?? "")) { Text(verbatim: title) }
            .labelsHidden()
            .font(.system(.caption, design: .monospaced))
            .frame(minWidth: 90, maxWidth: 170)
            .onSubmit {
                guard let draft, draft != row.value else { return }
                commit(draft)
            }
    }

    private func text(_ value: String) -> Binding<String> {
        Binding(get: { draft ?? value }, set: { draft = $0 })
    }

    /// What the menu's button says: the value, or its kind when a field next to it has the value. For a
    /// property that the rule does not set, what the element has now.
    private var menuTitle: Text {
        switch row.control {
        case _ where editsText: Text("CSS")
        case .keyword(nil):
            if row.parts.contains(where: \.isSet) { Text("Different sides").foregroundStyle(.secondary) }
            else { Text(verbatim: row.effective ?? "–").foregroundStyle(.secondary) }
        case .keyword(let word?): Text(verbatim: word)
        case .measure(_, let unit): unit.isEmpty ? Text("Number") : Text(verbatim: unit)
        case .color: Text("Color")
        case .siteValue(let css): Text(verbatim: siteValues.first { $0.css == css }?.label ?? css)
        case .text: Text("CSS")
        }
    }

    private var siteValues: [StyleSiteValue] { StyleSiteValue.values(for: row.property, among: variables) }

    private var valueMenu: some View {
        Menu {
            let siteValues = siteValues
            if !siteValues.isEmpty {
                Section("From this site") {
                    ForEach(siteValues) { value in
                        Button { commit(value.css) } label: { Text(verbatim: value.label) }
                    }
                }
            }
            if row.property.kinds.contains(.color) {
                Button("Other Color…") { commit("#808080") }
            }
            if !row.property.units.isEmpty {
                Section("Number") {
                    ForEach(row.property.units, id: \.self) { unit in
                        Button { commit(StyleControl.format(startNumber(for: unit)) + unit) } label: {
                            unit.isEmpty ? Text("No unit") : Text(verbatim: unit)
                        }
                    }
                }
            }
            let words = support.keywords(of: row.property)
            if words.count > 24 {
                Menu("Words") { keywordButtons(words) }
            } else if !words.isEmpty {
                Section("Words") { keywordButtons(words) }
            }
            Divider()
            Menu("Reset") { keywordButtons(StyleControl.cssWideKeywords) }
            Toggle("Edit as CSS", isOn: $editsText)
            // The line below the row opens it too, when there is one.
            if !row.competitors.isEmpty, row.value != nil, !row.isBeaten {
                Button("Where It Comes From…") { showsCompetitors = true }
            }
            Link(destination: row.property.specification) { Text("About \(row.id)") }
            if row.isDeclared {
                Divider()
                Button("Remove", role: .destructive) { Task { await actions.remove(row.property) } }
            }
        } label: {
            menuTitle.lineLimit(1)
        }
        .menuStyle(.borderlessButton)
        .fixedSize(horizontal: false, vertical: true)
        .frame(maxWidth: 130)
        .accessibilityLabel(Text(verbatim: title))
        .accessibilityValue(menuTitle)
    }

    private func keywordButtons(_ words: [String]) -> some View {
        ForEach(words, id: \.self) { word in
            Button { commit(word) } label: { Text(verbatim: word) }
        }
    }

    // MARK: - Changes

    private func commit(_ value: String) {
        Task { await write(value) }
    }

    private func write(_ value: String) async {
        isRefused = !(await actions.set(row.property, value))
        if !isRefused { draft = nil }
    }

    private func commitNumber(unit: String) {
        guard let draft = draft?.trimmingCharacters(in: .whitespaces) else { return }
        // "2" keeps the unit, and "2px", "auto" or "calc(…)" is a value of its own.
        commit(Double(draft) == nil ? draft : draft + unit)
    }

    private func step(_ number: Double, _ unit: String, by direction: Double) {
        let next = number + direction * row.property.step(unit: unit)
        commit(StyleControl.format(max(next, row.property.minimum ?? -.infinity)) + unit)
    }

    /// The number to start with in another unit. A new unit gives a new size, so only zero can stay.
    private func startNumber(for unit: String) -> Double {
        if case .measure(let number, let current) = row.control, current == unit || number == 0 { return number }
        return switch unit {
        case "%", "vw", "vh", "dvh", "cqi": 100
        // A line is thin: the edge, the outline and the lines under text.
        case "px": row.id.hasPrefix("border") && !row.id.contains("radius") || row.id.hasPrefix("outline") || row.id.contains("thickness") ? 1 : 16
        case "ch": 60
        case "deg": 0
        case "ms": 200
        case "": row.id == "font-weight" ? 400 : 1
        default: 1
        }
    }

    private func pick(_ color: Color) {
        let value = CSSColor.format(color)
        pickedColor = value
        actions.preview(row.property, value)
    }
}

private extension StyleSiteValue {
    /// "text muted", or "spacing × 4" for a step of the spacing unit.
    var label: String {
        step.map { String(localized: "spacing × \($0)", comment: "Style tab: a multiple of the site's spacing unit") } ?? title
    }
}
