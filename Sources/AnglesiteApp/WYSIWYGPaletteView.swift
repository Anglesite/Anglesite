import SwiftUI
import UniformTypeIdentifiers
import AnglesiteCore

extension UTType {
    /// App-internal only (no Info.plist export needed) — this payload never leaves the app's own
    /// drag sessions, so a dynamic UTType is sufficient, same posture `ComponentOutline.swift`'s
    /// `OutlineDragPayload` Transferable already takes for the Component Editor's own in-app drags.
    static let wysiwygBlockPaletteEntry = UTType(exportedAs: "io.dwk.anglesite.wysiwyg-block-palette-entry")
}

/// What a palette row exports when dragged into the canvas (Task 11 reads this on drop) — just
/// enough to build a fresh `BlockNodeContent`, not the whole `WYSIWYGBlockPaletteEntry` (whose
/// `id`/`props` schema the drop target doesn't need to carry across the drag).
struct WYSIWYGPaletteDragPayload: Codable, Transferable {
    let kind: BlockKind
    let componentName: String
    let displayName: String
    /// See `WYSIWYGBlockPaletteEntry.manifestName`. Without it a dropped component gets a guessed import.
    let manifestName: String?

    init(_ entry: WYSIWYGBlockPaletteEntry) {
        kind = entry.kind
        componentName = entry.componentName
        displayName = entry.displayName
        manifestName = entry.manifestName
    }

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .wysiwygBlockPaletteEntry)
    }
}

/// The native block palette (#1588 Task 9, design doc §4: "native source list"). A row inserts at
/// the page root (same as `InsertCommands`'s menu items) on double-click, Return, or Space, or
/// with VoiceOver's default action; dragging a row into the canvas places it anywhere else. The
/// keyboard paths are the non-drag alternative WCAG 2.2 SC 2.5.7 asks for (#2293) — a plain
/// `onTapGesture(count: 2)` reached only the mouse.
struct WYSIWYGPaletteView: View {
    let entries: [WYSIWYGBlockPaletteEntry]
    let onInsert: (WYSIWYGBlockPaletteEntry) -> Void

    @State private var selection: WYSIWYGBlockPaletteEntry.ID?

    var body: some View {
        List(entries, selection: $selection) { entry in
            Label(entry.displayName, systemImage: Self.icon(for: entry.kind))
                .draggable(WYSIWYGPaletteDragPayload(entry))
                .accessibilityAddTraits(.isButton)
                .accessibilityHint(Text("Inserts this block at the end of the page"))
                .accessibilityAction { onInsert(entry) }
        }
        .listStyle(.sidebar)
        // `primaryAction` is the macOS list's double-click and Return action.
        .contextMenu(forSelectionType: WYSIWYGBlockPaletteEntry.ID.self) { ids in
            if let entry = entries.first(where: { ids.contains($0.id) }) {
                Button("Insert") { onInsert(entry) }
            }
        } primaryAction: { ids in
            insert(ids)
        }
        .onKeyPress(.space) {
            guard let selection else { return .ignored }
            insert([selection])
            return .handled
        }
    }

    private func insert(_ ids: Set<WYSIWYGBlockPaletteEntry.ID>) {
        for entry in entries where ids.contains(entry.id) {
            onInsert(entry)
        }
    }

    private static func icon(for kind: BlockKind) -> String {
        switch kind {
        case .text: "text.alignleft"
        case .astro: "square.on.square"
        case .customElement: "puzzlepiece"
        // `.element`/`.fragment` (#1222) are structural target kinds the sidecar transport
        // reports on existing nodes — no palette entry (`WYSIWYGCanvasController.stubBlockPalette`)
        // is ever built with either kind, but the switch must stay exhaustive.
        case .element: "chevron.left.slash.chevron.right"
        case .fragment: "square.dashed"
        }
    }
}
