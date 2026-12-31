import AnglesiteCore
import SwiftUI

/// Website Settings ▸ Menu: the links at the top of every page, and folders of links (#2945).
struct SiteMenuTab: View {
    @Bindable var model: SiteMenuModel

    private enum Field: Hashable {
        case title(UUID)
        case address(UUID)

        var item: UUID {
            switch self {
            case .title(let id), .address(let id): id
            }
        }
    }

    private static let rowHeight: CGFloat = 30
    private static let titleWidth: CGFloat = 220

    @Environment(\.undoManager) private var undoManager
    @FocusState private var focusedField: Field?

    var body: some View {
        SettingsBox(title: "Navigation Menu") {
            VStack(alignment: .leading, spacing: 10) {
                note("Visitors see these links at the top of every page. A press on a folder's title opens its links.")
                VStack(spacing: 0) {
                    if model.menu.items.isEmpty {
                        Text("No links yet. Add one below.")
                            .foregroundStyle(.secondary)
                            .frame(maxWidth: .infinity, minHeight: 90)
                    } else {
                        columnTitles
                        Divider()
                        list
                    }
                    Divider()
                    buttons
                }
                .background(Color(nsColor: .controlBackgroundColor))
                .clipShape(RoundedRectangle(cornerRadius: 6, style: .continuous))
                .overlay {
                    RoundedRectangle(cornerRadius: 6, style: .continuous).stroke(Color.secondary.opacity(0.25))
                }
                .disabled(model.loadFailed)
                if model.showsBesideOwnHeader {
                    note("This site's header is your own, so the menu shows beside what is in it.")
                }
            }
        }
        .onChange(of: undoManager, initial: true) { _, undoManager in model.undoManager = undoManager }
        .onChange(of: focusedField) { _, field in
            if let field { model.selection = field.item }
        }
    }

    private var columnTitles: some View {
        HStack(spacing: 8) {
            Text("Title").frame(width: Self.titleWidth + 24, alignment: .leading)
            Text("Opens").frame(maxWidth: .infinity, alignment: .leading)
        }
        .font(.caption)
        .foregroundStyle(.secondary)
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .accessibilityHidden(true)
    }

    private var list: some View {
        let rows = model.menu.rows
        return List(selection: $model.selection) {
            ForEach(rows) { row in
                line(row).frame(height: Self.rowHeight - 6).listRowSeparator(.hidden)
            }
            .onMove { source, destination in
                if let first = source.first { model.moveRow(from: first, to: destination) }
            }
        }
        .listStyle(.plain)
        // The settings scroll as one page, so the list has room for every line.
        .scrollDisabled(true)
        .frame(height: CGFloat(rows.count) * Self.rowHeight + 12)
        .onDeleteCommand { model.removeSelection() }
        .accessibilityIdentifier(AXID.settingsMenuList)
    }

    private func line(_ row: SiteMenu.Row) -> some View {
        let indent: CGFloat = row.folder == nil ? 0 : 22
        return HStack(spacing: 8) {
            Image(systemName: row.item.isFolder ? "folder" : "link")
                .foregroundStyle(.secondary)
                .frame(width: 16)
                .accessibilityHidden(true)
            TextField(row.item.isFolder ? "Folder title" : "Link title", text: text(row.id, \.label))
                .fontWeight(row.item.isFolder ? .semibold : .regular)
                .focused($focusedField, equals: .title(row.id))
                .frame(width: Self.titleWidth - indent)
            if row.item.isFolder {
                Text("^[\(row.item.links?.count ?? 0) link](inflect: true)")
                    .foregroundStyle(.secondary)
            } else {
                TextField("Page or web address", text: text(row.id, \.path))
                    .focused($focusedField, equals: .address(row.id))
            }
            Spacer(minLength: 0)
        }
        .textFieldStyle(.plain)
        .padding(.leading, indent)
        .accessibilityElement(children: .contain)
        .accessibilityLabel(row.folder.flatMap { model.menu[id: $0]?.label }.map { Text("In the folder \($0)") } ?? Text("Menu"))
    }

    private func text(_ id: UUID, _ value: WritableKeyPath<SiteMenu.Item, String>) -> Binding<String> {
        Binding(
            get: { model.menu[id: id]?[keyPath: value] ?? "" },
            set: { newValue in
                guard var item = model.menu[id: id], item[keyPath: value] != newValue else { return }
                item[keyPath: value] = newValue
                model.menu[id: id] = item
            })
    }

    private var buttons: some View {
        HStack(spacing: 6) {
            Menu {
                Menu("Link to a Page") {
                    ForEach(model.pages) { page in
                        Button { add(SiteMenu.Item(label: page.name, path: page.path)) } label: {
                            Text(verbatim: "\(page.name) (\(page.path))")
                        }
                    }
                }
                Button("Link to Another Site") { add(SiteMenu.Item(label: "", path: "")) }
                Divider()
                Button("Folder") { add(SiteMenu.Item(label: "", links: [])) }
            } label: {
                Label("Add", systemImage: "plus")
            }
            .menuStyle(.button)
            .fixedSize()
            .accessibilityIdentifier(AXID.settingsMenuAdd)

            Group {
                button("Remove", "minus", isEnabled: model.selection != nil) { model.removeSelection() }
                button("Move Up", "arrow.up", isEnabled: model.canMoveSelection(.up)) { model.moveSelection(.up) }
                    .keyboardShortcut(.upArrow, modifiers: [.command, .option])
                button("Move Down", "arrow.down", isEnabled: model.canMoveSelection(.down)) { model.moveSelection(.down) }
                    .keyboardShortcut(.downArrow, modifiers: [.command, .option])
            }
            Spacer()
            if model.isSaving { ProgressView().controlSize(.small) }
        }
        .padding(8)
    }

    private func button(
        _ title: LocalizedStringKey, _ symbol: String, isEnabled: Bool, action: @escaping () -> Void
    ) -> some View {
        Button(action: action) {
            Label(title, systemImage: symbol).labelStyle(.iconOnly).frame(minWidth: 14, minHeight: 16)
        }
        .help(title)
        .disabled(!isEnabled)
    }

    private func add(_ item: SiteMenu.Item) {
        model.add(item)
        focusedField = .title(item.id)
    }

    private func note(_ text: LocalizedStringKey) -> some View {
        Text(text)
            .font(.callout)
            .foregroundStyle(.secondary)
            .fixedSize(horizontal: false, vertical: true)
    }
}
