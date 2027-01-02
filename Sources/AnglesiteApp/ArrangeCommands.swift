import AnglesiteCore
import SwiftUI

/// The Arrange menu (menu-bar spec §2.7). It is for parts that have a free place, which today are only the
/// parts of a drawing in the Drawing sheet. On a page, each element has its place from the layout, so the
/// items are gray there. Send to Back has no shortcut: the one of other apps, ⇧⌘B, is Paragraph here.
struct ArrangeCommands: Commands {
    private var sheet: DrawingSheetModel? { DrawingSheetModel.Front.shared.model }

    var body: some Commands {
        CommandMenu("Arrange") {
            Group {
                Button("Bring Forward") { sheet?.reorder(.forward) }
                Button("Bring to Front") { sheet?.reorder(.toFront) }
                Button("Send Backward") { sheet?.reorder(.backward) }
                Button("Send to Back") { sheet?.reorder(.toBack) }
            }
            .disabled(!can(\.canChange))

            Divider()

            Menu("Align Objects") {
                Button("Left") { change { $0.align(.start, .horizontal) } }
                Button("Center") { change { $0.align(.middle, .horizontal) } }
                Button("Right") { change { $0.align(.end, .horizontal) } }
                Divider()
                Button("Top") { change { $0.align(.start, .vertical) } }
                Button("Middle") { change { $0.align(.middle, .vertical) } }
                Button("Bottom") { change { $0.align(.end, .vertical) } }
            }
            .disabled(!can(\.canChange))

            Menu("Distribute Objects") {
                Button("Horizontally") { change { $0.distribute(.horizontal) } }
                Button("Vertically") { change { $0.distribute(.vertical) } }
            }
            .disabled(!can(\.canDistribute))

            Divider()

            Group {
                Button("Flip Horizontally") { change { $0.flip(.horizontal) } }
                Button("Flip Vertically") { change { $0.flip(.vertical) } }
            }
            .disabled(!can(\.canFlip))

            Divider()

            Button("Lock") { sheet?.setLocked(true) }
                .keyboardShortcut("l")
                .disabled(!can(\.canLock))
            Button("Unlock") { sheet?.setLocked(false) }
                .keyboardShortcut("l", modifiers: [.command, .option])
                .disabled(!can(\.canUnlock))

            Divider()

            Button("Group") { change { $0.group() } }
                .keyboardShortcut("g", modifiers: [.command, .option])
                .disabled(!can(\.canGroup))
            Button("Ungroup") { sheet?.ungroup() }
                .keyboardShortcut("g", modifiers: [.command, .option, .shift])
                .disabled(!can(\.canUngroup))
        }
    }

    private func can(_ command: KeyPath<DrawingEditor, Bool>) -> Bool { sheet?.editor[keyPath: command] ?? false }

    private func change(_ change: (inout DrawingEditor) -> Void) { sheet?.edit(change) }
}
