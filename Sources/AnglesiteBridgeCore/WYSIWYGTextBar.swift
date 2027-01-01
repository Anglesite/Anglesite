import Foundation

/// The webview-agnostic half of the bar over selected text on the block editor canvas (#2831):
/// decoding of what the page says to show, and the JS call for a click in the bar. Each platform
/// shell owns the native bar. The page keeps the selection and the keyboard
/// (`JS/wysiwyg-engine/src/host/selection-toolbar.ts`).
public enum WYSIWYGTextBar {
    /// What a control in the bar does. The raw values are the page's names.
    public enum Action: String, CaseIterable, Sendable {
        case strong, em, code
        case rewrite, tighten, friendlier, formal, confident
        case accept, discard
    }

    /// A format that all of the selected text has. The bar has a button for four of them, and the Format
    /// menu has them all.
    public enum Format: String, CaseIterable, Sendable {
        case strong, em, code, link
        case ins, del, u, s, mark, small, q, cite, dfn, abbr, kbd, samp, `var`, sup, sub
        case b, i, bdi, time, ruby
        case bdoLeftToRight = "bdo-ltr", bdoRightToLeft = "bdo-rtl"
    }

    public enum Phase: Equatable, Sendable {
        case buttons
        case rewriting
        /// A suggested rewrite. `notice` says that it came from a smaller model than it was made
        /// for (#1965).
        case preview(text: String, notice: String?)
        /// `message` is `nil` when the page only knows that it didn't work.
        case failed(message: String?)

        init?(jsObject: Any?) {
            guard let object = jsObject as? [String: Any] else { return nil }
            switch object["kind"] as? String {
            case "buttons": self = .buttons
            case "rewriting": self = .rewriting
            case "preview":
                guard let text = object["text"] as? String else { return nil }
                self = .preview(text: text, notice: object["notice"] as? String)
            case "failed": self = .failed(message: object["message"] as? String)
            default: return nil
            }
        }
    }

    /// What the bar shows.
    public struct State: Equatable, Sendable {
        /// Where the selected text is.
        public var rect: WYSIWYGLinkEdit.ViewportRect
        public var formats: Set<Format>
        public var phase: Phase

        public init(rect: WYSIWYGLinkEdit.ViewportRect, formats: Set<Format> = [], phase: Phase = .buttons) {
            self.rect = rect
            self.formats = formats
            self.phase = phase
        }
    }

    /// One `text-bar` message. Messages can be handled out of order, so a host ignores one whose
    /// `revision` is lower than one it has seen.
    public struct Update: Equatable, Sendable {
        public var revision: Double
        /// `nil` closes the bar.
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
            guard let rect = WYSIWYGLinkEdit.ViewportRect(jsObject: object["rect"]),
                  let formats = object["formats"] as? [String], let phase = Phase(jsObject: object["phase"])
            else { return nil }
            self.init(revision: revision, state: State(
                rect: rect, formats: Set(formats.compactMap(Format.init(rawValue:))), phase: phase))
        }
    }

    /// The page-world call for a click in the bar. Pass the action's raw value as the `action` argument.
    public static let performScript = "window.__anglesiteWysiwygSelectionToolbar?.perform(action)"
}
