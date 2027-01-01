import AnglesiteCore
import SwiftUI

/// The Microdata section of the inspector: what the selected element tells search engines, in the owner's
/// words, with the name that it has in the HTML beside it.
struct MicrodataSection: View {
    let model: MicrodataModel

    /// What the alert asks for.
    private enum Question {
        case type, property
    }

    @State private var question: Question?
    @State private var answer = ""
    @State private var id = ""
    @State private var isShowingMore = false

    /// The tags of the Item pop-up button that aren't the address of a type.
    private static let noItem = "none", otherType = "other"
    /// More of them would make a menu that is hard to read. The others are in a submenu.
    private static let menuLength = 12
    /// What a change of the type can change with it.
    private static let itemAttributes: Set<MicrodataAttribute> = [.itemscope, .itemtype, .itemid, .itemref]

    var body: some View {
        Section {
            switch model.availability {
            case .block:
                note("A block of your site makes its own HTML, so microdata can't be added to it here.")
            case .words:
                note("These words have no element of their own. Select the element around them.")
            case .element:
                element
            }
        } header: {
            Text("Microdata")
        } footer: {
            Text("Tells search engines what this part of the page is about. Visitors don't see it.")
        }
    }

    @ViewBuilder private var element: some View {
        let microdata = model.microdata
        itemPicker(microdata)
        if microdata.isItem {
            let names = model.ownProperties.map(MicrodataWords.property)
            LabeledContent("Properties") {
                Text(names.isEmpty ? String(localized: "None") : names.formatted(.list(type: .and, width: .narrow)))
                    .foregroundStyle(names.isEmpty ? .secondary : .primary)
            }
        }
        if !model.items.isEmpty || !microdata.properties.isEmpty {
            propertyMenu(microdata)
            ForEach(model.items, id: \.self) { item in
                LabeledContent("Part of") {
                    Button(MicrodataWords.item(model.types(of: item))) { model.select(item) }
                        .buttonStyle(.link)
                        .help(Text("Select this item on the page"))
                }
            }
        }
        if !microdata.properties.isEmpty { valueRow }
        if microdata.isItem || microdata.id != nil || !microdata.references.isEmpty {
            DisclosureGroup("More", isExpanded: $isShowingMore) {
                idField(microdata)
                referenceMenu(microdata)
            }
        }
        notes
    }

    // MARK: - Rows

