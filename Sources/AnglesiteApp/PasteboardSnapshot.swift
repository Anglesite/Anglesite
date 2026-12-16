import AppKit

/// What a pasteboard held at one moment, so a failed outline Cut or Copy (#2316) can put it back.
///
/// Edit ▸ Copy reaches the outline through `.onCopyCommand`, which must answer at once, but the
/// node's markup comes from the sidecar later. So the handler gives SwiftUI no item providers and
/// writes the pasteboard itself when the read succeeds. If SwiftUI clears the pasteboard before
/// it writes those (zero) providers, a failed read would leave the owner's clipboard empty. The
/// handler takes a snapshot first; on failure, `restore(to:)` puts it back, but only when the
/// pasteboard changed and is now empty — never over something another app wrote meanwhile.
struct PasteboardSnapshot: Sendable {
    private let changeCount: Int
    /// Each pasteboard item as its type identifiers and data, in order.
    private let items: [[(type: String, data: Data)]]

    @MainActor
    init(_ pasteboard: NSPasteboard) {
        changeCount = pasteboard.changeCount
        items = (pasteboard.pasteboardItems ?? []).map { item -> [(type: String, data: Data)] in
            item.types.compactMap { type -> (type: String, data: Data)? in
                guard let data = item.data(forType: type) else { return nil }
                return (type: type.rawValue, data: data)
            }
        }
    }

    /// Puts the snapshot back if `pasteboard` was cleared since and nothing was written to it.
    /// Returns whether it did.
    @MainActor
    @discardableResult
    func restore(to pasteboard: NSPasteboard) -> Bool {
        guard pasteboard.changeCount != changeCount,
              (pasteboard.pasteboardItems ?? []).isEmpty,
              !items.isEmpty else { return false }
        pasteboard.clearContents()
        let restored = items.map { entries in
            let item = NSPasteboardItem()
            for entry in entries { item.setData(entry.data, forType: NSPasteboard.PasteboardType(entry.type)) }
            return item
        }
        return pasteboard.writeObjects(restored)
    }
}
