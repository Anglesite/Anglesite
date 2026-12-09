import SwiftUI
import UniformTypeIdentifiers
import AnglesiteCore

/// Left pane: the component's structure outline plus the drag-and-drop palette (design spec
/// §4.1). Every drag has a non-drag alternative (#2293): rows have Move Up / Move Down (context
/// menu and Edit menu), and palette tiles are buttons that insert after the selection. Selection binds directly to `model.selectedNodeID`; drag/drop hit-testing decisions
/// (`dropZone`/parent+sibling resolution) and the resulting `insertNode`/`moveNode` dispatch live
/// on `ComponentEditorModel` (`performMove`/`performInsert`, #824) — this view only supplies the
/// SwiftUI-required synchronous guard (same file, not a self-drop) before handing off to the
/// model via `Task`.
struct ComponentEditorOutlinePane: View {
    @Bindable var model: ComponentEditorModel
    let onExtract: (String) -> Void
    /// The window's undo manager, handed to the model's outline undo (#2316).
    @Environment(\.undoManager) private var undoManager

    var body: some View {
        VStack(spacing: 0) {
            if let outlineError = model.outlineError {
                ComponentWriteErrorBanner(
                    model: model, failure: OwnerFacingCopy.Failure(summary: outlineError, detail: nil),
                    dismiss: { model.outlineError = nil })
                    .padding(.horizontal, 8)
                    .padding(.top, 6)
            }
            List(model.outlineRows, selection: $model.selectedNodeID) { row in
                outlineRow(row: row)
                    .tag(row.node.id)
            }
            .listStyle(.sidebar)
            // Edit ▸ Move Up / Move Down (⌥⌘↑/↓) for the selected node, live while this list has
            // focus (#2293). `BlockMoveMenuItems` reads it.
            .focusedValue(\.outlineMoveActions, outlineMoveActions)
            // Edit ▸ Cut / Copy / Paste for outline nodes (#2316), live while this list has
            // focus. A nil action leaves the modifier attached and shows the item disabled. Cut
            // and Copy write the pasteboard themselves once the sidecar answers, so they hand
            // SwiftUI no item providers.
            .onCutCommand(perform: model.canCutNode(model.selectedNodeID) ? {
                let snapshot = PasteboardSnapshot(.general)
                if let id = model.selectedNodeID { Task { await model.cutNode(id, snapshot: snapshot) } }
                return []
            } : nil)
            .onCopyCommand(perform: model.canCopyNode(model.selectedNodeID) ? {
                // Snapshot first: SwiftUI may clear the pasteboard before writing the zero
                // providers returned here; see `PasteboardSnapshot`.
                let snapshot = PasteboardSnapshot(.general)
                if let id = model.selectedNodeID { Task { await model.copyNode(id, snapshot: snapshot) } }
                return []
            } : nil)
            .onPasteCommand(
                of: [.anglesiteWYSIWYGBlockClipboard],
                validator: { _ in model.canPasteNode() ? true : nil },
                perform: { _ in Task { await model.pasteNode() } })
            // Edit ▸ Delete and the Delete key for the selected node. A nil action keeps the
            // modifier attached and shows Delete disabled (see `onDeleteCommand(active:perform:)`).
            .onDeleteCommand(perform: model.canDeleteNode(model.selectedNodeID) ? {
                if let id = model.selectedNodeID { Task { await model.deleteNode(id) } }
            } : nil)
            .onAppear { model.undoCoordinator.undoManager = undoManager }
            .onChange(of: undoManager) { _, newValue in model.undoCoordinator.undoManager = newValue }
            Divider()
            paletteView
                .frame(height: 160)
        }
    }

