import AppKit
import AnglesiteBridgeCore
import AnglesiteCore

/// A real `NSMenu` for a right-clicked block, built from the engine's hit-test result — never a
/// web context menu (spec §8.1: "the engine hit-tests and reports the block under the cursor; the
/// host builds the menu"). Follows the target/action + `representedObject` convention already used
/// for the app's Dock menu (`AnglesiteApp.swift`'s `applicationDockMenu`), the only prior native
/// `NSMenu` construction in this codebase.
@MainActor
enum WYSIWYGBlockContextMenu {
    /// Boxes the controller + block id together as the `representedObject` every item shares,
    /// since `NSMenuItem.representedObject` takes a single `Any`.
    private final class Context {
        let controller: WYSIWYGCanvasController
        let blockId: BlockId
        init(controller: WYSIWYGCanvasController, blockId: BlockId) {
            self.controller = controller
            self.blockId = blockId
        }
    }

    private final class TextType {
        let context: Context
        let tag: String
        init(context: Context, tag: String) {
            self.context = context
            self.tag = tag
        }
    }

    static func build(for blockId: BlockId, controller: WYSIWYGCanvasController) -> NSMenu {
        let menu = NSMenu()
        menu.autoenablesItems = false
        let context = Context(controller: controller, blockId: blockId)
        let target = Target()

        // Cut / Copy / Paste (#2316), first, in the standard Mac order. Paste puts the block on
        // the pasteboard right after this one.
        for (title, action, enabled) in [
            (String(localized: "Cut"), #selector(Target.cutBlock(_:)), !controller.isTransferringBlock),
            (String(localized: "Copy"), #selector(Target.copyBlock(_:)), true),
            (String(localized: "Paste"), #selector(Target.pasteBlock(_:)), controller.canPasteBlock()),
        ] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = target
            item.representedObject = context
            item.isEnabled = enabled
            menu.addItem(item)
        }
        menu.addItem(.separator())

        // The text types of the Format menu (#2831), for text only. A context menu hides what doesn't
        // apply, where the menu bar shows it gray.
        if let current = controller.textType(of: blockId) {
            let submenu = NSMenu()
            submenu.autoenablesItems = false
            for group in [WYSIWYGTextType.text, WYSIWYGTextType.lists] {
                let choices = group.filter { $0 == current || controller.canTurn(blockId, into: $0) }
                if !choices.isEmpty, submenu.numberOfItems > 0 { submenu.addItem(.separator()) }
                for tag in choices {
                    let item = NSMenuItem(
                        title: WYSIWYGSlashMenuItems.title(of: tag), action: #selector(Target.chooseTextType(_:)), keyEquivalent: "")
                    item.target = target
                    item.representedObject = TextType(context: context, tag: tag)
                    item.state = tag == current ? .on : .off
                    item.isEnabled = controller.canTurn(blockId, into: tag)
                    submenu.addItem(item)
                }
            }
            if submenu.numberOfItems > 0 {
                let format = NSMenuItem(title: String(localized: "Format"), action: nil, keyEquivalent: "")
                format.submenu = submenu
                menu.addItem(format)
                menu.addItem(.separator())
            }
        }

        let duplicate = NSMenuItem(title: "Duplicate", action: #selector(Target.duplicate(_:)), keyEquivalent: "")
        duplicate.target = target
        duplicate.representedObject = context
        menu.addItem(duplicate)

        let delete = NSMenuItem(title: "Delete", action: #selector(Target.delete(_:)), keyEquivalent: "")
        delete.target = target
        delete.representedObject = context
        menu.addItem(delete)

        // Move Up / Move Down (#2293): the non-drag alternative to reordering by drag. Disabled,
        // not hidden, at the first/last place, so the menu keeps its shape (Mac convention).
        menu.addItem(.separator())
        for (title, action, direction) in [
            (String(localized: "Move Up"), #selector(Target.moveUp(_:)), SiblingMove.Direction.up),
            (String(localized: "Move Down"), #selector(Target.moveDown(_:)), SiblingMove.Direction.down),
        ] {
            let item = NSMenuItem(title: title, action: action, keyEquivalent: "")
            item.target = target
            item.representedObject = context
            item.isEnabled = !controller.isMovingBlock && controller.moveTarget(for: blockId, direction: direction) != nil
            menu.addItem(item)
        }

        // `target` (an NSObject, needed for #selector/Objective-C dispatch) must outlive the
        // menu's lifetime on screen — stash it as an associated object on the menu itself so it
        // isn't deallocated the instant `build` returns.
        objc_setAssociatedObject(menu, &targetAssociationKey, target, .OBJC_ASSOCIATION_RETAIN)
        return menu
    }

    @MainActor
    private final class Target: NSObject {
        @objc func chooseTextType(_ sender: NSMenuItem) {
            guard let choice = sender.representedObject as? TextType else { return }
            choice.context.controller.turnBlock(choice.context.blockId, into: choice.tag)
        }

        @objc func duplicate(_ sender: NSMenuItem) {
            guard let context = sender.representedObject as? Context else { return }
            context.controller.selectedBlockId = context.blockId
            Task { await context.controller.duplicateSelectedBlock() }
        }

        @objc func delete(_ sender: NSMenuItem) {
            guard let context = sender.representedObject as? Context else { return }
            context.controller.selectedBlockId = context.blockId
            Task { await context.controller.deleteSelectedBlock() }
        }

        @objc func cutBlock(_ sender: NSMenuItem) {
            guard let context = sender.representedObject as? Context else { return }
            context.controller.selectedBlockId = context.blockId
            Task { await context.controller.cutSelectedBlock() }
        }

        @objc func copyBlock(_ sender: NSMenuItem) {
            guard let context = sender.representedObject as? Context else { return }
            context.controller.selectedBlockId = context.blockId
            context.controller.copySelectedBlock()
        }

        @objc func pasteBlock(_ sender: NSMenuItem) {
            guard let context = sender.representedObject as? Context else { return }
            context.controller.selectedBlockId = context.blockId
            Task { await context.controller.pasteBlock() }
        }

        @objc func moveUp(_ sender: NSMenuItem) {
            guard let context = sender.representedObject as? Context else { return }
            context.controller.selectedBlockId = context.blockId
            Task { await context.controller.moveSelectedBlock(.up) }
        }

        @objc func moveDown(_ sender: NSMenuItem) {
            guard let context = sender.representedObject as? Context else { return }
            context.controller.selectedBlockId = context.blockId
            Task { await context.controller.moveSelectedBlock(.down) }
        }
    }
}

@MainActor private var targetAssociationKey: UInt8 = 0
