import AnglesiteBridgeCore
import AnglesiteCore
import AppKit
import Observation
import WebKit

/// The style that Format ▸ Font ▸ Copy Style copied last. It is the same in each window, and a post can
/// take the style of a page. It isn't on the pasteboard, so Copy and Paste still have their own content.
@MainActor @Observable
final class TextStyleClipboard {
    static let shared = TextStyleClipboard()
    var style: CopiedTextStyle?
}

/// Format ▸ Text, Copy Style and Paste Style on a page. The page makes each change (`text-layout.ts`), so
/// the caret stays where it is, and the change comes back as an op of the engine, which is a ⌘Z step.
extension WYSIWYGCanvasController {
    /// Whether the selected text can give or take a style. One with a component in it can't be edited here.
    var canStyleSelection: Bool {
        guard let textLayout else { return false }
        return model.blocks[textLayout.blockId]?.textLocked != true
    }

    func align(_ alignment: WYSIWYGTextLayout.Alignment) {
        changeLayout(of: "class") { controller, blockId in
            await controller.changesPage(WYSIWYGTextLayout.alignScript, ["align": alignment.rawValue, "id": blockId])
        }
    }

    func setDirection(_ direction: WYSIWYGTextLayout.Direction) {
        changeLayout(of: "dir") { controller, blockId in
            await controller.changesPage(WYSIWYGTextLayout.directScript, ["direction": direction.rawValue, "id": blockId])
        }
    }

    func copyStyle() {
        guard let webView, canStyleSelection else { return }
        Task {
            let reply = try? await webView.callAsyncJavaScript(
                WYSIWYGTextLayout.copyStyleScript, arguments: [:], in: nil, contentWorld: .page)
            guard let json = reply as? String,
                  let style = try? JSONDecoder().decode(CopiedTextStyle?.self, from: Data(json.utf8)) else {
                return NSSound.beep()
            }
            TextStyleClipboard.shared.style = style
        }
    }

    func pasteStyle(_ style: CopiedTextStyle) {
        guard canStyleSelection, let json = try? String(decoding: JSONEncoder().encode(style), as: UTF8.self) else { return }
        // A post's style has no alignment, so the block's tag stays as it is.
        changeLayout(of: style.align == nil ? nil : "class") { controller, _ in
            await controller.changesPage(WYSIWYGTextLayout.pasteStyleScript, ["style": json])
        }
    }

    /// Runs `change` on the selected text when an edit of its `attribute`, if it changes one, would lose none
    /// of the owner's code, such as `class={name}`. Beeps when it can't, or when the page couldn't save it. One at a time:
    /// each one reads the page's file as the one before left it.
    private func changeLayout(
        of attribute: String?, _ change: @escaping @MainActor (WYSIWYGCanvasController, BlockId) async -> Bool
    ) {
        guard let blockId = textLayout?.blockId else { return }
        focusCanvas()
        layoutChange = Task { [previous = layoutChange, weak self] in
            await previous?.value
            guard let self else { return }
            _ = try? await webView?.callAsyncJavaScript(
                WYSIWYGTextLayout.settleScript, arguments: [:], in: nil, contentWorld: .page)
            if let attribute, await !canSetAttribute(blockId: blockId, name: attribute) { return NSSound.beep() }
            guard await change(self, blockId) else { return NSSound.beep() }
            await addAlignmentRules(for: blockId)
        }
    }

    private func changesPage(_ script: String, _ arguments: [String: Any]) async -> Bool {
        let reply = try? await webView?.callAsyncJavaScript(script, arguments: arguments, in: nil, contentWorld: .page)
        return reply as? Bool == true
    }

    /// A site from before the template had the rules gets them with the first text that needs one. After the
    /// page edit, so that the two don't use the site's history at once.
    func addAlignmentRules(for blockId: BlockId) async {
        guard let siteDirectory = mediaSiteDirectory, case .string(let classes)? = model.blocks[blockId]?.props["class"],
              TextAlignmentRules.isNeeded(by: classes) else { return }
        let install = Task.detached(priority: .userInitiated) { try TextAlignmentRules.install(in: siteDirectory) }
        do {
            guard let path = try await install.value else { return }
            await SettingsCommitter.commitChanged(
                [path], in: siteDirectory, message: "anglesite: add the text alignment styles", commit: mediaCommit).value
        } catch {
            await LogCenter.shared.append(
                source: "wysiwyg", stream: .stderr,
                text: "couldn't add the text alignment styles: \(error.localizedDescription)") // owner-error-text: not shown (Debug pane)
            NSSound.beep()
        }
    }
}
