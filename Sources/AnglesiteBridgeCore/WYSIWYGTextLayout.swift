import Foundation
import AnglesiteCore

/// The webview-agnostic half of Format ▸ Text, Copy Style and Paste Style on the block editor canvas: what
/// the page says about the selected text, and the JS calls for the menu
/// (`JS/wysiwyg-engine/src/text-layout.ts`).
public enum WYSIWYGTextLayout {
    /// Where the lines of a text are, as the owner sees them. The raw values are the page's names.
    public enum Alignment: String, CaseIterable, Sendable {
        case left, center, right, justify
    }

    public enum Direction: String, CaseIterable, Sendable {
        case leftToRight = "ltr"
        case rightToLeft = "rtl"
    }

    /// How the selected text looks on the page now.
    public struct State: Equatable, Sendable {
        public var blockId: BlockId
        public var alignment: Alignment
        public var direction: Direction

        public init(blockId: BlockId, alignment: Alignment, direction: Direction) {
            self.blockId = blockId
            self.alignment = alignment
            self.direction = direction
        }
    }

    /// One `text-layout` message. Messages can be handled out of order, so a host ignores one whose
    /// `revision` is lower than one it has seen.
    public struct Update: Equatable, Sendable {
        public var revision: Double
        /// `nil` when no text is selected that can have an alignment and a direction.
        public var state: State?

        public init(revision: Double, state: State?) {
            self.revision = revision
            self.state = state
        }

        /// Decodes the message's body, or returns `nil` for a shape this doesn't know.
        init?(body: [String: Any]) {
            guard let revision = WYSIWYGLinkEdit.Context.number(body["revision"]) else { return nil }
            guard let object = body["state"] as? [String: Any] else {
                self.init(revision: revision, state: nil)
                return
            }
            guard let blockId = object["blockId"] as? String,
                  let alignment = (object["align"] as? String).flatMap(Alignment.init(rawValue:)),
                  let direction = (object["direction"] as? String).flatMap(Direction.init(rawValue:)) else { return nil }
            self.init(revision: revision, state: State(blockId: blockId, alignment: alignment, direction: direction))
        }
    }

    /// Saves what was typed. Call it with `callAsyncJavaScript`, like the others here.
    public static let settleScript = "await window.__anglesiteWysiwygTextLayout?.settle()"
    /// Takes an ``Alignment`` raw value as `align`, and the block as `id`. Returns whether it was saved.
    public static let alignScript = "return await window.__anglesiteWysiwygTextLayout?.align(align, id) ?? false"
    /// Takes a ``Direction`` raw value as `direction`, and the block as `id`. Returns whether it was saved.
    public static let directScript = "return await window.__anglesiteWysiwygTextLayout?.direct(direction, id) ?? false"
    /// Returns a ``CopiedTextStyle`` as JSON, or nothing with no text selected.
    public static let copyStyleScript = "return JSON.stringify(window.__anglesiteWysiwygTextLayout?.copyStyle() ?? null)"
    /// Takes a ``CopiedTextStyle`` as JSON in `style`. Returns whether it was saved.
    public static let pasteStyleScript = "return await window.__anglesiteWysiwygTextLayout?.pasteStyle(JSON.parse(style)) ?? false"
}
