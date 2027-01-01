import SwiftUI
import UniformTypeIdentifiers
import AnglesiteBridgeCore
import AnglesiteCore

extension UTType {
    /// App-internal only (no Info.plist export needed) — this payload never leaves the app's own
    /// drag sessions, so a dynamic UTType is sufficient, same posture `ComponentOutline.swift`'s
    /// `OutlineDragPayload` Transferable already takes for the Component Editor's own in-app drags.
    static let wysiwygBlockPaletteEntry = UTType(exportedAs: "io.dwk.anglesite.wysiwyg-block-palette-entry")
}

/// What a palette row exports when dragged into the canvas: which block of the list it is.
struct WYSIWYGPaletteDragPayload: Codable, Transferable {
    let id: WYSIWYGBlockPaletteEntry.ID

    init(_ entry: WYSIWYGBlockPaletteEntry) {
        id = entry.id
    }

    static var transferRepresentation: some TransferRepresentation {
        CodableRepresentation(contentType: .wysiwygBlockPaletteEntry)
    }
}

/// The native block palette (#1588 Task 9, design doc §4: "native source list"). A row inserts after
/// the selected block (same as `InsertCommands`'s menu items) on double-click, Return, or Space, or
/// with VoiceOver's default action; dragging a row into the canvas places it anywhere else. The
/// keyboard paths are the non-drag alternative WCAG 2.2 SC 2.5.7 asks for (#2293) — a plain
/// `onTapGesture(count: 2)` reached only the mouse.
struct WYSIWYGPaletteView: View {
    let entries: [WYSIWYGBlockPaletteEntry]
    let onInsert: (WYSIWYGBlockPaletteEntry) -> Void

    @State private var selection: WYSIWYGBlockPaletteEntry.ID?

    var body: some View {
        List(selection: $selection) {
            ForEach(WYSIWYGBlockPaletteEntry.Group.allCases, id: \.self) { group in
                let members = entries.filter { $0.group == group }
                if !members.isEmpty {
                    Section(group.title) {
                        ForEach(members) { row($0) }
                    }
                }
            }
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

    private func row(_ entry: WYSIWYGBlockPaletteEntry) -> some View {
        Label(entry.displayName, systemImage: entry.item.symbolName)
            .help(entry.details)
            .draggable(WYSIWYGPaletteDragPayload(entry))
            .accessibilityAddTraits(.isButton)
            .accessibilityHint(Text("Inserts this block after the selected one, or at the end of the page"))
            .accessibilityAction { onInsert(entry) }
    }

    private func insert(_ ids: Set<WYSIWYGBlockPaletteEntry.ID>) {
        for entry in entries where ids.contains(entry.id) {
            onInsert(entry)
        }
    }
}

extension WYSIWYGBlockPaletteEntry.Group {
    var title: String {
        switch self {
        case .text: String(localized: "Text")
        case .block: String(localized: "Blocks")
        case .effect: String(localized: "Effects")
        }
    }
}

/// The list of blocks as menu items, a section for each group (#2831).
struct WYSIWYGBlockMenuItems: View {
    let canvas: WYSIWYGCanvasController
    var groups = WYSIWYGBlockPaletteEntry.Group.allCases

    var body: some View {
        ForEach(groups, id: \.self) { group in
            let entries = canvas.blockPalette.filter { $0.group == group }
            if !entries.isEmpty {
                Section(group.title) {
                    ForEach(entries) { entry in
                        Button(entry.displayName) {
                            Task { await canvas.insertBlock(entry.item) }
                        }
                    }
                }
            }
        }
    }
}