    private func itemPicker(_ microdata: Microdata) -> some View {
        let current = microdata.isItem ? microdata.types.joined(separator: " ") : Self.noItem
        let menu = SchemaVocabulary.menuTypes.map { SchemaVocabulary.base + $0 }
        return Picker(selection: Binding(get: { current }, set: choose)) {
            Text("None").tag(Self.noItem)
            Divider()
            ForEach(menu, id: \.self) { Text(MicrodataWords.type($0)).tag($0) }
            if microdata.isItem, !menu.contains(current) {
                Divider()
                (isCode(.itemtype) ? Text("Set by the page's code") : Text(MicrodataWords.item(microdata.types))).tag(current)
            }
            Divider()
            Text("Other Type…").tag(Self.otherType)
        } label: {
            label("Item", .itemtype)
        }
        .disabled(!model.canChange(Self.itemAttributes))
        .alert("Other Type", isPresented: isAsking(.type)) {
            TextField("Type", text: $answer)
            Button("Choose") {
                guard let type = SchemaVocabulary.typeAddress(from: answer) else { return }
                Task { await model.setType(type) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Type a name from schema.org, such as Bike Store, or the complete address of a type.")
        }
    }

    private func choose(_ tag: String) {
        switch tag {
        case Self.noItem: Task { await model.setType(nil) }
        case Self.otherType: ask(.type)
        default: Task { await model.setType(tag) }
        }
    }

    private func propertyMenu(_ microdata: Microdata) -> some View {
        let suggested = model.suggestedProperties
        let others = microdata.properties.filter { !suggested.contains($0) }
        return LabeledContent {
            Menu {
                ForEach(others + suggested.prefix(Self.menuLength), id: \.self) { propertyToggle($0, microdata) }
                if suggested.count > Self.menuLength {
                    Menu("More Properties") {
                        ForEach(suggested.dropFirst(Self.menuLength), id: \.self) { propertyToggle($0, microdata) }
                    }
                }
                Divider()
                Button("Other Property…") { ask(.property) }
                Button("None") { Task { await model.removeProperties() } }
                    .disabled(microdata.properties.isEmpty)
            } label: {
                let names = isCode(.itemprop)
                    ? [String(localized: "Set by the page's code")] : microdata.properties.map(MicrodataWords.property)
                Text(names.isEmpty ? String(localized: "None") : names.formatted(.list(type: .and, width: .narrow)))
            }
            .fixedSize(horizontal: false, vertical: true)
            .disabled(!model.canChange([.itemprop]))
        } label: {
            label("Property", .itemprop)
        }
        .alert("Other Property", isPresented: isAsking(.property)) {
            TextField("Name", text: $answer)
            Button("Add") {
                let name = answer.trimmingCharacters(in: .whitespacesAndNewlines)
                guard !name.isEmpty, !name.contains(where: \.isWhitespace) else { return }
                Task { await model.setProperty(name, isOn: true) }
            }
            Button("Cancel", role: .cancel) {}
        } message: {
            Text("Type the name as schema.org writes it, such as openingHours. It has no spaces.")
        }
    }

    private func propertyToggle(_ name: String, _ microdata: Microdata) -> some View {
        Toggle(MicrodataWords.property(name), isOn: Binding(
            get: { microdata.properties.contains(name) },
            set: { isOn in Task { await model.setProperty(name, isOn: isOn) } }))
            .help(Text(verbatim: name))
    }

    /// The value that search engines read, and the part of the element that it comes from.
    @ViewBuilder private var valueRow: some View {
        switch model.value {
        case .item:
            LabeledContent("Value") { Text("This item") }
        case .attribute(let name, let value):
            LabeledContent {
                valueText(value ?? "")
            } label: {
                HStack(spacing: 6) {
                    Text("Value")
                    htmlName(name)
                }
            }
        case .text(let words):
            LabeledContent("Value") { valueText(words) }
        case nil:
            EmptyView()
        }
    }

    @ViewBuilder private func valueText(_ value: String) -> some View {
        if value.isEmpty {
            Text("No value").foregroundStyle(.secondary)
        } else {
            Text(verbatim: value)
                .textSelection(.enabled)
                .lineLimit(4)
                .help(Text(verbatim: value))
        }
    }

    private func idField(_ microdata: Microdata) -> some View {
        TextField(text: $id, prompt: Text("None")) { label("Address of the Item", .itemid) }
            .onSubmit { Task { await model.setID(id) } }
            .onChange(of: microdata.id, initial: true) { _, new in id = new ?? "" }
            .disabled(microdata.types.isEmpty || !model.canChange([.itemid]))
            .help(Text("An address that is the same for this thing on each website, such as the number of a book."))
    }

    private func referenceMenu(_ microdata: Microdata) -> some View {
        let elements = model.elementsWithID
        let missing = microdata.references.filter { id in !elements.contains { $0.id == id } }
        return LabeledContent {
            Menu {
                ForEach(elements) { element in
                    let name = HTMLElementName.name(ofTag: element.tag) ?? element.tag
                    referenceToggle(element.id, Text(verbatim: "\(element.id) (\(name))"), microdata)
                }
                ForEach(missing, id: \.self) { referenceToggle($0, Text(verbatim: $0), microdata) }
            } label: {
                Text(microdata.references.isEmpty
                    ? String(localized: "None") : microdata.references.formatted(.list(type: .and, width: .narrow)))
            }
            .disabled((elements.isEmpty && missing.isEmpty) || !model.canChange([.itemref]))
            .help(Text("Elements in another part of the page whose properties belong to this item. They need an ID."))
        } label: {
            label("Also Includes", .itemref)
        }
    }

    private func referenceToggle(_ id: String, _ name: Text, _ microdata: Microdata) -> some View {
        Toggle(isOn: Binding(
            get: { microdata.references.contains(id) },
            set: { isOn in Task { await model.setReference(id, isOn: isOn) } })) { name }
    }

    // MARK: - Notes

    @ViewBuilder private var notes: some View {
        let problems = model.problems
        ForEach(problems, id: \.self) { warning(MicrodataWords.text(for: $0)) }
        if problems.contains(where: { if case .needsItem = $0 { true } else { false } }) {
            Button("Remove") { Task { await model.removeItemParts() } }
                .disabled(!model.canChange(Self.itemAttributes))
        }
        if let differences = model.differences {
            ForEach(differences, id: \.self) { warning(MicrodataWords.text(for: $0)) }
            if differences.isEmpty {
                note("Your site already tells search engines about this on this page, so you don't need microdata for it.")
            }
        }
        if let failure = model.failure { Text(verbatim: failure).font(.callout).foregroundStyle(.secondary) }
        if model.isRepeated {
            note("Your page repeats this element for each thing in a list, so a change applies to all of them.")
        }
        if model.isUnreadable {
            note("Anglesite can't read this part of the page now, so you can't change it here.")
        } else if model.source?.locked.isEmpty == false {
            note("Anglesite can't change all of this element without a risk to the page's own code.")
        }
    }

    private func warning(_ text: String) -> some View {
        Label {
            Text(verbatim: text).font(.callout)
        } icon: {
            Image(systemName: "exclamationmark.triangle").foregroundStyle(.orange)
        }
        .accessibilityElement(children: .combine)
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text).font(.callout).foregroundStyle(.secondary)
    }

    private func isCode(_ attribute: MicrodataAttribute) -> Bool { model.source?.code.contains(attribute) == true }

    // MARK: - Labels

    private func label(_ text: LocalizedStringKey, _ attribute: MicrodataAttribute) -> some View {
        HStack(spacing: 6) {
            Text(text)
            htmlName(attribute.rawValue)
        }
    }

    private func htmlName(_ name: String) -> some View {
        Text(verbatim: name)
            .font(.system(.caption, design: .monospaced))
            .foregroundStyle(.secondary)
    }

    private func ask(_ question: Question) {
        answer = ""
        self.question = question
    }

    private func isAsking(_ question: Question) -> Binding<Bool> {
        Binding(get: { self.question == question }, set: { if !$0 { self.question = nil } })
    }
}