    private func outlineRow(row: ComponentOutline.Row) -> some View {
        HStack(spacing: 4) {
            Image(systemName: icon(for: row.node.kind))
                .foregroundStyle(.secondary)
            Text(label(for: row.node))
            if row.isSealed {
                Spacer()
                Image(systemName: "ellipsis.circle")
                    .foregroundStyle(.tertiary)
                    .help("Contains slot-fill content — double-click to edit \(row.node.tag ?? "this component")")
            }
        }
        .padding(.leading, CGFloat(row.depth) * 14)
        .contentShape(Rectangle())
        .draggable(OutlineDragPayload.move(ComponentDragItem(fileID: model.relativePath, nodeID: row.node.id)))
        .dropDestination(for: OutlineDragPayload.self) { items, location in
            guard let item = items.first else { return false }
            switch item {
            case .move(let dragItem):
                guard dragItem.fileID == model.relativePath, dragItem.nodeID != row.node.id else { return false }
                Task { await model.performMove(draggedNodeID: dragItem.nodeID, targetRow: row, location: location) }
                return true
            case .insert(let payload):
                Task { await model.performInsert(payload: payload.kind, targetRow: row, location: location) }
                return true
            }
        }
        .onTapGesture(count: 2) {
            guard row.isSealed else { return }
            model.openReferencedComponent(tag: row.node.tag)
        }
        .contextMenu {
            if model.canExtractComponent(row) {
                Button("Extract into Component…") {
                    onExtract(row.node.id)
                }
                Divider()
            }
            // Cut / Paste (#2316): move a node anywhere, even to another component or a page.
            // Paste goes after this row.
            Button("Cut") {
                Task { await model.cutNode(row.node.id) }
            }
            .disabled(!model.canCutNode(row.node.id))
            Button("Copy") {
                Task { await model.copyNode(row.node.id) }
            }
            .disabled(!model.canCopyNode(row.node.id))
            Button("Paste") {
                model.selectedNodeID = row.node.id
                Task { await model.pasteNode() }
            }
            .disabled(!model.canPasteNode())
            Button("Delete") {
                Task { await model.deleteNode(row.node.id) }
            }
            .disabled(!model.canDeleteNode(row.node.id))
            Divider()
            // The non-drag alternative to reordering by drag (#2293, WCAG 2.2 SC 2.5.7).
            // Disabled, not hidden, at the first/last place.
            Button("Move Up") {
                Task { await model.moveNode(row.node.id, .up) }
            }
            .disabled(!model.canMoveNode(row.node.id, .up))
            Button("Move Down") {
                Task { await model.moveNode(row.node.id, .down) }
            }
            .disabled(!model.canMoveNode(row.node.id, .down))
        }
    }

    private var outlineMoveActions: BlockMoveActions? {
        guard let id = model.selectedNodeID else { return nil }
        func action(_ direction: SiblingMove.Direction) -> (@MainActor () -> Void)? {
            guard model.canMoveNode(id, direction) else { return nil }
            return { Task { await model.moveNode(id, direction) } }
        }
        return BlockMoveActions(moveUp: action(.up), moveDown: action(.down))
    }

    private var paletteView: some View {
        let items = ComponentPalette.items(projectComponents: model.projectComponents, excluding: model.file)
        return ScrollView {
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 90))], spacing: 8) {
                ForEach(items) { item in
                    // A real button (#2293, WCAG 2.2 SC 2.5.7): click, Space, or VoiceOver's
                    // press inserts after the selected node, so dragging is optional. The drag
                    // still works for placing it anywhere else. `.draggable` sits on the label,
                    // not the button: on macOS a button's press gesture can claim the mouse-down
                    // and stop a drag on the button itself from starting.
                    Button {
                        Task { await model.insertFromPalette(item.kind) }
                    } label: {
                        VStack(spacing: 2) {
                            Image(systemName: item.systemImage)
                            Text(item.label).font(.caption2).lineLimit(1)
                        }
                        .frame(width: 84, height: 44)
                        .background(.quaternary, in: RoundedRectangle(cornerRadius: 6))
                        .contentShape(RoundedRectangle(cornerRadius: 6))
                        .draggable(OutlineDragPayload.insert(PaletteDragPayload(label: item.label, kind: item.kind)))
                    }
                    .buttonStyle(.plain)
                    // Space presses a focused button already; Return does the same here.
                    .onKeyPress(.return) {
                        Task { await model.insertFromPalette(item.kind) }
                        return .handled
                    }
                    .accessibilityLabel(Text("Insert \(item.label)"))
                    .help(Text("Insert \(item.label) after the selection"))
                    .contextMenu {
                        if case .component(_, let componentPath) = item.kind {
                            Button("Duplicate & Modify") {
                                Task { await model.duplicateComponent(path: componentPath) }
                            }
                        }
                    }
                }
            }
            .padding(8)
        }
    }

    private func icon(for kind: ComponentModel.Node.Kind) -> String {
        switch kind {
        case .fragment: "square.dashed"
        case .element: "chevron.left.forwardslash.chevron.right"
        case .component: "puzzlepiece.extension"
        case .expression: "curlybraces"
        case .slot: "tray"
        case .text: "text.alignleft"
        }
    }

    private func label(for node: ComponentModel.Node) -> String {
        switch node.kind {
        case .text: node.text ?? "text"
        case .expression: "{…}"
        default: node.tag ?? node.kind.rawValue
        }
    }
}
