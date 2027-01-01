import Foundation

/// The webview-agnostic half of Insert ▸ Equation…: the calls to the page for a formula in the text that is
/// being edited. `beginFormulaEdit` holds the place, and then one of `commitFormulaEdit` or `cancelLinkEdit`
/// (`WYSIWYGLinkEdit.cancelScript`) releases it.
public enum WYSIWYGFormulaEdit {
    /// `beginFormulaEdit`'s reply.
    public struct Context: Equatable, Sendable {
        /// The `<math>` element of the selected formula. `nil` when the owner adds a new one at the caret.
        public var source: String?
        /// Whether the text has nothing in it yet, so that a new formula is on its own line there.
        public var isAlone: Bool

        /// Creates a context.
        public init(source: String?, isAlone: Bool) {
            self.source = source
            self.isAlone = isAlone
        }

        /// Decodes the page's reply, or returns `nil` when no text that can have a formula is being edited.
        public init?(jsReply: Any?) {
            guard let object = jsReply as? [String: Any] else { return nil }
            self.init(source: object["source"] as? String, isAlone: object["isAlone"] as? Bool == true)
        }
    }

    public static let beginScript = "return window.__anglesiteWysiwygRichTextEditor?.beginFormulaEdit() ?? null"

    /// Pass the new `<math>` element as the `source` argument. Its reply is a
    /// `WYSIWYGLinkEdit.CommitResult`.
    public static let commitScript =
        "return window.__anglesiteWysiwygRichTextEditor?.commitFormulaEdit(source) ?? \"stale\""
}
